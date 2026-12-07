import Testing
import EmbeddedJSON

// keyEquals, decodeString/decodedStringCount, integers, Double.

// MARK: - Helpers

func withSpan<R>(_ s: String, _ body: (Span<UInt8>) throws(JSONError) -> R) -> Result<R, JSONError> {
    let bytes = b(s)
    do throws(JSONError) { return .success(try body(bytes.span)) } catch { return .failure(error) }
}

func withSpan<R>(_ bytes: [UInt8], _ body: (Span<UInt8>) throws(JSONError) -> R) -> Result<R, JSONError> {
    do throws(JSONError) { return .success(try body(bytes.span)) } catch { return .failure(error) }
}

/// decodeString into a buffer of the given size: the resulting bytes or an error.
func decode(_ raw: [UInt8], capacity: Int) -> Result<[UInt8], JSONError> {
    var buffer = [UInt8](repeating: 0xAA, count: capacity)
    let r: Result<Int, JSONError> = buffer.withUnsafeMutableBufferPointer { ptr in
        var out = MutableSpan(_unsafeElements: ptr)
        do throws(JSONError) {
            return .success(try JSONBytes.decodeString(raw.span, into: &out))
        } catch {
            return .failure(error)
        }
    }
    return r.map { Array(buffer[0..<$0]) }
}

func decode(_ raw: String, capacity: Int = 64) -> Result<[UInt8], JSONError> { decode(b(raw), capacity: capacity) }

// MARK: - keyEquals

@Test func keyEqualsCases() {
    let doc = b("{\"name\":1,\"n\(bs)u0061me\":2,\"a\(bs)\(bs)b\":3}")
    func key(_ r: Range<Int>, _ literal: StaticString) -> Bool {
        JSONBytes.keyEquals(doc.span.extracting(r), literal)   // #expect does not accept Span
    }
    let plain = key(2..<6, "name")
    let escaped = key(11..<20, "name")                  // escape → false
    let prefix = key(2..<6, "nam")
    let rawVsSingle = key(25..<29, "a\\b")              // raw a\\b against the literal a\b
    let rawVsDouble = key(25..<29, "a\\\\b")          // and against the literal a\\b
    let empty = key(2..<2, "")
    #expect(plain)
    #expect(!escaped)
    #expect(!prefix)
    #expect(!rawVsSingle)
    #expect(!rawVsDouble)
    #expect(empty)
}

// MARK: - Strings

@Test func decodeStringEscapes() {
    #expect(decode("") == .success([]))
    #expect(decode("plain") == .success(b("plain")))
    #expect(decode("\(bs)\"\(bs)\(bs)\(bs)/\(bs)b\(bs)f\(bs)n\(bs)r\(bs)t") ==
            .success([0x22, 0x5C, 0x2F, 0x08, 0x0C, 0x0A, 0x0D, 0x09]))
    #expect(decode("\(bs)u0041\(bs)u00e9\(bs)u20AC") == .success(b("Aé€")))
    #expect(decode("\(bs)u0000") == .success([0]))
    #expect(decode("\(bs)uD83D\(bs)uDE00") == .success([0xF0, 0x9F, 0x98, 0x80]))   // 😀
    #expect(decode("\(bs)uDBFF\(bs)uDFFF") == .success([0xF4, 0x8F, 0xBF, 0xBF]))   // U+10FFFF
    #expect(decode("é€😀") == .success(b("é€😀")))                                 // UTF-8 as is
    #expect(decode("\(bs)u07FF\(bs)u0800\(bs)uFFFF") == .success([0xDF, 0xBF, 0xE0, 0xA0, 0x80, 0xEF, 0xBF, 0xBF]))
}

@Test func decodeStringErrorsMatchScanner() {
    // Errors are as in the scanner, but offsets are from the start of the slice.
    #expect(decode("a\"b") == .failure(JSONError(.unexpectedByte, at: 1)))
    #expect(decode([0x61, 0x01], capacity: 8) == .failure(JSONError(.controlCharacterInString, at: 1)))
    #expect(decode("\(bs)x") == .failure(JSONError(.invalidEscape, at: 1)))
    #expect(decode("\(bs)u12G4") == .failure(JSONError(.invalidUnicodeEscape, at: 4)))
    #expect(decode("\(bs)uDC00") == .failure(JSONError(.unpairedSurrogate, at: 0)))
    #expect(decode("\(bs)uD800x") == .failure(JSONError(.unpairedSurrogate, at: 6)))
    #expect(decode("\(bs)") == .failure(JSONError(.unexpectedEndOfInput, at: 1)))
    #expect(decode("\(bs)uD800") == .failure(JSONError(.unexpectedEndOfInput, at: 6)))
    #expect(decode([0xC3], capacity: 8) == .failure(JSONError(.unexpectedEndOfInput, at: 1)))
    #expect(decode([0xED, 0xA0, 0x80], capacity: 8) == .failure(JSONError(.invalidUTF8, at: 1)))
}

