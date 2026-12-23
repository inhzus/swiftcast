import Testing
@testable import CalculatorCore

struct CalculatorTests {
    private func display(_ input: String) -> String? {
        Calculator.evaluate(input)?.display
    }

    @Test func arithmeticPrecedenceAndAssociativity() {
        #expect(display("23*4") == "92")
        #expect(display("1 + 2 * 3") == "7")
        #expect(display("(1 + 2) * 3") == "9")
        #expect(display("10 / 4") == "2.5")
        #expect(display("2^3^2") == "512")
        #expect(display("-2^2") == "-4")
        #expect(display("2^-1") == "0.5")
        #expect(display("-(3 - 5)") == "2")
    }

    @Test func alternativeOperatorSymbols() {
        #expect(display("3 × 4") == "12")
        #expect(display("10 ÷ 4") == "2.5")
        #expect(display("2x3") == "6")
        #expect(display("2 x (1+1)") == "4")
        #expect(display("5 − 2") == "3")
    }

    @Test func percent() {
        #expect(display("200 * 15%") == "30")
        #expect(display("50%") == "0.5")
        #expect(display("200 + 10%") == "220")
        #expect(display("200 - 10%") == "180")
    }

    @Test func functionsAndConstants() {
        #expect(display("sqrt(16)") == "4")
        #expect(display("sin(pi/2)") == "1")
        #expect(display("sin(pi)") == "0")
        #expect(display("log(1000)") == "3")
        #expect(display("ln(e)") == "1")
        #expect(display("abs(-3) + round(2.6)") == "6")
        #expect(display("2 * π") == "6.28318530718")
        #expect(display("sqrt(2)") == "1.41421356237")
    }

    @Test func formatting() {
        let big = Calculator.evaluate("1234567 + 0.5")
        #expect(big?.display == "1,234,567.5")
        #expect(big?.copyText == "1234567.5")
        #expect(display("10^20 * 2") == "2e20")
        #expect(display("2^60") == "1.152921505e18")
        #expect(display("1/3 * 10^-12") == "3.333333333e-13")
    }

    @Test func nonMathIsNotHijacked() {
        for input in ["safari", "1password", "2048", "e", "pi", "(1+2", "1/0", "2,5+1", "10MB", "", "-5", "System Settings", "微信"] {
            #expect(Calculator.evaluate(input) == nil, "\(input)")
        }
    }

    @Test func equalsPrefix() {
        #expect(display("=1+1") == "2")
        #expect(display("= 2 * 3") == "6")
        #expect(display("=2048") == "2,048")
        #expect(display("=5 ft") == "5 ft")
        #expect(display("=pi") == "3.14159265359")
        #expect(Calculator.evaluate("=1+1")?.expression == "1+1")
        #expect(display("=30 °C") == "30 °C")
        #expect(display("=-40 F") == "-40 °F")
        #expect(display("30 C") == nil)
        #expect(display("=30 °C as %") == nil)
        for input in ["=", "= ", "=abc", "==1"] {
            #expect(Calculator.evaluate(input) == nil, "\(input)")
        }
    }

    @Test func smallValues() {
        #expect(display("=1 nm^2") == "1 nm²")
        #expect(display("1 nm^2 + 0 nm^2") == "1 nm²")
        #expect(display("1/10^16") == "1e-16")
        #expect(display("0.1 + 0.2 - 0.3") == "0")
        #expect(display("1000000000001 - 1000000000000") == "1")
        #expect(display("10^(-323)/2") == "5e-324")
        #expect(display("cos(pi/2)") == "0")
        #expect(display("0 * -1") == "0")
    }

