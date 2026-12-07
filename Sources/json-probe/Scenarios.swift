// API client scenarios. They compile on every target (host, WASI,
// wasm-none, armv6m, rv32) and run in json-probe.
import EmbeddedJSON

/// Two tokens in a row via `nextToken()`, then reading the bytes of the first one without copying.
/// For `{"name":"Ada"}`: `.objectStart`, then `.key(2..<6)` and `.string(9..<12)`.
public func scenarioTwoTokens(_ input: Span<UInt8>) throws(JSONError) -> Bool {
    var scanner = EmbeddedJSONScanner(input)
    guard try scanner.nextToken() == .objectStart else { return false }

    let first = try scanner.nextToken()    // .key(2..<6)
    let second = try scanner.nextToken()   // .string(9..<12)

    // Ranges are plain values; the next nextToken() does not change them.
    guard case .key(let keyRange) = first, case .string(let valueRange) = second else {
        return false
    }
    // Zero-copy read: a slice of the same buffer.
    let keyBytes: Span<UInt8> = scanner.input.extracting(keyRange)
    let valueBytes: Span<UInt8> = input.extracting(valueRange)   // the same via your own buffer
    return JSONBytes.keyEquals(keyBytes, "name") && valueBytes.count == 3
}

/// Picking one member and skipping the rest via `skipValue()`.
public func scenarioSkip(_ input: Span<UInt8>) throws(JSONError) -> Int64? {
    var scanner = EmbeddedJSONScanner(input)
    guard try scanner.nextToken() == .objectStart else { return nil }
    while let token = try scanner.nextToken() {
        switch token {
        case .key(let r) where JSONBytes.keyEquals(input.extracting(r), "id"):
            guard case .number(let n)? = try scanner.nextToken() else { return nil }
            return try JSONBytes.decodeInt64(input.extracting(n))
        case .key:
            try scanner.skipValue()           // a value of any nesting, no tokens
        default:
            return nil                        // .objectEnd
        }
    }
    return nil
}

/// Recursive parsing: counting tokens and maximum depth in the handler.
public func scenarioRecursive(_ input: Span<UInt8>) throws(JSONError) -> (tokens: Int, maxDepth: Int) {
    var tokens = 0
    var depth = 0
    var maxDepth = 0
    try EmbeddedJSONScanner.parseRecursively(input, maxDepth: 32) { (token: JSONToken) throws(JSONError) in
        tokens += 1
        switch token {
        case .objectStart, .arrayStart:
            depth += 1
            if depth > maxDepth { maxDepth = depth }
        case .objectEnd, .arrayEnd:
            depth -= 1
        default:
            break
        }
    }
    return (tokens, maxDepth)
}

/// Decoding a string into a caller-provided buffer.
public func scenarioDecode(_ raw: Span<UInt8>, into output: inout MutableSpan<UInt8>) throws(JSONError) -> Int {
    try JSONBytes.decodeString(raw, into: &output)
}
