import BigInt
import Foundation

/// An exact fraction, always reduced, with a positive denominator: 0.1 is 1/10, not the
/// nearest `Double`. Typed numbers, unit factors, and +, −, ×, ÷ and whole powers of them stay
/// exact, so 0.1 + 0.2 − 0.3 is 0 and 2000000000000001 − 2000000000000000 is 1.
struct Rational: Hashable, Sendable {
    let numerator: BigInt
    let denominator: BigInt

    /// Already in lowest terms with a positive denominator.
    private init(reduced numerator: BigInt, _ denominator: BigInt) {
        self.numerator = numerator
        self.denominator = denominator
    }

    /// Reduces, cheaply when the denominator is a power of two (as for every approximate
    /// value) or 1; a general GCD costs as much as dozens of multiplications.
    init(_ numerator: BigInt, _ denominator: BigInt = 1) {
        precondition(!denominator.isZero, "zero denominator")
        let n = denominator.sign == .minus ? -numerator : numerator
        let d = denominator.magnitude
        if n.isZero {
            self.init(reduced: 0, 1)
        } else if let k = Rational.exponentOfTwo(d) {
            let shift = min(k, n.magnitude.trailingZeroBitCount)
            self.init(reduced: BigInt(sign: n.sign, magnitude: n.magnitude >> shift), BigInt(d >> shift))
        } else {
            let divisor = Rational.gcd(n.magnitude, d)
            self.init(reduced: BigInt(sign: n.sign, magnitude: n.magnitude / divisor), BigInt(d / divisor))
        }
    }

    /// k when `x` is 2^k.
    static func exponentOfTwo(_ x: BigUInt) -> Int? {
        let k = x.trailingZeroBitCount
        return x.bitWidth == k + 1 ? k : nil
    }

    /// GCD, with the cheap cases first: 0, 1, or a power of two on either side.
    private static func gcd(_ a: BigUInt, _ b: BigUInt) -> BigUInt {
        if a.isZero { return b }
        if b.isZero || a == 1 || b == 1 { return b.isZero ? a : 1 }
        if exponentOfTwo(a) != nil || exponentOfTwo(b) != nil {
            return BigUInt(1) << min(a.trailingZeroBitCount, b.trailingZeroBitCount)
        }
        // Decimal denominators are 2^i·5^j: then the GCD is in the factors of 2 and 5 the
        // other side has, found by division (a general GCD of 13,000-bit numbers takes ~30 ms).
        let decimal = twosAndFives(b).map { (other: a, twos: $0.0, fives: $0.1) }
            ?? twosAndFives(a).map { (other: b, twos: $0.0, fives: $0.1) }
        if let decimal {
            let commonTwos = min(decimal.twos, decimal.other.trailingZeroBitCount)
            let commonFives = fivesDividing(decimal.other >> commonTwos, upTo: decimal.fives)
            return BigUInt(5).power(commonFives) << commonTwos
        }
        // One side fits a word: reduce the other by it first, then it's a word GCD.
        if a.bitWidth <= 64 || b.bitWidth <= 64 {
            let (big, small) = a.bitWidth <= 64 ? (b, UInt64(a)) : (a, UInt64(b))
            var (x, y) = (small, UInt64(big % BigUInt(small)))
            while y != 0 { (x, y) = (y, x % y) }
            return BigUInt(x)
        }
        return a.greatestCommonDivisor(with: b)
    }

    /// (i, j) when `x` is 2^i·5^j.
    private static func twosAndFives(_ x: BigUInt) -> (Int, Int)? {
        let twos = x.trailingZeroBitCount
        let rest = x >> twos
        let fives = fivesDividing(rest, upTo: .max)
        return BigUInt(5).power(fives) == rest ? (twos, fives) : nil
    }

    /// How many times 5 divides `x` (≠ 0), up to `limit`: by 5^27 (the most in a word) at a
    /// time, then by 5.
    private static func fivesDividing(_ x: BigUInt, upTo limit: Int) -> Int {
        guard !x.isZero else { return 0 }
        var x = x, count = 0
        let chunk: BigUInt = 7_450_580_596_923_828_125  // 5^27
        while count + 27 <= limit {
            let (quotient, remainder) = x.quotientAndRemainder(dividingBy: chunk)
            guard remainder.isZero else { break }
            (x, count) = (quotient, count + 27)
        }
        while count < limit {
            let (quotient, remainder) = x.quotientAndRemainder(dividingBy: 5)
            guard remainder.isZero else { break }
            (x, count) = (quotient, count + 1)
        }
        return count
    }

    /// The nearest multiple of 2^`k` to n/d (d > 0), halves away from zero, without reducing.
    static func dyadic(_ n: BigInt, over d: BigInt, roundedToMultipleOfPowerOfTwo k: Int) -> Rational {
        let m = k >= 0 ? roundedQuotient(n, d << k) : roundedQuotient(n << -k, d)
        return k >= 0 ? Rational(m << k) : Rational(m, BigInt(1) << -k)
    }

