import Foundation

/// A number with a kind, its value in base units: 1.5 GB is 1,610,612,736 of `.data`.
struct Quantity {
    var value: Number
    var dimension: Dimension
    /// The value as exactly a + b·π, when it's known to be: pi − pi is exactly 0 and sin(pi)
    /// exactly 0, where their approximations only say "within 2^-160 of 0".
    var piForm: PiLinear?

    init(value: Number, dimension: Dimension, piForm: PiLinear? = nil) {
        self.value = value
        self.dimension = dimension
        self.piForm = piForm
    }

    /// The value as a + b·π, from `piForm` or an exact value.
    var linear: PiLinear? {
        if let piForm { return piForm }
        if case .exact(let a) = value { return PiLinear(a: a, b: 0) }
        return nil
    }

    /// A quantity of exactly `form`, approximated with π to `precision` bits, when either
    /// operand had π in it; otherwise (or when the coefficients grow past the exact cap) the
    /// result of plain arithmetic, `fallback`.
    static func combining(_ operands: [Quantity], into form: PiLinear?, dimension: Dimension, precision: Int,
                          fallback: () -> Number?) -> Quantity? {
        guard let form, operands.contains(where: { $0.piForm != nil }), form.isWithinCap else {
            return fallback().map { Quantity(value: $0, dimension: dimension) }
        }
        if form.b.isZero { return Quantity(value: .exact(form.a), dimension: dimension) }
        let value = Number.exact(form.a) + Number.exact(form.b) * Number.pi(precision: precision)
        return Quantity(value: value, dimension: dimension, piForm: form)
    }
}

/// a + b·π with rational a and b. Sums and rational multiples of these stay exact; the form
/// is only ever used to prove a value exact (coefficients cancelling is a proof whatever π
/// is), so it can't make a result wrong.
struct PiLinear {
    var a: Rational
    var b: Rational

    static func + (x: PiLinear, y: PiLinear) -> PiLinear { PiLinear(a: x.a + y.a, b: x.b + y.b) }
    static prefix func - (x: PiLinear) -> PiLinear { PiLinear(a: -x.a, b: -x.b) }
    static func * (x: PiLinear, k: Rational) -> PiLinear { PiLinear(a: x.a * k, b: x.b * k) }
    /// A rational number, when π's coefficient is 0.
    var rational: Rational? { b.isZero ? a : nil }
    var isWithinCap: Bool {
        [a.numerator, a.denominator, b.numerator, b.denominator].allSatisfy {
            $0.magnitude.bitWidth <= Number.maxExactBits
        }
    }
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
    /// Whether `round` may take a value it can't tell from a half to be that half.
    let allowsGuesses: Bool
    var index = 0
    /// Binary operators, percentages, and function calls seen; zero means "not math".
    private(set) var operations = 0
    /// Units written after numbers, in order, for picking how to show the result.
    private(set) var usedUnits: [UnitExpression] = []
    /// The span of the exact values seen (typed numbers and exact results like 10^600), as
    /// powers of two: the largest magnitude, and the finest resolution (1e-300 is about
    /// 2^-997). The query holds information down to that scale, so the calculator doesn't take
    /// a value to be 0 or a half at a coarser precision (see `decisionBits`).
    private(set) var exactTop = 0
    private(set) var exactFinest = 0

    /// The fewest bits at which a result this query can't tell from 0 or a half may be taken
    /// to be one: past the whole span of its exact values, with a margin.
    var decisionBits: Int { exactTop - exactFinest + 128 }

    init(tokens: [Token], units: [String: Candidate], registry: UnitRegistry,
         precision: Int = Number.defaultPrecision, allowsGuesses: Bool = false) {
        self.tokens = tokens
        self.units = units
        self.registry = registry
        self.precision = precision
        self.allowsGuesses = allowsGuesses
    }

    /// `quantity`, or exactly 0 when guesses are allowed and it can't be told from 0: the same
    /// guess the result would get, made before a function, a division or a power that can't
    /// act on "maybe 0". So ln(sqrt(2)^2 − 2) is undefined, as ln(0) is, rather than escalating
    /// to the most bits and still unknown.
    private func decided(_ quantity: Quantity) -> Quantity {
        guard allowsGuesses, !quantity.value.isExact, quantity.value.isIndistinguishableFromZero,
              quantity.value.isShowable else { return quantity }
        return Quantity(value: .exact(0), dimension: quantity.dimension)
    }

    /// Records `quantity`'s exact value, if it has one, in `exactTop` and `exactFinest`.
    private mutating func track(_ quantity: Quantity) -> Quantity {
        if case .exact(let r) = quantity.value, let top = r.log2Ceiling {
            exactTop = max(exactTop, top)
            exactFinest = min(exactFinest, top - 1 - r.numerator.magnitude.bitWidth)
        }
        return quantity
    }

