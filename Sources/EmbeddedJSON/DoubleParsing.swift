// Correctly rounded Double parsing, integer arithmetic only.
//
// Fast path: Eisel-Lemire (Lemire, "Number Parsing at a Gigabyte per Second", 2021)
// with a 128-bit table of powers of 5 (Pow5Table.swift). If its result is not provably
// correct (ambiguous approximation or a mantissa truncated beyond 19 digits), the
// fallback is "simple decimal conversion" (Nigel Tao, Wuffs; also in Rust core::dec2flt)
// with a buffer of 768 decimal digits on the stack. The port follows Rust core::num::dec2flt.
//
// No heap. No floating-point arithmetic: the result is assembled from bits
// via Double(bitPattern:), so no soft-float is pulled in on MCUs without an FPU.

@usableFromInline
enum DoubleParser {
    static let mantissaExplicitBits = 52
    static let minimumExponent = -1023
    static let infinitePower = 0x7FF
    static let smallestPowerOfTen = -342
    static let largestPowerOfTen = 308
    static let minExponentRoundToEven = -4
    static let maxExponentRoundToEven = 23

    /// Binary representation with an unbiased mantissa and a biased exponent.
    /// `e < 0` means Eisel-Lemire could not produce a guaranteed result.
    struct BiasedFp: Equatable {
        var f: UInt64
        var e: Int
    }

    static func parse(_ s: Span<UInt8>) throws(JSONError) -> Double {
        // 1. Grammar exactly as in the scanner, offsets relative to the slice.
        let count = s.count
        guard count > 0 else { throw JSONError(.unexpectedEndOfInput, at: 0) }
        let first = s[0]
        guard first == Lexer.minus || Lexer.isDigit(first) else { throw JSONError(.unexpectedByte, at: 0) }
        let end = try Lexer.scanNumber(s, start: 0)
        guard end == count else { throw JSONError(.trailingData, at: end) }

        // 2. Layout: integer part, fraction, exponent. The lexeme is already valid.
        let negative = first == Lexer.minus
        let intStart = negative ? 1 : 0
        let intEnd = Lexer.skipDigits(s, from: intStart)
        var fracStart = intEnd
        var fracEnd = intEnd
        var i = intEnd
        if i < count && s[i] == Lexer.dot {
            fracStart = i &+ 1
            fracEnd = Lexer.skipDigits(s, from: fracStart)
            i = fracEnd
        }
        var explicitExponent = 0
        if i < count {                                   // e / E
            i &+= 1
            var expNegative = false
            if s[i] == Lexer.minus { expNegative = true; i &+= 1 } else if s[i] == Lexer.plus { i &+= 1 }
            while i < count {
                if explicitExponent < 0x10000 {          // beyond this the result is 0 or infinity anyway
                    explicitExponent = explicitExponent &* 10 &+ Int(s[i] &- Lexer.zero)
                }
                i &+= 1
            }
            if expNegative { explicitExponent = -explicitExponent }
        }

        // 3. Up to 19 significant digits in w; the rest sets the manyDigits flag.
        var w: UInt64 = 0
        var k = intStart
        while k < intEnd { w = w &* 10 &+ UInt64(s[k] &- Lexer.zero); k &+= 1 }
        k = fracStart
        while k < fracEnd { w = w &* 10 &+ UInt64(s[k] &- Lexer.zero); k &+= 1 }
        var exponent = explicitExponent &- (fracEnd &- fracStart)
        var digitCount = (intEnd &- intStart) &+ (fracEnd &- fracStart)

        var manyDigits = false
        if digitCount > 19 {
            // Leading zeros (in JSON only the "0" integer part and zeros at the start of the fraction) are not significant.
            k = intStart
            while k < intEnd && s[k] == Lexer.zero { digitCount &-= 1; k &+= 1 }
            if k == intEnd {
                k = fracStart
                while k < fracEnd && s[k] == Lexer.zero { digitCount &-= 1; k &+= 1 }
            }
            if digitCount > 19 {
                manyDigits = true
                let minNineteenDigit: UInt64 = 1_000_000_000_000_000_000
                w = 0
                k = intStart
                while w < minNineteenDigit && k < intEnd { w = w &* 10 &+ UInt64(s[k] &- Lexer.zero); k &+= 1 }
                if w >= minNineteenDigit {
                    exponent = (intEnd &- k) &+ explicitExponent
                } else {
                    k = fracStart
                    while w < minNineteenDigit && k < fracEnd { w = w &* 10 &+ UInt64(s[k] &- Lexer.zero); k &+= 1 }
                    exponent = (fracStart &- k) &+ explicitExponent
                }
            }
        }

        // 4. Eisel-Lemire; if ambiguous, the fallback path.
        var fp = computeFloat(q: exponent, w: w)
        if manyDigits && fp.e >= 0 && fp != computeFloat(q: exponent, w: w &+ 1) {
            fp.e = -1
        }
        if fp.e < 0 {
            fp = parseLongMantissa(s, from: intStart)
        }
        if fp.e >= infinitePower { throw JSONError(.numberOutOfRange, at: 0) }

        var bits = fp.f | UInt64(truncatingIfNeeded: fp.e) << UInt64(mantissaExplicitBits)
        if negative { bits |= 1 << 63 }
        return Double(bitPattern: bits)
    }