    /// n/d (d > 0) to the nearest integer, halves away from zero.
    static func roundedQuotient(_ n: BigInt, _ d: BigInt) -> BigInt {
        precondition(d > 0, "non-positive denominator")
        let whole = (n.magnitude * 2 + d.magnitude) / (d.magnitude * 2)
        return BigInt(sign: n.sign, magnitude: whole)
    }

    /// Parses digits with an optional fraction and exponent, exactly: "12.5", ".5", "1e-09".
    init?(decimal text: String) {
        var mantissa = Substring(text)
        var exponent = 0
        if let e = mantissa.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            // Anything past ±1,000,000 is far beyond the cap below; checking first keeps the
            // arithmetic from overflowing on an exponent like -9223372036854775808.
            guard let power = Int(mantissa[mantissa.index(after: e)...]), power.magnitude <= 1_000_000 else {
                return nil
            }
            exponent = power
            mantissa = mantissa[..<e]
        }
        let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        let digits = String(parts[0]) + String(fraction)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let integer = BigInt(digits, radix: 10) else { return nil }
        exponent -= fraction.count
        // Accept anything an exact result can be (see `Number.maxExactBits`), with room for
        // a shown result's rounding and a "%", so every result can be typed back in.
        let bits = Double(digits.count + Int(exponent.magnitude)) * log2(10)
        guard bits <= Double(Number.maxExactBits + 256) else { return nil }
        // 10^k = 5^k·2^k: build it as a shift, and reduce m / 10^k by cancelling 2s with a
        // shift and 5s by division rather than a general GCD.
        let k = Int(exponent.magnitude)
        if exponent >= 0 {
            self.init(reduced: (integer * BigInt(5).power(k)) << k, 1)
            return
        }
        guard !integer.isZero else {
            self.init(reduced: 0, 1)
            return
        }
        let shift = min(integer.trailingZeroBitCount, k)
        var m = integer >> shift, fives = k
        while fives > 0 {
            let (quotient, remainder) = m.quotientAndRemainder(dividingBy: 5)
            guard remainder.isZero else { break }
            (m, fives) = (quotient, fives - 1)
        }
        self.init(reduced: m, BigInt(5).power(fives) << (k - shift))
    }

    /// The exact value of a finite `Double`, which is always a fraction over a power of two.
    init(exactly value: Double) {
        precondition(value.isFinite, "not a finite number")
        let significand = BigInt(value.significandBitPattern | (value.isNormal ? 1 << 52 : 0))
        let exponent = value.isNormal ? Int(value.exponentBitPattern) - 1075 : -1074
        let signed = value.sign == .minus ? -significand : significand
        self = exponent >= 0 ? Rational(signed << exponent) : Rational(signed, BigInt(1) << -exponent)
    }

    var isZero: Bool { numerator.isZero }
    /// Over a power of two, as every approximate value is.
    var isDyadic: Bool { Rational.exponentOfTwo(denominator.magnitude) != nil }
    var isNegative: Bool { numerator < 0 }
    var isInteger: Bool { denominator == 1 }
    var absolute: Rational { isNegative ? -self : self }

    /// An upper bound on log₂|self|: |self| < 2^this. `nil` for 0.
    var log2Ceiling: Int? {
        isZero ? nil : numerator.magnitude.bitWidth - denominator.magnitude.bitWidth + 1
    }

    /// A lower bound on log₂|self|: |self| ≥ 2^this. `nil` for 0.
    var log2Floor: Int? {
        isZero ? nil : numerator.magnitude.bitWidth - denominator.magnitude.bitWidth - 1
    }

    static func powerOfTwo(_ k: Int) -> Rational {
        k >= 0 ? Rational(reduced: BigInt(1) << k, 1) : Rational(reduced: 1, BigInt(1) << -k)
    }

    /// The nearest multiple of 2^k.
    func rounded(toMultipleOfPowerOfTwo k: Int) -> Rational {
        Rational.dyadic(numerator, over: denominator, roundedToMultipleOfPowerOfTwo: k)
    }

    /// 0 to a negative power is `nil`. Powers of a reduced fraction are reduced.
    func power(_ n: Int) -> Rational? {
        if n >= 0 { return Rational(reduced: numerator.power(n), denominator.power(n)) }
        guard !isZero else { return nil }
        let (top, bottom) = (denominator.power(-n), numerator.power(-n))
        return bottom.sign == .minus ? Rational(reduced: -top, -bottom) : Rational(reduced: top, bottom)
    }

    /// 1 / self; traps on zero.
    var reciprocal: Rational {
        precondition(!isZero, "reciprocal of zero")
        return isNegative ? Rational(reduced: -denominator, -numerator) : Rational(reduced: denominator, numerator)
    }

    /// The nearest whole number, halves away from zero, like `Double.rounded()`.
    func rounded() -> Rational {
        let n = numerator.magnitude, d = denominator.magnitude
        let whole = BigInt(sign: .plus, magnitude: (n * 2 + d) / (d * 2))
        return Rational(isNegative ? -whole : whole)
    }

    /// The square root when it's exact, as for 16 or 9/4.
    var exactSquareRoot: Rational? {
        // Past 4,096 bits the square root takes milliseconds; the approximate one shows the
        // same digits.
        guard !isNegative, numerator.magnitude.bitWidth <= 4096, denominator.magnitude.bitWidth <= 4096,
              Rational.mightBeSquare(numerator.magnitude),
              Rational.mightBeSquare(denominator.magnitude) else { return nil }
        let n = numerator.magnitude.squareRoot(), d = denominator.magnitude.squareRoot()
        guard n * n == numerator.magnitude, d * d == denominator.magnitude else { return nil }
        return Rational(reduced: BigInt(sign: .plus, magnitude: n), BigInt(sign: .plus, magnitude: d))
    }

    /// The exact q-th root (q ≥ 2) of a non-negative value, when it has one: 8 → 2 for q = 3.
    func exactRoot(_ q: Int) -> Rational? {
        guard q >= 2, !isNegative else { return nil }
        if q == 2 { return exactSquareRoot }
        guard numerator.magnitude.bitWidth <= 4096, denominator.magnitude.bitWidth <= 4096,
              let n = Rational.integerRoot(numerator.magnitude, q),
              let d = Rational.integerRoot(denominator.magnitude, q) else { return nil }
        return Rational(reduced: BigInt(n), BigInt(d))
    }

    /// The q-th root of `a` when `a` is a perfect q-th power: Newton's method from above
    /// finds ⌊a^(1/q)⌋, then it's checked.
    private static func integerRoot(_ a: BigUInt, _ q: Int) -> BigUInt? {
        if a < 2 { return a }
        var x = BigUInt(1) << ((a.bitWidth + q - 1) / q)
        while true {
            let y = (BigUInt(q - 1) * x + a / x.power(q - 1)) / BigUInt(q)
            if y >= x { break }
            x = y
        }
        return x.power(q) == a ? x : nil
    }

    /// False when `x` certainly isn't a perfect square, from cheap tests that reject almost
    /// all non-squares before the costly square root: an odd number of trailing zero bits, or
    /// a non-residue modulo 64, 63, 65 or 11.
    private static func mightBeSquare(_ x: BigUInt) -> Bool {
        guard !x.isZero else { return true }
        if x.trailingZeroBitCount % 2 == 1 { return false }
        let residues: [(UInt64, Set<UInt64>)] = [
            (64, Set((0..<64).map { $0 * $0 % 64 })), (63, Set((0..<63).map { $0 * $0 % 63 })),
            (65, Set((0..<65).map { $0 * $0 % 65 })), (11, Set((0..<11).map { $0 * $0 % 11 })),
        ]
        return residues.allSatisfy { modulus, squares in squares.contains(UInt64(x % BigUInt(modulus))) }
    }

    /// k when this is exactly 10^k.
    var powerOfTen: Int? {
        func exponent(_ x: BigInt) -> Int? {
            let text = x.description
            guard text.first == "1", text.dropFirst().allSatisfy({ $0 == "0" }) else { return nil }
            return text.count - 1
        }
        if denominator == 1, let k = exponent(numerator) { return k }
        if numerator == 1, let k = exponent(denominator) { return -k }
        return nil
    }

    /// The nearest `Double`, rounding once (ties to even), including for values that are
    /// subnormal or too large for a `Double` (±∞).
    var double: Double {
        guard !isZero else { return 0 }
        let n = numerator.magnitude, d = denominator.magnitude
        // The value lies in (2^(e2 - 1), 2^(e2 + 1)).
        let e2 = n.bitWidth - d.bitWidth
        let magnitude: Double
        if e2 > 1025 {
            magnitude = .infinity
        } else if e2 < -1076 {
            magnitude = 0  // below half the smallest subnormal
        } else if e2 <= -1022 {
            // Subnormal (or nearly): round straight to a whole number of 2^-1074 steps, which
            // is at most 2^53 and so converts exactly.
            let (q, r) = (n << 1074).quotientAndRemainder(dividingBy: d)
            let twice = r << 1
            let roundsUp = twice > d || (twice == d && q % 2 == 1)
            let steps = roundsUp ? q + 1 : q
            magnitude = Double(sign: .plus, exponent: -1074, significand: Double(UInt64(steps)))
        } else {
            // Normal: a quotient of 62–63 bits plus a sticky bit for any remainder, so the
            // one rounding to 53 bits in `Double(UInt64)` is correct; scaling is exact.
            let shift = 62 - e2
            let (q, r) = shift >= 0
                ? (n << shift).quotientAndRemainder(dividingBy: d)
                : n.quotientAndRemainder(dividingBy: d << -shift)
            let bits = UInt64(q) | (r.isZero ? 0 : 1)
            magnitude = Double(sign: .plus, exponent: -shift, significand: Double(bits))
        }
        return isNegative ? -magnitude : magnitude
    }

    static prefix func - (x: Rational) -> Rational {
        Rational(reduced: -x.numerator, x.denominator)
    }

    static func + (a: Rational, b: Rational) -> Rational {
        if a.denominator == b.denominator { return Rational(a.numerator + b.numerator, a.denominator) }
        // Over powers of two, line up the numerators with a shift.
        if let ka = exponentOfTwo(a.denominator.magnitude), let kb = exponentOfTwo(b.denominator.magnitude) {
            return ka < kb
                ? Rational(a.numerator << (kb - ka) + b.numerator, b.denominator)
                : Rational(a.numerator + b.numerator << (ka - kb), a.denominator)
        }
        return Rational(a.numerator * b.denominator + b.numerator * a.denominator, a.denominator * b.denominator)
    }

    static func - (a: Rational, b: Rational) -> Rational {
        a + -b
    }

    /// Cancels across first (a/b · c/d with gcd(a, d) and gcd(c, b)), so the product is
    /// already reduced and the GCDs are of the smaller numbers.
    static func * (a: Rational, b: Rational) -> Rational {
        if a.isZero || b.isZero { return 0 }
        // Over powers of two, add exponents rather than multiply the denominators.
        if let ka = exponentOfTwo(a.denominator.magnitude), let kb = exponentOfTwo(b.denominator.magnitude) {
            return Rational(a.numerator * b.numerator, BigInt(1) << (ka + kb))
        }
        let g1 = BigInt(gcd(a.numerator.magnitude, b.denominator.magnitude))
        let g2 = BigInt(gcd(b.numerator.magnitude, a.denominator.magnitude))
        return Rational(reduced: (a.numerator / g1) * (b.numerator / g2), (a.denominator / g2) * (b.denominator / g1))
    }

    /// Traps on zero, like integer division; check first for values from a query.
    static func / (a: Rational, b: Rational) -> Rational {
        a * b.reciprocal
    }
}

