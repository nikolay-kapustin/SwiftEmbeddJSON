#!/usr/bin/env bash
# Builds and runs json-probe for every configuration. Runs INSIDE the container:
#   Scripts/podman.sh Scripts/build.sh [host|wasi|wasm-none|armv6m|rv32|all]
# Output: .build/embedded/<config>/
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
WASI_SDK=swift-6.4.3-RELEASE_wasm-embedded

CORE_SRC=(Sources/EmbeddedJSON/*.swift)
PROBE_SRC=(Sources/json-probe/*.swift)
RT=Embedded/probe/rt.c

# Common Embedded flags. Lifetimes: @_lifetime; Extern: @_extern(c) in json-probe.
EMB=(-enable-experimental-feature Embedded -enable-experimental-feature Lifetimes
     -enable-experimental-feature Extern -wmo -Osize
     -Xfrontend -function-sections -Xfrontend -disable-stack-protector)
CFLAGS=(-Os -ffreestanding -ffunction-sections -fno-builtin)
ALLOC_RE='swift_allocObject|swift_slowAlloc|swift_allocBox|posix_memalign|malloc|calloc|realloc'

hdr() { printf '\n==== %s ====\n' "$*"; }

# The library as a separate module (as a dependency), then the probe that imports it.
# $1 = output directory, then the target flags.
swift_embedded() {
  local out=$1; shift
  mkdir -p "$out"
  swiftc "$@" "${EMB[@]}" -parse-as-library -module-name EmbeddedJSON \
    -emit-module -emit-module-path "$out/EmbeddedJSON.swiftmodule" \
    -c "${CORE_SRC[@]}" -o "$out/EmbeddedJSON.o"
  swiftc "$@" "${EMB[@]}" -module-name json_probe -I "$out" \
    -c "${PROBE_SRC[@]}" -o "$out/json-probe.o"
}

check_alloc() {   # $1 = ELF/wasm; prints any allocator symbols found
  local n; n=$(llvm-nm "$1" 2>/dev/null | grep -E " ($ALLOC_RE)\$" || true)
  if [[ -z $n ]]; then echo "alloc symbols in $(basename "$1"): none"
  else echo "FAIL: alloc symbols in $(basename "$1"):"; echo "$n"; return 1; fi
}

build_host() {
  hdr "host: Linux $(uname -m), swift build (no Foundation)"
  swift build -c release --product json-probe
  local bin; bin=$(swift build -c release --show-bin-path)/json-probe
  # malloc counter: core paths run under LD_PRELOAD.
  clang -shared -fPIC -O2 Scripts/alloc-counter.c -o .build/alloc-counter.so
  LD_PRELOAD="$PWD/.build/alloc-counter.so" "$bin"
  if ldd "$bin" | grep -qi foundation; then echo "FAIL: Foundation linked"; return 1; else echo "Foundation: not linked"; fi
}

build_wasi() {
  hdr "wasi: wasm32-unknown-wasip1, Embedded (Swift SDK $WASI_SDK)"
  # --stack-first: the stack is in [0, 64 KiB) and overflow traps instead of silently corrupting data
  # (by default wasm-ld puts the stack right after the data). Only for the verification program.
  swift build -c release --swift-sdk "$WASI_SDK" --product json-probe \
    -Xlinker --stack-first -Xlinker -z -Xlinker stack-size=65536 -Xlinker --global-base=65536
  local wasm; wasm=$(swift build -c release --swift-sdk "$WASI_SDK" --show-bin-path)/json-probe.wasm
  ls -l "$wasm" | awk '{print "size:", $5, "bytes"}'
  node Scripts/run-wasm.mjs wasi "$wasm"
  check_core_objects
}

# WASI: wasi-libc itself pulls in malloc (argv, environ), and Embedded puts weak runtime
# definitions (swift_allocObject, swift_coroFrameAlloc, ...) into every module. So the
# check is not on the final .wasm but on the EmbeddedJSON objects: no library function
# may call the allocator.
check_core_objects() {
  local dir hits
  dir=$(find .build -type d -path '*webassembly-wasm32/EmbeddedJSON-t.build/Objects-normal/wasm32' | head -1)
  [[ -n $dir ]] || { echo "FAIL: EmbeddedJSON WASI objects not found"; return 1; }
  hits=$(for f in "$dir"/*.o; do
      llvm-objdump -dr --no-show-raw-insn "$f" |
        awk '/^[0-9a-f]+ </{fn=$2} /R_WASM_FUNCTION_INDEX_LEB/{print fn, $NF}'
    done | grep -E "($ALLOC_RE|swift_coroFrameAlloc)\\+0" | grep 'EmbeddedJSON' || true)
  if [[ -z $hits ]]; then echo "allocator calls from EmbeddedJSON functions (WASI objects): none"
  else echo "FAIL: allocator calls from EmbeddedJSON:"; echo "$hits"; return 1; fi
}

build_wasm_none() {
  local out=.build/embedded/wasm-none
  hdr "wasm-none: wasm32-unknown-none-wasm (freestanding, no WASI)"
  swift_embedded "$out" -target wasm32-unknown-none-wasm
  clang --target=wasm32-unknown-unknown "${CFLAGS[@]}" -c "$RT" -o "$out/rt.o"
  wasm-ld --no-entry --gc-sections --allow-undefined-file=/dev/null --stack-first -z stack-size=65536 \
    "$out/json-probe.o" "$out/EmbeddedJSON.o" "$out/rt.o" -o "$out/json-probe.wasm"
  ls -l "$out/json-probe.wasm" | awk '{print "size:", $5, "bytes"}'
  node Scripts/run-wasm.mjs none "$out/json-probe.wasm"
  check_alloc "$out/json-probe.wasm"
}

build_armv6m() {
  local out=.build/embedded/armv6m
  hdr "armv6m: armv6m-none-none-eabi (RP2040 = Cortex-M0+), run on QEMU microbit (Cortex-M0)"
  swift_embedded "$out" -target armv6m-none-none-eabi
  clang --target=armv6m-none-eabi -mthumb "${CFLAGS[@]}" -c "$RT" -o "$out/rt.o"
  # libgcc multilib thumb/v6-m/nofp: division and 64-bit arithmetic (__aeabi_uidiv, __aeabi_lmul...)
  local libgcc; libgcc=$(arm-none-eabi-gcc -mthumb -mcpu=cortex-m0plus -print-libgcc-file-name)
  ld.lld -T Embedded/probe/arm.ld --gc-sections -e start_c \
    "$out/json-probe.o" "$out/EmbeddedJSON.o" "$out/rt.o" "$libgcc" -o "$out/json-probe.elf"
  size "$out/json-probe.elf" | tail -1 | awk '{print "text:", $1, "data:", $2, "bss:", $3}'
  timeout 30 qemu-system-arm -M microbit -nographic \
    -semihosting-config enable=on,target=native -kernel "$out/json-probe.elf"
  check_alloc "$out/json-probe.elf"
}

build_rv32() {
  local out=.build/embedded/rv32
  local march=rv32imac_zicsr_zifencei
  hdr "rv32: riscv32-none-none-eabi -march=$march (ESP32-C6), run on QEMU virt"
  swift_embedded "$out" -target riscv32-none-none-eabi -Xcc -march=$march -Xcc -mabi=ilp32
  clang --target=riscv32-none-elf -march=$march -mabi=ilp32 -mno-relax "${CFLAGS[@]}" -c "$RT" -o "$out/rt.o"
  local libgcc; libgcc=$(riscv64-unknown-elf-gcc -march=rv32imac -mabi=ilp32 -print-libgcc-file-name)
  ld.lld -T Embedded/probe/rv.ld --gc-sections -e _start \
    "$out/json-probe.o" "$out/EmbeddedJSON.o" "$out/rt.o" "$libgcc" -o "$out/json-probe.elf"
  size "$out/json-probe.elf" | tail -1 | awk '{print "text:", $1, "data:", $2, "bss:", $3}'
  timeout 30 qemu-system-riscv32 -M virt -cpu rv32 -bios none -nographic \
    -semihosting-config enable=on,target=native -kernel "$out/json-probe.elf"
  check_alloc "$out/json-probe.elf"
}

case "${1:-all}" in
  host) build_host ;;
  wasi) build_wasi ;;
  wasm-none) build_wasm_none ;;
  armv6m) build_armv6m ;;
  rv32) build_rv32 ;;
  all) build_host; build_wasi; build_wasm_none; build_armv6m; build_rv32 ;;
  *) echo "usage: $0 [host|wasi|wasm-none|armv6m|rv32|all]"; exit 2 ;;
esac
