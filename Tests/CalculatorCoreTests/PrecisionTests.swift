import Testing
@testable import CalculatorCore

struct PrecisionTests {
    @Test func smallDifferencesSurviveRounding() {
        #expect(Calculator.evaluate("1-cos(1e-200)")?.display == "5e-401")
        #expect(Calculator.evaluate("round(cos(1e-200)-0.5)")?.display == "0")
        #expect(Calculator.evaluate("round(-cos(pi/3))")?.display == "-1")
    }

    @Test func largeAnglesKeepTheirFractionalPart() {
        #expect(Calculator.evaluate("sin(1e3000+0.1)")?.display == "0.885626056667")
        #expect(Calculator.evaluate("sin(1e3000/3)")?.display == "0.657817550108")
    }
}
