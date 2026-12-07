extension EmbeddedJSONScanner {
    /// Recursive parsing of a whole document with synchronous token delivery.
    ///
    /// - `maxDepth == nil` (default): no programmatic limit. Depth is limited only by
    ///   the call stack; overflowing it **crashes the process** (Linux: SIGSEGV,
    ///   MCU: HardFault or memory corruption, wasm: trap). For input of unknown depth,
    ///   use `EmbeddedJSONScanner` or an explicit `maxDepth` chosen for the stack
    ///   of the target environment (see "Memory and stack usage" in README.md).
    /// - `maxDepth == n`: before entering a container at depth `n + 1`,
    ///   `.maxDepthExceeded` is thrown at its opening bracket. `0` allows only scalars.
    ///
    /// One nesting level is one `parseContainer` frame. No heap is used.
    /// Measured usage (release, Swift 6.4.3): 144 B/level on
    /// aarch64 Linux, 48 B on wasm32, 80 B on armv6m, 64 B on rv32imac. The default stack
    /// is 2 KiB in Pico SDK and 3.5 KiB for the ESP-IDF main task: only a few dozen levels.
    /// Token order, ranges, error kinds and offsets match `nextToken()`.
    /// The handler may receive tokens of a valid prefix before an error.
    /// An error thrown by the handler stops parsing and is rethrown unchanged.
    public static func parseRecursively(
        _ input: Span<UInt8>,
        maxDepth: UInt? = nil,
        onToken: (JSONToken) throws(JSONError) -> Void
    ) throws(JSONError) {
        let remaining = maxDepth ?? UInt.max          // how many more containers may be opened
        let count = input.count
        let start = Lexer.skipWhitespace(input, from: 0)
        guard start < count else { throw JSONError(.unexpectedEndOfInput, at: count) }

        let end = try parseValue(input, at: start, remaining: remaining, onToken: onToken)

        let tail = Lexer.skipWhitespace(input, from: end)
        guard tail == count else { throw JSONError(.trailingData, at: tail) }
    }

    /// A value whose first (non-whitespace) byte is at `start`.
    /// `remaining` is how many more containers may be opened (`maxDepth` minus open ones;
    /// without a limit `UInt.max`, which the stack runs out long before).
    /// Returns the position after the value.
    @inline(__always)
    static func parseValue(
        _ input: Span<UInt8>, at start: Int, remaining: UInt,
        onToken: (JSONToken) throws(JSONError) -> Void
    ) throws(JSONError) -> Int {
        let b = input[start]
        if b == 0x7B || b == 0x5B {                          // { or [
            guard remaining > 0 else { throw JSONError(.maxDepthExceeded, at: start) }
            let isObject = b == 0x7B
            try onToken(isObject ? .objectStart : .arrayStart)
            return try parseContainer(
                input, contentStart: start &+ 1, isObject: isObject,
                remaining: remaining &- 1, onToken: onToken)
        }
        return try parseScalar(input, at: start, onToken: onToken)
    }

    /// A scalar and its token. Not inlined: the lexer's temporaries live only for the duration
    /// of this call, not in the frame of every `parseContainer` level.
    @inline(never)
    static func parseScalar(
        _ input: Span<UInt8>, at start: Int,
        onToken: (JSONToken) throws(JSONError) -> Void
    ) throws(JSONError) -> Int {
        let (token, end) = try Lexer.scanScalar(input, at: start)
        try onToken(token)
        return end
    }

    /// An object key and its token; returns the position after the closing quote.
    /// Not inlined for the same reason as `parseScalar`.
    @inline(never)
    static func parseKey(
        _ input: Span<UInt8>, at start: Int,
        onToken: (JSONToken) throws(JSONError) -> Void
    ) throws(JSONError) -> Int {
        let close = try Lexer.scanString(input, contentStart: start &+ 1)
        try onToken(.key(start &+ 1 ..< close))
        return close &+ 1
    }

    /// Contents of an object or array after the opening bracket, including the closing one.
    /// Byte decisions are made in the same order as in table 4.2 of the iterative
    /// state machine, so error kinds and offsets match. Returns the position after `}`/`]`.
    @inline(never)
    static func parseContainer(
        _ input: Span<UInt8>, contentStart: Int, isObject: Bool, remaining: UInt,
        onToken: (JSONToken) throws(JSONError) -> Void
    ) throws(JSONError) -> Int {
        let count = input.count
        let closing: UInt8 = isObject ? 0x7D : 0x5D
        let endToken: JSONToken = isObject ? .objectEnd : .arrayEnd

        // Phase objectFirst / arrayFirst: an immediate closing bracket means an empty container.
        var i = Lexer.skipWhitespace(input, from: contentStart)
        guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
        if input[i] == closing {
            try onToken(endToken)
            return i &+ 1
        }

        while true {
            // i is the first non-whitespace byte of the element, i < count.
            if isObject {
                // Phase key: the key.
                guard input[i] == Lexer.quote else { throw JSONError(.unexpectedByte, at: i) }
                let afterKey = try parseKey(input, at: i, onToken: onToken)

                // Phase colon.
                i = Lexer.skipWhitespace(input, from: afterKey)
                guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
                guard input[i] == 0x3A else { throw JSONError(.unexpectedByte, at: i) }

                // Phase value.
                i = Lexer.skipWhitespace(input, from: i &+ 1)
                guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
            }
            i = try parseValue(input, at: i, remaining: remaining, onToken: onToken)

            // Phase afterValue.
            i = Lexer.skipWhitespace(input, from: i)
            guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
            let b = input[i]
            if b == closing {
                try onToken(endToken)
                return i &+ 1
            }
            guard b == 0x2C else { throw JSONError(.unexpectedByte, at: i) }

            // After `,`: phase key (object) or value (array).
            i = Lexer.skipWhitespace(input, from: i &+ 1)
            guard i < count else { throw JSONError(.unexpectedEndOfInput, at: count) }
        }
    }
}
