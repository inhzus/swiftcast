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
            guard let power = Int(mantissa[mantissa.index(after: e)...]) else { return nil }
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
        guard exponent.magnitude <= 10_000 else { return nil }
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

/// A calculator value: exact when it can be, otherwise a `Double`.
///
/// Exact with exact stays exact. `sin`, `cos`, `tan`, `ln`, roots that aren't exact,
/// fractional powers, π and e give approximate values, and anything touching one is
/// approximate too. Only approximate values are ever rounded to 0, and only when the
/// result is within their own rounding error: `sin(pi)` is 0, `sin(10^-16)` is not.
enum Number: Sendable {
    case exact(Rational)
    case approx(Double)

    /// Approximate, with -0 turned into 0 so it never shows as "-0".
    static func approximate(_ value: Double) -> Number {
        .approx(value == 0 ? 0 : value)
    }

    /// Exact powers are capped at about this many bits (some 20,000 digits), beyond which
    /// they fall back to `pow`.
    static let maxExactBits = 65_536

    var double: Double {
        switch self {
        case .exact(let r): r.double
        case .approx(let d): d
        }
    }

    /// The exact value, or the exact value of the `Double`; `nil` for ∞ and NaN.
    var rational: Rational? {
        switch self {
        case .exact(let r): r
        case .approx(let d): d.isFinite ? Rational(exactly: d) : nil
        }
    }

    var isFinite: Bool {
        if case .approx(let d) = self { return d.isFinite }
        return true
    }

    var isZero: Bool {
        switch self {
        case .exact(let r): r.isZero
        case .approx(let d): d == 0
        }
    }

    /// The value as an `Int` when it's a whole number that fits.
    var integer: Int? {
        switch self {
        case .exact(let r): r.isInteger ? Int(exactly: r.numerator) : nil
        case .approx(let d): Int(exactly: d)
        }
    }

    /// |self| ≥ `bound`, for picking a unit from a ladder.
    func magnitudeIsAtLeast(_ bound: Rational) -> Bool {
        switch self {
        case .exact(let r): r.absolute >= bound
        case .approx(let d): abs(d) >= bound.double
        }
    }

    static prefix func - (x: Number) -> Number {
        switch x {
        case .exact(let r): .exact(-r)
        case .approx(let d): .approximate(-d)
        }
    }

    /// An approximate sum that cancels to within a few ulps of its larger operand is
    /// rounding error, as in sqrt(2)^2 − 2, and becomes 0.
    static func + (a: Number, b: Number) -> Number {
        if case .exact(let x) = a, case .exact(let y) = b { return .exact(x + y) }
        let (x, y) = (a.double, b.double)
        let sum = x + y
        return .approximate(abs(sum) <= 4 * max(abs(x), abs(y)).ulp ? 0 : sum)
    }

    static func - (a: Number, b: Number) -> Number {
        a + -b
    }

    static func * (a: Number, b: Number) -> Number {
        if case .exact(let x) = a, case .exact(let y) = b { return .exact(x * y) }
        return .approximate(a.double * b.double)
    }

    /// By a unit factor, which is never zero.
    static func / (a: Number, b: Rational) -> Number {
        switch a {
        case .exact(let x): .exact(x / b)
        case .approx(let d): .approximate(d / b.double)
        }
    }

    /// `nil` when dividing by zero.
    func divided(by b: Number) -> Number? {
        guard !b.isZero else { return nil }
        if case .exact(let x) = self, case .exact(let y) = b { return .exact(x / y) }
        return .approximate(double / b.double)
    }

    /// Exact for an exact base and a whole exponent, within `maxExactBits`; otherwise `pow`.
    /// `nil` for 0 to a negative power.
    func raised(to exponent: Number) -> Number? {
        if case .exact(let base) = self, case .exact(let e) = exponent, e.isInteger,
           let n = Int(exactly: e.numerator), n.magnitude <= UInt(Self.maxExactBits) {
            let width = max(base.numerator.magnitude.bitWidth, base.denominator.magnitude.bitWidth)
            if n.magnitude * UInt(width) <= UInt(Self.maxExactBits) {
                return base.power(n).map(Number.exact)
            }
        }
        if isZero && exponent.double < 0 { return nil }
        return .approximate(pow(double, exponent.double))
    }

    /// One of the calculator's functions of a plain number; `nil` for an unknown name.
    static func function(_ name: String, _ x: Number) -> Number? {
        switch name {
        case "abs":
            switch x {
            case .exact(let r): return .exact(r.absolute)
            case .approx(let d): return .approx(abs(d))
            }
        case "round":
            switch x {
            case .exact(let r): return .exact(r.rounded())
            case .approx(let d): return .approximate(d.rounded())
            }
        case "sqrt":
            if case .exact(let r) = x, let root = r.exactSquareRoot { return .exact(root) }
            return .approximate(sqrt(x.double))
        case "log":
            if case .exact(let r) = x, let k = r.powerOfTen { return .exact(Rational(BigInt(k))) }
            return .approximate(log10(x.double))
        case "ln":
            if case .exact(let r) = x, r == 1 { return .exact(0) }
            return .approximate(log(x.double))
        case "sin", "cos", "tan":
            if case .exact(let r) = x, r.isZero { return .exact(name == "cos" ? 1 : 0) }
            let d = x.double
            let result = name == "sin" ? sin(d) : name == "cos" ? cos(d) : tan(d)
            // An approximate argument (like pi) is off by up to an ulp, so a result that
            // small is indistinguishable from 0: sin(pi) is 1.2e-16 in Double.
            if case .approx = x, abs(result) <= 4 * d.ulp { return .approx(0) }
            return .approximate(result)
        default:
            return nil
        }
    }
}
