// parseRecursively stack usage and maximum verified depth on every target.
//
// Method: the handler takes the address of a local variable on the first
// token and on the deepest one. The difference for two depths gives bytes per level without
// the constant part. Then the deepest document that fits into 90 % of the stack available
// below the current frame is parsed, and the bottom of the stack is checked against the bound.
//
// Stack bound:
// - MCU: `__stack_limit` (end of .bss) from Embedded/probe/{arm,rv}.ld, via rt.c;
// - wasm-none and WASI: linked with `--stack-first -z stack-size=65536`, stack in [0, 64 KiB);
//   overflow traps instead of silently corrupting data;
// - Linux: `RLIMIT_STACK` of the main thread (overflow gives SIGSEGV).
import EmbeddedJSON

#if !hasFeature(Embedded) && canImport(Glibc)
import Glibc
#endif

#if hasFeature(Embedded) && !os(WASI)
@_extern(c, "probe_stack_limit") func probe_stack_limit() -> UInt
#endif

// The `[[[...0...]]]` document buffer is in .bss: on the stack it would eat the measured space.
// It is stored as UInt64 words: the optimizer folds a global InlineArray of hundreds of
// thousands of UInt8 very slowly (40,001 x UInt8 takes 14 s, 400,001 over 10 minutes),
// while the same bytes as words compile instantly. All targets are little-endian.
#if arch(arm)
typealias DeepWords = InlineArray<257, UInt64>           // 2,056 B: up to 1,027 levels (microbit RAM is 16 KiB)
#elseif arch(riscv32)
typealias DeepWords = InlineArray<5_001, UInt64>         // 40 KB: up to 20,003 levels
#elseif arch(wasm32)
typealias DeepWords = InlineArray<1_001, UInt64>         // 8 KB: up to 4,003 levels
#else
typealias DeepWords = InlineArray<50_001, UInt64>        // 400 KB: up to 200,003 levels
#endif
nonisolated(unsafe) var deepWords = DeepWords(repeating: 0)

var deepCapacity: Int { deepWords.count * 8 }

func setDeepByte(_ k: Int, _ b: UInt8) {
    let shift = UInt64((k & 7) * 8)
    deepWords[k >> 3] = deepWords[k >> 3] & ~(0xFF << shift) | UInt64(b) << shift
}

@inline(never)
func stackAddress() -> Int {
    var marker: UInt8 = 0
    return withUnsafeMutablePointer(to: &marker) { Int(bitPattern: $0) }
}

/// Lower bound of the stack, or `nil` if unknown.
func stackLowerBound(top: Int) -> Int? {
#if hasFeature(Embedded) && os(WASI)
    return 0                                            // --stack-first
#elseif hasFeature(Embedded)
    return Int(bitPattern: probe_stack_limit())
#elseif canImport(Glibc)
    var lim = rlimit()
    guard getrlimit(Int32(RLIMIT_STACK.rawValue), &lim) == 0, lim.rlim_cur != rlim_t.max else { return nil }
    // The main thread stack top is slightly above top: allow 64 KiB for what is already used.
    return top - Int(lim.rlim_cur) + 65_536
#else
    return nil
#endif
}

struct DepthRun {
    var ok = false
    var first = 0                                         // address at the first token (depth 0)
    var deepest = 0                                       // address at the number at the deepest level
}

/// Parses `[` x depth, `0`, `]` x depth without a depth limit.
func runDepth(_ depth: Int) -> DepthRun {
    let n = 2 * depth + 1
    guard n <= deepCapacity else { return DepthRun() }
    for i in 0..<depth {
        setDeepByte(i, 0x5B)
        setDeepByte(depth + 1 + i, 0x5D)
    }
    setDeepByte(depth, 0x30)
    var run = DepthRun()
    var tokens = 0
    do throws(JSONError) {
        let doc = Span<UInt8>(_bytes: deepWords.span.bytes).extracting(0..<n)
        try EmbeddedJSONScanner.parseRecursively(doc) { (t: JSONToken) throws(JSONError) in
            tokens += 1
            if tokens == 1 { run.first = stackAddress() }
            if case .number = t { run.deepest = stackAddress() }
        }
        run.ok = tokens == n
    } catch {
        run.ok = false
    }
    return run
}

func checkRecursion() -> Bool {
    let top = stackAddress()
    let shallow = runDepth(20)
    let deep = runDepth(100)
    guard shallow.ok && deep.ok else { put("  FAIL: depth 20/100\n"); return false }

    let spread20 = shallow.first - shallow.deepest
    let spread100 = deep.first - deep.deepest
    let perLevel = (spread100 - spread20 + 79) / 80         // round up
    let base = spread20 - 20 * perLevel                     // constant part (handler, lexer)
    line("recursion: bytes per level         = ", perLevel)
    line("recursion: constant part, bytes    = ", base)

    let capacity = (deepCapacity - 1) / 2
    var target = capacity
    guard let bound = stackLowerBound(top: top) else {
        put("recursion: stack bound unknown, running buffer capacity\n")
        let r = runDepth(capacity)
        line("recursion: max verified depth      = ", r.ok ? capacity : 0)
        return r.ok
    }
    // Space below the measuring point: minus frames up to the first token, the handler and 1 KiB of margin.
    let available = shallow.first - bound - base - 1_024
    line("recursion: stack available, bytes  = ", available + base + 1_024)
    let fits = available * 9 / 10 / perLevel
    if fits < target { target = fits }

    let r = runDepth(target)
    let margin = r.deepest - bound
    line("recursion: max verified depth      = ", r.ok ? target : 0)
    line("recursion: bytes left at deepest   = ", margin)
    put(target == capacity ? "recursion: limited by document buffer\n" : "recursion: limited by stack (90 %)\n")
    return r.ok && margin > 0 && target >= 64
}