extension Rational: Comparable {
    static func < (a: Rational, b: Rational) -> Bool {
        if let ka = exponentOfTwo(a.denominator.magnitude), let kb = exponentOfTwo(b.denominator.magnitude) {
            return ka < kb ? a.numerator << (kb - ka) < b.numerator : a.numerator < b.numerator << (ka - kb)
        }
        return a.numerator * b.denominator < b.numerator * a.denominator
    }
}

/// Literals read as written, so unit tables stay exact: `0.0254`, `1e-9`, `5.0 / 9`.
extension Rational: ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    init(integerLiteral value: Int) {
        self.init(BigInt(value))
    }

    /// Goes through the literal's shortest round-trip text ("0.0254"), which is the
    /// decimal as written, rather than the binary value nearest to it.
    init(floatLiteral value: Double) {
        self.init(decimal: value.description)!
    }
}

/// A calculator value: exact when it can be, otherwise a value with a known error bound.
///
/// Exact with exact stays exact. π, e and the functions (`sqrt`, `ln`, `log`, `sin`, `cos`,
/// `tan`, fractional powers) are computed by `Elementary` to a working precision in bits and
/// record how far off they can be. Every operation carries that bound along, so precision is
/// lost only where it really is: 1e16 + pi − 1e16 is 3.14159265359, and a result is shown as
/// 0 only when its bound covers 0, as for sin(pi). When a result isn't precise enough to
/// show, the calculator evaluates again at the next of `precisionLevels`.
enum Number: Sendable {
    case exact(Rational)
    /// Within 2^`error` of `value`.
    case approx(Rational, error: Int)
    /// No value, and more bits won't give one: sqrt(-1), ln of a negative number, past the
    /// range, or past the work budget.
    case undefined
    /// Can't tell at this precision: dividing by something that might be 0, an angle not
    /// known well enough, or a value too close to a half to round. More bits may tell.
    case unknown

