/// Operations on lexeme bytes. All functions take a lexeme slice
/// (`input.extracting(range)` from a token) and do not use the heap.
/// Error offsets are relative to the start of the slice passed in.
public enum JSONBytes {
    /// Compares the raw key bytes with the UTF-8 bytes of a literal.
    ///
    /// Intended for keys without escape sequences: if `raw` contains `\`, the result
    /// is `false` even if the decoded value would equal the literal.
    @inlinable
    public static func keyEquals(_ raw: Span<UInt8>, _ literal: StaticString) -> Bool {
        literal.withUTF8Buffer { lit in
            guard lit.count == raw.count else { return false }
            var i = 0
            while i < lit.count {
                let b = raw[i]
                if b != lit[i] || b == UInt8(ascii: "\\") { return false }
                i &+= 1
            }
            return true
        }
    }

    // MARK: - Strings

    /// Length of the `decodeString` result in bytes. Fully validates `raw`
    /// with the same rules as `decodeString`, but writes nothing.
    public static func decodedStringCount(_ raw: Span<UInt8>) throws(JSONError) -> Int {
        var total = 0
        var i = 0
        while i < raw.count {
            let e = try element(raw, at: i)
            total &+= e.length
            i = e.end
        }
        return total
    }

    /// Decodes string contents (without quotes) to UTF-8, starting at `output[0]`.
    ///
    /// Validation is the same as the scanner's (shared `Lexer` code); offsets are from the start of `raw`.
    /// An unescaped `"` inside `raw` gives `.unexpectedByte`.
    /// Returns the number of bytes written. Elements are processed in order: if the next
    /// byte or escape does not fit, `.outputTooSmall` is thrown with its offset in `raw`,
    /// and errors in later bytes are not checked.
    /// On any error a prefix of `output` may have been overwritten; its contents are undefined.
    /// To avoid any partial write, call `decodedStringCount` first.
    public static func decodeString(
        _ raw: Span<UInt8>,
        into output: inout MutableSpan<UInt8>
    ) throws(JSONError) -> Int {
        var written = 0
        var i = 0
        while i < raw.count {
            let e = try element(raw, at: i)
            guard e.length <= output.count &- written else { throw JSONError(.outputTooSmall, at: i) }
            if e.scalar == copyRaw {
                // A valid UTF-8 sequence is copied as is.
                var k = i
                while k < e.end { output[written] = raw[k]; written &+= 1; k &+= 1 }
            } else {
                written = writeUTF8(e.scalar, length: e.length, into: &output, at: written)
            }
            i = e.end
        }
        return written
    }

    /// Marker meaning "copy the source bytes" instead of a scalar.
    @usableFromInline static let copyRaw: UInt32 = 0xFFFF_FFFF

    /// One string element: an ASCII byte, a multi-byte UTF-8 sequence or an escape.
    /// `length` is the length of the result in UTF-8.
    @inline(__always)
    static func element(_ raw: Span<UInt8>, at i: Int) throws(JSONError) -> (end: Int, scalar: UInt32, length: Int) {
        let b = raw[i]
        if b == Lexer.quote { throw JSONError(.unexpectedByte, at: i) }
        if b < 0x20 { throw JSONError(.controlCharacterInString, at: i) }
        if b == Lexer.backslash {
            let (end, scalar) = try Lexer.scanEscape(raw, at: i)
            return (end, scalar, utf8Length(scalar))
        }
        if b < 0x80 { return (i &+ 1, UInt32(b), 1) }
        let end = try Lexer.scanUTF8(raw, at: i)
        return (end, copyRaw, end &- i)
    }

    @inline(__always)
    static func utf8Length(_ scalar: UInt32) -> Int {
        scalar < 0x80 ? 1 : scalar < 0x800 ? 2 : scalar < 0x10000 ? 3 : 4
    }

    /// Writes a scalar as UTF-8. Space is already checked. Returns the new position.
    @inline(__always)
    static func writeUTF8(
        _ s: UInt32, length: Int, into out: inout MutableSpan<UInt8>, at start: Int
    ) -> Int {
        switch length {
        case 1:
            out[start] = UInt8(truncatingIfNeeded: s)
        case 2:
            out[start] = 0xC0 | UInt8(truncatingIfNeeded: s >> 6)
            out[start &+ 1] = 0x80 | UInt8(truncatingIfNeeded: s & 0x3F)
        case 3:
            out[start] = 0xE0 | UInt8(truncatingIfNeeded: s >> 12)
            out[start &+ 1] = 0x80 | UInt8(truncatingIfNeeded: s >> 6 & 0x3F)
            out[start &+ 2] = 0x80 | UInt8(truncatingIfNeeded: s & 0x3F)
        default:
            out[start] = 0xF0 | UInt8(truncatingIfNeeded: s >> 18)
            out[start &+ 1] = 0x80 | UInt8(truncatingIfNeeded: s >> 12 & 0x3F)
            out[start &+ 2] = 0x80 | UInt8(truncatingIfNeeded: s >> 6 & 0x3F)
            out[start &+ 3] = 0x80 | UInt8(truncatingIfNeeded: s & 0x3F)
        }
        return start &+ length
    }

