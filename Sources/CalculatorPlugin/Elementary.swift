import BigInt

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
        (r * .powerOfTwo(q)).rounded().numerator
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
        let scaled = x * .powerOfTwo(2 * q)
        let n = (scaled.numerator / scaled.denominator).magnitude  // ⌊x·4^q⌋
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
        // ln 2 to q + 17 bits keeps k ln 2 (|k| < 2^17) within 2^-q.
        let r = k == 0 ? x : x - Rational(BigInt(k)) * ln2(bits: q + 17).value
        let small = fixed(r * .powerOfTwo(-s), q)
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
        // x = 2^m·y with y in [0.75, 1.5).
        var m = x.log2Floor!
        var y = x * .powerOfTwo(-m)
        while y >= Rational(3, 2) { y = y * Rational(1, 2); m += 1 }
        while y < Rational(3, 4) { y = y * 2; m -= 1 }
        // ln y = 2 artanh(z), |z| ≤ 0.2, with z exact so y near 1 keeps every digit.
        let z = (y - 1) / (y + 1)
        // With m ≠ 0, |ln x| > 0.28; otherwise ln x ≈ 2z, so precision is relative to z.
        let absolute = bits + 3 + (m == 0 ? max(0, -(z.log2Floor ?? 0)) : 0)
        let q = absolute + guardBits + 4
        var sum = BigInt(0)
        if !z.isZero {
            let zFixed = fixed(z, q)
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
        let absolute = bits + 2 + max(0, -(r.log2Floor ?? 0))
        let q = absolute + guardBits + 4
        let rFixed = fixed(r, q)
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
        let error = guardBits - 10 - q
        return ((value(sine, q), error), (value(cosine, q), error))
    }

    // MARK: Constants

    /// Bits the cached constants are computed to, enough for every precision level.
    private static let cachedBits = 4_400
    private static let cachedPi = computedPi(bits: cachedBits)
    private static let cachedLn2 = computedLn2(bits: cachedBits)

    /// π to within 2^-`bits`.
    static func pi(bits: Int) -> Result {
        bits <= cachedBits - 2
            ? (cachedPi.rounded(toMultipleOfPowerOfTwo: -(bits + 2)), -bits)
            : (computedPi(bits: bits), -bits)
    }

    /// ln 2 to within 2^-`bits`.
    static func ln2(bits: Int) -> Result {
        bits <= cachedBits - 2
            ? (cachedLn2.rounded(toMultipleOfPowerOfTwo: -(bits + 2)), -bits)
            : (computedLn2(bits: bits), -bits)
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
