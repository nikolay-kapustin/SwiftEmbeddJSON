#!/usr/bin/env bash
# Checks the chain Embedded Swift -> bare-metal ELF -> QEMU (armv6m and rv32imac).
# Run from the project root:
#   podman run --rm -v "$PWD":/work -w /work localhost/swift-embedded-json-env:latest Embedded/qemu-probe/run.sh
set -euo pipefail
cd "$(dirname "$0")"; out=.build; mkdir -p "$out"
EMB="-enable-experimental-feature Embedded -enable-experimental-feature Extern -wmo -parse-as-library -Osize \
     -Xfrontend -function-sections -Xfrontend -disable-stack-protector"
CF="-Os -ffreestanding -ffunction-sections -fno-builtin"
QS="-nographic -semihosting-config enable=on,target=native"

echo "== armv6m-none-none-eabi (qemu microbit, Cortex-M0; RP2040 = Cortex-M0+)"
swiftc -target armv6m-none-none-eabi $EMB -c main.swift -o $out/arm-main.o
clang --target=armv6m-none-eabi -mthumb $CF -c rt.c -o $out/arm-rt.o
ld.lld -T arm.ld --gc-sections -e reset $out/arm-main.o $out/arm-rt.o -o $out/arm.elf
timeout 20 qemu-system-arm -M microbit $QS -kernel $out/arm.elf

echo "== riscv32-none-none-eabi rv32imac (qemu virt; ESP32-C6 = rv32imac)"
RV="-march=rv32imac_zicsr_zifencei -mabi=ilp32"
swiftc -target riscv32-none-none-eabi $EMB -Xcc -march=rv32imac_zicsr_zifencei -Xcc -mabi=ilp32 -c main.swift -o $out/rv-main.o
clang --target=riscv32-none-elf $RV -mno-relax $CF -c rt.c -o $out/rv-rt.o
ld.lld -T rv.ld --gc-sections -e _start $out/rv-main.o $out/rv-rt.o -o $out/rv.elf
timeout 20 qemu-system-riscv32 -M virt -cpu rv32 -bios none $QS -kernel $out/rv.elf

echo "== allocator symbols in the ELF (expected 0)"
for f in $out/arm.elf $out/rv.elf; do
  n=$(llvm-nm "$f" | grep -cE 'swift_allocObject|swift_slowAlloc|posix_memalign|malloc' || true); echo "$f: $n"
done
