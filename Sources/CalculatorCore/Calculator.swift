import Foundation

/// The result of a math query, ready to show and copy.
public struct Calculation: Hashable, Sendable {
    /// The query as typed, trimmed.
    public let expression: String
    /// The value in its kind's base unit (bytes, metres, seconds…), or the plain number,
    /// as the nearest `Double`; `display` and `copyText` come from the exact value.
    public let value: Double
    /// Formatted for display, with grouping separators (e.g. "1,536 MB").
    public let display: String
    /// The same without grouping separators, for the clipboard.
    public let copyText: String
    /// How ambiguous unit words were read, e.g. "B = billion"; `nil` when none were.
    public let note: String?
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
public enum Calculator {
    public static func evaluate(_ input: String) -> Calculation? {
        evaluate(input, registry: .builtIn)
    }

    /// Builds the unit registry; call it off the main thread at launch so the first keystroke
    /// doesn't pay for it.
    public static func prewarm() {
        _ = evaluate("1 m + 1 ft")
    }

    static func evaluate(_ input: String, registry: UnitRegistry) -> Calculation? {
        var expression = input.trimmingCharacters(in: .whitespaces)
        let explicit = expression.hasPrefix("=")
        if explicit {
            expression = expression.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        guard !expression.isEmpty, expression.utf8.count <= 6000, var tokens = Lexer.tokenize(expression), tokens.count <= 192 else { return nil }
        let asPercent = splitPercentTarget(&tokens)
        let (body, targetTokens): ([Token], [Token]?) = asPercent ? (tokens, nil) : splitConversion(tokens)
        let words = (body + (targetTokens ?? [])).compactMap(\.word)
        let resolution = UnitResolver.resolve(words, in: registry)
        let note = resolution.readings.isEmpty ? nil : resolution.readings.joined(separator: ", ")

        if resolution.units.values.contains(where: { !$0.category.allowsArithmetic }) {
            return convertAffine(body, to: targetTokens, units: resolution.units, allowsNoTarget: explicit && !asPercent).flatMap { amount, unit in
                guard let value = amount.render(unit: true) else { return nil }
                let (display, copyText) = Format.strings(value.digits, value.places, suffix: " " + unit.symbol)
                return Calculation(expression: expression, value: value.value, display: display, copyText: copyText, note: note)
            }
        }

        var target: UnitExpression?
        if let targetTokens {
            var parser = Parser(tokens: targetTokens, units: resolution.units, registry: registry)
            guard let unit = parser.unitExpression(), parser.isAtEnd else { return nil }
            target = unit
        }
        var parser = Parser(tokens: body, units: resolution.units, registry: registry)
        guard let result = parser.parse(), parser.isAtEnd,
              explicit || asPercent || parser.operations > 0 || target != nil,
              let base = result.value.render() else { return nil }
        let output: (String, String)?
        if asPercent {
            guard result.dimension.isNone else { return nil }
            output = Format.text(result.value * 100, suffix: "%")
        } else if target == nil && result.dimension.isNone {
            output = Format.strings(base.digits, base.places, suffix: "")
        } else {
            output = Format.result(result.value, result.dimension, target: target,
                                   usedUnits: parser.usedUnits, registry: registry)
        }
        guard let (display, copyText) = output else { return nil }
        return Calculation(expression: expression, value: base.value, display: display, copyText: copyText, note: note)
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
                                      allowsNoTarget: Bool) -> (Expression, UnitDef)? {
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
