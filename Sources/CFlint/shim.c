#include <stdlib.h>
#include <mpfr.h>
#include "CFlint.h"
#include <flint/gr.h>
#include <flint/ca.h>
#include <flint/acb.h>
#include <flint/gr_generic.h>
#include <string.h>

// Each expression owns a real Calcium context, including all extension fields.
struct SCValue {
    gr_ctx_t ring;
    ca_t x;
};

static ca_ctx_struct *context(SCValue *v) { return gr_ctx_data_as_ptr(v->ring); }

void sc_free(SCValue *v) {
    ca_clear(v->x, context(v));
    gr_ctx_clear(v->ring);
    free(v);
}

SCValue *sc_eval(const char *expr) {
    SCValue *v = calloc(1, sizeof(*v));
    if (!v)
        return NULL;
    gr_ctx_init_real_ca(v->ring);
    gr_ctx_ca_set_option(v->ring, CA_OPT_PREC_LIMIT, 20000);
    // Factoring large integers for a symbolic square root can block the launcher.
    gr_ctx_ca_set_option(v->ring, CA_OPT_SMOOTH_LIMIT, 4);
    ca_init(v->x, context(v));
    if (gr_set_str(v->x, expr, v->ring) != GR_SUCCESS ||
        ca_check_is_number(v->x, context(v)) != T_TRUE) {
        sc_free(v);
        return NULL;
    }
    return v;
}

int sc_integer(SCValue *v, long *result) {
    fmpz_t z;
    fmpz_init(z);
    int ok = ca_get_fmpz(z, v->x, context(v)) && fmpz_fits_si(z);
    if (ok)
        *result = fmpz_get_si(z);
    fmpz_clear(z);
    return ok;
}

// Round a nonnegative exact fraction to the requested decimal grid, ties to even.
static void quantize(fmpz_t result, const fmpq_t x, long places) {
    fmpz_t scale, num, den, rem;
    fmpz_init_set_ui(scale, 10);
    fmpz_pow_ui(scale, scale, labs(places));
    fmpz_init(num);
    fmpz_init(den);
    fmpz_init(rem);
    fmpz_abs(num, fmpq_numref(x));
    fmpz_set(den, fmpq_denref(x));
    if (places >= 0)
        fmpz_mul(num, num, scale);
    else
        fmpz_mul(den, den, scale);
    fmpz_fdiv_qr(result, rem, num, den);
    int cmp = fmpz_cmp2abs(den, rem);
    if (cmp < 0 || (cmp == 0 && fmpz_is_odd(result)))
        fmpz_add_ui(result, result, 1);
    fmpz_clear(scale);
    fmpz_clear(num);
    fmpz_clear(den);
    fmpz_clear(rem);
}

static int digits(const fmpq_t x, int unit, char *buf, long *places) {
    if (fmpq_is_zero(x)) {
        strcpy(buf, "0");
        *places = 0;
        return 1;
    }
    // Find the leading decimal place using MPFR, then round the exact fraction.
    mpfr_t m;
    mpfr_init2(m, 128);
    fmpq_get_mpfr(m, x, MPFR_RNDN);
    mpfr_exp_t exp;
    char *tmp = mpfr_get_str(NULL, &exp, 10, 36, m, MPFR_RNDN);
    mpfr_free_str(tmp);
    mpfr_clear(m);
    if (exp > 4933 || exp < -4932)
        return 0;
    *places = unit ? (exp > 0 ? 2 : 3 - exp) : ((exp > 15 || exp <= -9 ? 10 : 12) - exp);
    fmpz_t z;
    fmpz_init(z);
    quantize(z, x, *places);
    if (fmpq_sgn(x) < 0)
        fmpz_neg(z, z);
    while (!fmpz_is_zero(z) && fmpz_fdiv_ui(z, 10) == 0) {
        fmpz_divexact_ui(z, z, 10);
        --*places;
    }
    fmpz_get_str(buf, 10, z);
    fmpz_clear(z);
    return 1;
}

