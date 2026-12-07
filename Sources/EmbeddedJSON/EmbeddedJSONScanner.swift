/// Iterative pull scanner for a single JSON document.
///
/// - Input: a `Span<UInt8>` owned by the caller; the scanner does not copy it
///   and cannot outlive it (`~Escapable`, lifetime bound to `input`).
/// - Memory: fixed-size state (23 bytes on 32-bit targets, 35 on 64-bit), no heap.
/// - Limit: at most `maxDepth` (64) simultaneously open containers.
///   A root object/array has depth 1, a root scalar has depth 0.
///
/// Behavior after completion:
/// - once `nextToken()` has returned `nil`, every later call returns `nil` again;
/// - after an error, every later call to `nextToken()` and `skipValue()` throws the same
///   error (same `kind` and `offset`) without reading the input.
public struct EmbeddedJSONScanner: ~Escapable {
    /// Maximum number of simultaneously open containers.
    public static var maxDepth: Int { 64 }

    // Field order avoids alignment padding on 32-bit targets:
    // UInt64 (align 8) first, then Span (2 words), Int, byte-sized fields.

    /// Container type stack: bit `d - 1` is 1 if the container at depth `d` is an object.
    @usableFromInline var containerIsObject: UInt64
    /// The input buffer.
    @usableFromInline let bytes: Span<UInt8>
    /// Position of the next unread byte. In the `.failed` phase, the error offset.
    @usableFromInline var position: Int
    /// Number of open containers, 0...64.
    @usableFromInline var openContainers: UInt8
    /// State machine phase.
    @usableFromInline var phase: Phase
    /// Error kind in the `.failed` phase.
    @usableFromInline var failureKind: JSONError.Kind

    /// State machine phases. The current container type comes from `containerIsObject`.
    @usableFromInline enum Phase: UInt8 {
        /// A value is expected: start of document, after `:`, after `,` in an array.
        case value
        /// After `[`: a value or `]`.
        case arrayFirst
        /// After `{`: a key or `}`.
        case objectFirst
        /// After `,` in an object: a key is expected.
        case key
        /// `.key` was returned: `:` is expected. The only phase where `skipValue()` is allowed.
        case colon
        /// A value is complete: `,`, a closing bracket or (at depth 0) the end of the document.
        case afterValue
        /// The document is complete and validated: `nextToken()` returns `nil`.
        case done
        /// Error; `position` holds the offset, `failureKind` the kind.
        case failed
    }

    @_lifetime(copy input)
    @inlinable
    public init(_ input: Span<UInt8>) {
        self.containerIsObject = 0
        self.bytes = input
        self.position = 0
        self.openContainers = 0
        self.phase = .value
        self.failureKind = .unexpectedEndOfInput
    }

    /// The input buffer, for reading token bytes: `scanner.input.extracting(range)`.
    public var input: Span<UInt8> {
        @_lifetime(copy self)
        @inlinable get { bytes }
    }

    /// Current number of open containers.
    @inlinable public var depth: Int { Int(openContainers) }

    /// Offset of the next unread byte (after an error, the error offset).
    @inlinable public var offset: Int { position }

    /// Returns the next token, or `nil` once the root value is complete
    /// and only whitespace follows it.
    public mutating func nextToken() throws(JSONError) -> JSONToken? {
        switch phase {
        case .failed: throw JSONError(failureKind, at: position)
        case .done: return nil
        default: break
        }
        do {
            return try step()
        } catch {
            phase = .failed
            failureKind = error.kind
            position = error.offset
            throw error
        }
    }

