enum Format {
    static func result(_ value: Expression, _ dimension: Dimension, target: UnitExpression?,
                       usedUnits: [UnitExpression], registry: UnitRegistry) -> (String, String)? {
        if let target {
            guard target.dimension == dimension else { return nil }
            return text(value / target.factor, suffix: " " + target.symbol)
        }
        guard let unit = displayUnit(value, dimension, usedUnits: usedUnits, registry: registry) else { return nil }
        return text(value / unit.factor, suffix: " " + unit.symbol)
    }

    /// The unit to show `value` of `dimension` in when there's no target, or `nil` if
    /// nothing can name it. In order: the category's ladder when it always uses one (data);
    /// the first unit in the query of the same kind ("5 ft + 3 in" stays in feet); the
    /// category's ladder.
    static func displayUnit(_ value: Expression, _ dimension: Dimension, usedUnits: [UnitExpression],
                            registry: UnitRegistry) -> (symbol: String, factor: Expression)? {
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

    static func text(_ value: Expression, suffix: String) -> (String, String)? {
        guard let result = value.render(unit: suffix != "%") else { return nil }
        return strings(result.digits, result.places, suffix: suffix)
    }

    static func strings(_ signed: String, _ places: Int, suffix: String) -> (String, String) {
        let negative = signed.hasPrefix("-")
        var digits = negative ? String(signed.dropFirst()) : signed
        let exponent = digits.count - places - 1
        if (suffix.isEmpty || suffix == "%") && (exponent >= 15 || exponent < -9) {
            while digits.count > 1 && digits.hasSuffix("0") { digits.removeLast() }
            let mantissa = digits.count > 1 ? "\(digits.first!).\(digits.dropFirst())" : digits
            let shown = (negative ? "-" : "") + mantissa + "e\(exponent)" + suffix
            return (shown, shown)
        }
        func format(_ group: Bool) -> String {
            plain(digits, exponent: exponent, negative: negative, grouping: group) + suffix
        }
        return (format(true), format(false))
    }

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
