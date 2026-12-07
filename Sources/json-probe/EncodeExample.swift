// README example: encoding a Swift model to JSON without heap.
// Not part of the EmbeddedJSON library (which only reads). It lives in json-probe so that
// it compiles and runs on every target. Update README.md when changing it.
import EmbeddedJSON

/// Writes JSON into a caller-provided fixed-size buffer. Does not allocate.
/// When out of space, throws `outputTooSmall` with offset = number of bytes already written;
/// what was written so far stays in the buffer (same contract as `JSONBytes.decodeString`).
public struct JSONWriter: ~Copyable, ~Escapable {
    var out: MutableSpan<UInt8>
    /// Number of bytes written: the result is the first `count` bytes of the buffer.
    public private(set) var count = 0

    @_lifetime(copy out)
    public init(_ out: consuming MutableSpan<UInt8>) { self.out = out }

    @_lifetime(self: copy self)
    public mutating func byte(_ b: UInt8) throws(JSONError) {
        guard count < out.count else { throw JSONError(.outputTooSmall, at: count) }
        out[count] = b
        count += 1
    }

    /// A literal as is: punctuation, quoted keys, `true`/`false`/`null`.
    @_lifetime(self: copy self)
    public mutating func raw(_ s: StaticString) throws(JSONError) {
        let p = s.utf8Start
        for i in 0..<s.utf8CodeUnitCount { try byte(p[i]) }
    }

    @_lifetime(self: copy self)
    public mutating func bool(_ v: Bool) throws(JSONError) {
        try raw(v ? "true" : "false")
    }

    @_lifetime(self: copy self)
    public mutating func uint(_ v: UInt64) throws(JSONError) {
        var digits = InlineArray<20, UInt8>(repeating: 0)   // UInt64.max has 20 digits
        var n = 0
        var x = v
        repeat {
            digits[n] = 0x30 + UInt8(x % 10)
            x /= 10
            n += 1
        } while x != 0
        while n > 0 { n -= 1; try byte(digits[n]) }
    }

    @_lifetime(self: copy self)
    public mutating func int(_ v: Int64) throws(JSONError) {
        if v < 0 { try byte(0x2D) }                         // '-'
        try uint(v.magnitude)                               // magnitude: no overflow on Int64.min
    }

    /// Fixed precision: up to `fractionDigits` digits after the point, trailing zeros
    /// dropped (21.5 -> `21.5`, 3.0 -> `3`). Not the shortest round-trip representation:
    /// that needs a Ryu/Schubfach-class algorithm with tables.
    /// NaN, infinity and |v| >= 9.2e18 / 10^fractionDigits give `numberOutOfRange`
    /// (JSON has no NaN or Infinity).
    @_lifetime(self: copy self)
    public mutating func double(_ v: Double, fractionDigits: Int = 3) throws(JSONError) {
        var scale: UInt64 = 1
        for _ in 0..<fractionDigits { scale *= 10 }
        let scaled = v.magnitude * Double(scale) + 0.5      // round half away from zero
        guard v.isFinite, scaled < 9.2e18 else { throw JSONError(.numberOutOfRange, at: count) }

        let fixed = UInt64(scaled)
        if v < 0 && fixed != 0 { try byte(0x2D) }           // '-'
        try uint(fixed / scale)

        var frac = fixed % scale
        guard frac != 0 else { return }
        var width = fractionDigits
        while frac % 10 == 0 { frac /= 10; width -= 1 }     // drop trailing zeros
        try byte(0x2E)                                      // '.'
        var div = scale / 10
        for _ in 0..<(fractionDigits - width) { div /= 10 }
        while div > 0 { try byte(0x30 + UInt8(frac / div % 10)); div /= 10 }
    }

    /// A string of UTF-8 bytes (assumed valid) in quotes, escaped:
    /// `"` and backslash, \n \r \t, other bytes 00..1F as a hex escape sequence.
    @_lifetime(self: copy self)
    public mutating func string(_ utf8: Span<UInt8>) throws(JSONError) {
        let backslash: UInt8 = 0x5C
        try byte(0x22)
        for i in utf8.indices {
            let b = utf8[i]
            switch b {
            case 0x22, backslash: try byte(backslash); try byte(b)
            case 0x0A: try byte(backslash); try byte(0x6E)      // n
            case 0x0D: try byte(backslash); try byte(0x72)      // r
            case 0x09: try byte(backslash); try byte(0x74)      // t
            case 0x00..<0x20:
                let hex: StaticString = "0123456789abcdef"
                try byte(backslash); try byte(0x75)             // u
                try byte(0x30); try byte(0x30)
                try byte(hex.utf8Start[Int(b >> 4)]); try byte(hex.utf8Start[Int(b & 0xF)])
            default: try byte(b)                                // UTF-8 is copied as is
            }
        }
        try byte(0x22)
    }
}

/// `{"id":7,"name":"probe-1","temperature":21.5,"active":true,"readings":[1,2,3]}`
@_lifetime(w: copy w)
public func encodeSensor(_ s: Sensor, into w: inout JSONWriter) throws(JSONError) {
    try w.raw("{\"id\":");           try w.int(s.id)
    try w.raw(",\"name\":");         try w.string(s.name.span.extracting(0..<s.nameCount))
    try w.raw(",\"temperature\":");  try w.double(s.temperature)
    try w.raw(",\"active\":");       try w.bool(s.active)
    try w.raw(",\"readings\":[")
    for i in 0..<s.readingsCount {
        if i > 0 { try w.raw(",") }
        try w.int(s.readings[i])
    }
    try w.raw("]}")
}

/// Demo for json-probe: encodes a model into a stack buffer and prints the result.
func checkEncode() -> Bool {
    var s = Sensor()
    s.id = 7
    s.temperature = -21.5
    s.active = true
    let name: StaticString = "probe\t1"
    for i in 0..<name.utf8CodeUnitCount { s.name[i] = name.utf8Start[i] }
    s.nameCount = name.utf8CodeUnitCount
    s.readings[0] = 1; s.readings[1] = -2; s.readings[2] = Int64.min
    s.readingsCount = 3

    var buffer = InlineArray<128, UInt8>(repeating: 0)
    var writer = JSONWriter(buffer.mutableSpan)
    do throws(JSONError) {
        try encodeSensor(s, into: &writer)
    } catch {
        return false
    }
    let n = writer.count
    _ = consume writer

    let expected: StaticString =
        "{\"id\":7,\"name\":\"probe\u{5C}t1\",\"temperature\":-21.5,\"active\":true,\"readings\":[1,-2,-9223372036854775808]}"
    put("encode: ")
    for i in 0..<n { _ = putchar(Int32(buffer[i])) }
    _ = putchar(10)
    guard n == expected.utf8CodeUnitCount else { return false }
    for i in 0..<n where buffer[i] != expected.utf8Start[i] { return false }

    // Out of space: outputTooSmall with offset = buffer size.
    var small = InlineArray<10, UInt8>(repeating: 0)
    var w2 = JSONWriter(small.mutableSpan)
    do throws(JSONError) {
        try encodeSensor(s, into: &w2)
        return false
    } catch {
        return error.kind == .outputTooSmall && error.offset == 10
    }
}