@Test func decodeStringOutputTooSmall() {
    // An element does not fit: the error carries its offset in raw.
    #expect(decode("abc", capacity: 2) == .failure(JSONError(.outputTooSmall, at: 2)))
    #expect(decode("ab€", capacity: 4) == .failure(JSONError(.outputTooSmall, at: 2)))    // € is 3 bytes
    #expect(decode("a\(bs)uD83D\(bs)uDE00", capacity: 4) == .failure(JSONError(.outputTooSmall, at: 1)))
    #expect(decode("ab€", capacity: 5) == .success(b("ab€")))                            // exact fit
    #expect(decode("", capacity: 0) == .success([]))
    // An element did not fit: later errors are no longer checked.
    #expect(decode("ab\(bs)x", capacity: 1) == .failure(JSONError(.outputTooSmall, at: 1)))
}

@Test func decodedStringCountMatchesDecode() {
    let samples = ["", "abc", "\(bs)u00e9\(bs)uD83D\(bs)uDE00 €", "\(bs)n\(bs)t\(bs)u0000", "ñ😀"]
    for s in samples {
        let count = withSpan(s) { (sp: Span<UInt8>) throws(JSONError) in try JSONBytes.decodedStringCount(sp) }
        guard case .success(let n) = decode(s, capacity: 64) else { Issue.record("decode failed: \(s)"); continue }
        #expect(count == .success(n.count), "\(s)")
        // Exactly decodedStringCount bytes are enough, one less is not.
        #expect(decode(s, capacity: n.count) == .success(n))
        if n.count > 0 { #expect((try? decode(s, capacity: n.count - 1).get()) == nil) }
    }
    let bad = withSpan("ok\(bs)q") { (sp: Span<UInt8>) throws(JSONError) in try JSONBytes.decodedStringCount(sp) }
    #expect(bad == .failure(JSONError(.invalidEscape, at: 3)))
}

/// Every string accepted by the scanner decodes; the decoder accepts the same strings as the scanner.
@Test func decodeAgreesWithScannerOnFuzzedStrings() {
    let alphabet: [UInt8] = b("ab\"\\/bfnrtu0123456789ABCDEFdD") + [0x00, 0x1F, 0x80, 0xBF, 0xC3, 0xA9, 0xE2, 0x82, 0xAC, 0xED, 0xA0, 0xF0, 0x9F, 0xF4, 0x90]
    var rng = SplitMix64(state: 0xDEC0DE)
    for _ in 0..<20_000 {
        let len = Int(rng.next() % 12)
        var content: [UInt8] = []
        for _ in 0..<len { content.append(alphabet[Int(rng.next() % UInt64(alphabet.count))]) }
        let doc = [0x22] + content + [0x22]
        let scanned = iterate(doc)
        let decoded = decode(content, capacity: 64)
        if scanned.error == nil, scanned.tokens == [.string(1..<(1 + content.count))] {
            #expect((try? decoded.get()) != nil, "\(content)")
        } else if case .failure(let e) = decoded, let se = scanned.error, se.kind != .unexpectedEndOfInput,
                  se.kind != .trailingData, se.offset <= content.count {
            // An error inside the contents. An error at the closing quote (UTF-8 cut short before `"`)
            // is invisible to the decoder: its slice ends earlier, so it throws unexpectedEnd.
            // Same error, offset one less (the slice has no opening quote).
            #expect(e == JSONError(se.kind, at: se.offset - 1), "\(content)")
        }
    }
}

// MARK: - Integers

func int64(_ s: String) -> Result<Int64, JSONError> {
    withSpan(s) { (sp: Span<UInt8>) throws(JSONError) in try JSONBytes.decodeInt64(sp) }
}
func uint64(_ s: String) -> Result<UInt64, JSONError> {
    withSpan(s) { (sp: Span<UInt8>) throws(JSONError) in try JSONBytes.decodeUInt64(sp) }
}
func int(_ s: String) -> Result<Int, JSONError> {
    withSpan(s) { (sp: Span<UInt8>) throws(JSONError) in try JSONBytes.decodeInt(sp) }
}

@Test func int64Boundaries() {
    #expect(int64("0") == .success(0))
    #expect(int64("-0") == .success(0))
    #expect(int64("42") == .success(42))
    #expect(int64("-42") == .success(-42))
    #expect(int64("9223372036854775807") == .success(Int64.max))
    #expect(int64("-9223372036854775808") == .success(Int64.min))
    #expect(int64("9223372036854775808") == .failure(JSONError(.numberOutOfRange, at: 0)))
    #expect(int64("-9223372036854775809") == .failure(JSONError(.numberOutOfRange, at: 0)))
    #expect(int64("100000000000000000000000") == .failure(JSONError(.numberOutOfRange, at: 0)))
}

@Test func uint64Boundaries() {
    #expect(uint64("0") == .success(0))
    #expect(uint64("-0") == .success(0))
    #expect(uint64("18446744073709551615") == .success(UInt64.max))
    #expect(uint64("18446744073709551616") == .failure(JSONError(.numberOutOfRange, at: 0)))
    #expect(uint64("18446744073709551620") == .failure(JSONError(.numberOutOfRange, at: 0)))
    #expect(uint64("99999999999999999999") == .failure(JSONError(.numberOutOfRange, at: 0)))
    #expect(uint64("-1") == .failure(JSONError(.numberOutOfRange, at: 0)))
}

@Test func integerGrammarErrors() {
    #expect(int64("") == .failure(JSONError(.unexpectedEndOfInput, at: 0)))
    #expect(int64("-") == .failure(JSONError(.unexpectedEndOfInput, at: 1)))
    #expect(int64("-a") == .failure(JSONError(.invalidNumber, at: 1)))
    #expect(int64("+1") == .failure(JSONError(.unexpectedByte, at: 0)))
    #expect(int64(" 1") == .failure(JSONError(.unexpectedByte, at: 0)))
    #expect(int64("01") == .failure(JSONError(.invalidNumber, at: 1)))
    #expect(int64("1.0") == .failure(JSONError(.notAnInteger, at: 1)))
    #expect(int64("1e3") == .failure(JSONError(.notAnInteger, at: 1)))
    #expect(int64("-12E3") == .failure(JSONError(.notAnInteger, at: 3)))
    #expect(int64("12x") == .failure(JSONError(.trailingData, at: 2)))
    #expect(uint64("1.5") == .failure(JSONError(.notAnInteger, at: 1)))
}

@Test func intIsPlatformWidth() {
    #expect(int("-42") == .success(-42))
    if Int.bitWidth == 64 {
        #expect(int("9223372036854775807") == .success(Int.max))
        #expect(int("9223372036854775808") == .failure(JSONError(.numberOutOfRange, at: 0)))
    } else {
        #expect(int("2147483647") == .success(Int.max))
        #expect(int("2147483648") == .failure(JSONError(.numberOutOfRange, at: 0)))
    }
}

@Test func integersFromScannerTokens() throws {
    let doc = b("[0,-1,123,-9223372036854775808]")
    var s = EmbeddedJSONScanner(doc.span)
    var values: [Int64] = []
    while let t = try s.nextToken() {
        if case .number(let r) = t { values.append(try JSONBytes.decodeInt64(doc.span.extracting(r))) }
    }
    #expect(values == [0, -1, 123, Int64.min])
}

// MARK: - Double

func double(_ s: String) -> Result<UInt64, JSONError> {
    withSpan(s) { (sp: Span<UInt8>) throws(JSONError) in try JSONBytes.decodeDouble(sp).bitPattern }
}

struct DoubleVector: CustomTestStringConvertible, Sendable {
    let input: String
    let bits: UInt64?            // nil — numberOutOfRange
    var testDescription: String { input.count > 40 ? String(input.prefix(40)) + "…" : input }
}

let doubleVectors: [DoubleVector] = [
    .init(input: "0", bits: 0x0000000000000000),
    .init(input: "-0", bits: 0x8000000000000000),
    .init(input: "-0.0e5", bits: 0x8000000000000000),
    .init(input: "0.1", bits: 0x3FB999999999999A),
    .init(input: "1", bits: 0x3FF0000000000000),
    .init(input: "21.5", bits: 0x4035800000000000),
    .init(input: "9007199254740993", bits: 0x4340000000000000),
    .init(input: "9007199254740993.0000000000000000000001", bits: 0x4340000000000001),
    .init(input: "5e-324", bits: 0x0000000000000001),
    .init(input: "2.4703282292062327e-324", bits: 0x0000000000000000),
    .init(input: "2.4703282292062328e-324", bits: 0x0000000000000001),
    .init(input: "2.2250738585072011e-308", bits: 0x000FFFFFFFFFFFFF),
    .init(input: "2.2250738585072014e-308", bits: 0x0010000000000000),
    .init(input: "1.7976931348623157e308", bits: 0x7FEFFFFFFFFFFFFF),
    .init(input: "1.7976931348623158e308", bits: 0x7FEFFFFFFFFFFFFF),
    .init(input: "1.7976931348623159e308", bits: nil),
    .init(input: "1e309", bits: nil),
    .init(input: "-1e309", bits: nil),
    .init(input: "1e400", bits: nil),
    .init(input: "1e-400", bits: 0x0000000000000000),
    .init(input: "-1e-400", bits: 0x8000000000000000),
    .init(input: "1" + String(repeating: "0", count: 800) + "e-800", bits: 0x3FF0000000000000),
    .init(input: "0." + String(repeating: "0", count: 800) + "1e801", bits: 0x3FF0000000000000),
    .init(input: "1e99999999999999999999", bits: nil),
    .init(input: "1e-99999999999999999999", bits: 0x0000000000000000),
]

@Test(arguments: doubleVectors)
func doubleAcceptanceVectors(_ v: DoubleVector) {
    if let bits = v.bits {
        #expect(double(v.input) == .success(bits))
    } else {
        #expect(double(v.input) == .failure(JSONError(.numberOutOfRange, at: 0)))
    }
}

@Test func doubleGrammarErrors() {
    #expect(double("") == .failure(JSONError(.unexpectedEndOfInput, at: 0)))
    #expect(double("1.") == .failure(JSONError(.unexpectedEndOfInput, at: 2)))
    #expect(double("01") == .failure(JSONError(.invalidNumber, at: 1)))
    #expect(double("1e+x") == .failure(JSONError(.invalidNumber, at: 3)))
    #expect(double("+1") == .failure(JSONError(.unexpectedByte, at: 0)))
    #expect(double("NaN") == .failure(JSONError(.unexpectedByte, at: 0)))
    #expect(double("1.5.3") == .failure(JSONError(.trailingData, at: 3)))
}

/// Reference: stdlib Double(String) on Linux (glibc strtod rounds correctly).
/// It returns ±inf on overflow, we throw numberOutOfRange.
func referenceBits(_ s: String) -> UInt64? {
    guard let d = Double(s) else { return nil }
    return d.isInfinite ? nil : d.bitPattern
}

func checkAgainstReference(_ s: String) -> Bool {
    let ours = double(s)
    switch (ours, referenceBits(s)) {
    case (.success(let a), let b?): return a == b
    case (.failure(let e), nil): return e == JSONError(.numberOutOfRange, at: 0)
    default: return false
    }
}

@Test func doubleMatchesReferenceOnRandomLexemes() {
    var rng = SplitMix64(state: 0xD0B1E)
    var failures = 0
    let total = 1_000_000
    for _ in 0..<total {
        var s = rng.next() & 1 == 0 ? "" : "-"
        // Integer part: 0 or 1-25 digits, sometimes long (up to 400).
        let intLen = rng.next() % 8 == 0 ? 0 : Int(rng.next() % (rng.next() % 50 == 0 ? 400 : 25)) + 1
        if intLen == 0 {
            s += "0"
        } else {
            s += String(UnicodeScalar(UInt8(49 + rng.next() % 9)))
            for _ in 1..<intLen { s += String(UnicodeScalar(UInt8(48 + rng.next() % 10))) }
        }
        if rng.next() % 2 == 0 {
            let fracLen = Int(rng.next() % (rng.next() % 50 == 0 ? 400 : 25)) + 1
            s += "."
            for _ in 0..<fracLen { s += String(UnicodeScalar(UInt8(48 + rng.next() % 10))) }
        }
        if rng.next() % 3 != 0 {
            s += rng.next() % 2 == 0 ? "e" : "E"
            switch rng.next() % 3 { case 0: s += "-"; case 1: s += "+"; default: break }
            s += String(rng.next() % 360)
        }
        if !checkAgainstReference(s) {
            failures += 1
            if failures <= 10 { Issue.record("mismatch: \(s) ours=\(double(s)) ref=\(String(describing: referenceBits(s)))") }
        }
    }
    #expect(failures == 0)
}

// MARK: - Halfway points between adjacent Doubles (exact decimal representations)

/// A non-negative big number in base 10^9 (least significant limbs first).
struct BigDecimal {
    var limbs: [UInt32] = [0]

    init(_ v: UInt64) {
        limbs = []
        var x = v
        repeat { limbs.append(UInt32(x % 1_000_000_000)); x /= 1_000_000_000 } while x != 0
    }

    mutating func multiply(by m: UInt32) {
        var carry: UInt64 = 0
        for i in limbs.indices {
            let p = UInt64(limbs[i]) * UInt64(m) + carry
            limbs[i] = UInt32(p % 1_000_000_000)
            carry = p / 1_000_000_000
        }
        while carry != 0 { limbs.append(UInt32(carry % 1_000_000_000)); carry /= 1_000_000_000 }
    }

    var digits: String {
        var s = String(limbs.last!)
        for limb in limbs.dropLast().reversed() {
            let part = String(limb)
            s += String(repeating: "0", count: 9 - part.count) + part
        }
        return s
    }
}

/// Exact decimal representation of (2m + 1) * 2^(e2 - 1), the midpoint between m*2^e2 and (m+1)*2^e2.
func exactMidpoint(mantissa m: UInt64, exponent2 e2: Int) -> String {
    var n = BigDecimal(2 * m + 1)
    let k = e2 - 1
    if k >= 0 {
        for _ in 0..<k { n.multiply(by: 2) }
        return n.digits
    }
    for _ in 0..<(-k) { n.multiply(by: 5) }       // (2m+1)·5^k / 10^k
    var d = n.digits
    if d.count <= -k { d = String(repeating: "0", count: -k - d.count + 1) + d }
    let point = d.index(d.endIndex, offsetBy: k)
    return String(d[..<point]) + "." + String(d[point...])
}

@Test func doubleHalfwayPointsRoundToEven() {
    var rng = SplitMix64(state: 0x4A1F)
    var failures = 0
    for i in 0..<3_000 {
        // A random finite Double, including subnormals; not the maximum.
        var bits = rng.next() & 0x7FEF_FFFF_FFFF_FFFF
        if i % 10 == 0 { bits &= 0x000F_FFFF_FFFF_FFFF }           // subnormals
        let x = Double(bitPattern: bits)
        let biased = Int(bits >> 52)
        let fraction = bits & 0x000F_FFFF_FFFF_FFFF
        let m = biased == 0 ? fraction : fraction | (1 << 52)
        let e2 = (biased == 0 ? 1 : biased) - 1075
        let mid = exactMidpoint(mantissa: m, exponent2: e2)
        // Ties to even: of x and x.nextUp, pick the one with an even mantissa.
        let expected = (bits & 1 == 0 ? x : x.nextUp).bitPattern
        // Slightly above the midpoint always gives nextUp.
        let above = mid.contains(".") ? mid + "1" : mid + ".1"
        let midOK = double(mid) == .success(expected)
        let aboveOK = double(above) == .success(x.nextUp.bitPattern)
        if !(midOK && aboveOK) {
            failures += 1
            if failures <= 5 { Issue.record("halfway mismatch for bits \(String(bits, radix: 16)): \(mid.prefix(60))…") }
        }
    }
    #expect(failures == 0)
}

@Test func doubleFromScannerTokens() throws {
    let doc = b("{\"t\":21.5,\"v\":[-0,1e-400,0.1]}")
    var s = EmbeddedJSONScanner(doc.span)
    var bits: [UInt64] = []
    while let t = try s.nextToken() {
        if case .number(let r) = t { bits.append(try JSONBytes.decodeDouble(doc.span.extracting(r)).bitPattern) }
    }
    #expect(bits == [0x4035800000000000, 0x8000000000000000, 0, 0x3FB999999999999A])
}
