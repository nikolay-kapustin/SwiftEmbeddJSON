import Testing
import EmbeddedJSON

// The iterative state machine, skipValue, parseRecursively and their agreement.

// MARK: - Valid documents: tokens and ranges

struct ValidCase: CustomTestStringConvertible, Sendable {
    let json: String
    let tokens: [JSONToken]
    var testDescription: String { json }
}

let validCases: [ValidCase] = [
    .init(json: "0", tokens: [.number(0..<1)]),
    .init(json: " -12.5e+3 ", tokens: [.number(1..<9)]),
    .init(json: "1e400", tokens: [.number(0..<5)]),
    .init(json: "true", tokens: [.bool(true)]),
    .init(json: "\tfalse\n", tokens: [.bool(false)]),
    .init(json: "null", tokens: [.null]),
    .init(json: "\"\"", tokens: [.string(1..<1)]),
    .init(json: "\"a\(bs)\"b\"", tokens: [.string(1..<5)]),
    .init(json: "{}", tokens: [.objectStart, .objectEnd]),
    .init(json: "[ ]", tokens: [.arrayStart, .arrayEnd]),
    .init(json: "{\"name\":\"Ada\"}", tokens: [.objectStart, .key(2..<6), .string(9..<12), .objectEnd]),
    .init(json: "[1,[],{},\"x\",null]", tokens: [
        .arrayStart, .number(1..<2), .arrayStart, .arrayEnd, .objectStart, .objectEnd,
        .string(10..<11), .null, .arrayEnd]),
    .init(json: " { \"a\" : [ true , { \"b\" : -0 } ] , \"a\" : 1 } ", tokens: [
        .objectStart, .key(4..<5), .arrayStart, .bool(true), .objectStart, .key(21..<22),
        .number(26..<28), .objectEnd, .arrayEnd, .key(36..<37), .number(41..<42), .objectEnd]),
    // A surrogate pair and multi-byte UTF-8 in a key.
    .init(json: "{\"\(bs)uD83D\(bs)uDE00\":\"€😀\"}", tokens: [
        .objectStart, .key(2..<14), .string(17..<24), .objectEnd]),
    .init(json: "\"\(bs)\"\(bs)\(bs)\(bs)/\(bs)b\(bs)f\(bs)n\(bs)r\(bs)t\(bs)u00e9\"", tokens: [.string(1..<23)]),
]

@Test(arguments: validCases)
func validDocuments(_ c: ValidCase) {
    let expected = Outcome(tokens: c.tokens, error: nil)
    #expect(iterate(c.json) == expected)
    #expect(recurse(c.json) == expected)
}

// MARK: - Errors: kinds and offsets

struct ErrorCase: CustomTestStringConvertible, Sendable {
    let name: String
    let bytes: [UInt8]
    let kind: JSONError.Kind
    let offset: Int
    var testDescription: String { name }

    init(_ json: String, _ kind: JSONError.Kind, _ offset: Int) {
        name = json; bytes = b(json); self.kind = kind; self.offset = offset
    }
    init(name: String, bytes: [UInt8], _ kind: JSONError.Kind, _ offset: Int) {
        self.name = name; self.bytes = bytes; self.kind = kind; self.offset = offset
    }
}

