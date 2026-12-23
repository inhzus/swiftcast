import BigInt
import Synchronization

/// Square roots, exp, ln, sin and cos of exact fractions to any number of bits, in big-integer
/// fixed point: a `BigInt` F stands for F / 2^q. Nothing goes through `Double`, so there's no
/// range limit (1e-400 and 1e400 work like 1) and no 53-bit floor (ln(1 + 1e-16) keeps its
/// digits).
///
/// Each function returns its result as (value, error) with |true − value| ≤ 2^error and the
/// error about 2^-`bits` relative to the result. `Number` adds the error its input carries.
/// Working precision has 32 guard bits, which cover the truncation in each step of a series
/// of up to millions of terms.
enum Elementary {
    typealias Result = (value: Rational, error: Int)

    private static let guardBits = 32

    // MARK: Fixed point

    /// The nearest integer to r·2^q.
    private static func fixed(_ r: Rational, _ q: Int) -> BigInt {
        fixed(r.numerator, r.denominator, q)
    }

    /// The nearest integer to (n/d)·2^q, for d > 0.
    private static func fixed(_ n: BigInt, _ d: BigInt, _ q: Int) -> BigInt {
        q >= 0 ? Rational.roundedQuotient(n << q, d) : Rational.roundedQuotient(n, d << -q)
    }

    /// F / 2^q.
    private static func value(_ f: BigInt, _ q: Int) -> Rational {
        Rational(f) * .powerOfTwo(-q)
    }

    /// a·b / 2^q, rounded toward zero. (`BigInt`'s `>>` rounds a negative value toward −∞
    /// but never past −1, so a shrinking negative series term would never reach 0.)
    private static func product(_ a: BigInt, _ b: BigInt, _ q: Int) -> BigInt {
        BigInt(sign: a.sign == b.sign ? .plus : .minus, magnitude: (a.magnitude * b.magnitude) >> q)
    }

    /// The number of bits in |n|: 0 for 0, 1 for ±1, 17 for 100,000.
    static func bitLength(_ n: Int) -> Int {
        Int.bitWidth - n.magnitude.leadingZeroBitCount
    }

    // MARK: Functions

    /// √x for x > 0.
    static func sqrt(_ x: Rational, bits: Int) -> Result {
        precondition(x > 0, "sqrt of a non-positive number")
        // √x ≥ 2^⌊low/2⌋, so q puts bits + 2 bits in the root.
        let low = x.log2Floor!
        let q = bits + 2 - (low >> 1)
        let n = 2 * q >= 0  // ⌊x·4^q⌋
            ? (x.numerator.magnitude << (2 * q)) / x.denominator.magnitude
            : x.numerator.magnitude / (x.denominator.magnitude << (-2 * q))
        // √(x·4^q) is within 1 of √n, which is within 1 of its integer part.
        let root = BigInt(sign: .plus, magnitude: n.squareRoot())
        return (value(root, q), 1 - q)
    }

    /// e^x, or `nil` when it's beyond any value `Number` can hold.
    static func exp(_ x: Rational, bits: Int) -> Result? {
        guard x.absolute <= Rational(46_000) else { return nil }  // 2^±66,000
        // x = k ln2 + r with |r| ≤ ln2/2 (and a little).
        let k = Int((x / ln2(bits: 64).value).rounded().numerator)
        // Halving r s times and squaring back s times needs s extra bits.
        let s = Int(Double(bits).squareRoot()) / 2
        let q = bits + guardBits + s
        // r·2^-s in fixed point, from x and k ln 2 at 18 more bits, each within half a unit
        // there, so with |k| < 2^17 the difference is within a unit at q after the shift.
        let wide = q + 18
        var rWide = fixed(x, wide)
        if k != 0 { rWide -= BigInt(k) * fixed(ln2(bits: wide + 1).value, wide) }
        let small = fixed(rWide, 1, -(18 + s))
        let one = BigInt(1) << q
        var sum = one, term = one, n = 1
        while true {
            term = product(term, small, q) / BigInt(n)
            if term.isZero { break }
            sum += term
            n += 1
        }
        for _ in 0..<s { sum = product(sum, sum, q) }
        // e^r < 1.5; each squaring at most doubles the relative error and adds a unit.
        return (value(sum, q - k), k - bits - 8)
    }