    /// The result of an operation on `a` and `b` that couldn't give a value: undefined if
    /// either is, otherwise unknown.
    static func failure(_ a: Number, _ b: Number = .exact(0)) -> Number {
        if case .undefined = a { return .undefined }
        if case .undefined = b { return .undefined }
        return .unknown
    }

    /// Exact values are capped at about this many bits in numerator or denominator (some
    /// 4,900 digits, so magnitudes up to about 1e4932, the range of an 80-bit float). Past it
    /// they become approximate, and approximate values past it in magnitude are undefined, so
    /// every result can be typed back in. It's also part of the work budget: big-integer
    /// multiplication grows with the square of the size, and this runs on every keystroke.
    static let maxExactBits = 16_384

    /// Working precisions in bits: most queries need only the first; cancellation like
    /// e^(1e-30) − 1 needs the second. The cached constants cover the last; past it, the
    /// calculator escalates by doubling, up to `maxDecisionBits`.
    static let precisionLevels = [160, 768, 2048]
    static let defaultPrecision = precisionLevels[0]

    /// The most bits the calculator escalates to while a result is undecided (see
    /// `Calculator.evaluate`), as many as the range spans, so a query has to span more than
    /// 1e-4932 to 1e4932 to need more. Past it, a result it can't tell from 0 or a half has no
    /// value. Arb does a function at this precision in a few milliseconds.
    static let maxDecisionBits = 16_384

    /// The most bits any step may work with, which bounds the time a query takes (it runs on
    /// every keystroke): reducing sin(x) needs π to about log₂|x| + precision bits. This covers
    /// every angle within the range (about 1e4932) at every precision level.
    static let maxWorkingBits = 20_000