    // MARK: - Eisel–Lemire

    /// 64 x 64 -> 128 without the built-in 128-bit multiply (on 32-bit targets
    /// LLVM would turn it into `__multi3`, which libgcc lacks for ARM/RV32).
    @inline(__always)
    static func fullMultiplication(_ a: UInt64, _ b: UInt64) -> (high: UInt64, low: UInt64) {
        let aLo = a & 0xFFFF_FFFF, aHi = a >> 32
        let bLo = b & 0xFFFF_FFFF, bHi = b >> 32
        let ll = aLo &* bLo
        let lh = aLo &* bHi
        let hl = aHi &* bLo
        let hh = aHi &* bHi
        let mid = (ll >> 32) &+ (lh & 0xFFFF_FFFF) &+ (hl & 0xFFFF_FFFF)
        let low = (mid << 32) | (ll & 0xFFFF_FFFF)
        let high = hh &+ (lh >> 32) &+ (hl >> 32) &+ (mid >> 32)
        return (high, low)
    }

    /// The product w x 5^q with `precision` high bits of accuracy.
    static func computeProductApprox(q: Int, w: UInt64, precision: Int) -> (low: UInt64, high: UInt64) {
        let mask: UInt64 = precision < 64 ? UInt64.max >> UInt64(precision) : UInt64.max
        let index = (q &- smallestPowerOfTen) &* 2
        let hi5 = powersOfFive128[index]
        let lo5 = powersOfFive128[index &+ 1]
        var first = fullMultiplication(w, hi5)
        if first.high & mask == mask {
            // The low half of 5^q is needed: a carry may change the high bits.
            let second = fullMultiplication(w, lo5)
            first.low = first.low &+ second.high
            if second.high > first.low { first.high &+= 1 }
        }
        return (first.low, first.high)
    }

    /// floor(log2(5^q)) + q + 63, as in fast_float.
    @inline(__always)
    static func power(_ q: Int) -> Int {
        let q32 = Int32(truncatingIfNeeded: q)
        return Int((q32 &* (152_170 &+ 65_536)) >> 16) &+ 63
    }