    /// ln x for x > 0.
    static func ln(_ x: Rational, bits: Int) -> Result {
        precondition(x > 0, "ln of a non-positive number")
        // x = 2^m·y with y = yn/yd in [0.75, 1.5), kept as an unreduced pair.
        var m = x.log2Floor!
        var (yn, yd) = m >= 0 ? (x.numerator, x.denominator << m) : (x.numerator << -m, x.denominator)
        while 2 * yn >= 3 * yd { yd <<= 1; m += 1 }
        while 4 * yn < 3 * yd { yn <<= 1; m -= 1 }
        // ln y = 2 artanh(z), |z| ≤ 0.2, with z exact so y near 1 keeps every digit.
        let (zn, zd) = (yn - yd, yn + yd)
        let zLow: Int? = zn.isZero ? nil : zn.magnitude.bitWidth - zd.magnitude.bitWidth - 1
        // With m ≠ 0, |ln x| > 0.28; otherwise ln x ≈ 2z, so precision is relative to z.
        let absolute = bits + 3 + (m == 0 ? max(0, -(zLow ?? 0)) : 0)
        let q = absolute + guardBits + 4
        var sum = BigInt(0)
        if !zn.isZero {
            let zFixed = fixed(zn, zd, q)
            let zSquared = product(zFixed, zFixed, q)
            var term = zFixed, k = 0
            while !term.isZero {
                sum += term / BigInt(2 * k + 1)
                term = product(term, zSquared, q)
                k += 1
            }
        }
        var result = value(2 * sum, q)
        if m != 0 {
            result = result + Rational(BigInt(m)) * ln2(bits: absolute + 4 + bitLength(m)).value
        }
        return (result, -absolute + 1)
    }

    /// sin r and cos r, for |r| up to about 1 (after reducing by π/2).
    static func sinCos(_ r: Rational, bits: Int) -> (sin: Result, cos: Result) {
        // cos r > 0.5 here; sin r ≈ r, so its precision is relative to r.
        let low = r.log2Floor ?? 0
        let absolute = bits + 2 + max(0, -low)
        // Halve r s times so the series is short, then double back with sin 2x = 2 sin x cos x
        // and cos 2x = cos²x − sin²x. Each doubling at most quadruples the error, so 2s more
        // bits. A tiny r needs no halving: its series is short already.
        let s = low < -(bits / 8) ? 0 : Int(Double(bits).squareRoot()) / 2
        let q = absolute + guardBits + 4 + 2 * s
        let rFixed = fixed(r.numerator, r.denominator << s, q)
        let rSquared = product(rFixed, rFixed, q)
        var sine = rFixed, term = rFixed, k = 1
        while !term.isZero {
            term = -product(term, rSquared, q) / BigInt((2 * k) * (2 * k + 1))
            sine += term
            k += 1
        }
        var cosine = BigInt(1) << q
        term = cosine
        k = 1
        while !term.isZero {
            term = -product(term, rSquared, q) / BigInt((2 * k - 1) * (2 * k))
            cosine += term
            k += 1
        }
        for _ in 0..<s {
            (sine, cosine) = (2 * product(sine, cosine, q), product(cosine, cosine, q) - product(sine, sine, q))
        }
        let error = guardBits - 10 - q + 2 * s
        return ((value(sine, q), error), (value(cosine, q), error))
    }

    // MARK: Constants