    /// Arithmetic on typed numbers is exact, so there's no float noise to hide.
    @Test func exactArithmetic() {
        #expect(display("2000000000000001 - 2000000000000000") == "1")
        #expect(display("10^(-323) + 10^(-323)") == "2e-323")
        #expect(display("0.1 * 3") == "0.3")
        #expect(display("1.1 * 1.1") == "1.21")
        #expect(display("10^400") == "1e400")
        #expect(display("-10^400 / 3") == "-3.333333333e399")
        #expect(display("2^-1074 / 2") == "2.470328229e-324")
        #expect(display("(1/3) * 3") == "1")
        #expect(display("9^9^9") == nil)
        #expect(display("0^-1") == nil)
    }

    /// Functions and π give approximate values; only those are rounded to 0, and only within
    /// their own rounding error.
    @Test func approximateValues() {
        #expect(display("sin(10^(-16)) * 10^16") == "1")
        #expect(display("sin(10^(-16))") == "1e-16")
        #expect(display("sqrt(2)^2 - 2") == "0")
        #expect(display("tan(pi)") == "0")
        #expect(display("sin(0)") == "0")
        #expect(display("cos(0)") == "1")
        #expect(display("sqrt(9/4)") == "1.5")
        #expect(display("log(0.001)") == "-3")
        #expect(display("round(2.5) + round(-2.5)") == "0")
        #expect(display("sqrt(-1)") == nil)
        // π, e and functions carry their error bound, so nothing is
        // lost to Double rounding, and 0 is shown only when the bound covers it.
        #expect(display("1e16 + pi - 1e16") == "3.14159265359")
        #expect(display("1e16 + sin(1) - 1e16") == "0.841470984808")
        #expect(display("pi - pi") == "0")
        #expect(display("0 * pi") == "0")
        #expect(display("sin(pi) * 10^30") == "0")
        #expect(display("e^1000") == "1.970071114e434")
        #expect(display("e^-1000") == "5.075958898e-435")
        #expect(display("pi^100") == "5.187848314e49")
        #expect(display("1.5^20000") == "6.686226948e3521")
        #expect(display("1.5^100000") == nil)  // past 1e4932
        #expect(display("10^(1/3)") == "2.15443469003")
        // Angles are reduced by π/2 exactly, so large ones keep their precision.
        #expect(display("cos(1e16*pi)") == "1")
        #expect(display("sin(1e16*pi + pi/6)") == "0.5")
        #expect(display("sin(1e22)") == "-0.852200849767")
        // Roots and logs scale by powers of two first, so they work past Double's range.
        #expect(display("sqrt(2e-400)") == "1.414213562e-200")
        #expect(display("sqrt(2e400)") == "1.414213562e200")
        #expect(display("ln(1e400)") == "921.034037198")
        #expect(display("ln(1e-400)") == "-921.034037198")
        #expect(display("log(2e400)") == "400.301029996")
        // Functions are computed in big-integer fixed point, never in Double, so neither
        // range nor 53 bits limit them.
        #expect(display("1e400^0.5") == "1e200")
        #expect(display("1e-400^0.5") == "1e-200")
        #expect(display("(1e400)^(1/3)") == "2.15443469e133")
        #expect(display("2^-0.5") == "0.707106781187")
        #expect(display("e^0.5") == "1.6487212707")
        #expect(display("ln(1+1e-16)*1e16") == "1")
        #expect(display("ln(1+1e-300)*1e300") == "1")
        #expect(display("sin(1e-400)*1e400") == "1")
        #expect(display("cos(1e-400)") == "1")
        #expect(display("sin(1e300)") == "-0.98575042516")
        // Cancellation is caught by evaluating again with more bits.
        #expect(display("e^(1e-30) - 1") == "1e-30")
        // Undefined rather than a huge or wrong number.
        for input in ["1/sin(pi)", "tan(pi/2)", "1/(pi - pi)", "ln(-pi)", "(-8)^(1/3)", "log(0)"] {
            #expect(display(input) == nil, "\(input)")
        }
    }