    static var pi: Number { Number.pi(precision: defaultPrecision) }
    static var e: Number { Number.e(precision: defaultPrecision) }

    static func pi(precision: Int) -> Number {
        let (value, error) = Elementary.pi(bits: precision)
        return .approx(value, error: error)
    }

    static func e(precision: Int) -> Number {
        let (value, error) = Elementary.e(bits: precision)
        return .approx(value, error: error)
    }

    /// The value, and the error exponent (`nil` when exact); `nil` when undefined.
    private var parts: (value: Rational, error: Int?)? {
        switch self {
        case .exact(let r): (r, nil)
        case .approx(let v, let k): (v, k)
        case .undefined, .unknown: nil
        }
    }

    var isExact: Bool {
        if case .exact = self { return true }
        return false
    }

    var isDefined: Bool {
        switch self {
        case .exact, .approx: true
        case .undefined, .unknown: false
        }
    }

    /// Can be shown: anything but undefined, or an approximate value whose bound covers 0
    /// but is wider than about 1e-30. "0" means 0 to at least that many places; 1e300 ×
    /// sin(pi), with sin(pi) known to 2^-760, is only known to be within 1e71 of 0.
    var isShowable: Bool {
        switch self {
        case .exact: true
        case .approx(_, let error): !isIndistinguishableFromZero || error <= -100
        case .undefined, .unknown: false
        }
    }

    /// Exact, or approximate with digits to spare beyond the 12 shown.
    var isPreciseEnough: Bool {
        switch self {
        case .exact: true
        case .approx: (reliableDigits ?? 0) >= 15
        case .undefined, .unknown: false
        }
    }

    /// The value to show: exact, or the middle of what's known.
    var rational: Rational? { parts?.value }

    var double: Double { parts?.value.double ?? .nan }

    /// An exact 0, or an approximate value whose error bound covers 0.
    var isIndistinguishableFromZero: Bool {
        switch self {
        case .exact(let r): r.isZero
        case .approx(let v, let k): v.absolute <= .powerOfTwo(k)
        case .undefined, .unknown: false
        }
    }

    /// How many significant decimal digits of an approximate value can be trusted.
    var reliableDigits: Int? {
        guard case .approx(let v, let k) = self, let low = v.log2Floor else { return nil }
        return Int((Double(low - k) * log10(2.0)).rounded(.down))
    }

    var isZero: Bool {
        if case .exact(let r) = self { return r.isZero }
        return false
    }

    /// The value as an `Int` when it's an exact whole number that fits.
    var integer: Int? {
        guard case .exact(let r) = self, r.isInteger else { return nil }
        return Int(exactly: r.numerator)
    }

    /// |self| ≥ `bound`, for picking a unit from a ladder.
    func magnitudeIsAtLeast(_ bound: Rational) -> Bool {
        parts.map { $0.value.absolute >= bound } ?? false
    }

    /// Exact, unless it has outgrown `maxExactBits`.
    static func checked(_ r: Rational) -> Number {
        let bits = max(r.numerator.magnitude.bitWidth, r.denominator.magnitude.bitWidth)
        guard bits > maxExactBits, let top = r.log2Ceiling else { return .exact(r) }
        return approximate(r, error: top - 128)
    }

    /// An approximate value, undefined when it or its error is beyond the cap, and kept only
    /// as precise as it's known so its size stays bounded: rounding it to a grid 2^64 finer
    /// than the error at most doubles the error.
    ///
    /// Approximate values are always over a power of two, so arithmetic on them never needs a
    /// general GCD: a value that isn't is rounded to the grid too.
    static func approximate(_ value: Rational, error k: Int) -> Number {
        guard k <= maxExactBits else { return .unknown }  // the error, not the value, is too big
        if let top = value.log2Ceiling, abs(top) > maxExactBits, value.absolute > .powerOfTwo(k) {
            return .undefined
        }
        let grid = k - 64
        if !value.isDyadic || value.denominator.magnitude.bitWidth > max(0, -grid) + 64 {
            return approximate(n: value.numerator, d: value.denominator, error: k)
        }
        return .approx(value, error: k)
    }

    /// n/d known to within 2^`k`, from an operation's unreduced result: over a power of two
    /// it's reduced by a shift; otherwise it's rounded to the grid directly, never reduced.
    static func approximate(n: BigInt, d: BigInt, error k: Int) -> Number {
        let (n, d) = d.sign == .minus ? (-n, -d) : (n, d)
        if Rational.exponentOfTwo(d.magnitude) != nil, d.magnitude.bitWidth <= max(0, 64 - k) + 64 {
            return approximate(Rational(n, d), error: k)
        }
        let value = Rational.dyadic(n, over: d, roundedToMultipleOfPowerOfTwo: k - 64)
        guard k + 1 <= maxExactBits else { return .unknown }
        if let top = value.log2Ceiling, abs(top) > maxExactBits, value.absolute > .powerOfTwo(k + 1) {
            return .undefined
        }
        return .approx(value, error: k + 1)
    }

