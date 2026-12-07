// Output without String: putchar from libc (host, WASI) or from Embedded/probe/rt.c (wasm-none, MCU).
// The functions live outside main.swift so they are not isolated to the MainActor
// (in Embedded WASI a closure from top-level code triggers an executor check).

import EmbeddedJSON

@_extern(c, "putchar") func putchar(_ c: Int32) -> Int32

func put(_ s: StaticString) {
    s.withUTF8Buffer { for b in $0 { _ = putchar(Int32(b)) } }
}

func put(_ v: Int) {
    if v < 0 { _ = putchar(45); put(-v); return }
    if v >= 10 { put(v / 10) }
    _ = putchar(Int32(48 + v % 10))
}

func line(_ label: StaticString, _ v: Int) { put(label); put(v); _ = putchar(10) }

/// Key comparison with a `StaticString` on the target platform.
/// The second key is written as "n\u{5C}u0061me" (\u{5C} in a Swift literal is a backslash).
func checkKeyEquals() -> Bool {
    let doc: StaticString = "{\"name\":1,\"n\u{5C}u0061me\":2}"
    return doc.withUTF8Buffer { buf in
        let span = Span(_unsafeElements: buf)
        return JSONBytes.keyEquals(span.extracting(2..<6), "name")
            && !JSONBytes.keyEquals(span.extracting(11..<20), "name")
            && !JSONBytes.keyEquals(span.extracting(2..<6), "nam")
    }
}

func runProbe() -> Int32 {
    put("EmbeddedJSON probe (stage 4: core, decoders, recursion depth)\n")
    line("Int bits                           = ", Int.bitWidth)
    line("EmbeddedJSONScanner size           = ", MemoryLayout<EmbeddedJSONScanner>.size)
    line("                    stride         = ", MemoryLayout<EmbeddedJSONScanner>.stride)
    line("                    alignment      = ", MemoryLayout<EmbeddedJSONScanner>.alignment)
    line("JSONToken size                     = ", MemoryLayout<JSONToken>.size)
    line("          stride                   = ", MemoryLayout<JSONToken>.stride)
    line("JSONError size                     = ", MemoryLayout<JSONError>.size)
    line("Scanner.maxDepth                   = ", EmbeddedJSONScanner.maxDepth)
    let ok = checkKeyEquals()
    put(ok ? "keyEquals: OK\n" : "keyEquals: FAIL\n")
    let encOK = checkEncode()
    put(encOK ? "encode: OK\n" : "encode: FAIL\n")
    let coreOK = checkCore()
    put(coreOK ? "core: OK\n" : "core: FAIL\n")
    let decOK = checkDecoders()
    put(decOK ? "decoders: OK\n" : "decoders: FAIL\n")
    let recOK = checkRecursion()
    put(recOK ? "recursion: OK\n" : "recursion: FAIL\n")
    let allocOK = checkAllocations()
    put(allocOK ? "allocations: OK\n" : "allocations: FAIL\n")
    return ok && encOK && coreOK && decOK && recOK && allocOK ? 0 : 1
}