    /// One rule per kind of edge, rather than one fix per query.
    @Test func edgeRules() {
        // round decides from the bound when it can, with more bits when it can't, and with
        // the most bits takes a value that close to a half to be the half.
        #expect(display("round(cos(pi/3))") == "1")
        #expect(display("round(-cos(pi/3))") == "-1")
        #expect(display("round(sqrt(2)^2)") == "2")
        #expect(display("round(0.1e400 * tan(2))") == "-2.185039863e399")  // bound wider than 1/2
        // x^y and sqrt share the rule for a base that might be 0.
        #expect(display("(pi-pi)^0.5") == "0")
        #expect(display("sqrt(pi-pi)") == "0")
        #expect(display("(pi-pi)^-1") == nil)
        // Exact roots stay exact.
        #expect(display("8^(1/3)") == "2")
        #expect(display("27^(2/3)") == "9")
        #expect(display("0.25^0.5") == "0.5")
        #expect(display("(8^(1/3))^30") == "1,073,741,824")
        // "0" only when it's 0 to at least ~30 places, not 0 ± 1e71: sin(pi) is pinned down
        // with more bits until it is.
        #expect(display("(1e300 - 3) * sin(pi)") == "0")
        #expect(display("tan(pi) / 1e-300") == "0")
        #expect(display("sin(pi) * 1e30") == "0")
        // Sums and rational multiples of π are exact, and so are sin, cos and tan of them
        // where the result is rational.
        #expect(display("pi + 1e-300 - pi") == "1e-300")
        #expect(display("1e600 * sin(pi)") == "0")
        #expect(display("10^600 * sin(pi)") == "0")
        #expect(display("sin(pi/6)") == "0.5")
        #expect(display("cos(-2*pi/3)") == "-0.5")
        #expect(display("tan(pi/2)") == nil)
        #expect(display("tan(3*pi/4)") == "-1")
        #expect(display("sin(1e16*pi)") == "0")
        #expect(display("2*pi - 6.28") == "0.00318530717959")
        // A value is taken to be 0 or a half only at a precision finer than anything typed:
        // 0.5 − 1e-300 is below a half.
        #expect(display("round(0.5 - 1e-300 + pi - pi)") == "0")
        #expect(display("round(0.5 + 1e-300 + pi - pi)") == "1")
        #expect(display("round(0.5 - 1e-300 + e - e)") == "0")
        #expect(display("e + 1e-500 - e") == "1e-500")
        #expect(display("1e600 * (e - e)") == "0")
        #expect(display("1e-4000 + e - e") == "1e-4000")
        #expect(display("round(0.5 - 1e-4000 + sqrt(2) - sqrt(2))") == "0")
        #expect(display("1e4900 * (1e-4900 + e - e)") == "1")
        // Past `Number.maxDecisionBits` (0 ± 1e4900 · 2^-16384 isn't tight), no result
        // rather than a guess.
        #expect(display("1e4900 * (e - e)") == nil)
        // Plain or scientific by the value as rounded, so results read the same typed back.
        #expect(display("e - 1e15") == "-1e15")
        #expect(display("=999999999999999.7") == "1e15")
        #expect(display("=0.00000000099999999999995") == "0.000000001")
    }

    /// Bounded work per query: it runs on every keystroke, on the main thread.
    @Test func workBudget() {
        #expect(display("sin(1e2000)") == "0.267836744214")
        #expect(display("sin(1e3000)") == "0.834839070326")
        #expect(display("sin(1e4000)") == "0.486928099873")
        #expect(display("sin(1e4900)") == "-0.602173793506")  // near the top of the range
        #expect(display("1.5^20000") == "6.686226948e3521")
        #expect(display("1.5^100000") == nil)  // past 1e4932
    }