    static prefix func - (x: Number) -> Number {
        switch x {
        case .exact(let r): .exact(-r)
        case .approx(let v, let k): .approx(-v, error: k)
        case .undefined: .undefined
        case .unknown: .unknown
        }
    }

    static func + (a: Number, b: Number) -> Number {
        guard case let (x, ea)? = a.parts, case let (y, eb)? = b.parts else { return failure(a, b) }
        let k: Int
        switch (ea, eb) {
        case (nil, nil): return checked(x + y)
        case let (ea?, eb?): k = max(ea, eb) + 1
        default: k = (ea ?? eb)!
        }
        if x.isDyadic, y.isDyadic { return approximate(x + y, error: k) }
        return approximate(n: x.numerator * y.denominator + y.numerator * x.denominator,
                           d: x.denominator * y.denominator, error: k)
    }

    static func - (a: Number, b: Number) -> Number {
        a + -b
    }

    /// |xy − (x ± rx)(y ± ry)| ≤ |x|ry + |y|rx + rx·ry.
    static func * (a: Number, b: Number) -> Number {
        guard case let (x, ea)? = a.parts, case let (y, eb)? = b.parts else { return failure(a, b) }
        // Certainly past the range: no value, without multiplying huge numbers first.
        if let lx = lowerLog2(x, ea), let ly = lowerLog2(y, eb), lx + ly > maxExactBits + 8 { return .undefined }
        if ea == nil, eb == nil {
            if let tx = x.log2Ceiling, let ty = y.log2Ceiling, tx + ty < -(maxExactBits + 8) { return .undefined }
            return checked(x * y)
        }
        var terms: [Int] = []
        if let eb, let top = x.log2Ceiling { terms.append(top + eb) }
        if let ea, let top = y.log2Ceiling { terms.append(top + ea) }
        if let ea, let eb { terms.append(ea + eb) }
        guard let largest = terms.max() else { return .exact(0) }  // an exact 0 times anything
        if x.isDyadic, y.isDyadic { return approximate(x * y, error: largest + 2) }
        return approximate(n: x.numerator * y.numerator, d: x.denominator * y.denominator, error: largest + 2)
    }

    /// A lower bound on log₂ of the magnitude of x ± 2^error, if it excludes 0 by a factor of 2.
    private static func lowerLog2(_ x: Rational, _ error: Int?) -> Int? {
        guard let floor = x.log2Floor else { return nil }
        guard let error else { return floor }
        return floor > error + 1 ? floor - 1 : nil
    }

    /// By a unit factor, which is never zero.
    static func / (a: Number, b: Rational) -> Number {
        a * .exact(b.reciprocal)
    }

    /// `nil` when dividing by an exact 0; undefined when the divisor might be 0.
    func divided(by b: Number) -> Number? {
        guard case let (x, ea)? = parts, case let (y, eb)? = b.parts else { return Self.failure(self, b) }
        guard let low = y.log2Floor else { return eb == nil ? nil : .unknown }
        if ea == nil, eb == nil { return Self.checked(x / y) }
        // |x/y − (x ± rx)/(y ± ry)| ≤ (rx + |x/y|·ry) / (|y| − ry), and ry ≤ |y|/2.
        if let eb, eb > low - 1 { return .unknown }
        var terms: [Int] = []
        if let ea { terms.append(ea) }
        // |x/y| < 2^(⌈log₂|x|⌉ − low).
        if let eb, let top = x.log2Ceiling { terms.append(top - low + eb) }
        guard let largest = terms.max() else { return .exact(0) }
        let k = largest + 2 - low
        if let kx = Rational.exponentOfTwo(x.denominator.magnitude),
           let ky = Rational.exponentOfTwo(y.denominator.magnitude) {
            // (a/2^kx) / (b/2^ky) = a·2^(ky−kx) / b, with shifts instead of multiplying.
            return Self.approximate(n: x.numerator << max(0, ky - kx), d: y.numerator << max(0, kx - ky), error: k)
        }
        return Self.approximate(n: x.numerator * y.denominator, d: x.denominator * y.numerator, error: k)
    }

