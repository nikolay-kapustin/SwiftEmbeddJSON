import Testing
@testable import EmbeddedJSON

/// API shape and memory budget checks. Parser behavior is covered in ParserTests and DecoderTests.
@Suite struct APIShapeTests {
    @Test func scannerStateIsSmallAndFixed() {
        // 64-bit target: UInt64 + Span(16) + Int(8) + 3 bytes = 35, stride 40.
        #expect(MemoryLayout<EmbeddedJSONScanner>.size <= 40)
        #expect(EmbeddedJSONScanner.maxDepth == 64)
        #expect(UInt64.bitWidth == EmbeddedJSONScanner.maxDepth)   // one bit per level
    }

    @Test func tokensAreValuesWithRanges() {
        #expect(JSONToken.key(2..<6) == .key(2..<6))
        #expect(JSONToken.key(2..<6) != .string(2..<6))
        #expect(MemoryLayout<JSONToken>.size <= 17)
    }

    @Test func errorCarriesKindAndOffset() {
        let e = JSONError(.unexpectedEndOfInput, at: 7)
        #expect(e.kind == .unexpectedEndOfInput && e.offset == 7)
    }

    @Test func initialStateAndWhitespace() {
        let bytes: [UInt8] = Array(" \t\r\n[]".utf8)
        bytes.withUnsafeBufferPointer { buf in
            let span = Span(_unsafeElements: buf)
            let scanner = EmbeddedJSONScanner(span)
            #expect(scanner.depth == 0 && scanner.offset == 0 && scanner.input.count == 6)
            #expect(Lexer.skipWhitespace(span, from: 0) == 4)
            #expect(Lexer.skipWhitespace(span, from: 6) == 6)
        }
    }

    @Test(arguments: [
        (#""name""#, true),          // exact match
        ("\"n\u{5C}u006Eame\"", false),   // "n\u006Eame": escape → false
        (#""nam""#, false),
        (#""names""#, false),
        (#""a\\b""#, false),         // raw bytes a\\b, the literal below is a\\b too: still false
    ])
    func keyEquals(_ json: String, _ expected: Bool) {
        let bytes = Array(json.utf8)
        bytes.withUnsafeBufferPointer { buf in
            let raw = Span(_unsafeElements: buf).extracting(1..<(buf.count - 1))
            if json.contains("\\\\") {
                #expect(JSONBytes.keyEquals(raw, #"a\\b"#) == expected)
            } else {
                #expect(JSONBytes.keyEquals(raw, "name") == expected)
            }
        }
    }
}