    /// Bits the cached constants are computed to, once, on first use: enough for every
    /// precision level (with exp's extra bits).
    private static let cachedBits = Number.precisionLevels.last! + 256
    private static let cachedPi = computedPi(bits: cachedBits)
    private static let cachedLn2 = computedLn2(bits: cachedBits)
    /// π beyond `cachedBits`, for reducing huge angles: the most bits computed so far (up to
    /// `Number.maxWorkingBits`, which takes tens of milliseconds the first time).
    private static let largePi = Mutex<Result>((0, 1))
    /// ln 2 and e beyond `cachedBits`, for evaluating a query at up to
    /// `Number.maxDecisionBits`; likewise the most bits computed so far.
    private static let largeLn2 = Mutex<Result>((0, 1))
    private static let largeE = Mutex<Result>((0, 1))

    /// A constant to within 2^-`bits` from `cache`, refilled with `compute(bits + 2)` (a
    /// value and its error) when it isn't precise enough.
    private static func grown(_ cache: borrowing Mutex<Result>, bits: Int,
                              compute: (Int) -> Result) -> Result {
        let cached = cache.withLock { cache in
            if cache.error > -(bits + 2) { cache = compute(bits + 2) }
            return cache
        }
        // Rounding to a multiple of 2^-(bits + 4) adds at most 2^-(bits + 5).
        return (cached.value.rounded(toMultipleOfPowerOfTwo: -(bits + 4)), max(cached.error + 1, -bits))
    }

    /// π to within 2^-`bits`.
    static func pi(bits: Int) -> Result {
        if bits <= cachedBits - 2 {
            return (cachedPi.rounded(toMultipleOfPowerOfTwo: -(bits + 2)), -bits)
        }
        return grown(largePi, bits: bits) { (computedPi(bits: $0), -$0) }
    }

    /// ln 2 to within 2^-`bits`.
    static func ln2(bits: Int) -> Result {
        if bits <= cachedBits - 2 {
            return (cachedLn2.rounded(toMultipleOfPowerOfTwo: -(bits + 2)), -bits)
        }
        return grown(largeLn2, bits: bits) { (computedLn2(bits: $0), -$0) }
    }

    /// e to within 2^-`bits`.
    static func e(bits: Int) -> Result {
        // e < 4, so exp's relative precision is about as many absolute bits; ask for a few
        // more, and `grown` reports whatever error it actually has.
        grown(largeE, bits: bits) { exp(1, bits: $0 + 4)! }
    }

    /// Computes the cached constants now rather than on first use.
    static func prewarm() {
        _ = pi(bits: 64)
        _ = ln2(bits: 64)
        _ = pi(bits: Number.maxWorkingBits)
        _ = ln2(bits: Number.maxDecisionBits + 256)
        _ = e(bits: Number.maxDecisionBits)
    }

    /// arctan(1/n) (or artanh(1/n) when not `alternating`) × 2^`bits`, from its series, with
    /// truncation off by at most twice the number of terms.
    private static func inverseSeries(_ n: Int, bits: Int, alternating: Bool) -> BigInt {
        let nSquared = BigInt(n * n)
        var power = (BigInt(1) << bits) / BigInt(n)
        var sum = BigInt(0), k = 0
        while !power.isZero {
            let term = power / BigInt(2 * k + 1)
            sum += alternating && k % 2 == 1 ? -term : term
            power /= nSquared
            k += 1
        }
        return sum
    }

    /// Machin's formula, π = 16 arctan(1/5) − 4 arctan(1/239), to within 2^-`bits`.
    private static func computedPi(bits: Int) -> Rational {
        let g = bits + guardBits
        let sum = 16 * inverseSeries(5, bits: g, alternating: true) - 4 * inverseSeries(239, bits: g, alternating: true)
        return value(sum, g)
    }

    /// ln 2 = 2 artanh(1/3), to within 2^-`bits`.
    private static func computedLn2(bits: Int) -> Rational {
        let g = bits + guardBits
        return value(2 * inverseSeries(3, bits: g, alternating: false), g)
    }
}
