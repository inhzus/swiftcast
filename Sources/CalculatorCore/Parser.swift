import Foundation

/// A number with a kind, its value in base units: 1.5 GB is 1,610,612,736 of `.data`.
struct Quantity {
    var value: Number
    var dimension: Dimension
}

/// A unit as written in a query, possibly compound: "km", "MB/s", "m^2".
struct UnitExpression {
    var symbol: String
    var factor: Rational
    var dimension: Dimension

    init(_ candidate: Candidate) {
        symbol = candidate.unit.symbol
        factor = candidate.unit.factor
        dimension = candidate.category.dimension
    }
}

/// Recursive descent, lowest precedence first:
/// sum → product → unary → power → postfix (%) → primary.
///
/// Units are already resolved (see `UnitResolver`), so this only checks that kinds line up:
/// `+` needs matching dimensions, `×` and `÷` combine them.
struct Parser {
    /// Words with a fixed meaning here, which units must not reuse.
    static let reservedWords: Set<String> = [
        "pi", "π", "e", "abs", "round", "sqrt", "sin", "cos", "tan", "log", "ln", "to", "as", "x",
    ]

    let tokens: [Token]
    let units: [String: Candidate]
    /// For `round`, which rounds in the unit its argument would be shown in.
    let registry: UnitRegistry
    /// Bits for π, e, and functions (see `Number.precisionLevels`).
    let precision: Int
    var index = 0
    /// Binary operators, percentages, and function calls seen; zero means "not math".
    private(set) var operations = 0
    /// Units written after numbers, in order, for picking how to show the result.
    private(set) var usedUnits: [UnitExpression] = []

    init(tokens: [Token], units: [String: Candidate], registry: UnitRegistry,
         precision: Int = Number.defaultPrecision) {
        self.tokens = tokens
        self.units = units
        self.registry = registry
        self.precision = precision
    }

    var isAtEnd: Bool { index == tokens.count }

    mutating func parse() -> Quantity? {
        sum()?.quantity
    }

    /// A unit, optionally raised to an integer power, then optionally "/" another:
    /// "km", "m^2", "MB/s". Also used on its own for the target of "in"/"to"/"as".
    mutating func unitExpression() -> UnitExpression? {
        guard var expression = poweredUnit() else { return nil }
        while current == .divide, index + 1 < tokens.count, let word = tokens[index + 1].word, units[word] != nil {
            index += 1
            guard let denominator = poweredUnit() else { return nil }
            expression.symbol += "/" + denominator.symbol
            expression.factor = expression.factor / denominator.factor
            expression.dimension = expression.dimension / denominator.dimension
            guard expression.dimension.isWithinLimits else { return nil }
        }
        return expression
    }

    private mutating func poweredUnit() -> UnitExpression? {
        guard let word = current?.word, let candidate = units[word], candidate.category.allowsArithmetic else {
            return nil
        }
        index += 1
        var expression = UnitExpression(candidate)
        if current == .power, index + 1 < tokens.count, case .number(let n) = tokens[index + 1], n.isInteger {
            // A power too large to keep the factor exact fails the query, rather than being
            // read as a power of the whole quantity.
            guard let power = Int(exactly: n.numerator),
                  case .exact(let factor)? = Number.exact(expression.factor).raised(to: .exact(n)) else { return nil }
            index += 2
            expression.symbol += power == 2 ? "²" : power == 3 ? "³" : "^\(power)"
            expression.factor = factor
            expression.dimension = expression.dimension.raised(to: power)
            guard expression.dimension.isWithinLimits else { return nil }
        }
        return expression
    }

    private var current: Token? { index < tokens.count ? tokens[index] : nil }

    private mutating func take(_ token: Token) -> Bool {
        guard current == token else { return false }
        index += 1
        return true
    }

    /// `a + b%` adds b percent of a.
    private mutating func sum() -> (quantity: Quantity, isPercent: Bool)? {
        guard var left = product() else { return nil }
        while let op = current, op == .plus || op == .minus {
            index += 1
            guard let right = product() else { return nil }
            operations += 1
            let change = op == .plus ? right.quantity.value : -right.quantity.value
            if right.isPercent {
                left.quantity.value = left.quantity.value * (Number.exact(1) + change)
            } else {
                guard left.quantity.dimension == right.quantity.dimension else { return nil }
                left.quantity.value = left.quantity.value + change
            }
            left.isPercent = false
        }
        return left
    }

