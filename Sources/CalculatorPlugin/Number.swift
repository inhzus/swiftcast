import BigInt
import Foundation

/// An exact fraction, always reduced, with a positive denominator: 0.1 is 1/10, not the
/// nearest `Double`. Typed numbers, unit factors, and +, −, ×, ÷ and whole powers of them stay
/// exact, so 0.1 + 0.2 − 0.3 is 0 and 2000000000000001 − 2000000000000000 is 1.
struct Rational: Hashable, Sendable {
    let numerator: BigInt
    let denominator: BigInt

    init(_ numerator: BigInt, _ denominator: BigInt = 1) {
        precondition(!denominator.isZero, "zero denominator")
        let divisor = numerator.greatestCommonDivisor(with: denominator)
        let sign: BigInt = denominator < 0 ? -1 : 1
        self.numerator = sign * numerator / divisor
        self.denominator = sign * denominator / divisor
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
        let scale = BigInt(10).power(Int(exponent.magnitude))
        self = exponent >= 0 ? Rational(integer * scale) : Rational(integer, scale)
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
        k >= 0 ? Rational(BigInt(1) << k) : Rational(1, BigInt(1) << -k)
    }

    /// The nearest multiple of 2^k.
    func rounded(toMultipleOfPowerOfTwo k: Int) -> Rational {
        let unit = Rational.powerOfTwo(k)
        return (self / unit).rounded() * unit
    }

    /// 0 to a negative power is `nil`.
    func power(_ n: Int) -> Rational? {
        if n >= 0 { return Rational(numerator.power(n), denominator.power(n)) }
        guard !isZero else { return nil }
        return Rational(denominator.power(-n), numerator.power(-n))
    }

    /// The nearest whole number, halves away from zero, like `Double.rounded()`.
    func rounded() -> Rational {
        let n = numerator.magnitude, d = denominator.magnitude
        let whole = BigInt(sign: .plus, magnitude: (n * 2 + d) / (d * 2))
        return Rational(isNegative ? -whole : whole)
    }

    /// The square root when it's exact, as for 16 or 9/4.
    var exactSquareRoot: Rational? {
        guard !isNegative else { return nil }
        let n = numerator.magnitude.squareRoot(), d = denominator.magnitude.squareRoot()
        guard n * n == numerator.magnitude, d * d == denominator.magnitude else { return nil }
        return Rational(BigInt(sign: .plus, magnitude: n), BigInt(sign: .plus, magnitude: d))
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
        Rational(-x.numerator, x.denominator)
    }

    static func + (a: Rational, b: Rational) -> Rational {
        Rational(a.numerator * b.denominator + b.numerator * a.denominator, a.denominator * b.denominator)
    }

    static func - (a: Rational, b: Rational) -> Rational {
        a + -b
    }

    static func * (a: Rational, b: Rational) -> Rational {
        Rational(a.numerator * b.numerator, a.denominator * b.denominator)
    }

    /// Traps on zero, like integer division; check first for values from a query.
    static func / (a: Rational, b: Rational) -> Rational {
        Rational(a.numerator * b.denominator, a.denominator * b.numerator)
    }
}