    static func computeFloat(q: Int, w: UInt64) -> BiasedFp {
        let zero = BiasedFp(f: 0, e: 0)
        let inf = BiasedFp(f: 0, e: infinitePower)
        let fail = BiasedFp(f: 0, e: -1)

        if w == 0 || q < smallestPowerOfTen { return zero }
        if q > largestPowerOfTen { return inf }

        let lz = w.leadingZeroBitCount
        let wn = w << UInt64(lz)
        let (lo, hi) = computeProductApprox(q: q, w: wn, precision: mantissaExplicitBits &+ 3)
        if lo == UInt64.max {
            // The approximation may have underestimated the product by 1 in the last place.
            if !(q >= -27 && q <= 55) { return fail }
        }
        let upperBit = Int(hi >> 63)
        let shift = UInt64(upperBit &+ 64 &- mantissaExplicitBits &- 3)
        var mantissa = hi >> shift
        var power2 = power(q) &+ upperBit &- lz &- minimumExponent

        if power2 <= 0 {
            // Subnormal or zero.
            if -power2 &+ 1 >= 64 { return zero }
            mantissa >>= UInt64(-power2 &+ 1)
            mantissa &+= mantissa & 1
            mantissa >>= 1
            power2 = mantissa >= (UInt64(1) << UInt64(mantissaExplicitBits)) ? 1 : 0
            return BiasedFp(f: mantissa, e: power2)
        }

        // Exactly halfway between two Doubles: round to even.
        if lo <= 1 && q >= minExponentRoundToEven && q <= maxExponentRoundToEven
            && mantissa & 3 == 1 && (mantissa << shift) == hi {
            mantissa &= ~1
        }
        mantissa &+= mantissa & 1
        mantissa >>= 1
        if mantissa >= (UInt64(2) << UInt64(mantissaExplicitBits)) {
            mantissa = UInt64(1) << UInt64(mantissaExplicitBits)
            power2 &+= 1
        }
        mantissa &= ~(UInt64(1) << UInt64(mantissaExplicitBits))
        if power2 >= infinitePower { return inf }
        return BiasedFp(f: mantissa, e: power2)
    }

    // MARK: - Fallback: simple decimal conversion

    static func parseLongMantissa(_ s: Span<UInt8>, from start: Int) -> BiasedFp {
        let maxShift = 60
        @inline(__always) func getShift(_ n: Int) -> Int {
            // A shift such that 10^n fits into 2^shift with room to spare (as in Rust core).
            switch n {
            case 0: return 0
            case 1: return 3
            case 2: return 6
            case 3: return 9
            case 4: return 13
            case 5: return 16
            case 6: return 19
            case 7: return 23
            case 8: return 26
            case 9: return 29
            case 10: return 33
            case 11: return 36
            case 12: return 39
            case 13: return 43
            case 14: return 46
            case 15: return 49
            case 16: return 53
            case 17: return 56
            case 18: return 59
            default: return maxShift
            }
        }

        let zero = BiasedFp(f: 0, e: 0)
        let inf = BiasedFp(f: 0, e: infinitePower)

        var d = DecimalDigits()
        d.parse(s, from: start)          // in place: no second copy of 768 digits on the stack
        if d.numDigits == 0 || d.decimalPoint < -324 { return zero }
        if d.decimalPoint >= 310 { return inf }

        var exp2 = 0
        while d.decimalPoint > 0 {
            let shift = getShift(d.decimalPoint)
            d.rightShift(shift)
            if d.decimalPoint < -DecimalDigits.decimalPointRange { return zero }
            exp2 &+= shift
        }
        while d.decimalPoint <= 0 {
            let shift: Int
            if d.decimalPoint == 0 {
                let first = d.digits[0]
                if first >= 5 { break }
                shift = first < 2 ? 2 : 1
            } else {
                shift = getShift(-d.decimalPoint)
            }
            d.leftShift(shift)
            if d.decimalPoint > DecimalDigits.decimalPointRange { return inf }
            exp2 &-= shift
        }
        // The value is now in [1/2, 1); the binary format uses [1, 2).
        exp2 &-= 1
        while minimumExponent &+ 1 > exp2 {
            var n = (minimumExponent &+ 1) &- exp2
            if n > maxShift { n = maxShift }
            d.rightShift(n)
            exp2 &+= n
        }
        if exp2 &- minimumExponent >= infinitePower { return inf }

        d.leftShift(mantissaExplicitBits &+ 1)
        var mantissa = d.round()
        if mantissa >= (UInt64(1) << UInt64(mantissaExplicitBits &+ 1)) {
            // Rounding up carried over: shift back to the hidden bit.
            d.rightShift(1)
            exp2 &+= 1
            mantissa = d.round()
            if exp2 &- minimumExponent >= infinitePower { return inf }
        }
        var power2 = exp2 &- minimumExponent
        if mantissa < (UInt64(1) << UInt64(mantissaExplicitBits)) { power2 &-= 1 }
        mantissa &= (UInt64(1) << UInt64(mantissaExplicitBits)) &- 1
        return BiasedFp(f: mantissa, e: power2)
    }
}

