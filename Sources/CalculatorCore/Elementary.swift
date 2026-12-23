import BigInt
internal import CFlint

/// Square roots, exp, ln, sin and cos of exact fractions, and π, ln 2 and e, to any number of
/// bits, computed by FLINT's ball arithmetic (Arb): each result is a midpoint and a proven
/// radius. Nothing goes through `Double`, so there's no range limit and no 53-bit floor.
///
/// Each function returns its result as (value, error) with |true − value| ≤ 2^error, the value
/// a fraction over a power of two, and the error about 2^-`bits` relative to the result.
/// `Number` adds the error its input carries.
enum Elementary {
    typealias Result = (value: Rational, error: Int)

    /// Working precision beyond the bits asked for, so the result's radius stays below them.
    private static let guardBits = 32

    /// The number of bits in |n|: 0 for 0, 1 for ±1, 17 for 100,000.
    static func bitLength(_ n: Int) -> Int {
        Int.bitWidth - n.magnitude.leadingZeroBitCount
    }

    /// √x for x > 0.
    static func sqrt(_ x: Rational, bits: Int) -> Result {
        unary(x, bits: bits, arb_sqrt)!
    }

    /// e^x, or `nil` when it's beyond any value `Number` can hold.
    static func exp(_ x: Rational, bits: Int) -> Result? {
        guard x.absolute <= Rational(46_000) else { return nil }  // 2^±66,000
        return unary(x, bits: bits, arb_exp)
    }

    /// ln x for x > 0.
    static func ln(_ x: Rational, bits: Int) -> Result {
        // ln x near 1 is about x − 1, so ask for bits relative to that too, as Arb's
        // precision is relative to the result's working size.
        let distance = (x - 1).log2Floor.map { max(0, -$0) } ?? 0
        return unary(x, bits: bits + distance, arb_log)!
    }

    /// sin x and cos x. Arb reduces x by π itself, with as many more bits as x is large.
    static func sinCos(_ r: Rational, bits: Int) -> (sin: Result, cos: Result) {
        let prec = bits + guardBits
        let x = Ball(r, prec: prec), s = Ball(), c = Ball()
        arb_sin_cos(s.pointer, c.pointer, x.pointer, prec)
        return (s.result(bits: bits)!, c.result(bits: bits)!)
    }

    /// π to within 2^-`bits`.
    static func pi(bits: Int) -> Result { constant(bits: bits, arb_const_pi) }

    /// ln 2 to within 2^-`bits`.
    static func ln2(bits: Int) -> Result { constant(bits: bits, arb_const_log2) }

    /// e to within 2^-`bits`.
    static func e(bits: Int) -> Result { constant(bits: bits, arb_const_e) }

    private static func unary(_ x: Rational, bits: Int,
                              _ f: (UnsafeMutablePointer<arb_struct>, UnsafePointer<arb_struct>, Int) -> Void) -> Result? {
        let prec = bits + guardBits
        let input = Ball(x, prec: prec), output = Ball()
        f(output.pointer, input.pointer, prec)
        return output.result(bits: bits)
    }

    private static func constant(bits: Int, _ f: (UnsafeMutablePointer<arb_struct>, Int) -> Void) -> Result {
        // The constants are below 4, so `bits` + 2 of relative precision is 2^-bits absolute.
        let output = Ball()
        f(output.pointer, bits + guardBits)
        return output.result(bits: bits)!
    }
}

/// An Arb ball, freed with the object.
private final class Ball {
    let pointer: UnsafeMutablePointer<arb_struct>

    init() {
        pointer = .allocate(capacity: 1)
        arb_init(pointer)
    }

    /// `r`, rounded to `prec` bits unless it's over a power of two (then exact).
    convenience init(_ r: Rational, prec: Int) {
        self.init()
        let numerator = FlintInteger(r.numerator)
        if let k = Rational.exponentOfTwo(r.denominator.magnitude) {
            arb_set_fmpz(pointer, numerator.pointer)
            arb_mul_2exp_si(pointer, pointer, -k)
        } else {
            let denominator = FlintInteger(r.denominator)
            arb_set_fmpz(pointer, numerator.pointer)
            arb_div_fmpz(pointer, pointer, denominator.pointer, prec)
        }
    }

    deinit {
        arb_clear(pointer)
        pointer.deallocate()
    }

    /// (midpoint, error) with the midpoint rounded to a multiple of about 2^-(bits + 8)
    /// relative to it (so later exact arithmetic on it stays small); `nil` if not finite.
    func result(bits: Int) -> Elementary.Result? {
        guard arb_is_finite(pointer) != 0 else { return nil }
        let mantissa = FlintInteger(), exponent = FlintInteger()
        withUnsafeMutablePointer(to: &pointer.pointee.mid) { arf_get_fmpz_2exp(mantissa.pointer, exponent.pointer, $0) }
        guard fmpz_fits_si(exponent.pointer) != 0 else { return nil }
        let value = Rational(mantissa.bigInt) * .powerOfTwo(fmpz_get_si(exponent.pointer))
        let radius = FlintFloat()
        withUnsafeMutablePointer(to: &pointer.pointee.rad) { arf_set_mag(radius.pointer, $0) }
        // An exact result (radius 0) gets an error far below anything asked for.
        let error = arf_is_zero(radius.pointer) != 0
            ? (value.log2Floor ?? 0) - bits - 64
            : arf_abs_bound_lt_2exp_si(radius.pointer)
        guard let top = value.log2Ceiling else { return (value, error) }
        // Round the midpoint to a dyadic with no more bits than needed, adding to the error.
        let step = min(error, top - bits) - 8
        let rounded = value.rounded(toMultipleOfPowerOfTwo: step)
        return (rounded, max(error, step) + 1)
    }
}

/// A FLINT integer, freed with the object.
private final class FlintInteger {
    let pointer: UnsafeMutablePointer<fmpz>

    init() {
        pointer = .allocate(capacity: 1)
        fmpz_init(pointer)
    }

    convenience init(_ n: BigInt) {
        self.init()
        let words = Array(n.magnitude.words)
        words.withUnsafeBufferPointer { fmpz_set_ui_array(pointer, $0.baseAddress, words.count) }
        if n.sign == .minus { fmpz_neg(pointer, pointer) }
    }

    deinit {
        fmpz_clear(pointer)
        pointer.deallocate()
    }

    var bigInt: BigInt {
        let sign = fmpz_sgn(pointer)
        guard sign != 0 else { return 0 }
        let magnitude = FlintInteger()
        fmpz_abs(magnitude.pointer, pointer)
        let count = max(1, fmpz_size(magnitude.pointer))
        var words = [UInt](repeating: 0, count: count)
        words.withUnsafeMutableBufferPointer { fmpz_get_ui_array($0.baseAddress, count, magnitude.pointer) }
        let value = BigInt(sign: .plus, magnitude: BigUInt(words: words))
        return sign < 0 ? -value : value
    }
}

/// A FLINT floating-point number, freed with the object.
private final class FlintFloat {
    let pointer: UnsafeMutablePointer<arf_struct>

    init() {
        pointer = .allocate(capacity: 1)
        arf_init(pointer)
    }

    deinit {
        arf_clear(pointer)
        pointer.deallocate()
    }
}
