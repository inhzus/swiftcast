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
    /// No meaningful value: overflow, sqrt(-1), or dividing by something that might be 0.
    case undefined

    /// Exact values are capped at about this many bits in numerator or denominator (some
    /// 19,700 digits, so magnitudes up to about 1e19728). Past it they become approximate,
    /// and approximate values past it in magnitude are undefined, so every result can be
    /// typed back in.
    static let maxExactBits = 65_536

    /// Working precisions in bits: most queries need only the first; cancellation like
    /// e^(1e-30) − 1 needs more.
    static let precisionLevels = [160, 1024, 4096]
    static let defaultPrecision = precisionLevels[0]

    static var pi: Number { Number.pi(precision: defaultPrecision) }
    static var e: Number { Number.e(precision: defaultPrecision) }

    static func pi(precision: Int) -> Number {
        let (value, error) = Elementary.pi(bits: precision)
        return .approx(value, error: error)
    }

    static func e(precision: Int) -> Number {
        let (value, error) = Elementary.exp(1, bits: precision)!
        return .approx(value, error: error)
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

    /// Exact, or approximate with digits to spare beyond the 12 shown.
    var isPreciseEnough: Bool {
        switch self {
        case .exact: true
        case .approx: (reliableDigits ?? 0) >= 15
        case .undefined: false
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
    /// anything else as e^(y ln x). `nil` for an exact 0 to a negative power.
    func raised(to exponent: Number, precision: Int = Number.defaultPrecision) -> Number? {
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
        if x.isZero, ea == nil {
            return y > 0 && Self.excludesZero(y, eb) ? .exact(0) : .undefined
        }
        // A negative base only to a whole power: (-8)^(1/3) has no real value here.
        let integerExponent = eb == nil && y.isInteger
        guard Self.excludesZero(x, ea), x > 0 || integerExponent else { return .undefined }
        // y ln|x| is at most about 2^16 before e^ overflows, so 20 more bits in ln keep its
        // product with y precise to `precision` bits.
        let logarithm = Self.ln(x.absolute, ea, bits: precision + 20)
        let magnitude = Self.exp(logarithm * exponent, bits: precision)
        return integerExponent && !(y.numerator % 2).isZero && x.isNegative ? -magnitude : magnitude
    }

    private static let functions: Set<String> = ["abs", "round", "sqrt", "log", "ln", "sin", "cos", "tan"]

    /// One of the calculator's functions of a plain number; `nil` for an unknown name.
    static func function(_ name: String, _ x: Number, precision: Int = defaultPrecision) -> Number? {
        guard functions.contains(name) else { return nil }
        guard case let (v, error)? = x.parts else { return .undefined }
        switch name {
        case "abs":
            return error.map { Number.approx(v.absolute, error: $0) } ?? .exact(v.absolute)
        case "round":
            return .exact(v.rounded())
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
            // Reduce to r = x − kπ/2 first, with π to spare, so large arguments keep their
            // precision: cos(1e16 pi) is 1.
            guard case let (quadrant, reduced)? = reducedAngle(x, v, precision: precision),
                  case let (r, rError)? = reduced.parts else { return .undefined }
            // An angle known only to within an eighth of a radian says nothing useful.
            if let rError, rError > -4 { return .undefined }
            // |sin′| and |cos′| are at most 1, so r's error carries over unchanged.
            let (sr, cr) = Elementary.sinCos(r, bits: precision)
            let s = combined(sr, inputError: rError), c = combined(cr, inputError: rError)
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

    /// √(v ± 2^error).
    private static func sqrt(_ v: Rational, _ error: Int?, bits: Int) -> Number {
        if error == nil, let root = v.exactSquareRoot { return .exact(root) }
        if !excludesZero(v, error) {
            // Might be 0, or noise either side of it: the root is somewhere in
            // [0, √(|v| + 2^error)], and |v| + 2^error < 2^(top + 1).
            let top = [v.log2Ceiling, error].compactMap { $0 }.max() ?? 0
            return approximate(0, error: (top + 2) >> 1)
        }
        guard v > 0, let low = v.log2Floor else { return .undefined }
        // The true value is at least v/2, and √′ = 1/(2√x) ≤ 1/√v ≤ 2^⌈-low/2⌉.
        return combined(Elementary.sqrt(v, bits: bits), inputError: error.map { $0 + ((1 - low) >> 1) })
    }

    /// ln(v ± 2^error).
    private static func ln(_ v: Rational, _ error: Int?, bits: Int) -> Number {
        guard v > 0, excludesZero(v, error), let low = v.log2Floor else { return .undefined }
        // The true value is at least v/2, so ln′ = 1/x ≤ 2/v ≤ 2^(1 - low).
        return combined(Elementary.ln(v, bits: bits), inputError: error.map { $0 + 1 - low })
    }

    /// e^x, undefined when it's beyond the cap or x isn't known to within 1/2.
    private static func exp(_ x: Number, bits: Int) -> Number {
        guard case let (v, error)? = x.parts else { return .undefined }
        if error == nil, v.isZero { return .exact(1) }
        if let error, error > -1 { return .undefined }
        guard let result = Elementary.exp(v, bits: bits) else { return .undefined }
        // e^(v ± r) is within e^v·(e^r − 1) ≤ e^v·2r of e^v, for r ≤ 1.
        let top = result.value.log2Ceiling ?? 0
        return combined(result, inputError: error.map { $0 + top + 1 })
    }

    /// A function's value at the midpoint, plus how far the input's error can move it.
    private static func combined(_ result: Elementary.Result, inputError: Int?) -> Number {
        approximate(result.value, error: inputError.map { max($0, result.error) + 1 } ?? result.error)
    }

    /// x = kπ/2 + r with k the nearest whole number: (k mod 4, r). π gets enough bits that
    /// kπ/2 stays precise, even for x near the cap.
    private static func reducedAngle(_ x: Number, _ v: Rational, precision: Int) -> (Int, Number)? {
        let halfPi = Number.pi(precision: precision + max(0, v.log2Ceiling ?? 0) + 8) * .exact(Rational(1, 2))
        guard let halfPiValue = halfPi.rational else { return nil }
        let k = (v / halfPiValue).rounded()
        if k.isZero { return (0, x) }
        let reduced = x - .exact(k) * halfPi
        guard reduced.isDefined else { return nil }
        return (Int((k.numerator % 4 + 4) % 4), reduced)
    }

    /// Whether a value known to within 2^`error` (or exactly) is certainly not 0, with margin.
    private static func excludesZero(_ x: Rational, _ error: Int?) -> Bool {
        guard !x.isZero else { return false }
        guard let error else { return true }
        return x.absolute > .powerOfTwo(error + 1)
    }
}
