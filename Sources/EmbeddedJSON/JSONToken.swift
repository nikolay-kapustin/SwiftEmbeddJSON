/// A JSON token. Holds no pointers: only the kind and half-open byte ranges
/// relative to the start of the input buffer. A token can be kept indefinitely;
/// its bytes are read from the same buffer: `input.extracting(range)` (no copy).
public enum JSONToken: Equatable, Sendable {
    case objectStart
    case objectEnd
    case arrayStart
    case arrayEnd
    /// Object member name. Range excludes the quotes; escape sequences are as in the source.
    case key(Range<Int>)
    /// String value. Range excludes the quotes; escape sequences are as in the source.
    case string(Range<Int>)
    /// Number. The range covers the whole lexeme: sign, integer and fraction parts, exponent.
    case number(Range<Int>)
    case bool(Bool)
    case null
}
