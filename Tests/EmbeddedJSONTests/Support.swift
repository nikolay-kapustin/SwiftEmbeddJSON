import EmbeddedJSON

/// Backslash. Escape sequences in test data are built with it,
/// e.g. `"\(bs)n"`, so the source stays unambiguous.
let bs = "\u{5C}"

/// UTF-8 bytes of a string.
func b(_ s: String) -> [UInt8] { Array(s.utf8) }

/// Parse result: tokens before the error and the error itself (if any).
struct Outcome: Equatable, CustomStringConvertible {
    var tokens: [JSONToken] = []
    var error: JSONError?

    var description: String {
        "tokens: \(tokens), error: \(error.map { "\($0.kind)@\($0.offset)" } ?? "nil")"
    }
}

/// The iterative scanner until `nil` or an error.
func iterate(_ bytes: [UInt8]) -> Outcome {
    var out = Outcome()
    let span = bytes.span
    var scanner = EmbeddedJSONScanner(span)
    do throws(JSONError) {
        while let t = try scanner.nextToken() { out.tokens.append(t) }
    } catch {
        out.error = error
    }
    return out
}

/// Recursive parsing.
func recurse(_ bytes: [UInt8], maxDepth: UInt? = nil) -> Outcome {
    var out = Outcome()
    let span = bytes.span
    do throws(JSONError) {
        try EmbeddedJSONScanner.parseRecursively(span, maxDepth: maxDepth) { (t: JSONToken) throws(JSONError) in
            out.tokens.append(t)
        }
    } catch {
        out.error = error
    }
    return out
}

func iterate(_ s: String) -> Outcome { iterate(b(s)) }
func recurse(_ s: String, maxDepth: UInt? = nil) -> Outcome { recurse(b(s), maxDepth: maxDepth) }

/// Index of the token that completes the value starting at `tokens[start]`,
/// or `nil` if the value is not complete in this sequence.
func valueEnd(_ tokens: [JSONToken], from start: Int) -> Int? {
    guard start < tokens.count else { return nil }
    var depth = 0
    var i = start
    while i < tokens.count {
        switch tokens[i] {
        case .objectStart, .arrayStart: depth += 1
        case .objectEnd, .arrayEnd: depth -= 1
        default: break
        }
        if depth == 0 { return i }
        i += 1
    }
    return nil
}

/// Checks `skipValue()` against normal reading for every key of the document.
/// Returns a description of the first mismatch, or `nil`.
func skipMismatch(_ bytes: [UInt8]) -> String? {
    let normal = iterate(bytes)
    let span = bytes.span
    for (k, token) in normal.tokens.enumerated() {
        guard case .key = token else { continue }

        // Normal reading: go through the key and the whole value, remember the position.
        var reader = EmbeddedJSONScanner(span)
        var readError: JSONError?
        var expectedOffset = -1
        var expectedDepth = -1
        let end = valueEnd(normal.tokens, from: k + 1)
        do throws(JSONError) {
            for _ in 0...k { _ = try reader.nextToken() }
            if let end {
                for _ in (k + 1)...end { _ = try reader.nextToken() }
                expectedOffset = reader.offset
                expectedDepth = reader.depth
            } else {
                while try reader.nextToken() != nil {}
            }
        } catch {
            readError = error
        }

        // Skipping.
        var skipper = EmbeddedJSONScanner(span)
        var skipError: JSONError?
        do throws(JSONError) {
            for _ in 0...k { _ = try skipper.nextToken() }
            try skipper.skipValue()
        } catch {
            skipError = error
        }

        if let end {
            if skipError != nil { return "key #\(k): skip threw \(skipError!), read was fine" }
            if skipper.offset != expectedOffset || skipper.depth != expectedDepth {
                return "key #\(k): skip at \(skipper.offset)/\(skipper.depth), read at \(expectedOffset)/\(expectedDepth)"
            }
            // The tail after skipping matches the tail of normal reading.
            var tail = Outcome()
            do throws(JSONError) {
                while let t = try skipper.nextToken() { tail.tokens.append(t) }
            } catch {
                tail.error = error
            }
            let expectedTail = Outcome(tokens: Array(normal.tokens[(end + 1)...]), error: normal.error)
            if tail != expectedTail { return "key #\(k): tail \(tail) != \(expectedTail)" }
        } else {
            if skipError != readError {
                return "key #\(k): skip error \(String(describing: skipError)) != read error \(String(describing: readError))"
            }
        }
    }
    return nil
}

/// Deterministic generator (SplitMix64) for reproducible fuzz tests.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
