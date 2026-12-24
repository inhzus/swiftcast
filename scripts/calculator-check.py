#!/usr/bin/env python3
"""Checks the calculator against an independent high-precision reference.

Builds `calc-eval` from the root Swift package, feeds it generated and curated
queries, and reports:

  wrong       the displayed digits differ from the reference's (exact math, Decimal at
              1,200 digits, with cancellation to 0 treated as exact 0)
  missing     no result where the reference has one (or the other way round)
  imprecise   fewer digits shown than the 12 (10 in scientific notation) a result gets
  mismatch    two queries that must agree don't: x^0.5 and sqrt(x), x^2 and x*x,
              log(x) and ln(x)/ln(10), or a result typed back in ("=" + its copy text)
  slow        took longer than the budget (default 16 ms; it runs on every keystroke)
  crash       calc-eval died; the query is printed

Usage: scripts/calculator-check.py [--count 3000] [--edges 750] [--fuzz 20000] [--seed 1] [--budget-ms 16]
Exits 1 if anything other than `slow` was found (or `slow` too, with --strict-time).
"""

import argparse
import decimal
import os
import random
import subprocess
import sys
from decimal import Decimal as D
from fractions import Fraction as F

sys.set_int_max_str_digits(0)

DIGITS = 1200                         # reference working precision
ZERO = D(10) ** -(DIGITS - 100)       # relative size below which a cancellation is exact 0
CAP = 2 ** 16384                      # Number.maxExactBits
RANGE = D(10) ** 4000                 # generated results stay well inside the cap
ctx = decimal.Context(prec=DIGITS, Emax=10**7, Emin=-10**7)
decimal.setcontext(ctx)


class Undefined(Exception):
    """No real value: domain error, pole, or past the calculator's range."""


class Skip(Exception):
    """Outside what this checker models (huge angles, the range boundary, ...)."""


# ---------- reference values: exact Fraction, or approximate Decimal ----------

def compute_pi():
    a, b, t, p = D(1), D(1) / D(2).sqrt(), D(1) / 4, D(1)
    for _ in range(14):
        an = (a + b) / 2
        b = (a * b).sqrt()
        t -= p * (a - an) ** 2
        a = an
        p *= 2
    return (a + b) ** 2 / (4 * t)


PI = compute_pi()
E = D(1).exp()


def dec(x):
    return D(x.numerator) / D(x.denominator) if isinstance(x, F) else x


def is_zero(x):
    return x == 0


def snap(value, scale):
    """A result that cancelled to within rounding noise of the operands is exactly 0."""
    if isinstance(value, D) and abs(value) <= ZERO * max(D(1), abs(dec(scale))):
        return F(0)
    return value


def bits(x):
    return max(abs(x.numerator).bit_length(), x.denominator.bit_length())


def add(a, b):
    if isinstance(a, F) and isinstance(b, F):
        return a + b
    return snap(dec(a) + dec(b), max(abs(dec(a)), abs(dec(b))))


def mul(a, b):
    if isinstance(a, F) and isinstance(b, F):
        return a * b
    if is_zero(a) or is_zero(b):
        return F(0)
    return dec(a) * dec(b)


def div(a, b):
    if is_zero(b):
        raise Undefined
    if isinstance(a, F) and isinstance(b, F):
        return a / b
    if is_zero(a):
        return F(0)
    return dec(a) / dec(b)


def sin_cos(x):
    """sin and cos of a Decimal, reduced by pi/2 first."""
    if abs(x) > D(10) ** 600:
        raise Skip  # needs more digits of pi than DIGITS
    k = (x / (PI / 2)).to_integral_value(rounding=decimal.ROUND_HALF_EVEN)
    r = x - k * (PI / 2)
    s, term, n = r, r, 1
    r2 = r * r
    while abs(term) > ZERO * ZERO * max(abs(r), ZERO):
        term = -term * r2 / ((2 * n) * (2 * n + 1))
        s += term
        n += 1
    c, term, n = D(1), D(1), 1
    while abs(term) > ZERO * ZERO:
        term = -term * r2 / ((2 * n - 1) * (2 * n))
        c += term
        n += 1
    q = int(k % 4)
    return [(s, c), (c, -s), (-s, -c), (-c, s)][q]