let errorCases: [ErrorCase] = [
    // 6.2 structure and literals
    .init("", .unexpectedEndOfInput, 0),
    .init("   ", .unexpectedEndOfInput, 3),
    .init("{]", .unexpectedByte, 1),
    .init("[1,]", .unexpectedByte, 3),
    .init("{\"a\":1,}", .unexpectedByte, 7),
    .init("[1 2]", .unexpectedByte, 3),
    .init("{\"a\" 1}", .unexpectedByte, 5),
    .init("1 2", .trailingData, 2),
    .init("{} x", .trailingData, 3),
    .init("[]]", .trailingData, 2),
    .init(name: "BOM", bytes: [0xEF, 0xBB, 0xBF, 0x31], .unexpectedByte, 0),
    .init("tru", .unexpectedEndOfInput, 3),
    .init("trux", .invalidLiteral, 3),
    .init("nulL", .invalidLiteral, 3),
    .init("[fals", .unexpectedEndOfInput, 5),
    .init("[", .unexpectedEndOfInput, 1),
    .init("{\"a\"", .unexpectedEndOfInput, 4),
    .init("{\"a\":", .unexpectedEndOfInput, 5),
    .init("{\"a\":1", .unexpectedEndOfInput, 6),
    .init("[1,", .unexpectedEndOfInput, 3),
    .init("{1:2}", .unexpectedByte, 1),
    .init("{\"a\",1}", .unexpectedByte, 4),
    .init("[}", .unexpectedByte, 1),
    .init("[1}", .unexpectedByte, 2),
    .init("{\"a\":1]", .unexpectedByte, 6),
    .init(":", .unexpectedByte, 0),
    .init(",", .unexpectedByte, 0),
    .init("[,1]", .unexpectedByte, 1),
    .init("{,}", .unexpectedByte, 1),
    .init("[1,,2]", .unexpectedByte, 3),
    .init("{\"a\"::1}", .unexpectedByte, 5),
    // 6.3 numbers
    .init("01", .invalidNumber, 1),
    .init("-01", .invalidNumber, 2),
    .init("1.", .unexpectedEndOfInput, 2),
    .init("[1.]", .invalidNumber, 3),
    .init("1e", .unexpectedEndOfInput, 2),
    .init("1e+", .unexpectedEndOfInput, 3),
    .init("1e+]", .invalidNumber, 3),
    .init("[1e+]", .invalidNumber, 4),
    .init("-", .unexpectedEndOfInput, 1),
    .init("-a", .invalidNumber, 1),
    .init("+1", .unexpectedByte, 0),
    .init("NaN", .unexpectedByte, 0),
    .init("Infinity", .unexpectedByte, 0),
    .init(".5", .unexpectedByte, 0),
    .init("1.5.3", .trailingData, 3),
    .init("[1.e5]", .invalidNumber, 3),
    .init("[-]", .invalidNumber, 2),
    .init("0x10", .trailingData, 1),
    // 6.4 strings
    .init(name: "control byte", bytes: [0x22, 0x61, 0x01, 0x22], .controlCharacterInString, 2),
    .init(name: "raw newline", bytes: [0x5B, 0x22, 0x0A, 0x22, 0x5D], .controlCharacterInString, 2),
    .init("\"\(bs)x\"", .invalidEscape, 2),
    .init("\"\(bs)U0041\"", .invalidEscape, 2),
    .init("\"\(bs)u12G4\"", .invalidUnicodeEscape, 5),
    .init("\"\(bs)uDC00\"", .unpairedSurrogate, 1),
    .init("\"ab\(bs)uDFFF\"", .unpairedSurrogate, 3),
    .init("\"\(bs)uD800\"", .unpairedSurrogate, 7),
    .init("\"\(bs)uD800\(bs)n\"", .unpairedSurrogate, 8),
    .init("\"\(bs)uD800\(bs)u0041\"", .unpairedSurrogate, 7),
    .init("\"\(bs)uD800\(bs)uD800\"", .unpairedSurrogate, 7),
    .init("\"\(bs)uD800\(bs)uDZ00\"", .invalidUnicodeEscape, 10),
    .init("\"abc", .unexpectedEndOfInput, 4),
    .init("\"\(bs)", .unexpectedEndOfInput, 2),
    .init("\"\(bs)u12", .unexpectedEndOfInput, 5),
    .init("\"\(bs)uD800", .unexpectedEndOfInput, 7),
    .init("\"\(bs)uD800\(bs)", .unexpectedEndOfInput, 8),
    .init("\"\(bs)uD800\(bs)u", .unexpectedEndOfInput, 9),
    .init(name: "overlong C0 80", bytes: [0x22, 0xC0, 0x80, 0x22], .invalidUTF8, 1),
    .init(name: "C1", bytes: [0x22, 0xC1, 0xBF, 0x22], .invalidUTF8, 1),
    .init(name: "lone continuation", bytes: [0x22, 0x80, 0x22], .invalidUTF8, 1),
    .init(name: "F5", bytes: [0x22, 0xF5, 0x80, 0x80, 0x80, 0x22], .invalidUTF8, 1),
    .init(name: "FF", bytes: [0x22, 0xFF, 0x22], .invalidUTF8, 1),
    .init(name: "overlong E0 80", bytes: [0x22, 0xE0, 0x80, 0x80, 0x22], .invalidUTF8, 2),
    .init(name: "surrogate ED A0", bytes: [0x22, 0xED, 0xA0, 0x80, 0x22], .invalidUTF8, 2),
    .init(name: "overlong F0 80", bytes: [0x22, 0xF0, 0x80, 0x80, 0x80, 0x22], .invalidUTF8, 2),
    .init(name: "F4 90 > U+10FFFF", bytes: [0x22, 0xF4, 0x90, 0x80, 0x80, 0x22], .invalidUTF8, 2),
    .init(name: "bad 2nd continuation", bytes: [0x22, 0xE2, 0x82, 0x28, 0x22], .invalidUTF8, 3),
    .init(name: "ASCII after lead", bytes: [0x22, 0xC3, 0x28, 0x22], .invalidUTF8, 2),
    .init(name: "truncated E2 82", bytes: [0x22, 0xE2, 0x82], .unexpectedEndOfInput, 3),
    .init(name: "invalid UTF-8 in key", bytes: [0x7B, 0x22, 0xC0, 0x22, 0x3A, 0x31, 0x7D], .invalidUTF8, 2),
]

