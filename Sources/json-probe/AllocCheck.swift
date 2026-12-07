// Linux: number of heap allocations on core paths (LD_PRELOAD Scripts/alloc-counter.c).
// On Embedded targets the absence of an allocator is checked via image symbols (build.sh).
import EmbeddedJSON

#if !hasFeature(Embedded) && canImport(Glibc)
import Glibc

typealias CounterFn = @convention(c) () -> Int

func allocCounter() -> CounterFn? {
    guard let sym = dlsym(nil, "alloc_counter_value") else { return nil }   // nil = RTLD_DEFAULT
    return unsafeBitCast(sym, to: CounterFn.self)
}

/// All core paths: both APIs on a corpus with errors, skipValue, the 64 limit, decoders,
/// recursion 1,000 deep. Output only on failure.
func exerciseCore() -> Bool {
    checkKeyEquals() && checkCore() && checkDecoders() && runDepth(1_000).ok
}

func checkAllocations() -> Bool {
    guard let counter = allocCounter() else {
        put("alloc counter: not preloaded (run with LD_PRELOAD=.build/alloc-counter.so)\n")
        return true
    }
    let c0 = counter()
    _ = exerciseCore()                                  // 1st pass: one-time runtime allocations
    let c1 = counter()
    let ok = exerciseCore()                             // 2nd pass: must be heap-free
    let c2 = counter()

    // Control: the counter really sees Swift allocations.
    var control = ContiguousArray<UInt8>(repeating: 1, count: deepCapacity)
    control[deepCapacity - 1] = 2
    let c3 = counter()

    line("heap allocations, 1st pass         = ", c1 - c0)
    line("heap allocations, 2nd pass         = ", c2 - c1)
    line("control (ContiguousArray) allocs   = ", c3 - c2)
    return ok && c2 == c1 && c3 > c2 && control[deepCapacity - 1] == 2
}
#else
func checkAllocations() -> Bool { true }
#endif
