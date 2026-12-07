/// Lexical layer shared by `EmbeddedJSONScanner` and `parseRecursively`.
/// All functions are pure: they take the buffer and a position and return a new position
/// or throw a `JSONError` with an absolute offset. No state, no heap.
/// Offset rules: see `JSONError`.
@usableFromInline
enum Lexer {
    // Grammar bytes.
    @usableFromInline static let quote: UInt8 = 0x22         // "
    @usableFromInline static let backslash: UInt8 = 0x5C     // backslash
    @usableFromInline static let minus: UInt8 = 0x2D         // -
    @usableFromInline static let plus: UInt8 = 0x2B          // +
    @usableFromInline static let dot: UInt8 = 0x2E           // .
    @usableFromInline static let zero: UInt8 = 0x30          // 0

    /// Skips RFC 8259 whitespace bytes (0x20, 0x09, 0x0A, 0x0D). Returns the first
    /// position holding a non-whitespace byte, or `input.count`.
    @inlinable
    static func skipWhitespace(_ input: Span<UInt8>, from start: Int) -> Int {
        var i = start
        while i < input.count {
            switch input[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i &+= 1
            default: return i
            }
        }
        return i
    }

    @inlinable
    static func isDigit(_ b: UInt8) -> Bool { b &- 0x30 < 10 }

    /// Value of a hex digit, or `nil`.
    @inlinable
    static func hexValue(_ b: UInt8) -> UInt32? {
        switch b {
        case 0x30...0x39: return UInt32(b &- 0x30)
        case 0x41...0x46: return UInt32(b &- 0x41 &+ 10)
        case 0x61...0x66: return UInt32(b &- 0x61 &+ 10)
        default: return nil
        }
    }

    // MARK: - Strings

    /// Scans a string starting at the byte after the opening `"`.
    /// Validates UTF-8, control bytes, escapes and surrogate pairs.
    /// Returns the position of the closing `"`.
    static func scanString(_ input: Span<UInt8>, contentStart: Int) throws(JSONError) -> Int {
        let count = input.count
        var i = contentStart
        while i < count {
            let b = input[i]
            if b == quote { return i }
            if b < 0x20 { throw JSONError(.controlCharacterInString, at: i) }
            if b == backslash {
                i = try scanEscape(input, at: i).end
            } else if b < 0x80 {
                i &+= 1
            } else {
                i = try scanUTF8(input, at: i)
            }
        }
        throw JSONError(.unexpectedEndOfInput, at: count)
    }

    /// Escape sequence starting at the `\` at position `start`.
    /// Returns the position after the sequence and the Unicode scalar it denotes
    /// (for a surrogate pair, the combined scalar). The string decoder uses the same code.
    @usableFromInline
    static func scanEscape(_ input: Span<UInt8>, at start: Int) throws(JSONError) -> (end: Int, scalar: UInt32) {
        let count = input.count
        let i = start &+ 1
        guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
        switch input[i] {
        case 0x22: return (i &+ 1, 0x22)                 // \"
        case 0x5C: return (i &+ 1, 0x5C)                 // backslash
        case 0x2F: return (i &+ 1, 0x2F)                 // \/
        case 0x62: return (i &+ 1, 0x08)                 // \b
        case 0x66: return (i &+ 1, 0x0C)                 // \f
        case 0x6E: return (i &+ 1, 0x0A)                 // \n
        case 0x72: return (i &+ 1, 0x0D)                 // \r
        case 0x74: return (i &+ 1, 0x09)                 // \t
        case 0x75:                                       // u + 4 hex
            let high = try hex4(input, at: i &+ 1)
            let afterHigh = i &+ 5
            if high & 0xFC00 == 0xDC00 {
                // Low surrogate without a high one.
                throw JSONError(.unpairedSurrogate, at: start)
            }
            if high & 0xFC00 != 0xD800 {
                return (afterHigh, high)
            }
            // High surrogate: a second escape with a low surrogate is required.
            guard afterHigh < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
            guard input[afterHigh] == backslash else { throw JSONError(.unpairedSurrogate, at: afterHigh) }
            let u = afterHigh &+ 1
            guard u < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
            guard input[u] == 0x75 else { throw JSONError(.unpairedSurrogate, at: u) }
            let low = try hex4(input, at: u &+ 1)
            guard low & 0xFC00 == 0xDC00 else { throw JSONError(.unpairedSurrogate, at: afterHigh) }
            let scalar = 0x10000 &+ ((high &- 0xD800) << 10) &+ (low &- 0xDC00)
            return (u &+ 5, scalar)
        default:
            throw JSONError(.invalidEscape, at: i)
        }
    }

    /// Four hex digits starting at `start`.
    @inlinable
    static func hex4(_ input: Span<UInt8>, at start: Int) throws(JSONError) -> UInt32 {
        var value: UInt32 = 0
        var i = start
        let end = start &+ 4
        while i < end {
            guard i < input.count else { throw JSONError(.unexpectedEndOfInput, at: input.count) }
            guard let d = hexValue(input[i]) else { throw JSONError(.invalidUnicodeEscape, at: i) }
            value = value << 4 | d
            i &+= 1
        }
        return value
    }