/// Arbitrary-length decimal: up to 768 digits on the stack plus a truncation flag.
/// 768 digits are enough to distinguish halfway points between adjacent Doubles
/// (the longest such point has 767 significant digits).
struct DecimalDigits {
    static let maxDigits = 768
    static let maxDigitsWithoutOverflow = 19
    static let decimalPointRange = 2047

    var numDigits = 0
    var decimalPoint = 0
    var truncated = false
    var digits = InlineArray<768, UInt8>(repeating: 0)

    @inline(__always)
    mutating func tryAddDigit(_ digit: UInt8) {
        if numDigits < Self.maxDigits { digits[numDigits] = digit }
        numDigits &+= 1
    }

    init() {}

    /// Parses an already validated lexeme without the sign (`start` is the first digit).
    mutating func parse(_ s: Span<UInt8>, from start: Int) {
        let count = s.count
        var i = start
        while i < count && s[i] == Lexer.zero { i &+= 1 }
        while i < count && Lexer.isDigit(s[i]) { tryAddDigit(s[i] &- Lexer.zero); i &+= 1 }
        if i < count && s[i] == Lexer.dot {
            i &+= 1
            let first = i
            if numDigits == 0 {
                while i < count && s[i] == Lexer.zero { i &+= 1 }
            }
            while i < count && Lexer.isDigit(s[i]) { tryAddDigit(s[i] &- Lexer.zero); i &+= 1 }
            decimalPoint = first &- i
        }
        if numDigits != 0 {
            // Trailing zeros do not affect the value.
            var trailingZeros = 0
            var k = i
            while k > start {
                k &-= 1
                let c = s[k]
                if c == Lexer.zero { trailingZeros &+= 1 } else if c != Lexer.dot { break }
            }
            decimalPoint &+= trailingZeros
            numDigits &-= trailingZeros
            decimalPoint &+= numDigits
            if numDigits > Self.maxDigits {
                truncated = true
                numDigits = Self.maxDigits
            }
        }
        if i < count {                                   // e / E
            i &+= 1
            var negative = false
            if s[i] == Lexer.minus { negative = true; i &+= 1 } else if s[i] == Lexer.plus { i &+= 1 }
            var exp = 0
            while i < count {
                if exp < 0x10000 { exp = exp &* 10 &+ Int(s[i] &- Lexer.zero) }
                i &+= 1
            }
            decimalPoint &+= negative ? -exp : exp
        }
        var z = numDigits
        while z < Self.maxDigitsWithoutOverflow { digits[z] = 0; z &+= 1 }
    }

    mutating func trim() {
        while numDigits != 0 && digits[numDigits &- 1] == 0 { numDigits &-= 1 }
    }

    /// Integer part, rounded to nearest, ties to even.
    func round() -> UInt64 {
        if numDigits == 0 || decimalPoint < 0 { return 0 }
        if decimalPoint > 18 { return UInt64.max }
        let dp = decimalPoint
        var n: UInt64 = 0
        var i = 0
        while i < dp {
            n = n &* 10
            if i < numDigits { n &+= UInt64(digits[i]) }
            i &+= 1
        }
        var roundUp = false
        if dp < numDigits {
            roundUp = digits[dp] >= 5
            if digits[dp] == 5 && dp &+ 1 == numDigits {
                roundUp = truncated || (dp != 0 && digits[dp &- 1] & 1 != 0)
            }
        }
        if roundUp { n &+= 1 }
        return n
    }

