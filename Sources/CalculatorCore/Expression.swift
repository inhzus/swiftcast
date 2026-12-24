import CFlint

/// Only trusted tokens from Parser reach Calcium. Never forward the raw query.
/// Parenthesize each operation to preserve SwiftCast precedence (including percentages).
struct Expression: Sendable, Equatable, ExpressibleByIntegerLiteral {
    private let text: String
    private init(_ text: String) { self.text = text.utf8.count <= 32768 ? text : "(1/0)" }
    init(integerLiteral value: Int) { text = String(value) }
    init(_ numerator: String, _ denominator: String) { text = "(\(numerator)/\(denominator))" }
    init?(decimal: String) {
        let parts = decimal.lowercased().split(separator: "e")
        guard let mantissa = parts.first, mantissa.filter({ $0 == "." }).count <= 1,
              let exponent = Int(parts.count == 2 ? parts[1] : "0"), exponent.magnitude <= 4932 else { return nil }
        let digits = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        let scale = exponent - (digits.count == 2 ? digits[1].count : 0)
        let integer = digits.joined()
        guard !integer.isEmpty, integer.count + abs(scale) <= 10000 else { return nil }
        // A single division lets Arb represent dyadic decimals such as 1.5 exactly.
        if scale < 0 {
            text = "(\(integer)/10^\(-scale))"
        } else {
            text = scale == 0 ? integer : "(\(integer)*10^\(scale))"
        }
    }

    static let pi = Expression("pi")
    static let e = Expression("exp(1)")
    static prefix func - (x: Self) -> Self { Self("(-\(x.text))") }
    static func + (a: Self, b: Self) -> Self { Self("(\(a.text)+\(b.text))") }
    static func - (a: Self, b: Self) -> Self { Self("(\(a.text)-\(b.text))") }
    static func * (a: Self, b: Self) -> Self { Self("(\(a.text)*\(b.text))") }
    static func / (a: Self, b: Self) -> Self { Self("(\(a.text)/\(b.text))") }

    func raised(to y: Self) -> Self? {
        guard let exponent = y.render(), abs(exponent.value) <= 65536 else { return nil }
        return Self("(\(text)^(\(y.text)))")
    }

    static func function(_ name: String, _ x: Self) -> Self? {
        switch name {
        case "abs", "sin", "cos", "tan", "sqrt": return Self("\(name)(\(x.text))")
        case "ln": return Self("log(\(x.text))")
        case "log": return Self("(log(\(x.text))/log(10))")
        case "round": return Self("(sgn(\(x.text))*floor(abs(\(x.text))+1/2))")
        default: return nil
        }
    }

    var integer: Int? {
        if let n = Int(text) { return n }
        guard let v = sc_eval(text) else { return nil }
        defer { sc_free(v) }
        var n = 0
        return sc_integer(v, &n) == 1 ? n : nil
    }

    func magnitudeIsAtLeast(_ bound: Self) -> Bool {
        (Self("sgn(abs(\(text))-\(bound.text))").integer ?? -1) >= 0
    }

    func render(unit: Bool = false) -> (digits: String, places: Int, value: Double)? {
        var buf = [CChar](repeating: 0, count: 5000)
        var places = 0, value = 0.0
        guard sc_digits(text, unit ? 1 : 0, &buf, &places, &value) == 1 else { return nil }
        return (buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }, places, value)
    }
}
