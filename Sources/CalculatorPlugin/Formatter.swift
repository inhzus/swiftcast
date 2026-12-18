import Foundation

enum Format {
    /// How to show `value` of `dimension`, as (display, copyText), or `nil` when it isn't a
    /// kind anything in the query or registry can name (e.g. GB²).
    ///
    /// In order: the `in`/`to` target; the category's ladder when it always uses one (data);
    /// the first unit in the query of the same kind ("5 ft + 3 in" stays in feet); the
    /// category's ladder.
    static func result(_ value: Double, _ dimension: Dimension, target: UnitExpression?,
                       usedUnits: [UnitExpression], registry: UnitRegistry) -> (String, String)? {
        if let target {
            guard target.dimension == dimension else { return nil }
            return both { quantity(value / target.factor, unit: target.symbol, grouping: $0) }
        }
        if dimension.isNone {
            return both { number(value, grouping: $0) }
        }
        let category = registry.category(for: dimension)
        if let category, category.alwaysUsesLadder, let step = category.readable(value) {
            return both { quantity(step.amount, unit: step.unit.symbol, grouping: $0) }
        }
        if let unit = usedUnits.first(where: { $0.dimension == dimension }) {
            return both { quantity(value / unit.factor, unit: unit.symbol, grouping: $0) }
        }
        if let step = category?.readable(value) {
            return both { quantity(step.amount, unit: step.unit.symbol, grouping: $0) }
        }
        return nil
    }

    /// The display text (grouped) and the clipboard text (ungrouped).
    static func both(_ format: (Bool) -> String) -> (String, String) {
        (format(true), format(false))
    }

    /// Up to 12 significant digits; very large or small values as e.g. "1.152921505e18".
    static func number(_ value: Double, grouping: Bool) -> String {
        let magnitude = abs(value)
        guard magnitude >= 1e15 || (magnitude > 0 && magnitude < 1e-9) else {
            return decimal(value, significantDigits: 12, grouping: grouping)
        }
        // C's %e handles rounding up (9.9999999999 → 1e+n) and subnormals, where dividing by
        // pow(10, exponent) would underflow to 0. "1.500000000e+20" becomes "1.5e20".
        let parts = String(format: "%.9e", value).split(separator: "e")
        guard parts.count == 2, let exponent = Int(parts[1]) else { return String(value) }
        var mantissa = parts[0]
        while mantissa.hasSuffix("0") { mantissa.removeLast() }
        if mantissa.hasSuffix(".") { mantissa.removeLast() }
        return "\(mantissa)e\(exponent)"
    }

    private static func decimal(_ value: Double, significantDigits: Int, grouping: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesSignificantDigits = true
        formatter.maximumSignificantDigits = significantDigits
        formatter.usesGroupingSeparator = grouping
        return formatter.string(from: value as NSNumber) ?? String(value)
    }

    /// An amount of `unit`: up to 2 decimals, or 3 significant digits below 1.
    static func quantity(_ amount: Double, unit: String, grouping: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = grouping
        if abs(amount) < 1, amount != 0 {
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = 3
        } else {
            formatter.maximumFractionDigits = 2
        }
        return (formatter.string(from: amount as NSNumber) ?? String(amount)) + " " + unit
    }
}
