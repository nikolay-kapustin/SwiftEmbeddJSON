@_extern(c, "sh_putc") func sh_putc(_ c: UInt8)
@_extern(c, "sh_exit") func sh_exit(_ code: Int32)

func sum(_ s: Span<UInt8>) -> Int { var r = 0; for i in s.indices { r &+= Int(s[i]) }; return r }

@_cdecl("swift_main") public func swiftMain() {
  let a: InlineArray<4, UInt8> = [1, 2, 3, 4]
  let ok = sum(a.span) == 10
  for c in (ok ? "OK\n" : "FAIL\n").utf8 { sh_putc(c) }
  sh_exit(ok ? 0 : 1)
}