    /// Skips the value of the current member. Call it right after `.key`.
    ///
    /// Checks the `:`, then reads and validates exactly one value with the same state
    /// machine and the same depth limit as `nextToken()`. Errors inside the value have
    /// the same kind and offset as with normal reading.
    /// Calling it in any other phase throws `.skipNotAfterKey` with offset `offset`
    /// and leaves the state unchanged (the error is not sticky).
    public mutating func skipValue() throws(JSONError) {
        switch phase {
        case .failed: throw JSONError(failureKind, at: position)
        case .colon: break
        default: throw JSONError(.skipNotAfterKey, at: position)
        }
        // The same state machine step, tokens are discarded. The first token starts the value:
        // a scalar keeps the depth, a bracket increases it, and the loop runs to the matching bracket.
        // `nil` is impossible here: a document cannot end inside an object.
        let startDepth = openContainers
        repeat {
            _ = try nextToken()
        } while openContainers != startDepth
    }

    // MARK: - State machine

    /// One token. Separators `,` and `:` produce no tokens, so the step loops until a token.
    /// Errors propagate; `nextToken()` switches the phase to `.failed`.
    @usableFromInline
    mutating func step() throws(JSONError) -> JSONToken? {
        let count = bytes.count
        while true {
            let i = Lexer.skipWhitespace(bytes, from: position)

            if phase == .afterValue && openContainers == 0 {
                // The root is complete: only the end of the buffer may follow.
                guard i == count else { throw JSONError(.trailingData, at: i) }
                position = i
                phase = .done
                return nil
            }
            guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
            let b = bytes[i]

            switch phase {
            case .value, .arrayFirst:
                switch b {
                case 0x7B:                                   // {
                    try push(isObject: true, at: i)
                    position = i &+ 1
                    phase = .objectFirst
                    return .objectStart
                case 0x5B:                                   // [
                    try push(isObject: false, at: i)
                    position = i &+ 1
                    phase = .arrayFirst
                    return .arrayStart
                case 0x5D where phase == .arrayFirst:        // ] right after [
                    return close(at: i)
                default:
                    let (token, end) = try Lexer.scanScalar(bytes, at: i)
                    position = end
                    phase = .afterValue
                    return token
                }

            case .objectFirst, .key:
                if b == Lexer.quote {
                    let close = try Lexer.scanString(bytes, contentStart: i &+ 1)
                    position = close &+ 1
                    phase = .colon
                    return .key(i &+ 1 ..< close)
                }
                if b == 0x7D && phase == .objectFirst {      // } right after {
                    return close(at: i)
                }
                throw JSONError(.unexpectedByte, at: i)

            case .colon:
                guard b == 0x3A else { throw JSONError(.unexpectedByte, at: i) }
                position = i &+ 1
                phase = .value

            case .afterValue:
                let inObject = topIsObject
                switch b {
                case 0x2C:                                   // ,
                    position = i &+ 1
                    phase = inObject ? .key : .value
                case 0x7D where inObject, 0x5D where !inObject:
                    return close(at: i)
                default:
                    throw JSONError(.unexpectedByte, at: i)
                }

            case .done, .failed:
                // Filtered out in nextToken() before step() is called.
                return nil
            }
        }
    }

    /// Type of the container on top of the stack. Call only when `openContainers > 0`.
    @inlinable
    var topIsObject: Bool {
        containerIsObject >> UInt64(openContainers &- 1) & 1 == 1
    }

    /// Opens a container; the 65th one throws `maxDepthExceeded` at the bracket offset.
    @inlinable
    mutating func push(isObject: Bool, at offset: Int) throws(JSONError) {
        guard openContainers < UInt8(Self.maxDepth) else {
            throw JSONError(.maxDepthExceeded, at: offset)
        }
        let bit: UInt64 = 1 << UInt64(openContainers)
        if isObject { containerIsObject |= bit } else { containerIsObject &= ~bit }
        openContainers &+= 1
    }

    /// Closes the top of the stack with the bracket at `offset` and returns the matching token.
    @inlinable
    mutating func close(at offset: Int) -> JSONToken {
        let wasObject = topIsObject
        openContainers &-= 1
        position = offset &+ 1
        phase = .afterValue
        return wasObject ? .objectEnd : .arrayEnd
    }
}