    // MARK: - Integers

    /// JSON integer `-?(0|[1-9][0-9]*)` to `Int64`, including `Int64.min`. `-0` gives `0`.
    /// A fraction or exponent gives `.notAnInteger` at the `.`/`e`/`E`;
    /// out of range gives `.numberOutOfRange` at offset 0.
    public static func decodeInt64(_ lexeme: Span<UInt8>) throws(JSONError) -> Int64 {
        let (negative, magnitude) = try integerMagnitude(lexeme)
        if negative {
            guard magnitude <= UInt64(1) << 63 else { throw JSONError(.numberOutOfRange, at: 0) }
            return Int64(bitPattern: 0 &- magnitude)          // 2^63 becomes Int64.min without overflow
        }
        guard magnitude <= UInt64(Int64.max) else { throw JSONError(.numberOutOfRange, at: 0) }
        return Int64(magnitude)
    }

    /// JSON integer to `UInt64`. `-0` gives `0`; other negative values give `.numberOutOfRange`.
    public static func decodeUInt64(_ lexeme: Span<UInt8>) throws(JSONError) -> UInt64 {
        let (negative, magnitude) = try integerMagnitude(lexeme)
        guard !negative || magnitude == 0 else { throw JSONError(.numberOutOfRange, at: 0) }
        return magnitude
    }

    /// JSON integer to `Int`. The range depends on the platform:
    /// 64 bits on Linux aarch64 and x86_64, 32 bits on wasm32, armv6m and riscv32.
    public static func decodeInt(_ lexeme: Span<UInt8>) throws(JSONError) -> Int {
        let v = try decodeInt64(lexeme)
        guard let r = Int(exactly: v) else { throw JSONError(.numberOutOfRange, at: 0) }
        return r
    }

    /// Validates the integer grammar and returns the sign and magnitude. A magnitude above
    /// `UInt64.max` gives `.numberOutOfRange`. No 128-bit arithmetic and no division: on 32-bit
    /// targets this is only comparisons and `__aeabi_lmul`.
    static func integerMagnitude(_ lexeme: Span<UInt8>) throws(JSONError) -> (negative: Bool, magnitude: UInt64) {
        let count = lexeme.count
        guard count > 0 else { throw JSONError(.unexpectedEndOfInput, at: 0) }
        var i = 0
        let negative = lexeme[0] == Lexer.minus
        if negative { i = 1 }
        guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
        let first = lexeme[i]
        guard Lexer.isDigit(first) else {
            throw JSONError(negative ? .invalidNumber : .unexpectedByte, at: i)
        }
        let digitsStart = i
        if first == Lexer.zero {
            i &+= 1
            if i < count && Lexer.isDigit(lexeme[i]) { throw JSONError(.invalidNumber, at: i) }
        } else {
            i = Lexer.skipDigits(lexeme, from: i &+ 1)
        }
        if i < count {
            let b = lexeme[i]
            if b == Lexer.dot || b | 0x20 == 0x65 { throw JSONError(.notAnInteger, at: i) }
            throw JSONError(.trailingData, at: i)
        }

        // UInt64.max = 18446744073709551615: compare with max / 10 before multiplying.
        let limit: UInt64 = 1_844_674_407_370_955_161
        var magnitude: UInt64 = 0
        var k = digitsStart
        while k < i {
            let d = UInt64(lexeme[k] &- Lexer.zero)
            guard magnitude < limit || (magnitude == limit && d <= 5) else {
                throw JSONError(.numberOutOfRange, at: 0)
            }
            magnitude = magnitude &* 10 &+ d
            k &+= 1
        }
        return (negative, magnitude)
    }

    // MARK: - Double

    /// JSON number to `Double`, correctly rounded (to nearest, ties to even).
    /// Overflow gives `.numberOutOfRange` at 0,
    /// underflow gives ±0 without an error, subnormals are supported, the sign of `-0` is kept.
    /// Integer arithmetic only: no soft-float library is needed on MCUs without an FPU.
    public static func decodeDouble(_ lexeme: Span<UInt8>) throws(JSONError) -> Double {
        try DoubleParser.parse(lexeme)
    }
}
