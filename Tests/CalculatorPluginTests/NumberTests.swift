import BigInt
import Testing
@testable import CalculatorPlugin

struct NumberTests {
    @Test func parsesDecimalsExactly() {
        #expect(Rational(decimal: "12.5") == Rational(25, 2))
        #expect(Rational(decimal: ".5") == Rational(1, 2))
        #expect(Rational(decimal: "0.0254") == Rational(127, 5000))
        #expect(Rational(decimal: "1e-09") == Rational(1, 1_000_000_000))
        #expect(Rational(decimal: "1e+20") == Rational(BigInt(10).power(20)))
        for text in ["", ".", "1.2.3", "1e", "abc", "-1"] {
            #expect(Rational(decimal: text) == nil, "\(text)")
        }
    }

    @Test func literalsAreTheDecimalsAsWritten() {
        let tenth: Rational = 0.1, fifth: Rational = 0.2, sum: Rational = 0.3
        #expect(tenth + fifth == sum)
        let fahrenheit: Rational = 5.0 / 9
        #expect(fahrenheit == Rational(5, 9))
        let tiny: Rational = 1e-9
        #expect(tiny == Rational(1, 1_000_000_000))
    }

    @Test func reducesAndKeepsTheDenominatorPositive() {
        let r = Rational(6, -4)
        #expect(r.numerator == -3 && r.denominator == 2)
        #expect(Rational(0, 5) == 0)
    }

    @Test func convertsToTheNearestDouble() {
        #expect(Rational(1, 3).double == 1.0 / 3)
        #expect(Rational(decimal: "0.1")!.double == 0.1)
        #expect(Rational(-7, 2).double == -3.5)
        #expect(Rational(BigInt(10).power(400)).double == .infinity)
        #expect(Rational(1, BigInt(10).power(400)).double == 0)
        for value in [Double.leastNonzeroMagnitude, Double.leastNormalMagnitude, 5e-324 * 3,
                      Double.greatestFiniteMagnitude, 1e300, 123.456, -2.5e-310] {
            #expect(Rational(exactly: value).double == value, "\(value)")
        }
    }

    @Test func powersAreExactWithinTheCap() {
        guard case .exact(let r)? = Number.exact(2).raised(to: .exact(100)) else {
            Issue.record("2^100 should be exact")
            return
        }
        #expect(r == Rational(BigInt(1) << 100))
        #expect(Number.exact(Rational(1, 2)).raised(to: .exact(-3))?.double == 8)
        // Past the cap an exact power turns approximate, and past it in magnitude, undefined.
        guard case .approx? = Number.exact(Rational(3, 2)).raised(to: .exact(100_000)) else {
            Issue.record("1.5^100000 should be approximate")
            return
        }
        #expect(Number.exact(9).raised(to: .exact(1_000_000))?.isDefined == false)
    }

    @Test func approximateValuesCarryTheirError() {
        // π is known far beyond a Double, so adding and removing 1e16 loses nothing.
        let sum = Number.exact(Rational(BigInt(10).power(16))) + Number.pi - Number.exact(Rational(BigInt(10).power(16)))
        guard case .approx(let value, let error) = sum else {
            Issue.record("expected an approximate value")
            return
        }
        #expect(error < -200)
        #expect((value - Rational(decimal: "3.14159265358979323846")!).absolute < Rational(1, BigInt(10).power(20)))
        // sin(pi) in Double is 1.2e-16, but π's Double is off by about that much, so it's 0.
        #expect(Number.function("sin", .pi)?.isIndistinguishableFromZero == true)
        #expect(Number.function("sin", .exact(Rational(1, BigInt(10).power(16))))?.isIndistinguishableFromZero == false)
        // An exact 0 times anything is exactly 0.
        guard case .exact(let zero) = Number.exact(0) * .pi else {
            Issue.record("0 × pi should be exact")
            return
        }
        #expect(zero == 0)
    }
}
