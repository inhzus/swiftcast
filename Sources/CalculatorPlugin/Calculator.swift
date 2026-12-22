import Foundation

/// The result of a math query, ready to show and copy.
struct Calculation: Hashable, Sendable {
    /// The query as typed, trimmed.
    let expression: String
    /// The value in its kind's base unit (bytes, metres, seconds…), or the plain number,
    /// as the nearest `Double`; `display` and `copyText` come from the exact value.
    let value: Double
    /// Formatted for display, with grouping separators (e.g. "1,536 MB").
    let display: String
    /// The same without grouping separators, for the clipboard.
    let copyText: String
    /// How ambiguous unit words were read, e.g. "B = billion"; `nil` when none were.
    let note: String?
}

/// Evaluates quick-math queries: arithmetic, a few functions, percentages, and units.
///
/// Returns `nil` for anything that isn't clearly math, so app searches like "1password" or
/// "2048" are never hijacked: the whole query must parse, and it must contain an operator,
/// a percentage, a function call, or an `in`/`to`/`as` conversion. A leading `=` marks the
/// query as math explicitly, so then a bare number or quantity ("=2048") is enough.
///
/// The pipeline is lex → split off the target → resolve unit words → parse → format. Only
/// the unit tables in `Units/` know about particular units.
enum Calculator {
    static func evaluate(_ input: String) -> Calculation? {
        evaluate(input, registry: .builtIn)
    }

    static func evaluate(_ input: String, registry: UnitRegistry) -> Calculation? {
        var expression = input.trimmingCharacters(in: .whitespaces)
        let explicit = expression.hasPrefix("=")
        if explicit {
            expression = expression.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        guard !expression.isEmpty, var tokens = Lexer.tokenize(expression) else { return nil }
        let asPercent = splitPercentTarget(&tokens)
        let (body, targetTokens): ([Token], [Token]?) = asPercent ? (tokens, nil) : splitConversion(tokens)
        let words = (body + (targetTokens ?? [])).compactMap(\.word)
        let resolution = UnitResolver.resolve(words, in: registry)
        let note = resolution.readings.isEmpty ? nil : resolution.readings.joined(separator: ", ")

        if resolution.units.values.contains(where: { !$0.category.allowsArithmetic }) {
            return convertAffine(body, to: targetTokens, units: resolution.units, allowsNoTarget: explicit && !asPercent).map { amount, unit in
                let (display, copyText) = Format.both { Format.quantity(.exact(amount), unit: unit.symbol, grouping: $0) }
                return Calculation(expression: expression, value: amount.double, display: display, copyText: copyText, note: note)
            }
        }

        var target: UnitExpression?
        if let targetTokens {
            var parser = Parser(tokens: targetTokens, units: resolution.units, registry: registry)
            guard let unit = parser.unitExpression(), parser.isAtEnd else { return nil }
            target = unit
        }
        // Evaluate at the lowest precision first, and again with more bits only while the
        // result isn't precise enough to show (or is undefined, which may just mean "might be
        // 0" at this precision).
        var parser = Parser(tokens: body, units: resolution.units, registry: registry,
                            precision: Number.precisionLevels[0])
        var parsed = parser.parse()
        for precision in Number.precisionLevels.dropFirst() where !(parsed?.value.isPreciseEnough ?? true) {
            parser = Parser(tokens: body, units: resolution.units, registry: registry, precision: precision)
            parsed = parser.parse()
        }
        guard let result = parsed, parser.isAtEnd,
              explicit || asPercent || parser.operations > 0 || target != nil,
              result.value.isDefined else { return nil }
        let value = result.value
        if asPercent {
            let percent = value * Number.exact(100)
            guard result.dimension.isNone, percent.isDefined else { return nil }
            let (display, copyText) = Format.both { Format.number(percent, grouping: $0) + "%" }
            return Calculation(expression: expression, value: value.double, display: display, copyText: copyText, note: note)
        }
        guard let (display, copyText) = Format.result(value, result.dimension, target: target,
                                                      usedUnits: parser.usedUnits, registry: registry) else {
            return nil
        }
        return Calculation(expression: expression, value: value.double, display: display, copyText: copyText, note: note)
    }

    /// Strips a trailing "as %" (or "in %", "to %") from "0.35 as %", returning whether it did.
    private static func splitPercentTarget(_ tokens: inout [Token]) -> Bool {
        guard tokens.count > 2, tokens.last == .percent,
              let keyword = tokens[tokens.count - 2].word?.lowercased(),
              conversionKeywords.contains(keyword) else { return false }
        tokens.removeLast(2)
        return true
    }

    private static let conversionKeywords: Set<String> = ["in", "to", "as"]

    /// Splits "1.5 GB in MB" into the body and the target ("MB"), at the last `in`/`to`/`as`
    /// followed by something shaped like a unit: words, `/`, and `^` with a number. So
    /// "5 in in cm" is inches to centimetres, and a trailing "in" is just inches.
    private static func splitConversion(_ tokens: [Token]) -> ([Token], [Token]?) {
        for k in stride(from: tokens.count - 2, through: 1, by: -1) {
            guard let keyword = tokens[k].word?.lowercased(), conversionKeywords.contains(keyword) else { continue }
            let rest = Array(tokens[(k + 1)...])
            if isUnitShaped(rest) {
                return (Array(tokens[..<k]), rest)
            }
        }
        return (tokens, nil)
    }

    private static func isUnitShaped(_ tokens: [Token]) -> Bool {
        var expectsWord = true
        var i = 0
        while i < tokens.count {
            if expectsWord {
                guard tokens[i].word != nil else { return false }
                expectsWord = false
            } else if tokens[i] == .power, i + 1 < tokens.count, case .number = tokens[i + 1] {
                i += 1
            } else if tokens[i] == .divide {
                expectsWord = true
            } else {
                return false
            }
            i += 1
        }
        return !expectsWord
    }

    /// "30 C in F": an optionally negative number, one affine unit, and a target of the
    /// same category. With `allowsNoTarget` ("=30 °C"), a missing target shows the amount
    /// as typed. Anything else involving these units isn't supported.
    private static func convertAffine(_ body: [Token], to target: [Token]?, units: [String: Candidate],
                                      allowsNoTarget: Bool) -> (Rational, UnitDef)? {
        var body = body[...]
        let negative = body.first == .minus
        if negative { body = body.dropFirst() }
        guard body.count == 2, case .number(let typed) = body.first,
              let fromWord = body.last?.word, let from = units[fromWord] else { return nil }
        let amount = negative ? -typed : typed
        guard let target else {
            return allowsNoTarget ? (amount, from.unit) : nil
        }
        guard target.count == 1, let toWord = target[0].word, let to = units[toWord],
              from.category.id == to.category.id else { return nil }
        let base = amount * from.unit.factor + from.unit.offset
        return ((base - to.unit.offset) / to.unit.factor, to.unit)
    }
}