def exact_root(x, q):
    """The exact q-th root of a non-negative Fraction, if it has one."""
    def iroot(n):
        if n < 2:
            return n
        r = int(round(float(n) ** (1.0 / q))) if n.bit_length() < 1000 else 1 << (n.bit_length() // q)
        lo, hi = max(0, r - 2), r + 2
        while hi ** q <= n:
            hi *= 2
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if mid ** q <= n:
                lo = mid
            else:
                hi = mid - 1
        return lo if lo ** q == n else None
    n, d = iroot(x.numerator), iroot(x.denominator)
    return F(n, d) if n is not None and d is not None else None


def power(a, b):
    if isinstance(b, F) and b.denominator == 1 and abs(b.numerator) <= 1 << 20:
        n = b.numerator
        if is_zero(a):
            if n < 0:
                raise Undefined
            return F(1) if n == 0 else F(0)
        if isinstance(a, F) and bits(a) * abs(n) <= 4 * 16384:
            return a ** n
        return dec(a) ** n
    if isinstance(a, F) and isinstance(b, F) and b.denominator <= 64 and a >= 0 and abs(b.numerator) <= 1 << 20:
        root = exact_root(a, b.denominator)
        if root is not None:
            return power(root, F(b.numerator))
    if is_zero(a):
        if dec(b) > 0:
            return F(0)
        raise Undefined
    integer = isinstance(b, F) and b.denominator == 1
    if dec(a) < 0 and not integer:
        raise Undefined
    magnitude = (dec(b) * abs(dec(a)).ln()).exp()
    return -magnitude if dec(a) < 0 and integer and b.numerator % 2 else magnitude


def func(name, x):
    if name == "abs":
        return abs(x)
    if name == "round":
        if isinstance(x, F):
            return F(int(abs(x) + F(1, 2))) * (1 if x >= 0 else -1)
        v = x
        floor = v.to_integral_value(rounding=decimal.ROUND_FLOOR)
        if abs(v - floor - D("0.5")) <= ZERO * max(D(1), abs(v)):
            half = floor + D("0.5")  # a tie, to within the noise: away from zero
            return F(int(floor) + 1) if half > 0 else F(int(floor))
        return F(int(v.to_integral_value(rounding=decimal.ROUND_HALF_UP)))
    if name == "sqrt":
        if is_zero(x):
            return F(0)
        if dec(x) < 0:
            raise Undefined
        if isinstance(x, F):
            root = exact_root(x, 2)
            if root is not None:
                return root
        return dec(x).sqrt()
    if name in ("ln", "log"):
        if is_zero(x) or dec(x) < 0:
            raise Undefined
        if x == 1:
            return F(0)
        if name == "log" and isinstance(x, F):
            n, d = x.numerator, x.denominator
            if d == 1 and str(n).rstrip("0") == "1":
                return F(len(str(n)) - 1)
            if n == 1 and str(d).rstrip("0") == "1":
                return F(-(len(str(d)) - 1))
        v = dec(x).ln()
        return snap(v / D(10).ln(), 1) if name == "log" else snap(v, 1)
    if isinstance(x, F) and x == 0:
        return F(1) if name == "cos" else F(0)
    s, c = sin_cos(dec(x))
    s, c = snap(s, 1), snap(c, 1)
    if name == "sin":
        return s
    if name == "cos":
        return c
    if is_zero(c):
        raise Undefined
    return div(s, c)


def check_range(v):
    if is_zero(v):
        return v
    m = abs(dec(v))
    if m >= RANGE or m <= 1 / RANGE:
        raise Skip
    return v


# ---------- expressions ----------

class Num:
    def __init__(self, text):
        self.text = text

    def render(self):
        return self.text

    def eval(self):
        if self.text == "pi":
            return PI
        if self.text == "e":
            return E
        return F(D(self.text))


class Neg:
    def __init__(self, a):
        self.a = a

    def render(self):
        return "-(" + self.a.render() + ")"

    def eval(self):
        return -self.a.eval()


class Bin:
    def __init__(self, op, a, b):
        self.op, self.a, self.b = op, a, b

    def render(self):
        return "(" + self.a.render() + ")" + self.op + "(" + self.b.render() + ")"

    def eval(self):
        a, b = self.a.eval(), self.b.eval()
        if self.op == "+":
            return check_range(add(a, b))
        if self.op == "-":
            return check_range(add(a, -b))
        if self.op == "*":
            return check_range(mul(a, b))
        if self.op == "/":
            return check_range(div(a, b))
        return check_range(power(a, b))


class Call:
    def __init__(self, name, a):
        self.name, self.a = name, a

    def render(self):
        return self.name + "(" + self.a.render() + ")"

    def eval(self):
        return check_range(func(self.name, self.a.eval()))


ATOMS = ["0", "1", "2", "3", "10", "0.5", "0.1", "1.5", "7", "100", "1e-16", "1e16", "1e-400", "1e400",
         "1e-300", "1e300", "123.456", "0.001", "pi", "e", "2.5", "9", "4", "1e-9", "1e15"]
EXPONENTS = ["2", "3", "0.5", "-1", "-0.5", "1/3", "2/3", "10", "0.25", "-2", "1.5"]
FUNCTIONS = ["sqrt", "ln", "log", "sin", "cos", "tan", "round", "abs"]


TRANSCENDENTALS = ["pi", "e", "sqrt(2)", "ln(3)", "sin(1)", "2^0.5", "pi/3", "log(7)"]
NEAR_ZEROS = ["sin(pi)", "tan(pi)", "cos(pi/2)", "sin(2*pi)", "(X-X)", "(sin(1)^2+cos(1)^2-1)"]


def generate_edge(rng):
    """Queries made to sit on the calculator's decisions: is it 0, is it a half?"""
    x = rng.choice(TRANSCENDENTALS)
    # Up to 1e-1000: the reference keeps about 1,100 digits through a cancellation.
    k = rng.choice([20, 50, 100, 230, 300, 500, 700, 1000])
    roll = rng.random()
    if roll < 0.35:  # cancellation with a tiny perturbation
        return f"{x}+1e-{k}-{x}" if rng.random() < 0.5 else f"{x}-1e-{k}-{x}"
    if roll < 0.65:  # near ties
        h = rng.choice(["0.5", "1.5", "-0.5", "2.5"])
        sign = rng.choice("+-")
        return f"round({h}{sign}1e-{k}+{x}-{x})"
    z = rng.choice(NEAR_ZEROS).replace("X", x)
    scale = rng.choice([f"1e{k}", f"10^{k}"])
    return f"{scale}*{z}"


def generate(rng, depth):
    if depth == 0 or rng.random() < 0.25:
        return Num(rng.choice(ATOMS))
    roll = rng.random()
    if roll < 0.35:
        return Call(rng.choice(FUNCTIONS), generate(rng, depth - 1))
    if roll < 0.45:
        b = Num(rng.choice(EXPONENTS))
        if "/" in b.text:
            p, q = b.text.split("/")
            b = Bin("/", Num(p), Num(q))
        return Bin("^", generate(rng, depth - 1), b)
    if roll < 0.5:
        return Neg(generate(rng, depth - 1))
    return Bin(rng.choice("+-*/"), generate(rng, depth - 1), generate(rng, depth - 1))


CURATED = [
    "round(cos(pi/3))", "round(-cos(pi/3))", "round(2.5)", "round(-2.5)", "(pi-pi)^0.5", "sqrt(pi-pi)",
    "sin(pi)", "1/sin(pi)", "tan(pi/2)", "tan(pi)", "cos(pi/2)", "sin(1e16*pi)", "cos(1e16*pi)",
    "1e16 + pi - 1e16", "sqrt(2)^2 - 2", "e^(1e-30) - 1", "ln(1+1e-16)*1e16", "sin(1e-400)*1e400",
    "1e400^0.5", "(1e400)^(1/3)", "8^(1/3)", "27^(2/3)", "0.25^0.5", "(-8)^(1/3)", "0^0.5", "0^-1",
    "2000000000000001 - 2000000000000000", "10^(-323)/2", "1.5^20000", "ln(1e-400)", "log(2e400)",
    "sqrt(2e-400)", "sqrt(2e400)", "e^1000", "e^-1000", "pi^100", "sin(1e300)", "cos(1e-400)",
    "ln(e)", "log(0.001)", "sqrt(9/4)", "(sqrt(2)-1)*(sqrt(2)+1)", "e^(ln(10))", "10^log(7)",
    "sin(pi/6)*2", "cos(pi/3)*2", "tan(pi/4)", "round(sqrt(2)^2)", "round(0.49999999999999999999)",
    "pi+1e-300-pi", "round(0.5-1e-300+pi-pi)", "round(0.5+1e-300+pi-pi)", "1e600*sin(pi)",
    "10^600*sin(pi)", "e+1e-500-e", "1e600*(e-e)", "round(0.5-1e-300+e-e)", "tan(3*pi/4)",
]

FUZZ_WORDS = ["sin", "cos", "tan", "ln", "log", "sqrt", "round", "abs", "pi", "e", "m", "km", "ft", "in",
              "s", "h", "GB", "MB", "°C", "F", "as", "to", "x", "K", "B", "kg", "nm"]
FUZZ_SYMBOLS = list("+-*/^%().") + ["e", "e-", "E+", "²", "³", "−", "×", "÷", " ", "="]


def fuzz_query(rng):
    parts = []
    for _ in range(rng.randint(1, 16)):
        roll = rng.random()
        if roll < 0.35:
            parts.append(rng.choice(["0", "1", "2", "9", "10", "1.5", "1e400", "1e-400", "99999999999999999999",
                                     "1e9223372036854775807", "1e-9223372036854775808", "1048576", "0.000001"]))
        elif roll < 0.65:
            parts.append(rng.choice(FUZZ_SYMBOLS))
        else:
            parts.append(rng.choice(FUZZ_WORDS))
        if rng.random() < 0.3:
            parts.append(" ")
    return "".join(parts)


# ---------- the calculator's formatting, independently ----------

def round_half_even(n, d):
    q, r = divmod(n, d)
    if 2 * r > d or (2 * r == d and q % 2 == 1):
        q += 1
    return q


def significant(x, count):
    """(digits, exponent) of positive Fraction x to `count` significant digits."""
    e = len(str(x.numerator)) - len(str(x.denominator))
    while x < F(10) ** e:
        e -= 1
    while x >= F(10) ** (e + 1):
        e += 1
    shift = count - 1 - e
    scaled = x * F(10) ** shift
    digits = str(round_half_even(scaled.numerator, scaled.denominator))
    if len(digits) > count:
        digits, e = digits[:-1], e + 1
    return digits, e


def group(whole):
    out = ""
    for i, ch in enumerate(whole):
        if i and (len(whole) - i) % 3 == 0:
            out += ","
        out += ch
    return out


def display(v):
    """What Format.number shows for an exact value v."""
    if v == 0:
        return "0"
    neg, m = v < 0, abs(v)
    # Plain or scientific by the value as rounded (999999999999999.7 shows as 1e15).
    plain_digits = significant(m, 12) if F(1, 10 ** 9) <= m < F(10) ** 15 else None
    if plain_digits is None or plain_digits[1] >= 15:
        digits, e = significant(m, 10)
        if e == -9:  # rounded up to 1e-9
            return ("-" if neg else "") + "0." + "0" * 8 + digits.rstrip("0")
        digits = digits.rstrip("0") or "0"
        mantissa = digits[0] + ("." + digits[1:] if len(digits) > 1 else "")
        return ("-" if neg else "") + mantissa + "e" + str(e)
    digits, e = plain_digits
    whole_count = e + 1
    if whole_count <= 0:
        whole, frac = "0", "0" * (-whole_count) + digits
    elif whole_count >= len(digits):
        whole, frac = digits + "0" * (whole_count - len(digits)), ""
    else:
        whole, frac = digits[:whole_count], digits[whole_count:]
    frac = frac.rstrip("0")
    text = group(whole) + ("." + frac if frac else "")
    zero = not frac and set(whole) <= {"0"}
    return ("-" if neg and not zero else "") + text


def expected_display(v):
    """The display for reference value v, or None if v sits on a rounding boundary."""
    if isinstance(v, F):
        return display(v)
    x = F(v)
    wobble = F(D(10) ** -(DIGITS - 200)) * abs(x)
    shown = display(x)
    if display(x + wobble) != shown or display(x - wobble) != shown:
        return None
    return shown


def shown_digits(text):
    mantissa = text.split("e")[0].lstrip("-").replace(",", "").replace(".", "").lstrip("0")
    return len(mantissa.rstrip("0")) if "e" not in text else len(mantissa)


# ---------- running calc-eval ----------

class Evaluator:
    def __init__(self, path):
        self.path = path
        self.start()

    def start(self):
        self.proc = subprocess.Popen([self.path], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, text=True, bufsize=1)

    def __call__(self, query):
        """(display or None, copy text or None, microseconds), or raises RuntimeError on a crash."""
        try:
            self.proc.stdin.write(query.replace("\n", " ") + "\n")
            self.proc.stdin.flush()
            line = self.proc.stdout.readline()
        except BrokenPipeError:
            line = ""
        if not line:
            self.proc.wait()
            self.start()
            raise RuntimeError("calc-eval died")
        shown, copy, micros = line.rstrip("\n").split("\t")
        return (None if shown == "-" else shown), (None if copy == "-" else copy), int(micros)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--count", type=int, default=3000, help="generated expressions to check")
    parser.add_argument("--fuzz", type=int, default=20000, help="random token strings to check for crashes")
    parser.add_argument("--edges", type=int, default=None,
                        help="queries on the 0-or-half decisions (default: count / 4)")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--budget-ms", type=float, default=16.0)
    parser.add_argument("--strict-time", action="store_true", help="fail on slow queries too")
    parser.add_argument("--eval", help="path to a built calc-eval (default: build it)")
    parser.add_argument("--show", type=int, default=12, help="examples to print per kind")
    args = parser.parse_args()

    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    path = args.eval
    if not path:
        subprocess.run(["scripts/build-flint.sh"], cwd=root, check=True)
        build = ["swift", "build", "-c", "release"]
        subprocess.run(build + ["--product", "calc-eval"], cwd=root, check=True)
        path = os.path.join(subprocess.check_output(build + ["--show-bin-path"], cwd=root, text=True).strip(), "calc-eval")
    run = Evaluator(path)
    rng = random.Random(args.seed)
    found = {k: [] for k in ["crash", "wrong", "missing", "imprecise", "mismatch", "slow"]}
    times = []
    checked = skipped = 0

    def calc(query):
        try:
            shown, copy, micros = run(query)
        except RuntimeError:
            found["crash"].append(query)
            return None, None
        times.append((micros, query))
        if micros > args.budget_ms * 1000:
            found["slow"].append(f"{micros / 1000:.1f} ms  {query}")
        return shown, copy

    def agree(a, b, why):
        sa, _ = calc(a)
        sb, _ = calc(b)
        if sa != sb:
            found["mismatch"].append(f"{why}: {a} -> {sa}  vs  {b} -> {sb}")

    queries = [(q, None) for q in CURATED]
    queries += [(None, generate(rng, rng.randint(1, 3))) for _ in range(args.count)]
    edges = args.count // 4 if args.edges is None else args.edges
    queries += [(generate_edge(rng), None) for _ in range(edges)]
    for text, tree in queries:
        # "=" marks a query as math, so a bare number is evaluated rather than left alone.
        query = "=" + (text or tree.render())
        shown, copy = calc(query)
        try:
            # Curated queries use the calculator's own syntax; parse them with Python only
            # for the reference value, mapping ^ and constants.
            value = tree.eval() if tree else eval_curated(query[1:])
            want = expected_display(value)
            defined = True
        except Undefined:
            want, defined = None, False
        except Skip:
            skipped += 1
            continue
        except (decimal.Overflow, decimal.InvalidOperation, OverflowError, ZeroDivisionError, ValueError):
            skipped += 1
            continue
        checked += 1
        if not defined:
            if shown is not None:
                found["missing"].append(f"{query} -> {shown}, but it has no value")
        elif shown is None:
            found["missing"].append(f"{query} -> no result, expected {want or display(F(value))}")
        elif shown == "0" and abs(dec(value)) < D(2) ** -100:
            pass  # "0" means within 2^-100 of 0 (Number.isShowable)
        elif want is not None and shown != want:
            full = 10 if "e" in want else 12
            if shown_digits(shown) < min(full, shown_digits(want)) and want.startswith(shown.rstrip("0").rstrip(".")[:1]):
                found["imprecise"].append(f"{query} -> {shown}, expected {want}")
            else:
                found["wrong"].append(f"{query} -> {shown}, expected {want}")
        if shown is not None and copy is not None and len(query) < 200:
            back, _ = calc("=" + copy)
            if back != shown:
                found["mismatch"].append(f"typed back: {query} -> {shown}, but ={copy} -> {back}")
            inner = query[1:]
            agree(f"=({inner})^0.5", f"=sqrt({inner})", "x^0.5 vs sqrt")
            agree(f"=({inner})^2", f"=({inner})*({inner})", "x^2 vs x*x")
            agree(f"=log({inner})", f"=ln({inner})/ln(10)", "log vs ln/ln10")

    for _ in range(args.fuzz):
        calc(fuzz_query(rng))

    times.sort(reverse=True)
    print(f"checked {checked} against the reference ({skipped} outside the model), "
          f"{len(times)} queries in all, fuzz {args.fuzz}")
    if times:
        ms = sorted(t for t, _ in times)
        print(f"time: median {ms[len(ms) // 2] / 1000:.2f} ms, 99th {ms[len(ms) * 99 // 100] / 1000:.2f} ms, "
              f"max {ms[-1] / 1000:.1f} ms ({times[0][1]})")
    failed = False
    for kind, items in found.items():
        if not items:
            continue
        if kind != "slow" or args.strict_time:
            failed = True
        print(f"\n{kind}: {len(items)}")
        for item in items[:args.show]:
            print("  " + item)
    sys.exit(1 if failed else 0)


def eval_curated(text):
    """Parses a curated query (the calculator's syntax) into an expression tree."""
    tokens, i = [], 0
    while i < len(text):
        c = text[i]
        if c.isspace():
            i += 1
        elif c.isdigit() or c == ".":
            j = i
            while j < len(text) and (text[j].isdigit() or text[j] == "."):
                j += 1
            if j < len(text) and text[j] in "eE" and j + 1 < len(text) and (text[j + 1].isdigit() or text[j + 1] in "+-"):
                j += 2
                while j < len(text) and text[j].isdigit():
                    j += 1
            tokens.append(Num(text[i:j]))
            i = j
        elif c.isalpha():
            j = i
            while j < len(text) and text[j].isalpha():
                j += 1
            tokens.append(text[i:j])
            i = j
        else:
            tokens.append(c)
            i += 1
    pos = [0]

    def peek():
        return tokens[pos[0]] if pos[0] < len(tokens) else None

    def take():
        pos[0] += 1
        return tokens[pos[0] - 1]

    def sum_():
        left = product()
        while peek() in ("+", "-"):
            op = take()
            left = Bin(op, left, product())
        return left

    def product():
        left = unary()
        while peek() in ("*", "/"):
            op = take()
            left = Bin(op, left, unary())
        return left

    def unary():
        if peek() == "-":
            take()
            return Neg(unary())
        return pow_()

    def pow_():
        base = primary()
        if peek() == "^":
            take()
            return Bin("^", base, unary())
        return base

    def primary():
        t = take()
        if isinstance(t, Num):
            return t
        if t == "(":
            inner = sum_()
            take()
            return inner
        if t in ("pi", "e"):
            return Num(t)
        take()  # (
        arg = sum_()
        take()  # )
        return Call(t, arg)

    return sum_().eval()


if __name__ == "__main__":
    main()
