import BigInt

/// Turns values into text from their exact digits, never through `Double` printing. An
/// approximate value shows as 0 when its error bound covers 0, and with no more digits than
/// its bound supports. Rounding is half to even, like `NumberFormatter`'s default.
enum Format {
    /// How to show `value` of `dimension`, as (display, copyText), or `nil` when it isn't a
    /// kind anything in the query or registry can name (e.g. GB²).
    ///
    /// The `in`/`to` target if there is one, otherwise `displayUnit`.
    static func result(_ value: Number, _ dimension: Dimension, target: UnitExpression?,
                       usedUnits: [UnitExpression], registry: UnitRegistry) -> (String, String)? {
        if let target {
            guard target.dimension == dimension else { return nil }
            return both { quantity(value / target.factor, unit: target.symbol, grouping: $0) }
        }
        if dimension.isNone {
            return both { number(value, grouping: $0) }
        }
        guard let unit = displayUnit(value, dimension, usedUnits: usedUnits, registry: registry) else { return nil }
        return both { quantity(value / unit.factor, unit: unit.symbol, grouping: $0) }
    }

    /// The unit to show `value` of `dimension` in when there's no target, or `nil` if
    /// nothing can name it. In order: the category's ladder when it always uses one (data);
    /// the first unit in the query of the same kind ("5 ft + 3 in" stays in feet); the
    /// category's ladder.
    static func displayUnit(_ value: Number, _ dimension: Dimension, usedUnits: [UnitExpression],
                            registry: UnitRegistry) -> (symbol: String, factor: Rational)? {
        let category = registry.category(for: dimension)
        if let category, category.alwaysUsesLadder, let step = category.readable(value) {
            return (step.unit.symbol, step.unit.factor)
        }
        if let unit = usedUnits.first(where: { $0.dimension == dimension }) {
            return (unit.symbol, unit.factor)
        }
        if let step = category?.readable(value) {
            return (step.unit.symbol, step.unit.factor)
        }
        return nil
    }

    /// The display text (grouped) and the clipboard text (ungrouped).
    static func both(_ format: (Bool) -> String) -> (String, String) {
        (format(true), format(false))
    }

    private static let scientificAbove: Rational = 1e15
    private static let scientificBelow: Rational = 1e-9

    /// Up to 12 significant digits; very large or small values as e.g. "1.152921505e18".
    static func number(_ value: Number, grouping: Bool) -> String {
        guard let r = value.rational else { return "?" }
        guard !value.isIndistinguishableFromZero else { return "0" }
        let reliable = max(1, value.reliableDigits ?? .max)
        let magnitude = r.absolute
        guard magnitude >= scientificAbove || magnitude < scientificBelow else {
            let (digits, exponent) = significantDigits(magnitude, count: min(12, reliable))
            return plain(digits, exponent: exponent, negative: r.isNegative, grouping: grouping)
        }
        let (significant, exponent) = significantDigits(magnitude, count: min(10, reliable))
        var digits = significant
        while digits.count > 1, digits.hasSuffix("0") { digits.removeLast() }
        let mantissa = digits.count > 1 ? "\(digits.first!).\(digits.dropFirst())" : digits
        return (r.isNegative ? "-" : "") + mantissa + "e\(exponent)"
    }

    /// An amount of `unit`: up to 2 decimals, or 3 significant digits below 1.
    static func quantity(_ amount: Number, unit: String, grouping: Bool) -> String {
        guard let shown = amount.rational else { return "? " + unit }
        let r = amount.isIndistinguishableFromZero ? 0 : shown
        let text: String
        if !r.isZero, r.absolute < 1 {
            let (digits, exponent) = significantDigits(r.absolute, count: 3)
            text = plain(digits, exponent: exponent, negative: r.isNegative, grouping: grouping)
        } else {
            let scaled = roundedQuotient(r.numerator.magnitude, r.denominator.magnitude, shift: 2).description
            let padded = String(repeating: "0", count: max(0, 3 - scaled.count)) + scaled
            text = assemble(whole: String(padded.dropLast(2)), fraction: String(padded.suffix(2)),
                            negative: r.isNegative, grouping: grouping)
        }
        return text + " " + unit
    }

    /// `r` (positive) to `count` significant digits: the digits, and the power of ten of the
    /// first one. 0.012345 to 3 digits is ("123", -2).
    private static func significantDigits(_ r: Rational, count: Int) -> (String, Int) {
        let n = r.numerator.magnitude, d = r.denominator.magnitude
        // With a digits in n and b in d, r is in (10^(a-b-1), 10^(a-b+1)).
        var exponent = n.description.count - d.description.count
        let ten = BigUInt(10)
        let belowPower = exponent >= 0
            ? n < d * ten.power(exponent)
            : n * ten.power(-exponent) < d
        if belowPower { exponent -= 1 }
        var digits = roundedQuotient(n, d, shift: count - 1 - exponent).description
        if digits.count > count {  // rounded up to the next power of ten
            digits.removeLast()
            exponent += 1
        }
        return (digits, exponent)
    }

    /// n / d × 10^shift, rounded to a whole number, half to even.
    private static func roundedQuotient(_ n: BigUInt, _ d: BigUInt, shift: Int) -> BigUInt {
        let scale = BigUInt(10).power(abs(shift))
        let (numerator, denominator) = shift >= 0 ? (n * scale, d) : (n, d * scale)
        let (q, r) = numerator.quotientAndRemainder(dividingBy: denominator)
        let twice = r * 2
        let roundsUp = twice > denominator || (twice == denominator && q % 2 == 1)
        return roundsUp ? q + 1 : q
    }

    /// Places the decimal point in significant `digits` whose first is at 10^`exponent`:
    /// ("123", 4) is "12300", ("123", -2) is "0.0123".
    private static func plain(_ digits: String, exponent: Int, negative: Bool, grouping: Bool) -> String {
        let wholeCount = exponent + 1
        if wholeCount <= 0 {
            return assemble(whole: "0", fraction: String(repeating: "0", count: -wholeCount) + digits,
                            negative: negative, grouping: grouping)
        }
        if wholeCount >= digits.count {
            return assemble(whole: digits + String(repeating: "0", count: wholeCount - digits.count),
                            fraction: "", negative: negative, grouping: grouping)
        }
        return assemble(whole: String(digits.prefix(wholeCount)), fraction: String(digits.dropFirst(wholeCount)),
                        negative: negative, grouping: grouping)
    }

    /// Drops trailing fraction zeros, groups thousands, and adds the sign unless everything
    /// rounded to zero.
    private static func assemble(whole: String, fraction: String, negative: Bool, grouping: Bool) -> String {
        var fraction = fraction
        while fraction.hasSuffix("0") { fraction.removeLast() }
        let isZero = fraction.isEmpty && whole.allSatisfy { $0 == "0" }
        var text = negative && !isZero ? "-" : ""
        for (i, digit) in whole.enumerated() {
            if grouping, i > 0, (whole.count - i) % 3 == 0 { text.append(",") }
            text.append(digit)
        }
        return fraction.isEmpty ? text : text + "." + fraction
    }
}