    /// Multi-byte UTF-8 sequence starting at a lead byte `>= 0x80`.
    /// Returns the position after it. Rejects overlong forms, surrogates and values > U+10FFFF.
    @usableFromInline
    static func scanUTF8(_ input: Span<UInt8>, at start: Int) throws(JSONError) -> Int {
        let lead = input[start]
        let length: Int
        // The valid range of the second byte depends on the lead byte (Unicode, table 3-7).
        var low: UInt8 = 0x80
        var high: UInt8 = 0xBF
        switch lead {
        case 0xC2...0xDF: length = 2
        case 0xE0: length = 3; low = 0xA0
        case 0xE1...0xEC, 0xEE...0xEF: length = 3
        case 0xED: length = 3; high = 0x9F
        case 0xF0: length = 4; low = 0x90
        case 0xF1...0xF3: length = 4
        case 0xF4: length = 4; high = 0x8F
        default: throw JSONError(.invalidUTF8, at: start)     // 80..C1, F5..FF
        }
        var i = start &+ 1
        let end = start &+ length
        while i < end {
            guard i < input.count else { throw JSONError(.unexpectedEndOfInput, at: input.count) }
            let b = input[i]
            guard b >= low && b <= high else { throw JSONError(.invalidUTF8, at: i) }
            low = 0x80
            high = 0xBF
            i &+= 1
        }
        return end
    }

    // MARK: - Numbers

    /// Scans a number by the RFC 8259 grammar, starting at `-` or a digit.
    /// Returns the position after the last byte of the lexeme.
    static func scanNumber(_ input: Span<UInt8>, start: Int) throws(JSONError) -> Int {
        let count = input.count
        var i = start
        if input[i] == minus { i &+= 1 }

        // Integer part: 0 | [1-9][0-9]*
        guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
        let first = input[i]
        if first == zero {
            i &+= 1
            if i < count && isDigit(input[i]) { throw JSONError(.invalidNumber, at: i) }
        } else if isDigit(first) {
            i = skipDigits(input, from: i &+ 1)
        } else {
            throw JSONError(.invalidNumber, at: i)
        }

        // Fraction: \.[0-9]+
        if i < count && input[i] == dot {
            i = try requireDigits(input, from: i &+ 1)
        }

        // Exponent: [eE][+-]?[0-9]+
        if i < count && (input[i] | 0x20) == 0x65 {
            i &+= 1
            if i < count && (input[i] == plus || input[i] == minus) { i &+= 1 }
            i = try requireDigits(input, from: i)
        }
        return i
    }

    @inlinable
    static func skipDigits(_ input: Span<UInt8>, from start: Int) -> Int {
        var i = start
        while i < input.count && isDigit(input[i]) { i &+= 1 }
        return i
    }

    /// At least one digit at `start`, then all following digits.
    @inlinable
    static func requireDigits(_ input: Span<UInt8>, from start: Int) throws(JSONError) -> Int {
        guard start < input.count else { throw JSONError(.unexpectedEndOfInput, at: input.count) }
        guard isDigit(input[start]) else { throw JSONError(.invalidNumber, at: start) }
        return skipDigits(input, from: start &+ 1)
    }

    // MARK: - Literals

    /// Checks `true`/`false`/`null` starting at the first byte.
    /// Returns the position after the literal.
    static func scanLiteral(
        _ input: Span<UInt8>, start: Int, expected: StaticString
    ) throws(JSONError) -> Int {
        let bytes = expected.utf8Start
        let length = expected.utf8CodeUnitCount
        var k = 1                                    // the first byte already matched when choosing the literal
        while k < length {
            let i = start &+ k
            guard i < input.count else { throw JSONError(.unexpectedEndOfInput, at: input.count) }
            guard input[i] == bytes[k] else { throw JSONError(.invalidLiteral, at: i) }
            k &+= 1
        }
        return start &+ length
    }

    // MARK: - Scalar value (shared by both APIs)

    /// Parses a scalar (string, number, literal) whose first byte is at `start`.
    /// Returns the token and the position after the value. Any other first byte, including
    /// brackets handled by the caller, gives `unexpectedByte`.
    @usableFromInline
    static func scanScalar(_ input: Span<UInt8>, at start: Int) throws(JSONError) -> (token: JSONToken, end: Int) {
        switch input[start] {
        case quote:
            let close = try scanString(input, contentStart: start &+ 1)
            return (.string(start &+ 1 ..< close), close &+ 1)
        case minus, 0x30...0x39:
            let end = try scanNumber(input, start: start)
            return (.number(start ..< end), end)
        case 0x74:   // t
            return (.bool(true), try scanLiteral(input, start: start, expected: "true"))
        case 0x66:   // f
            return (.bool(false), try scanLiteral(input, start: start, expected: "false"))
        case 0x6E:   // n
            return (.null, try scanLiteral(input, start: start, expected: "null"))
        default:
            throw JSONError(.unexpectedByte, at: start)
        }
    }
}