    @Test func scientificNotationInput() {
        #expect(display("1e-10%") == "1e-12")
        #expect(display("2e3 + 1") == "2,001")
        #expect(display("1.5E-3 * 2") == "0.003")
        #expect(display("1e+2 * 3") == "300")
        // Scientific results can be typed back in and give the same thing.
        for input in ["2^60", "10^(-323)/2", "-10^400 / 3", "1/3 * 10^-12"] {
            let shown = display(input)
            #expect(shown != nil && display("=" + shown!) == shown, "\(input)")
        }
        #expect(display("10^-12 as %") == "1e-10%")
        #expect(display("1e-10% as %") == "1e-10%")
        // Input accepts anything an exact result can be, so huge results round-trip too.
        #expect(display("1e4000 as %") == "1e4002%")
        #expect(display("=1e4002%") == "1e4000")
        #expect(display("1e4900 as %") == "1e4902%")
        #expect(display("=1e4902%") == "1e4900")
        #expect(display("=1e30000") == nil)
        #expect(display("1e3000 * 1e3000") == nil)
        #expect(display("1e10") == nil)
        #expect(display("=1.5e-9223372036854775808") == nil)
        #expect(display("=1e9223372036854775807") == nil)
    }

    @Test func unitPowersAndRounding() {
        #expect(display("2 m^101 / 1 m^101") == "2")
        #expect(display("=1 nm^100") == "1 nm^100")
        // Unit exponents that would overflow are rejected instead of crashing.
        #expect(display("=((1 m^1000000)^1000000)^1000000") == nil)
        #expect(display("=(((1 m^1048576)^1048576)^1048576)^1048576") == nil)
        #expect(display("round(1.5 ft)") == "2 ft")
        #expect(display("round(1.5 GB)") == "2 GB")
        #expect(display("round(2.4 ft) in in") == "24 in")
        #expect(display("round(1.5 ft + 1 in)") == "2 ft")
        // round works in the unit its argument would be shown in.
        #expect(display("round(1.5 km / 1 h)") == "2 km/h")
        #expect(display("round(1.5 km / 1 h) in km/h") == "2 km/h")
        #expect(display("round(1 GB / 20 MB/s)") == "51 s")
        #expect(display("round(1500 MB)") == "1 GB")
    }

    @Test func asPercent() {
        #expect(display("0.35 as %") == "35%")
        #expect(display("1/8 in %") == "12.5%")
        #expect(display("2 to %") == "200%")
        #expect(display("50% as %") == "50%")
        #expect(display("1/3 as %") == "33.3333333333%")
        #expect(display("=0.35 as %") == "35%")
        #expect(display("12345 as %") == "1,234,500%")
        #expect(Calculator.evaluate("12345 as %")?.copyText == "1234500%")
        #expect(display("10^300 as %") == "1e302%")
        #expect(display("10^307 as %") == "1e309%")
        for input in ["as %", "in %", "1 GB as %", "30 C as %", "0.35 as"] {
            #expect(Calculator.evaluate(input) == nil, "\(input)")
        }
    }

    @Test func dataSizes() {
        #expect(display("10000 * 10MB") == "97.66 GB")
        #expect(display("1gb + 512mb") == "1.5 GB")
        #expect(display("2GB / 512MB") == "4")
        #expect(display("1GB + 10%") == "1.1 GB")
        #expect(display("1KiB * 2") == "2 KB")
        #expect(display("256B * 2") == "512 B")
        #expect(display("100 Mb in MB") == "12.5 MB")
        #expect(display("1 GB to Mb") == "8,192 Mb")
        #expect(display("1.5 GB in MB") == "1,536 MB")
        #expect(display("1.5 GB as MB") == "1,536 MB")
        #expect(display("1 KB in GB") == "0.000000954 GB")
        #expect(Calculator.evaluate("10000 * 10MB")?.copyText == "97.66 GB")
        #expect(Calculator.evaluate("1.5 GB in MB")?.copyText == "1536 MB")
    }

    @Test func invalidSizeMath() {
        for input in ["1GB + 1", "1GB * 1GB", "5 in MB", "2^1GB", "sqrt(4GB)", "10% in MB"] {
            #expect(Calculator.evaluate(input) == nil, "\(input)")
        }
    }
}
