/// A parsing or decoding error.
///
/// `offset` is a zero-based byte offset:
/// - for the scanner and `parseRecursively`, from the start of the input buffer;
/// - for `JSONBytes` functions, from the start of the slice passed to them.
///
/// General rule: `offset` points at the **first byte with which the document can no longer
/// be valid** ("first offending byte"). If no such byte occurs before the end of the
/// buffer, the kind is `.unexpectedEndOfInput` and `offset == input.count`.
/// Details are listed for each kind below.
public struct JSONError: Error, Equatable, Sendable {
    public enum Kind: UInt8, Equatable, Sendable {
        // --- syntax (scanner and parseRecursively) ---
        /// The buffer ended before the root value was complete. `offset == count`.
        case unexpectedEndOfInput
        /// The byte is not allowed at this point of the grammar: wrong start of a value,
        /// separator, mismatched bracket, leading UTF-8 BOM (`offset == 0`).
        case unexpectedByte
        /// A non-whitespace byte follows the complete root value.
        case trailingData
        /// Error inside `true` / `false` / `null`: offset of the first mismatching byte.
        case invalidLiteral
        /// RFC 8259 number grammar violation (`01`, `1.]`, `-x`, `1e+]`).
        case invalidNumber
        /// Unescaped byte `0x00...0x1F` inside a string.
        case controlCharacterInString
        /// Unknown escape (`\x`): offset of the byte after `\`.
        case invalidEscape
        /// Non-hex digit in `\uXXXX`: offset of that digit.
        case invalidUnicodeEscape
        /// Lone surrogate in `\uXXXX`: the offset points at the escape or byte that breaks the pair.
        case unpairedSurrogate
        /// Invalid UTF-8 sequence: offset of the first byte that cannot continue
        /// a valid sequence.
        case invalidUTF8
        /// Opening a container beyond the limit. `offset` is the offset of `{` or `[`.
        case maxDepthExceeded

        // --- API misuse ---
        /// `skipValue()` was not called right after a `.key` token. Scanner state is unchanged.
        case skipNotAfterKey

        // --- JSONBytes decoders ---
        /// The output `MutableSpan` is too small. `offset` is the offset in the input slice of the byte
        /// or escape sequence whose result did not fit.
        case outputTooSmall
        /// The number is syntactically valid but not representable in the target type.
        case numberOutOfRange
        /// An integer decoder got a number with a fraction or an exponent.
        case notAnInteger
    }

    public var kind: Kind
    public var offset: Int

    @inlinable
    public init(_ kind: Kind, at offset: Int) {
        self.kind = kind
        self.offset = offset
    }
}