static int interval_digits(arb_srcptr real, int unit, char *buf, long *places) {
    if (!arb_is_finite(real) || arb_contains_zero(real) || arb_rel_accuracy_bits(real) < 48)
        return 0;
    fmpq_t lo, hi;
    fmpq_init(lo);
    fmpq_init(hi);
    arf_t l, h;
    arf_init(l);
    arf_init(h);
    arb_get_interval_arf(l, h, real, FLINT_MAX(128, arb_bits(real) + 32));
    arf_get_fmpq(lo, l);
    arf_get_fmpq(hi, h);
    arf_clear(l);
    arf_clear(h);
    char other[5000];
    long scale;
    int ok = digits(lo, unit, buf, places) && digits(hi, unit, other, &scale) && scale == *places &&
             !strcmp(other, buf);
    fmpq_clear(lo);
    fmpq_clear(hi);
    return ok;
}

// Return signed integer digits and the decimal scale only if both bounds agree.
static int symbolic_digits(SCValue *v, int unit, char *buf, long *places, double *approx) {
    ca_ctx_struct *ctx = context(v);
    acb_t a;
    acb_init(a);
    ca_get_acb(a, v->x, 96, ctx);
    arb_ptr real = acb_realref(a);
    int ok = 0;
    if (!acb_is_finite(a) ||
        (!arb_contains_zero(real) && arf_cmpabs_2exp_si(arb_midref(real), -16384) < 0) ||
        arf_cmpabs_2exp_si(arb_midref(real), 16384) >= 0)
        goto done;
    *approx = arf_get_d(arb_midref(real), ARF_RND_NEAR);
    fmpq_t lo;
    fmpq_init(lo);
    if (ca_get_fmpq(lo, v->x, ctx)) {
        ok = digits(lo, unit, buf, places);
    } else if (arb_contains_zero(real) && ca_check_is_zero(v->x, ctx) == T_TRUE) {
        strcpy(buf, "0");
        *places = 0;
        ok = 1;
    } else if (!arb_contains_zero(real)) {
        if (unit && arf_cmpabs_2exp_si(arb_midref(real), 64) > 0)
            ca_get_acb(a, v->x, arf_abs_bound_lt_2exp_si(arb_midref(real)) + 96, ctx);
        ok = interval_digits(real, unit, buf, places);
    }
    fmpq_clear(lo);
done:
    acb_clear(a);
    return ok;
}

// Evaluate the complete expression in Arb first. Accept only an enclosure
// whose endpoints give the same displayed result. Calcium resolves exact
// cancellations and rounding boundaries that intervals alone cannot decide.
int sc_digits(const char *expr, int unit, char *buf, long *places, double *approx) {
    gr_ctx_t ring;
    gr_ctx_init_real_arb(ring, 2048);
    arb_t x;
    arb_init(x);
    int status = gr_generic_set_str_ring_exponents(x, expr, ring);
    int ok = 0;
    if (!status && arb_is_zero(x)) {
        strcpy(buf, "0");
        *places = 0;
        *approx = 0;
        ok = 1;
    } else if (!status && arb_is_finite(x) && !arb_contains_zero(x) &&
               arf_cmpabs_2exp_si(arb_midref(x), -16384) >= 0 &&
               arf_cmpabs_2exp_si(arb_midref(x), 16384) < 0) {
        ok = interval_digits(x, unit, buf, places);
        *approx = arf_get_d(arb_midref(x), ARF_RND_NEAR);
    }
    arb_clear(x);
    gr_ctx_clear(ring);
    if (ok || (status & GR_DOMAIN))
        return ok;
    SCValue *v = sc_eval(expr);
    if (!v)
        return 0;
    ok = symbolic_digits(v, unit, buf, places, approx);
    sc_free(v);
    return ok;
}