    /// Whole exponents (up to 2^20) by squaring, exact while that stays within the cap;
    /// anything else as e^(y ln x). `nil` for an exact 0 to a negative power.
    func raised(to exponent: Number, precision: Int = Number.defaultPrecision) -> Number? {
        guard case let (x, ea)? = parts, case let (y, eb)? = exponent.parts else {
            return Self.failure(self, exponent)
        }
        if eb == nil, y.isInteger, let n = Int(exactly: y.numerator), n.magnitude <= 1 << 20 {
            if x.isZero, ea == nil, n < 0 { return nil }
            let width = max(x.numerator.magnitude.bitWidth, x.denominator.magnitude.bitWidth)
            if ea == nil, n.magnitude * UInt(width) <= UInt(Self.maxExactBits) {
                return x.power(n).map(Number.exact)
            }
            // Past the range for certain (|x|^n beyond 2^maxExactBits, so 1/|x|^n too): no
            // value, without squaring huge numbers first. log₂ of a lower bound on |x|.
            let lower = x.absolute - (ea.map { Rational.powerOfTwo($0) } ?? 0)
            if lower > 1, let floor = lower.log2Floor {
                let log2Lower = floor >= 1 ? Double(floor) : log2(lower.double)
                if Double(n.magnitude) * log2Lower > Double(Self.maxExactBits) + 64 { return .undefined }
            }
            // Too big to stay exact: square and multiply an approximation instead, precise
            // enough for n multiplications, so the numbers stay small (1.5^100000).
            var base = self
            if ea == nil, let low = x.log2Floor {
                base = Self.approximate(x, error: low - precision - 64 - Elementary.bitLength(n))
            }
            var result = Number.exact(1), remaining = n.magnitude
            while true {
                if remaining & 1 == 1 { result = result * base }
                remaining >>= 1
                guard remaining > 0, result.isDefined else { break }
                base = base * base
                guard base.isDefined else { return base }
            }
            if n >= 0 { return result }
            return Number.exact(1).divided(by: result)
        }
        // Exact roots stay exact: 8^(1/3) = 2, 27^(2/3) = 9, 0.25^0.5 = 0.5.
        if ea == nil, eb == nil, let q = Int(exactly: y.denominator), q <= 64,
           let p = Int(exactly: y.numerator), p.magnitude <= 1 << 20, let root = x.exactRoot(q) {
            return Number.exact(root).raised(to: .exact(Rational(BigInt(p))), precision: precision)
        }
        if x.isZero, ea == nil {
            if y > 0, Self.excludesZero(y, eb) { return .exact(0) }
            return Self.excludesZero(y, eb) ? .undefined : .unknown
        }
        // Might be 0: as for sqrt, somewhere in [0, (|x| + 2^ea)^y] for y > 0.
        if !Self.excludesZero(x, ea) {
            guard y > 0, Self.excludesZero(y, eb) else { return .unknown }
            return Self.powerNearZero(x, ea, y, eb)
        }
        // A negative base only to a whole power: (-8)^(1/3) has no real value here.
        let integerExponent = eb == nil && y.isInteger
        guard x > 0 || integerExponent else { return .undefined }
        // y ln|x| is at most about 2^16 before e^ overflows, so 20 more bits in ln keep its
        // product with y precise to `precision` bits.
        let logarithm = Self.ln(x.absolute, ea, bits: precision + 20)
        let magnitude = Self.exp(logarithm * exponent, bits: precision)
        return integerExponent && !(y.numerator % 2).isZero && x.isNegative ? -magnitude : magnitude
    }

    /// x^y for an x that might be 0 (|x| < 2^top) and y > 0: 0, within (2^top)^y.
    private static func powerNearZero(_ x: Rational, _ ea: Int?, _ y: Rational, _ eb: Int?) -> Number {
        let top = [x.log2Ceiling, ea].compactMap { $0 }.max()! + 1
        // Only a bound, so Double is fine: the largest (2^top)^y over the y in range.
        let spread = eb.map { Double(sign: .plus, exponent: $0, significand: 1) } ?? 0
        let power = top >= 0 ? y.double + spread : max(0, y.double - spread)
        let exponent = (Double(top) * power).rounded(.up)
        guard exponent < Double(maxExactBits) else { return .undefined }
        return approximate(0, error: Int(max(exponent, -Double(maxExactBits))) + 1)
    }

    /// sin, cos or tan of b·π, exactly when that's rational: sin(pi) is 0, cos(pi/3) is 1/2,
    /// tan(pi/4) is 1 and tan(pi/2) undefined. Otherwise b is reduced exactly mod 2 first, so
    /// sin(1e16 pi) is 0 too. `nil` for other function names.
    static func trigOfPiMultiple(_ name: String, _ b: Rational, precision: Int) -> Number? {
        guard ["sin", "cos", "tan"].contains(name) else { return nil }
        let period = b.denominator * 2
        var turns = b.numerator % period
        if turns.sign == .minus { turns += period }
        let reduced = Rational(turns, b.denominator)  // in [0, 2)
        let sixths = reduced * Rational(6)
        if name != "tan", sixths.isInteger, let n = Int(exactly: sixths.numerator) {
            // sin(nπ/6) for n = 0…11; nil where it's ±√3/2.
            let sines: [Rational?] = [0, Rational(1, 2), nil, 1, nil, Rational(1, 2),
                                      0, Rational(-1, 2), nil, -1, nil, Rational(-1, 2)]
            if let value = sines[(name == "sin" ? n : n + 3) % 12] { return .exact(value) }
        }
        let quarters = reduced * Rational(4)
        if name == "tan", quarters.isInteger, let n = Int(exactly: quarters.numerator) {
            let tangents: [Rational?] = [0, 1, nil, -1]
            return tangents[n % 4].map { .exact($0) } ?? .undefined
        }
        return function(name, .exact(reduced) * pi(precision: precision), precision: precision)
    }

    private static let functions: Set<String> = ["abs", "round", "sqrt", "log", "ln", "sin", "cos", "tan"]