extension Rational: Comparable {
    static func < (a: Rational, b: Rational) -> Bool {
        a.numerator * b.denominator < b.numerator * a.denominator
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
/// Exact with exact stays exact. π and e are known to about 80 digits; `sin`, `cos`, `tan`,
/// `ln`, `log`, roots and fractional powers are computed in `Double` and record how far off
/// they can be. Every operation carries that bound along, so precision is lost only where it
/// really is: 1e16 + pi − 1e16 is 3.14159265359, and a result is shown as 0 only when its
/// bound covers 0, as for sin(pi).
enum Number: Sendable {
    case exact(Rational)
    /// Within 2^`error` of `value`.
    case approx(Rational, error: Int)
    /// No meaningful value: overflow, sqrt(-1), or dividing by something that might be 0.
    case undefined

    /// Exact values are capped at about this many bits in numerator or denominator (some
    /// 19,700 digits, so magnitudes up to about 1e19728). Past it they become approximate,
    /// and approximate values past it in magnitude are undefined, so every result can be
    /// typed back in.
    static let maxExactBits = 65_536

    /// π, e, ln 2 and ln 10 to within 2^-1024 (about 308 digits).
    static let pi = Number.approx(computedPi(bits: 1024), error: -1024)
    static let e = Number.approx(computedE(bits: 1024), error: -1024)
    private static let ln2 = Number.approx(computedLn2(bits: 1024), error: -1024)
    private static let ln10 = Number.approx(computedLn10(bits: 1024), error: -1024)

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

    /// Machin's formula, π = 16 arctan(1/5) − 4 arctan(1/239), to within 2^-`bits`; 32 guard
    /// bits cover the truncation of up to millions of terms.
    static func computedPi(bits: Int) -> Rational {
        let g = bits + 32
        let sum = 16 * inverseSeries(5, bits: g, alternating: true) - 4 * inverseSeries(239, bits: g, alternating: true)
        return Rational(sum, BigInt(1) << g)
    }

    /// e = Σ 1/k!, to within 2^-`bits`.
    private static func computedE(bits: Int) -> Rational {
        let g = bits + 32
        var term = BigInt(1) << g, sum = term, k = 1
        while !term.isZero {
            term /= BigInt(k)
            sum += term
            k += 1
        }
        return Rational(sum, BigInt(1) << g)
    }

    /// ln 2 = 2 artanh(1/3), to within 2^-`bits`.
    private static func computedLn2(bits: Int) -> Rational {
        let g = bits + 32
        return Rational(2 * inverseSeries(3, bits: g, alternating: false), BigInt(1) << g)
    }

    /// ln 10 = 3 ln 2 + ln(5/4) = 6 artanh(1/3) + 2 artanh(1/9), to within 2^-`bits`.
    private static func computedLn10(bits: Int) -> Rational {
        let g = bits + 32
        let sum = 6 * inverseSeries(3, bits: g, alternating: false) + 2 * inverseSeries(9, bits: g, alternating: false)
        return Rational(sum, BigInt(1) << g)
    }

    /// The value, and the error exponent (`nil` when exact); `nil` when undefined.
    private var parts: (value: Rational, error: Int?)? {
        switch self {
        case .exact(let r): (r, nil)
        case .approx(let v, let k): (v, k)
        case .undefined: nil
        }
    }

    var isDefined: Bool {
        if case .undefined = self { return false }
        return true
    }

    /// The value to show: exact, or the middle of what's known.
    var rational: Rational? { parts?.value }

    var double: Double { parts?.value.double ?? .nan }

    /// An exact 0, or an approximate value whose error bound covers 0.
    var isIndistinguishableFromZero: Bool {
        switch self {
        case .exact(let r): r.isZero
        case .approx(let v, let k): v.absolute <= .powerOfTwo(k)
        case .undefined: false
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
    static func approximate(_ value: Rational, error k: Int) -> Number {
        guard k <= maxExactBits else { return .undefined }
        if let top = value.log2Ceiling, abs(top) > maxExactBits, value.absolute > .powerOfTwo(k) {
            return .undefined
        }
        let grid = k - 64
        if value.denominator.magnitude.bitWidth > max(0, -grid) + 64 {
            return .approx(value.rounded(toMultipleOfPowerOfTwo: grid), error: k + 1)
        }
        return .approx(value, error: k)
    }

    static prefix func - (x: Number) -> Number {
        switch x {
        case .exact(let r): .exact(-r)
        case .approx(let v, let k): .approx(-v, error: k)
        case .undefined: .undefined
        }
    }

    static func + (a: Number, b: Number) -> Number {
        guard case let (x, ea)? = a.parts, case let (y, eb)? = b.parts else { return .undefined }
        switch (ea, eb) {
        case (nil, nil): return checked(x + y)
        case let (ea?, eb?): return approximate(x + y, error: max(ea, eb) + 1)
        default: return approximate(x + y, error: (ea ?? eb)!)
        }
    }

    static func - (a: Number, b: Number) -> Number {
        a + -b
    }

    /// |xy − (x ± rx)(y ± ry)| ≤ |x|ry + |y|rx + rx·ry.
    static func * (a: Number, b: Number) -> Number {
        guard case let (x, ea)? = a.parts, case let (y, eb)? = b.parts else { return .undefined }
        if ea == nil, eb == nil { return checked(x * y) }
        var terms: [Int] = []
        if let eb, let top = x.log2Ceiling { terms.append(top + eb) }
        if let ea, let top = y.log2Ceiling { terms.append(top + ea) }
        if let ea, let eb { terms.append(ea + eb) }
        guard let largest = terms.max() else { return .exact(0) }  // an exact 0 times anything
        return approximate(x * y, error: largest + 2)
    }

    /// By a unit factor, which is never zero.
    static func / (a: Number, b: Rational) -> Number {
        a * .exact(1 / b)
    }

    /// `nil` when dividing by an exact 0; undefined when the divisor might be 0.
    func divided(by b: Number) -> Number? {
        guard case let (x, ea)? = parts, case let (y, eb)? = b.parts else { return .undefined }
        guard let low = y.log2Floor else { return eb == nil ? nil : .undefined }
        if ea == nil, eb == nil { return Self.checked(x / y) }
        // |x/y − (x ± rx)/(y ± ry)| ≤ (rx + |x/y|·ry) / (|y| − ry), and ry ≤ |y|/2.
        if let eb, eb > low - 1 { return .undefined }
        let quotient = x / y
        var terms: [Int] = []
        if let ea { terms.append(ea) }
        if let eb, let top = quotient.log2Ceiling { terms.append(top + eb) }
        guard let largest = terms.max() else { return .exact(0) }
        return Self.approximate(quotient, error: largest + 2 - low)
    }

    /// Whole exponents (up to 2^20) by squaring, exact while that stays within the cap;
    /// anything else through `pow`. `nil` for an exact 0 to a negative power.
    func raised(to exponent: Number) -> Number? {
        guard case let (x, ea)? = parts, case let (y, eb)? = exponent.parts else { return .undefined }
        if eb == nil, y.isInteger, let n = Int(exactly: y.numerator), n.magnitude <= 1 << 20 {
            if x.isZero, ea == nil, n < 0 { return nil }
            let width = max(x.numerator.magnitude.bitWidth, x.denominator.magnitude.bitWidth)
            if ea == nil, n.magnitude * UInt(width) <= UInt(Self.maxExactBits) {
                return x.power(n).map(Number.exact)
            }
            var result = Number.exact(1), base = self, remaining = n.magnitude
            while true {
                if remaining & 1 == 1 { result = result * base }
                remaining >>= 1
                guard remaining > 0, result.isDefined else { break }
                base = base * base
                guard base.isDefined else { return .undefined }
            }
            if n >= 0 { return result }
            return Number.exact(1).divided(by: result)
        }
        return Self.approximatePower(x, ea, y, eb)
    }

    /// x^y in `Double`, with relative error |y|·rx/|x| + |ln x|·ry.
    private static func approximatePower(_ x: Rational, _ ea: Int?, _ y: Rational, _ eb: Int?) -> Number {
        if x.isZero, ea == nil {
            return y > 0 && excludesZero(y, eb) ? .exact(0) : .undefined
        }
        guard case let (xd, iex)? = inputError(x, ea), case let (yd, iey)? = inputError(y, eb) else {
            return .undefined
        }
        let integerExponent = iey == nil && y.isInteger
        guard excludesZero(x, iex), x > 0 || integerExponent else { return .undefined }
        let r = pow(xd, yd)
        guard r.isFinite else { return .undefined }
        var relative = 0.0
        if let iex { relative += abs(yd) * Double(sign: .plus, exponent: iex, significand: 1) / abs(xd) }
        if let iey { relative += abs(log(abs(xd))) * Double(sign: .plus, exponent: iey, significand: 1) }
        guard relative <= 0.25 else { return .undefined }
        var largest = r.ulp.exponent + 1
        let bound = abs(r) * relative * 2
        if bound > 0 { largest = max(largest, ceilLog2(bound)) }
        return approximate(Rational(exactly: r), error: largest + 1)
    }

    private static let functions: Set<String> = ["abs", "round", "sqrt", "log", "ln", "sin", "cos", "tan"]

    /// One of the calculator's functions of a plain number; `nil` for an unknown name.
    static func function(_ name: String, _ x: Number) -> Number? {
        guard functions.contains(name) else { return nil }
        guard case let (v, error)? = x.parts else { return .undefined }
        switch name {
        case "abs":
            return error.map { Number.approx(v.absolute, error: $0) } ?? .exact(v.absolute)
        case "round":
            return .exact(v.rounded())
        case "sqrt":
            if error == nil, let root = v.exactSquareRoot { return .exact(root) }
            if !excludesZero(v, error) {
                // Might be 0, or noise either side of it. sqrt is steep there, so the error
                // is about the square root of the uncertainty.
                guard case let (xd, inErr)? = inputError(v, error) else { return .undefined }
                let top = [v.log2Ceiling, inErr].compactMap { $0 }.max() ?? 0
                return approximate(Rational(exactly: sqrt(max(xd, 0))), error: (top + 2) / 2 + 2)
            }
            guard v > 0, let low = v.log2Floor else { return .undefined }
            // √x = 2^h · √(x / 4^h), with x / 4^h near 1 so it fits a Double however large or
            // small x is: sqrt(2e-400) and sqrt(2e400) both work.
            let h = Int((Double(low) / 2).rounded(.down))
            let scaled = h == 0 ? x : x * .exact(.powerOfTwo(-2 * h))
            guard case let (sv, se)? = scaled.parts, case let (sd, inErr)? = inputError(sv, se) else {
                return .undefined
            }
            let r = sqrt(sd)
            let root = fromDouble(r, inputError: inErr, derivative: 1 / r)
            return h == 0 ? root : root * .exact(.powerOfTwo(h))
        case "log", "ln":
            if error == nil {
                if name == "log", let k = v.powerOfTen { return .exact(Rational(BigInt(k))) }
                if v == 1 { return .exact(0) }
            }
            guard v > 0, excludesZero(v, error), let m = v.log2Floor else { return .undefined }
            // ln x = ln(x / 2^m) + m ln 2, with x / 2^m in [1, 4) so it fits a Double.
            let scaled = m == 0 ? x : x * .exact(.powerOfTwo(-m))
            guard case let (sv, se)? = scaled.parts, case let (sd, inErr)? = inputError(sv, se) else {
                return .undefined
            }
            var result = fromDouble(log(sd), inputError: inErr, derivative: 2 / sd)
            if m != 0 { result = result + .exact(Rational(BigInt(m))) * ln2 }
            return name == "log" ? result.divided(by: ln10) ?? .undefined : result
        default:  // sin, cos, tan
            if error == nil, v.isZero { return .exact(name == "cos" ? 1 : 0) }
            // Reduce to r = x − kπ/2 exactly (with π to spare), so large arguments keep
            // their precision: cos(1e16 pi) is 1, not whatever cos of its Double is.
            guard case let (quadrant, reduced)? = reducedAngle(x, v),
                  case let (rv, re)? = reduced.parts, case let (rd, inErr)? = inputError(rv, re) else {
                return .undefined
            }
            // An angle known only to within an eighth of a radian says nothing useful.
            if let inErr, inErr > -4 { return .undefined }
            let s = fromDouble(sin(rd), inputError: inErr, derivative: 1)
            let c = fromDouble(cos(rd), inputError: inErr, derivative: 1)
            let (sine, cosine): (Number, Number) = switch quadrant {
            case 0: (s, c)
            case 1: (c, -s)
            case 2: (-s, -c)
            default: (-c, s)
            }
            switch name {
            case "sin": return sine
            case "cos": return cosine
            default: return sine.divided(by: cosine) ?? .undefined  // undefined at a pole
            }
        }
    }

    /// x = kπ/2 + r with k the nearest whole number: (k mod 4, r). π is used with enough
    /// bits that kπ/2 stays precise, even for x near the cap.
    private static func reducedAngle(_ x: Number, _ v: Rational) -> (Int, Number)? {
        let neededBits = (v.log2Ceiling ?? 0) + 128
        let piValue = neededBits <= 1024 ? pi : .approx(computedPi(bits: neededBits), error: -neededBits)
        let halfPi = piValue * .exact(Rational(1, 2))
        guard let halfPiValue = halfPi.rational else { return nil }
        let k = (v / halfPiValue).rounded()
        if k.isZero { return (0, x) }
        let reduced = x - .exact(k) * halfPi
        guard reduced.isDefined else { return nil }
        let quadrant = Int((k.numerator % 4 + 4) % 4)
        return (quadrant, reduced)
    }

    /// `x` as a `Double`, and the exponent bounding how far that is from the true value:
    /// the conversion's rounding plus `x`'s own error. `nil` when `x` doesn't fit in a `Double`.
    private static func inputError(_ x: Rational, _ error: Int?) -> (Double, Int?)? {
        let xd = x.double
        guard xd.isFinite else { return nil }
        let conversion: Int? = Rational(exactly: xd) == x ? nil : xd.ulp.exponent
        switch (conversion, error) {
        case let (c?, e?): return (xd, max(c, e) + 1)
        case let (c, e): return (xd, c ?? e)
        }
    }

    /// A function's `Double` result: within a couple of ulps (libm's accuracy), plus how far
    /// the input's error can move it, bounded by `derivative` × the input error.
    private static func fromDouble(_ r: Double, inputError: Int?, derivative: Double) -> Number {
        guard r.isFinite else { return .undefined }
        var largest = r.ulp.exponent + 1
        if let inputError {
            guard derivative.isFinite else { return .undefined }
            if derivative > 0 { largest = max(largest, ceilLog2(derivative) + inputError + 1) }
        }
        return approximate(Rational(exactly: r), error: largest + 1)
    }

    /// Whether a value known to within 2^`error` (or exactly) is certainly not 0, with margin.
    private static func excludesZero(_ x: Rational, _ error: Int?) -> Bool {
        guard !x.isZero else { return false }
        guard let error else { return true }
        return x.absolute > .powerOfTwo(error + 1)
    }

    /// ⌈log₂ x⌉ for a positive, finite x.
    private static func ceilLog2(_ x: Double) -> Int {
        Int(log2(x).rounded(.up))
    }
}