@Test(arguments: errorCases)
func errorKindAndOffset(_ c: ErrorCase) {
    let it = iterate(c.bytes)
    let rec = recurse(c.bytes)
    #expect(it.error == JSONError(c.kind, at: c.offset), "\(it)")
    #expect(rec == it, "recursive \(rec) != iterative \(it)")
}

// MARK: - Depth

/// Mixed nesting: even levels are arrays, odd levels are objects with the key "a".
func nested(_ depth: Int, leaf: String = "1") -> String {
    var open = ""
    var close = ""
    for d in 0..<depth {
        if d % 2 == 0 { open += "["; close = "]" + close } else { open += "{\"a\":"; close = "}" + close }
    }
    return open + leaf + close
}

/// Offset of the opening bracket of level `level` (from 1) in `nested`.
func bracketOffset(_ level: Int) -> Int {
    var offset = 0
    for d in 0..<(level - 1) { offset += d % 2 == 0 ? 1 : 5 }
    return offset
}

@Test func depth64IsAccepted() {
    let doc = nested(64)
    let it = iterate(doc)
    #expect(it.error == nil)
    #expect(it.tokens.count == 64 * 2 + 32 + 1)
    #expect(recurse(doc) == it)
    #expect(recurse(doc, maxDepth: 64) == it)
}

@Test func depth65() {
    let doc = nested(65)
    let expected = JSONError(.maxDepthExceeded, at: bracketOffset(65))
    let it = iterate(doc)
    #expect(it.error == expected)
    // Recursive without a limit parses all of it; with limit 64 the same error and the same tokens.
    #expect(recurse(doc).error == nil)
    #expect(recurse(doc, maxDepth: 64) == it)
}

@Test func objectAt65thLevel() {
    let doc = String(repeating: "[", count: 64) + "{}" + String(repeating: "]", count: 64)
    #expect(iterate(doc).error == JSONError(.maxDepthExceeded, at: 64))
}

@Test func recursiveDeepAndErrorInsideDeepBranch() {
    let deep = nested(1000)
    let ok = recurse(deep)
    #expect(ok.error == nil)
    #expect(ok.tokens.count == 1000 * 2 + 500 + 1)

    // A syntax error at depth 1000.
    let bad = nested(1000, leaf: "[1,]")
    let leafStart = bracketOffset(1000) + (1000 % 2 == 0 ? 5 : 1)
    #expect(recurse(bad).error == JSONError(.unexpectedByte, at: leafStart + 3))
}

@Test func recursiveMaxDepthZeroAndExplicitLimit() {
    #expect(recurse("1", maxDepth: 0).error == nil)
    #expect(recurse(" []", maxDepth: 0).error == JSONError(.maxDepthExceeded, at: 1))
    #expect(recurse("[[1]]", maxDepth: 1) == Outcome(tokens: [.arrayStart], error: JSONError(.maxDepthExceeded, at: 1)))
    #expect(recurse("[[1]]", maxDepth: 2).error == nil)
}

// MARK: - API behavior

@Test func repeatedCallsAfterEndAndError() throws {
    let ok = b(" [] ")
    var s = EmbeddedJSONScanner(ok.span)
    #expect(try s.nextToken() == .arrayStart)
    #expect(try s.nextToken() == .arrayEnd)
    #expect(try s.nextToken() == nil)
    #expect(try s.nextToken() == nil)
    #expect(s.offset == 4)
    #expect(throws: JSONError(.skipNotAfterKey, at: 4)) { try s.skipValue() }

    let bad = b("[1,]")
    var e = EmbeddedJSONScanner(bad.span)
    _ = try e.nextToken(); _ = try e.nextToken()
    let expected = JSONError(.unexpectedByte, at: 3)
    #expect(throws: expected) { try e.nextToken() }
    #expect(throws: expected) { try e.nextToken() }
    #expect(throws: expected) { try e.skipValue() }
    #expect(e.offset == 3)
}