    private mutating func product() -> (quantity: Quantity, isPercent: Bool)? {
        guard var left = unary() else { return nil }
        while let op = current, op == .times || op == .divide {
            index += 1
            guard let right = unary() else { return nil }
            operations += 1
            if op == .times {
                left.quantity.value = left.quantity.value * right.quantity.value
                left.quantity.dimension = left.quantity.dimension * right.quantity.dimension
            } else {
                guard let quotient = left.quantity.value.divided(by: right.quantity.value) else { return nil }
                left.quantity.value = quotient
                left.quantity.dimension = left.quantity.dimension / right.quantity.dimension
            }
            guard left.quantity.dimension.isWithinLimits else { return nil }
            left.isPercent = false
        }
        return left
    }

    private mutating func unary() -> (quantity: Quantity, isPercent: Bool)? {
        if take(.minus) {
            guard var operand = unary() else { return nil }
            operand.quantity.value = -operand.quantity.value
            return operand
        }
        if take(.plus) { return unary() }
        return power()
    }

    /// Right-associative, and binds tighter than unary minus: -2^2 = -4. A quantity with a
    /// kind can only be raised to a whole number: (3 m)^2 is 9 m².
    private mutating func power() -> (quantity: Quantity, isPercent: Bool)? {
        guard let base = postfix() else { return nil }
        guard take(.power) else { return base }
        guard let exponent = unary(), exponent.quantity.dimension.isNone else { return nil }
        var dimension = Dimension.none
        if !base.quantity.dimension.isNone {
            guard let whole = exponent.quantity.value.integer else { return nil }
            dimension = base.quantity.dimension.raised(to: whole)
            guard dimension.isWithinLimits else { return nil }
        }
        guard let value = base.quantity.value.raised(to: exponent.quantity.value, precision: precision) else {
            return nil
        }
        operations += 1
        return (Quantity(value: value, dimension: dimension), false)
    }

    private mutating func postfix() -> (quantity: Quantity, isPercent: Bool)? {
        guard var value = primary() else { return nil }
        if take(.percent) {
            guard value.dimension.isNone else { return nil }
            operations += 1
            value.value = value.value * Number.exact(Rational(1, 100))
            return (value, true)
        }
        return (value, false)
    }

    private mutating func primary() -> Quantity? {
        guard let token = current else { return nil }
        index += 1
        switch token {
        case .number(let number):
            if current?.word.flatMap({ units[$0] }) != nil {
                guard let unit = unitExpression() else { return nil }
                usedUnits.append(unit)
                return Quantity(value: .exact(number * unit.factor), dimension: unit.dimension)
            }
            return Quantity(value: .exact(number), dimension: .none)
        case .open:
            guard let inner = sum()?.quantity, take(.close) else { return nil }
            return inner
        case .word(let word):
            switch word.lowercased() {
            case "pi", "π": return Quantity(value: Number.pi(precision: precision), dimension: .none)
            case "e": return Quantity(value: Number.e(precision: precision), dimension: .none)
            case let name: return call(name)
            }
        default:
            return nil
        }
    }

    /// abs and round keep the argument's kind; the rest need a plain number.
    private mutating func call(_ name: String) -> Quantity? {
        let unitsBefore = usedUnits.count
        guard take(.open), let argument = sum()?.quantity, take(.close) else { return nil }
        operations += 1
        // Round in the unit the argument would be shown in: round(1.5 ft) is 2 ft and
        // round(1.5 km / 1 h) is 2 km/h, not their value in metres or m/s rounded.
        if name == "round", !argument.dimension.isNone,
           let unit = Format.displayUnit(argument.value, argument.dimension,
                                         usedUnits: Array(usedUnits[unitsBefore...]), registry: registry) {
            guard let rounded = Number.function(name, argument.value / unit.factor) else { return nil }
            return Quantity(value: rounded * Number.exact(unit.factor), dimension: argument.dimension)
        }
        let keepsKind = name == "abs" || name == "round"
        guard keepsKind || argument.dimension.isNone,
              let value = Number.function(name, argument.value, precision: precision) else { return nil }
        return Quantity(value: value, dimension: keepsKind ? argument.dimension : .none)
    }
}