    /// Multiplies by 2^shift, shift <= 60.
    mutating func leftShift(_ shift: Int) {
        if numDigits == 0 { return }
        let newDigits = numberOfDigitsDecimalLeftShift(shift)
        var readIndex = numDigits
        var writeIndex = numDigits &+ newDigits
        var n: UInt64 = 0
        let sh = UInt64(shift)
        while readIndex != 0 {
            readIndex &-= 1
            writeIndex &-= 1
            n &+= UInt64(digits[readIndex]) << sh
            let quotient = n / 10
            let remainder = n &- 10 &* quotient
            if writeIndex < Self.maxDigits {
                digits[writeIndex] = UInt8(truncatingIfNeeded: remainder)
            } else if remainder > 0 {
                truncated = true
            }
            n = quotient
        }
        while n > 0 {
            writeIndex &-= 1
            let quotient = n / 10
            let remainder = n &- 10 &* quotient
            if writeIndex < Self.maxDigits {
                digits[writeIndex] = UInt8(truncatingIfNeeded: remainder)
            } else if remainder > 0 {
                truncated = true
            }
            n = quotient
        }
        numDigits &+= newDigits
        if numDigits > Self.maxDigits { numDigits = Self.maxDigits }
        decimalPoint &+= newDigits
        trim()
    }

    /// Divides by 2^shift, shift <= 60.
    mutating func rightShift(_ shift: Int) {
        var readIndex = 0
        var writeIndex = 0
        var n: UInt64 = 0
        let sh = UInt64(shift)
        while n >> sh == 0 {
            if readIndex < numDigits {
                n = 10 &* n &+ UInt64(digits[readIndex])
                readIndex &+= 1
            } else if n == 0 {
                return
            } else {
                while n >> sh == 0 {
                    n = n &* 10
                    readIndex &+= 1
                }
                break
            }
        }
        decimalPoint &-= readIndex &- 1
        if decimalPoint < -Self.decimalPointRange {
            numDigits = 0
            decimalPoint = 0
            truncated = false
            return
        }
        let mask: UInt64 = (1 << sh) &- 1
        while readIndex < numDigits {
            let newDigit = UInt8(truncatingIfNeeded: n >> sh)
            n = 10 &* (n & mask) &+ UInt64(digits[readIndex])
            readIndex &+= 1
            digits[writeIndex] = newDigit
            writeIndex &+= 1
        }
        while n > 0 {
            let newDigit = UInt8(truncatingIfNeeded: n >> sh)
            n = 10 &* (n & mask)
            if writeIndex < Self.maxDigits {
                digits[writeIndex] = newDigit
                writeIndex &+= 1
            } else if newDigit > 0 {
                truncated = true
            }
        }
        numDigits = writeIndex
        trim()
    }

    /// Number of new digits when multiplying by 2^shift: N or N - 1 depending on whether
    /// the digits of the number are not less than the digits of 5^shift (lexicographically).
    func numberOfDigitsDecimalLeftShift(_ shift: Int) -> Int {
        let s = shift & 63
        let xa = Int(decimalLeftShiftTable[s])
        let xb = Int(decimalLeftShiftTable[s &+ 1])
        let numNewDigits = xa >> 11
        let pow5a = xa & 0x7FF
        let pow5b = xb & 0x7FF
        var i = 0
        while i < pow5b &- pow5a {
            if i >= numDigits { return numNewDigits &- 1 }
            let p5 = powersOfFiveDigits[pow5a &+ i]
            let digit = digits[i]
            if digit != p5 { return digit < p5 ? numNewDigits &- 1 : numNewDigits }
            i &+= 1
        }
        return numNewDigits
    }
}
