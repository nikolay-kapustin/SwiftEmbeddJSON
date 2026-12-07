# EmbeddedJSON

[![Tests](https://github.com/nikolay-kapustin/SwiftEmbeddJSON/actions/workflows/test.yml/badge.svg)](https://github.com/nikolay-kapustin/SwiftEmbeddJSON/actions/workflows/test.yml)

A heap-free JSON parser for Embedded Swift. It reads a whole JSON document from a `Span<UInt8>` and gives you tokens one at a time (pull API) or through a callback (recursive API). The same source code runs on Linux, WebAssembly (WASI and freestanding) and microcontrollers such as the RP2040 (Cortex-M0+) and the ESP32-C6 (RISC-V).

- **No heap.** No allocations on any path, including errors. Scanner state is a fixed 23 bytes on 32-bit targets.
- **Zero copy.** Tokens carry byte ranges into your buffer. Decode only what you need, into buffers you provide.
- **Strict RFC 8259 validation.** UTF-8, escapes and surrogate pairs are validated, including in values you skip. Every error has a kind and an exact byte offset.
- **Correctly rounded `Double`.** Eisel–Lemire with an exact fallback, integer arithmetic only, so no soft-float library on chips without an FPU.
- **No Foundation, `String`, `Codable`, classes, existentials or escaping closures** in the library.

## Contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Quick start](#quick-start)
- [API overview](#api-overview)
- [Errors and validation](#errors-and-validation)
- [Example: JSON to a Swift model](#example-json-to-a-swift-model)
- [Example: a Swift model to JSON](#example-a-swift-model-to-json)
- [Memory and stack usage](#memory-and-stack-usage)
- [Supported platforms](#supported-platforms)
- [Building and testing](#building-and-testing)
- [Project layout](#project-layout)
- [Non-goals](#non-goals)
- [License](#license)

## Requirements

- Swift 6.2 or later (`Span`, `MutableSpan`, `InlineArray`, typed throws). Tested with Swift 6.4.3.
- The `Lifetimes` experimental feature in targets that use the scanner, because `EmbeddedJSONScanner` is `~Escapable`.

## Installation

Add the package to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/nikolay-kapustin/SwiftEmbeddJSON.git", .upToNextMinor(from: "0.1.0")),
],
targets: [
    .target(
        name: "App",
        dependencies: [.product(name: "EmbeddedJSON", package: "SwiftEmbeddJSON")],
        swiftSettings: [.enableExperimentalFeature("Lifetimes")]
    ),
]
```

While the version is 0.x, minor releases may contain breaking API changes, so `.upToNextMinor` accepts only 0.1.x patch releases.

The package does not set any Embedded Swift flags itself, so it works as an ordinary dependency. For Embedded builds, your application, build script or Swift SDK passes `-enable-experimental-feature Embedded`, `-wmo` and the target triple. See [Building and testing](#building-and-testing).

## Quick start

### Pull API

```swift
import EmbeddedJSON

// input: Span<UInt8> over a buffer that the caller owns, e.g. {"name":"Ada","age":36}
var scanner = EmbeddedJSONScanner(input)
while let token = try scanner.nextToken() {
    switch token {
    case .key(let range):
        let key = input.extracting(range)               // zero-copy slice, without quotes
        if !JSONBytes.keyEquals(key, "age") {
            try scanner.skipValue()                     // skip and validate the value
        }
    case .number(let range):
        let age = try JSONBytes.decodeInt64(input.extracting(range))
        _ = age
    default:
        break
    }
}
// nil: the document is complete and nothing but whitespace follows it
```

Keep calling `nextToken()` until it returns `nil` or throws: only then is the whole document validated, including the bytes after the root value.

### Recursive API

```swift
try EmbeddedJSONScanner.parseRecursively(input, maxDepth: 32) { (token: JSONToken) throws(JSONError) in
    // called synchronously for every token, in document order
}
```

The handler is non-escaping and may capture and modify local variables. In Embedded Swift, spell out the closure type: `(JSONToken) throws(JSONError) in`. An error thrown by the handler stops parsing and is rethrown unchanged.

## API overview

### `EmbeddedJSONScanner`

| Member | Description |
|---|---|
| `init(_ input: Span<UInt8>)` | Creates a scanner over a buffer. The scanner is `~Escapable` and cannot outlive the buffer. |
| `mutating func nextToken() throws(JSONError) -> JSONToken?` | Next token, or `nil` after the root value is complete and only whitespace follows. |
| `mutating func skipValue() throws(JSONError)` | Call right after a `.key` token. Reads and validates exactly one value of any nesting, without producing tokens. |
| `static func parseRecursively(_:maxDepth:onToken:) throws(JSONError)` | Parses the whole document and passes each token to `onToken`. |
| `var input: Span<UInt8>` | The input buffer, for reading token bytes. |
| `var depth: Int` | Number of open containers. |
| `var offset: Int` | Offset of the next unread byte, or the error offset after an error. |
| `static var maxDepth: Int` | 64: the iterative scanner's container limit. |

Behavior at the edges:

| Situation | `nextToken()` | `skipValue()` |
|---|---|---|
| Root value complete, only whitespace left | `nil` | throws `skipNotAfterKey`, state unchanged |
| After `nil` | `nil` again, input not read | throws `skipNotAfterKey` |
| After an error | throws the same error (same kind and offset) | throws the same error |
| Not right after `.key` | – | throws `skipNotAfterKey` at `offset`; the error is not sticky |

**Depth.** A root object or array has depth 1, a root scalar has depth 0. The iterative scanner allows 64 open containers and rejects the 65th with `maxDepthExceeded` at its opening bracket. `parseRecursively` has no limit by default (`maxDepth: nil`) and is bounded only by the call stack. Overflowing the stack crashes the program. With an explicit `maxDepth: n`, the container at depth `n + 1` is rejected with `maxDepthExceeded`; `maxDepth: 0` accepts only scalars. For input of unknown depth, prefer the iterative scanner or set `maxDepth` (see [Memory and stack usage](#memory-and-stack-usage)).

Both APIs share the same lexer and produce the same tokens, ranges, error kinds and error offsets for any document within depth 64.

### `JSONToken`

```swift
public enum JSONToken: Equatable, Sendable {
    case objectStart, objectEnd, arrayStart, arrayEnd
    case key(Range<Int>)       // without quotes, escapes as in the source
    case string(Range<Int>)    // without quotes, escapes as in the source
    case number(Range<Int>)    // the whole lexeme: sign, fraction, exponent
    case bool(Bool)
    case null
}
```

Ranges are byte offsets from the start of the input buffer. A token holds no pointers, so you can keep it after the scanner is gone and read its bytes later with `input.extracting(range)`, as long as the buffer is alive.

### `JSONBytes`

Decoders for token bytes. They take the slice `input.extracting(range)`, never allocate, and report error offsets relative to that slice.

| Function | Description |
|---|---|
| `keyEquals(_ raw: Span<UInt8>, _ literal: StaticString) -> Bool` | Compares raw key bytes with a literal. A key containing escapes never matches, even if its decoded value would. |
| `decodeString(_ raw:, into: inout MutableSpan<UInt8>) throws(JSONError) -> Int` | Decodes a string or key into UTF-8 in your buffer and returns the byte count. Handles every JSON escape, including surrogate pairs. |
| `decodedStringCount(_ raw:) throws(JSONError) -> Int` | The exact size `decodeString` needs, without writing anything. |
| `decodeInt64`, `decodeUInt64`, `decodeInt` | Integers with range checks, including `Int64.min`. `Int` is 64-bit on 64-bit hosts and 32-bit on wasm32, armv6m and riscv32. |
| `decodeDouble(_ lexeme:) throws(JSONError) -> Double` | Correctly rounded to nearest, ties to even. Subnormals are supported, `-0` keeps its sign, underflow gives ±0, overflow throws `numberOutOfRange`. |

If the output buffer is too small, `decodeString` throws `outputTooSmall` with the offset of the element that did not fit. A prefix of the buffer may already be overwritten. To avoid partial writes, call `decodedStringCount` first.

The scanner validates number syntax only. `1e400` is a valid `.number` token; whether it fits a type is decided by the decoder you call.

## Errors and validation

All errors are `JSONError { kind: JSONError.Kind, offset: Int }`, thrown with typed throws (`throws(JSONError)`).

**Offset rule:** `offset` is the zero-based offset of the first byte with which the document can no longer be valid. If the buffer ends before such a byte appears, the kind is `unexpectedEndOfInput` and `offset` equals the buffer length.

| Kind | Meaning | Example (offset) |
|---|---|---|
| `unexpectedEndOfInput` | The buffer ended inside a value | `[1,` (3) |
| `unexpectedByte` | A byte not allowed here: wrong value start, separator, mismatched bracket, leading BOM | `[1,]` (3), `{]` (1) |
| `trailingData` | Non-whitespace after the root value | `1 2` (2) |
| `invalidLiteral` | Misspelled `true`, `false` or `null` | `nulL` (3) |
| `invalidNumber` | RFC 8259 number grammar violation | `01` (1), `[1.]` (3) |
| `controlCharacterInString` | Unescaped byte `00`–`1F` in a string | |
| `invalidEscape` | Unknown escape such as `\x` | |
| `invalidUnicodeEscape` | Non-hex digit in `\uXXXX` | |
| `unpairedSurrogate` | A lone high or low surrogate | |
| `invalidUTF8` | Invalid UTF-8: bad lead byte, overlong form, encoded surrogate, beyond U+10FFFF | |
| `maxDepthExceeded` | A container beyond the depth limit (offset of its bracket) | 65 × `[` (64) |
| `skipNotAfterKey` | `skipValue()` called outside the position right after `.key` | |
| `outputTooSmall` | The `decodeString` output buffer is too small | |
| `numberOutOfRange` | The number does not fit the target type | `9223372036854775808` for `Int64` |
| `notAnInteger` | An integer decoder got a fraction or exponent | `1.5` (1) |

Validation follows RFC 8259 strictly:
- Exactly one root value of any type, with optional whitespace (space, tab, LF, CR) around it. Empty input and a UTF-8 byte order mark are rejected.
- No trailing commas, no leading zeros, no `+1`, `.5`, `1.`, `1e`, `NaN` or `Infinity`.
- Strings: valid UTF-8, no unescaped control bytes, only the standard escapes, surrogates only in valid pairs. This is checked for every string and key, including ones you never decode and values you skip.
- Member order is preserved, and duplicate keys are reported as separate tokens.

## Example: JSON to a Swift model

The library does not create Swift objects. Mapping onto your model is a few lines of code on top of the pull API, and it stays heap-free and fully under your control: which fields to read, what to skip and what to do with extra elements. The model below uses only fixed-size types: `InlineArray` instead of `String` and `Array`.

```swift
import EmbeddedJSON

/// A model without String and Array: fixed-size types only.
public struct Sensor {
    public var id: Int64 = 0
    public var temperature: Double = 0
    public var active = false
    /// The name in UTF-8: a fixed buffer instead of String.
    public var name = InlineArray<16, UInt8>(repeating: 0)
    public var nameCount = 0
    /// Up to 8 readings; extra array elements are skipped.
    public var readings = InlineArray<8, Int64>(repeating: 0)
    public var readingsCount = 0

    public init() {}
}

/// `{"id": 7, "name": "probe-1", "temperature": 21.5, "active": true, "readings": [1, 2, 3], "meta": {...}}`
///
/// Unknown members are skipped with `skipValue()`. A value of the wrong type gives
/// `unexpectedByte` at the offset right after that value (`scanner.offset`).
public func decodeSensor(_ input: Span<UInt8>) throws(JSONError) -> Sensor {
    var sensor = Sensor()
    var scanner = EmbeddedJSONScanner(input)
    guard try scanner.nextToken() == .objectStart else {
        throw JSONError(.unexpectedByte, at: scanner.offset)
    }

    while let token = try scanner.nextToken() {
        guard case .key(let keyRange) = token else { break }   // .objectEnd: the object is complete
        let key = input.extracting(keyRange)

        if JSONBytes.keyEquals(key, "id") {
            guard case .number(let r)? = try scanner.nextToken() else { throw mismatch(scanner) }
            sensor.id = try JSONBytes.decodeInt64(input.extracting(r))

        } else if JSONBytes.keyEquals(key, "temperature") {
            guard case .number(let r)? = try scanner.nextToken() else { throw mismatch(scanner) }
            sensor.temperature = try JSONBytes.decodeDouble(input.extracting(r))

        } else if JSONBytes.keyEquals(key, "active") {
            guard case .bool(let b)? = try scanner.nextToken() else { throw mismatch(scanner) }
            sensor.active = b

        } else if JSONBytes.keyEquals(key, "name") {
            guard case .string(let r)? = try scanner.nextToken() else { throw mismatch(scanner) }
            var out = sensor.name.mutableSpan              // write straight into the model field
            sensor.nameCount = try JSONBytes.decodeString(input.extracting(r), into: &out)

        } else if JSONBytes.keyEquals(key, "readings") {
            guard try scanner.nextToken() == .arrayStart else { throw mismatch(scanner) }
            sensor.readingsCount = 0
            while let element = try scanner.nextToken() {
                if element == .arrayEnd { break }
                guard case .number(let r) = element else { throw mismatch(scanner) }
                if sensor.readingsCount < sensor.readings.count {
                    sensor.readings[sensor.readingsCount] = try JSONBytes.decodeInt64(input.extracting(r))
                    sensor.readingsCount += 1
                }
                // The overflow policy is up to the application: here extra elements
                // are read and discarded; throwing an error is another option.
            }

        } else {
            try scanner.skipValue()                        // unknown member, any nesting
        }
    }

    while try scanner.nextToken() != nil {}                // validate the rest of the document
    return sensor
}

@inline(__always)
func mismatch(_ scanner: borrowing EmbeddedJSONScanner) -> JSONError {
    JSONError(.unexpectedByte, at: scanner.offset)
}
```

Notes:
- **Keys are compared without copying.** `keyEquals` checks raw bytes against a `StaticString`. A key written with escapes does not match; if you expect such keys, decode them into a temporary buffer with `decodeString`.
- **Unknown members** are skipped with `skipValue()` together with all their nesting, and still validated.
- **A value of the wrong type** throws an error whose offset is right after that value.
- **The string is decoded straight into the model field** through `mutableSpan`. A name longer than 16 bytes throws `outputTooSmall`.
- **Member order does not matter.** A repeated key overwrites the field with the last value.
- The final loop reads the document to `nil`, so garbage after the root object is not missed.

This code is [`Sources/json-probe/ModelExample.swift`](Sources/json-probe/ModelExample.swift); it is compiled and run on every supported target.

## Example: a Swift model to JSON

The library only reads JSON, but writing it is straightforward and needs no heap either. The output is valid by construction, so the writer needs no validation, only four primitives:

| Primitive | What it does |
|---|---|
| `raw(StaticString)` | Literals, quoted keys, punctuation |
| `int` / `uint` | Integers in decimal, including `Int64.min` |
| `string(Span<UInt8>)` | Quotes and escapes `"`, backslash and bytes `00`–`1F`; other UTF-8 is copied as is |
| `double` | Fixed precision (3 digits by default), trailing zeros dropped |

```swift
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
```

<details>
<summary>The <code>JSONWriter</code> used above (about 100 lines)</summary>

```swift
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
```

</details>

Usage, with a buffer on the stack:

```swift
var buffer = InlineArray<128, UInt8>(repeating: 0)
var writer = JSONWriter(buffer.mutableSpan)
try encodeSensor(sensor, into: &writer)
let n = writer.count
_ = consume writer                                  // end the writer's access to buffer
let json = buffer.span.extracting(0..<n)            // Span<UInt8> with the JSON text
```

Notes:
- **Running out of space** throws `outputTooSmall` with `offset` equal to the number of bytes already written, which stay in the buffer.
- **`double` is deliberately simple.** Fixed precision does not give the shortest round-trip representation. That needs a Ryu- or Schubfach-class algorithm with tables of a few KB. The standard `description` is not an option, because it creates a heap-allocated `String`. NaN and infinity throw `numberOutOfRange`, since JSON cannot represent them.
- **Size on MCUs without an FPU.** `Double` arithmetic and 64-bit division pull in software routines from `libgcc`, about 3–4 KB on armv6m and rv32. Without `Double` in the model, none of that is linked.
- **Strings must be valid UTF-8.** The writer does not check them; strings decoded with `decodeString` are already validated.

This code is [`Sources/json-probe/EncodeExample.swift`](Sources/json-probe/EncodeExample.swift); it is compiled and run on every supported target.

Both examples are plain functions, so a Swift macro in your own package (for example `@JSONCodable`) could generate them from a struct's stored properties. Macros run on the host at build time, and the generated code is the same heap-free code. Such a macro is not part of this library.

## Memory and stack usage

| | 32-bit targets | 64-bit targets |
|---|---|---|
| `EmbeddedJSONScanner` | 23 bytes | 35 bytes |
| `JSONToken` | 9 bytes | 17 bytes |
| `JSONError` | 8 bytes | 16 bytes |

The iterative scanner keeps its container stack as a 64-bit mask inside its state, so its stack usage does not depend on nesting depth.

**`parseRecursively`** uses one stack frame per nesting level. Measured in release builds with Swift 6.4.3:

| Target | Bytes per level | Stack in the test setup | Verified depth |
|---|---|---|---|
| Linux aarch64 | 144 | 8 MiB (main thread) | 49,510 |
| wasm32 (WASI and freestanding) | 48 | 64 KiB | 1,055 |
| armv6m (RP2040 class), QEMU | 80 | ≈ 12 KB | 123 |
| riscv32 rv32imac (ESP32-C6 class), QEMU | 64 | ≈ 0.9 MB | 12,960 |

Default stacks on real boards are small: 2 KiB in the Pico SDK (`PICO_STACK_SIZE`) and 3.5 KiB for the ESP-IDF main task (`CONFIG_ESP_MAIN_TASK_STACK_SIZE`). That is only about 20–25 levels on an RP2040 and about 50 on an ESP32-C6, minus what your application already uses. On microcontrollers, use the iterative scanner for untrusted input or pass a `maxDepth` that fits your stack.

**`decodeDouble`** adds about 11.8 KB of read-only tables (powers of five) and uses about 0.8 KB of stack on its slow path, which handles very long mantissas and exact halfway cases. With `--gc-sections`, none of this is linked unless you call `decodeDouble`. The rest of the library only needs 64-bit integer multiplication and division from `libgcc` on 32-bit targets.

## Supported platforms

| Configuration | Triple | Verified by |
|---|---|---|
| Linux | `aarch64-unknown-linux-gnu` | Swift Testing, native run |
| WASI Preview 1 | `wasm32-unknown-wasip1` (Embedded) | Node.js `node:wasi` |
| WebAssembly without WASI | `wasm32-unknown-none-wasm` (Embedded) | Node.js, the only import is `env.putchar` |
| ARM Cortex-M0+ (RP2040 class) | `armv6m-none-none-eabi` (Embedded) | QEMU `microbit` (Cortex-M0, same ISA) |
| RISC-V (ESP32-C6 class) | `riscv32-none-none-eabi`, `rv32imac` (Embedded) | QEMU `virt` |

The microcontroller targets are verified at the instruction-set level in QEMU, without board peripherals. The library has not yet been run on physical boards or built through the Pico SDK or ESP-IDF.

## Building and testing

The unit tests need only a Swift toolchain:

```sh
swift test
```

The full cross-target check (`Scripts/build.sh`) runs on Linux and needs:

- Swift 6.4.3 or later for Linux
- the Swift SDK for WebAssembly, installed with `swift sdk install` (it contains the Embedded SDK)
- Node.js 22 or later, to run the `.wasm` builds
- `qemu-system-arm` and `qemu-system-misc` (for `qemu-system-riscv32`)
- `gcc-arm-none-eabi` and `gcc-riscv64-unknown-elf`, only for their `libgcc.a` (64-bit arithmetic helpers); compiling and linking use `swiftc`, `clang` and `ld.lld` from the Swift toolchain

On Ubuntu 24.04 the last two items are `apt` packages. [`Scripts/ci-setup.sh`](Scripts/ci-setup.sh) installs all of them into a stock `swift:6.4.3-noble` container, as CI does. Put these tools into a container image (for example on top of `swift:6.4.3-noble`) and run the scripts through it:

```sh
Scripts/podman.sh swift test                 # unit tests on Linux
Scripts/podman.sh Scripts/build.sh all       # build and run json-probe on all five configurations
Scripts/podman.sh Scripts/build.sh armv6m    # one configuration: host | wasi | wasm-none | armv6m | rv32
```

`Scripts/podman.sh` runs a command in the image `localhost/swift-embedded-json-env:latest` (override with `IMAGE=...`) with the repository mounted at `/work`. Inside a Linux machine that already has the tools, run `Scripts/build.sh all` directly.

For Embedded targets the library is compiled with:

```
-enable-experimental-feature Embedded -enable-experimental-feature Lifetimes
-wmo -Osize -Xfrontend -function-sections -Xfrontend -disable-stack-protector
```

and linked with `--gc-sections`. `Scripts/build.sh` shows the complete commands for each target, including the bare-metal runtime in `Embedded/probe/` (startup code, `memcpy`/`memset`, semihosting output) and the linker scripts.

What the checks cover:
- **Unit tests** (Swift Testing): every error kind with exact offsets, depth 64/65 limits, agreement between both APIs and between `skipValue` and normal reading, 20,000 fuzzed documents, all decoders. `decodeDouble` is compared against the C library on 1,000,000 random inputs and 3,000 exact halfway points between adjacent `Double` values.
- **`json-probe`** runs on all five configurations: both APIs on a corpus with errors, the depth limit, all decoders, both README examples, and a recursion depth measurement.
- **No heap:** on Linux, an `LD_PRELOAD` allocation counter (`Scripts/alloc-counter.c`) sees zero allocations across all library paths; on the other targets the linked images contain no allocator calls.

## Project layout

```
Sources/EmbeddedJSON/     the library
  EmbeddedJSONScanner.swift   iterative scanner and skipValue
  Recursive.swift             parseRecursively
  Lexer.swift                 strings, numbers and literals, shared by both APIs
  JSONBytes.swift             keyEquals, string and integer decoders
  DoubleParsing.swift         decodeDouble
  Pow5Table.swift             generated by Scripts/gen-pow5.py
  JSONToken.swift, JSONError.swift
Sources/json-probe/       verification program for all targets, plus the README examples
Tests/EmbeddedJSONTests/  Swift Testing suite
Embedded/probe/           bare-metal runtime and linker scripts for wasm-none and QEMU
Scripts/                  build.sh, ci-setup.sh, podman.sh, run-wasm.mjs, alloc-counter.c, gen-pow5.py
```

## Non-goals

- **Writing JSON.** The library only reads. See the [encoding example](#example-a-swift-model-to-json) for a heap-free writer you can copy.
- **A document tree (DOM) or `Codable`.** Use the token API and map onto your own types.
- **Streaming input.** The whole document must be in one contiguous buffer.

## License

MIT. See [LICENSE](LICENSE).
