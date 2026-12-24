#pragma once
typedef struct SCValue SCValue;
SCValue *sc_eval(const char *expr);
void sc_free(SCValue *value);
int sc_integer(SCValue *value, long *result);
int sc_digits(const char *expr, int unit, char buf[5000], long *places, double *approx);
