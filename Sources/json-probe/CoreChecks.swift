// Core checks on every target: both APIs on one corpus, skipValue, the 64 limit.
// Token streams are compared via a hash, without arrays or heap.
import EmbeddedJSON

/// FNV-1a over the token kind and range bounds.
struct Digest: Equatable {
    var hash: UInt32 = 2_166_136_261
    var count = 0

    mutating func mix(_ v: Int) {
        var x = UInt32(truncatingIfNeeded: v)
        for _ in 0..<4 {
            hash = (hash ^ (x & 0xFF)) &* 16_777_619
            x >>= 8
        }
    }

    mutating func add(_ t: JSONToken) {
        count += 1
        switch t {
        case .objectStart: mix(1)
        case .objectEnd: mix(2)
        case .arrayStart: mix(3)
        case .arrayEnd: mix(4)
        case .key(let r): mix(5); mix(r.lowerBound); mix(r.upperBound)
        case .string(let r): mix(6); mix(r.lowerBound); mix(r.upperBound)
        case .number(let r): mix(7); mix(r.lowerBound); mix(r.upperBound)
        case .bool(let v): mix(v ? 8 : 9)
        case .null: mix(10)
        }
    }
}

struct Run: Equatable {
    var digest = Digest()
    var error: JSONError?
}

func runIterative(_ input: Span<UInt8>) -> Run {
    var run = Run()
    var scanner = EmbeddedJSONScanner(input)
    do throws(JSONError) {
        while let t = try scanner.nextToken() { run.digest.add(t) }
    } catch {
        run.error = error
    }
    return run
}

func runRecursive(_ input: Span<UInt8>, maxDepth: UInt?) -> Run {
    var run = Run()
    do throws(JSONError) {
        try EmbeddedJSONScanner.parseRecursively(input, maxDepth: maxDepth) { (t: JSONToken) throws(JSONError) in
            run.digest.add(t)
        }
    } catch {
        run.error = error
    }
    return run
}

/// One document: both APIs agree, token count and error are as expected.
func checkDoc(_ input: Span<UInt8>, tokens: Int, _ kind: JSONError.Kind?, _ offset: Int) -> Bool {
    let it = runIterative(input)
    let rec = runRecursive(input, maxDepth: 64)
    let expectedError: JSONError? = kind.map { JSONError($0, at: offset) }
    return it == rec && it.digest.count == tokens && it.error == expectedError
}

func checkDoc(_ doc: StaticString, tokens: Int, _ kind: JSONError.Kind? = nil, _ offset: Int = 0) -> Bool {
    doc.withUTF8Buffer { checkDoc(Span(_unsafeElements: $0), tokens: tokens, kind, offset) }
}

/// Walks a document, skipping the values of all top-level keys. Returns the key count.
func skipAllTopLevel(_ input: Span<UInt8>) throws(JSONError) -> Int {
    var scanner = EmbeddedJSONScanner(input)
    guard try scanner.nextToken() == .objectStart else { return -1 }
    var keys = 0
    while let t = try scanner.nextToken() {
        guard case .key = t else { break }
        keys += 1
        try scanner.skipValue()
    }
    while try scanner.nextToken() != nil {}
    return keys
}

func checkCore() -> Bool {
    var ok = true
    func expect(_ cond: Bool, _ label: StaticString) {
        if !cond { put("  FAIL: "); put(label); _ = putchar(10); ok = false }
    }

    // Corpus: valid and invalid documents with exact error offsets.
    expect(checkDoc("{\"a\":[1,-2.5e3,true,false,null,\"s\"],\"b\":{}}", tokens: 14), "valid mixed")
    expect(checkDoc(" 42 ", tokens: 1), "root scalar")
    expect(checkDoc("\"\u{5C}uD83D\u{5C}uDE00 \u{20AC}\"", tokens: 1), "surrogate pair")
    expect(checkDoc("[1,]", tokens: 2, .unexpectedByte, 3), "[1,]")
    expect(checkDoc("{\"a\":1,}", tokens: 3, .unexpectedByte, 7), "trailing comma")
    expect(checkDoc("1 2", tokens: 1, .trailingData, 2), "trailing data")
    expect(checkDoc("[01]", tokens: 1, .invalidNumber, 2), "leading zero")
    expect(checkDoc("[1e+]", tokens: 1, .invalidNumber, 4), "bad exponent")
    expect(checkDoc("\"\u{5C}uD800x\"", tokens: 0, .unpairedSurrogate, 7), "lone surrogate")
    expect(checkDoc("nulL", tokens: 0, .invalidLiteral, 3), "literal")
    expect(checkDoc("{\"a\":[", tokens: 3, .unexpectedEndOfInput, 6), "truncated")

    // The 64 limit: 64 nested arrays are OK, 65 give maxDepthExceeded at the 65th bracket.
    var deep = InlineArray<130, UInt8>(repeating: 0x5D)          // ]
    for i in 0..<65 { deep[i] = 0x5B }                            // [
    let span65 = deep.span
    expect(checkDoc(span65, tokens: 64, .maxDepthExceeded, 64), "depth 65")
    expect(runRecursive(span65, maxDepth: nil).error == nil, "recursive depth 65 without limit")
    let span64 = deep.span.extracting(1..<129)
    expect(checkDoc(span64, tokens: 128, nil, 0), "depth 64")

    // Client scenarios from Scenarios.swift.
    let twoTokens: StaticString = "{\"name\":\"Ada\"}"
    let twoOK = twoTokens.withUTF8Buffer { buf -> Bool in
        do throws(JSONError) { return try scenarioTwoTokens(Span(_unsafeElements: buf)) } catch { return false }
    }
    expect(twoOK, "scenarioTwoTokens")

    let recDoc: StaticString = "[{\"a\":[1,{}]},[]]"
    let recOK = recDoc.withUTF8Buffer { buf -> Bool in
        do throws(JSONError) {
            let r = try scenarioRecursive(Span(_unsafeElements: buf))
            return r.tokens == 12 && r.maxDepth == 4
        } catch { return false }
    }
    expect(recOK, "scenarioRecursive")

    let skipDoc: StaticString = "{\"x\":{\"y\":[1,[2,{\"z\":null}]]},\"id\":7,\"t\":\"s\"}"
    let skipOK = skipDoc.withUTF8Buffer { buf -> Bool in
        do throws(JSONError) { return try skipAllTopLevel(Span(_unsafeElements: buf)) == 3 } catch { return false }
    }
    expect(skipOK, "skipValue")

    let skipBad: StaticString = "{\"x\":{\"y\":[1,]},\"id\":7}"
    let skipBadOK = skipBad.withUTF8Buffer { buf -> Bool in
        do throws(JSONError) { _ = try skipAllTopLevel(Span(_unsafeElements: buf)); return false }
        catch { return error == JSONError(.unexpectedByte, at: 13) }
    }
    expect(skipBadOK, "skipValue error inside skipped branch")

    return ok
}