@Test func skipNotAfterKeyIsNotSticky() throws {
    let doc = b("{\"a\":[1,{\"b\":2}],\"c\":3}")
    var s = EmbeddedJSONScanner(doc.span)
    #expect(throws: JSONError(.skipNotAfterKey, at: 0)) { try s.skipValue() }
    #expect(try s.nextToken() == .objectStart)
    #expect(throws: JSONError(.skipNotAfterKey, at: 1)) { try s.skipValue() }
    #expect(try s.nextToken() == .key(2..<3))
    try s.skipValue()
    #expect(s.offset == 16)
    #expect(s.depth == 1)
    #expect(throws: JSONError(.skipNotAfterKey, at: 16)) { try s.skipValue() }
    #expect(try s.nextToken() == .key(18..<19))
    #expect(try s.nextToken() == .number(21..<22))
    #expect(try s.nextToken() == .objectEnd)
    #expect(try s.nextToken() == nil)
}

@Test func skipValueWithMaxDepthInsideSkippedBranch() throws {
    // A key at depth 1 whose value takes the depth to 65.
    let doc = b("{\"a\":" + String(repeating: "[", count: 64) + String(repeating: "]", count: 64) + "}")
    var s = EmbeddedJSONScanner(doc.span)
    _ = try s.nextToken(); _ = try s.nextToken()
    #expect(throws: JSONError(.maxDepthExceeded, at: 5 + 63)) { try s.skipValue() }
}

@Test func handlerErrorIsPropagatedUnchanged() {
    let doc = b("[1,2,3]")
    var seen = 0
    let marker = JSONError(.notAnInteger, at: 999)
    #expect(throws: marker) {
        try EmbeddedJSONScanner.parseRecursively(doc.span) { (t: JSONToken) throws(JSONError) in
            seen += 1
            if case .number = t { throw marker }
        }
    }
    #expect(seen == 2)
}

@Test func validPrefixTokensBeforeError() {
    let expected = Outcome(tokens: [.arrayStart, .number(1..<2), .objectStart, .key(5..<6)],
                           error: JSONError(.unexpectedByte, at: 7))
    #expect(iterate("[1,{\"a\"}]") == expected)
    #expect(recurse("[1,{\"a\"}]") == expected)
}

// MARK: - skipValue versus normal reading

let skipCorpus: [String] = [
    "{\"a\":1,\"b\":[1,2,{\"c\":null}],\"d\":{\"e\":{\"f\":[]}},\"g\":\"s\"}",
    "{\"a\":{\"b\":[1,2,]}}",
    "{\"a\":[1,2",
    "{\"a\":\"x\(bs)q\",\"b\":1}",
    "{\"a\" 1}",
    "{\"a\":{\"b\":1}} x",
    "[{\"a\":[{\"b\":{}}]},{\"c\":tru}]",
    "{\"a\":1e+}",
    "{\"k\":" + nested(63) + "}",
    "{\"k\":" + nested(64) + "}",
]

@Test(arguments: skipCorpus)
func skipMatchesNormalReading(_ doc: String) {
    #expect(skipMismatch(b(doc)) == nil)
}

// MARK: - Fuzzing: both APIs and skipValue agree on randomly damaged documents

@Test func fuzzBothAPIsAgree() {
    let seeds: [[UInt8]] = (validCases.map(\.json) + skipCorpus + [nested(70), "{\"a\":[1,{\"b\":\"€\"}],\"c\":-1.5e3}"]).map(b)
    let alphabet: [UInt8] = b("{}[]:,\" \\-+.0123456789eEtrufalsn") + [0x00, 0x1F, 0x80, 0xC3, 0xA9, 0xE2, 0xED, 0xF0, 0xFF]
    var rng = SplitMix64(state: 0x5EED)
    var checked = 0
    for _ in 0..<20_000 {
        var doc = seeds[Int(rng.next() % UInt64(seeds.count))]
        for _ in 0..<(1 + rng.next() % 3) {
            let pos = doc.isEmpty ? 0 : Int(rng.next() % UInt64(doc.count))
            let byte = alphabet[Int(rng.next() % UInt64(alphabet.count))]
            switch rng.next() % 4 {
            case 0 where !doc.isEmpty: doc[pos] = byte
            case 1: doc.insert(byte, at: pos)
            case 2 where !doc.isEmpty: doc.remove(at: pos)
            default: doc.removeLast(doc.isEmpty ? 0 : Int(rng.next() % UInt64(min(doc.count, 4)) + 1))
            }
        }
        let it = iterate(doc)
        let rec = recurse(doc, maxDepth: 64)   // the depth both APIs share
        #expect(rec == it, "\(doc)")
        if let m = skipMismatch(doc) {
            Issue.record("skip mismatch for \(doc): \(m)")
        }
        // The error is always inside the buffer or exactly at its end.
        if let e = it.error { #expect(e.offset >= 0 && e.offset <= doc.count) }
        checked += 1
        if rec != it { break }
    }
    #expect(checked == 20_000)
}