    /// One of the calculator's functions of a plain number; `nil` for an unknown name.
    ///
    /// `allowsGuesses` lets `round` take a value too close to a half to tell to be that half;
    /// the calculator allows it only at a precision finer than anything in the query.
    static func function(_ name: String, _ x: Number, precision: Int = defaultPrecision,
                         allowsGuesses: Bool = false) -> Number? {
        guard functions.contains(name) else { return nil }
        guard case let (v, error)? = x.parts else { return failure(x) }
        switch name {
        case "abs":
            return error.map { Number.approx(v.absolute, error: $0) } ?? .exact(v.absolute)
        case "round":
            guard let error else { return .exact(v.rounded()) }
            // A bound wider than a half can't be decided at any precision, but rounding moves
            // a value by at most a half, so it still bounds the result.
            if error >= -1 { return approximate(v.rounded(), error: error + 1) }
            let low = (v - .powerOfTwo(error)).rounded(), high = (v + .powerOfTwo(error)).rounded()
            if low == high { return .exact(low) }
            // The bound straddles a half: decide with more bits, and once guesses are allowed
            // take the value to be that half, as Android's calculator does, rounding away
            // from zero.
            guard allowsGuesses, high - low == 1 else { return .unknown }
            return .exact(low + high > 0 ? high : low)
        case "sqrt":
            return sqrt(v, error, bits: precision)
        case "log", "ln":
            if error == nil {
                if name == "log", let k = v.powerOfTen { return .exact(Rational(BigInt(k))) }
                if v == 1 { return .exact(0) }
            }
            let natural = ln(v, error, bits: precision)
            guard name == "log" else { return natural }
            return natural.divided(by: ln(10, nil, bits: precision)) ?? .undefined
        default:  // sin, cos, tan
            if error == nil, v.isZero { return .exact(name == "cos" ? 1 : 0) }
            // Reducing x by π needs π to about log₂|x| more bits, which bounds the angles
            // there's time for (Arb does the reduction itself).
            guard precision + max(0, v.log2Ceiling ?? 0) <= maxWorkingBits else { return .undefined }
            // An angle known only to within an eighth of a radian says nothing useful.
            if let error, error > -4 { return .unknown }
            // |sin′| and |cos′| are at most 1, so x's error carries over unchanged.
            let (s, c) = Elementary.sinCos(v, bits: precision)
            let sine = combined(s, inputError: error), cosine = combined(c, inputError: error)
            switch name {
            case "sin": return sine
            case "cos": return cosine
            default: return sine.divided(by: cosine) ?? .unknown  // unknown near a pole
            }
        }
    }

    /// √(v ± 2^error).
    private static func sqrt(_ v: Rational, _ error: Int?, bits: Int) -> Number {
        if error == nil, let root = v.exactSquareRoot { return .exact(root) }
        // Might be 0, or noise either side of it: the same rule as x^(1/2).
        if !excludesZero(v, error) { return powerNearZero(v, error, Rational(1, 2), nil) }
        guard v > 0, let low = v.log2Floor else { return .undefined }
        // The true value is at least v/2, and √′ = 1/(2√x) ≤ 1/√v ≤ 2^⌈-low/2⌉.
        return combined(Elementary.sqrt(v, bits: bits), inputError: error.map { $0 + ((1 - low) >> 1) })
    }

    /// ln(v ± 2^error).
    private static func ln(_ v: Rational, _ error: Int?, bits: Int) -> Number {
        if error == nil, v <= 0 { return .undefined }
        guard excludesZero(v, error) else { return .unknown }  // might be 0
        guard v > 0, let low = v.log2Floor else { return .undefined }
        // The true value is at least v/2, so ln′ = 1/x ≤ 2/v ≤ 2^(1 - low).
        return combined(Elementary.ln(v, bits: bits), inputError: error.map { $0 + 1 - low })
    }

    /// e^x, undefined when it's beyond the cap or x isn't known to within 1/2.
    private static func exp(_ x: Number, bits: Int) -> Number {
        guard case let (v, error)? = x.parts else { return failure(x) }
        if error == nil, v.isZero { return .exact(1) }
        if let error, error > -1 { return .unknown }
        guard let result = Elementary.exp(v, bits: bits) else { return .undefined }
        // e^(v ± r) is within e^v·(e^r − 1) ≤ e^v·2r of e^v, for r ≤ 1.
        let top = result.value.log2Ceiling ?? 0
        return combined(result, inputError: error.map { $0 + top + 1 })
    }

    /// A function's value at the midpoint, plus how far the input's error can move it.
    private static func combined(_ result: Elementary.Result, inputError: Int?) -> Number {
        approximate(result.value, error: inputError.map { max($0, result.error) + 1 } ?? result.error)
    }

    /// Whether a value known to within 2^`error` (or exactly) is certainly not 0, with margin.
    private static func excludesZero(_ x: Rational, _ error: Int?) -> Bool {
        guard !x.isZero else { return false }
        guard let error else { return true }
        return x.absolute > .powerOfTwo(error + 1)
    }
}