    private func combining(_ operands: [Quantity], into form: PiLinear?, dimension: Dimension,
                           fallback: () -> Number?) -> Quantity? {
        Quantity.combining(operands, into: form, dimension: dimension, precision: precision, fallback: fallback)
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
            let (l, r) = (left.quantity, right.quantity)
            let change = op == .plus ? r.value : -r.value
            let changeForm = r.linear.map { op == .plus ? $0 : -$0 }
            let combined: Quantity?
            if right.isPercent {
                let form = changeForm?.rational.flatMap { k in l.linear.map { $0 * (1 + k) } }
                combined = combining([l, r], into: form, dimension: l.dimension) {
                    l.value * (Number.exact(1) + change)
                }
            } else {
                guard l.dimension == r.dimension else { return nil }
                let form = changeForm.flatMap { c in l.linear.map { $0 + c } }
                combined = combining([l, r], into: form, dimension: l.dimension) { l.value + change }
            }
            guard let combined else { return nil }
            left = (track(combined), false)
        }
        return left
    }

    private mutating func product() -> (quantity: Quantity, isPercent: Bool)? {
        guard var left = unary() else { return nil }
        while let op = current, op == .times || op == .divide {
            index += 1
            guard let right = unary() else { return nil }
            operations += 1
            let (l, r) = (left.quantity, op == .divide ? decided(right.quantity) : right.quantity)
            let combined: Quantity?
            if op == .times {
                // π times a rational stays exact; π times π doesn't.
                let form = r.linear?.rational.flatMap { k in l.linear.map { $0 * k } }
                    ?? l.linear?.rational.flatMap { k in r.linear.map { $0 * k } }
                combined = combining([l, r], into: form, dimension: l.dimension * r.dimension) { l.value * r.value }
            } else {
                let form = r.linear?.rational.flatMap { k in k.isZero ? nil : l.linear.map { $0 * k.reciprocal } }
                combined = combining([l, r], into: form, dimension: l.dimension / r.dimension) {
                    l.value.divided(by: r.value)
                }
            }
            guard let combined, combined.dimension.isWithinLimits else { return nil }
            left = (track(combined), false)
        }
        return left
    }

    private mutating func unary() -> (quantity: Quantity, isPercent: Bool)? {
        if take(.minus) {
            guard var operand = unary() else { return nil }
            operand.quantity.value = -operand.quantity.value
            operand.quantity.piForm = operand.quantity.piForm.map { -$0 }
            return operand
        }
        if take(.plus) { return unary() }
        return power()
    }

    /// Right-associative, and binds tighter than unary minus: -2^2 = -4. A quantity with a
    /// kind can only be raised to a whole number: (3 m)^2 is 9 m².
    private mutating func power() -> (quantity: Quantity, isPercent: Bool)? {
        guard let written = postfix() else { return nil }
        guard take(.power) else { return written }
        guard let exponent = unary(), exponent.quantity.dimension.isNone else { return nil }
        let base = (quantity: decided(written.quantity), isPercent: written.isPercent)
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
        return (track(Quantity(value: value, dimension: dimension)), false)
    }

    private mutating func postfix() -> (quantity: Quantity, isPercent: Bool)? {
        guard var value = primary() else { return nil }
        if take(.percent) {
            guard value.dimension.isNone else { return nil }
            operations += 1
            let operand = value
            guard let percent = combining([operand], into: operand.linear.map { $0 * Rational(1, 100) },
                                          dimension: operand.dimension,
                                          fallback: { operand.value * Number.exact(Rational(1, 100)) }) else {
                return nil
            }
            return (track(percent), true)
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
                return track(Quantity(value: .exact(number * unit.factor), dimension: unit.dimension))
            }
            return track(Quantity(value: .exact(number), dimension: .none))
        case .open:
            guard let inner = sum()?.quantity, take(.close) else { return nil }
            return inner
        case .word(let word):
            switch word.lowercased() {
            case "pi", "π":
                return Quantity(value: Number.pi(precision: precision), dimension: .none, piForm: PiLinear(a: 0, b: 1))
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
        guard take(.open), let written = sum()?.quantity, take(.close) else { return nil }
        let argument = decided(written)
        operations += 1
        // Round in the unit the argument would be shown in: round(1.5 ft) is 2 ft and
        // round(1.5 km / 1 h) is 2 km/h, not their value in metres or m/s rounded.
        if name == "round", !argument.dimension.isNone,
           let unit = Format.displayUnit(argument.value, argument.dimension,
                                         usedUnits: Array(usedUnits[unitsBefore...]), registry: registry) {
            guard let rounded = Number.function(name, argument.value / unit.factor, precision: precision,
                                                allowsGuesses: allowsGuesses) else { return nil }
            return track(Quantity(value: rounded * Number.exact(unit.factor), dimension: argument.dimension))
        }
        let keepsKind = name == "abs" || name == "round"
        guard keepsKind || argument.dimension.isNone else { return nil }
        // Exactly a multiple of π: sin(pi) is exactly 0 and cos(pi/3) exactly 1/2.
        if let form = argument.piForm, form.a.isZero,
           let value = Number.trigOfPiMultiple(name, form.b, precision: precision) {
            return track(Quantity(value: value, dimension: .none))
        }
        guard let value = Number.function(name, argument.value, precision: precision,
                                          allowsGuesses: allowsGuesses) else { return nil }
        return track(Quantity(value: value, dimension: keepsKind ? argument.dimension : .none))
    }
}
