#!/usr/bin/env bash
# Installs the tools Scripts/build.sh needs into a stock swift:6.4.3-noble container (as root).
# Used by CI (.github/workflows/test.yml); also works for a local throwaway container:
#   podman run --rm -v "$PWD":/work -w /work swift:6.4.3-noble \
#     bash -c 'Scripts/ci-setup.sh && Scripts/build.sh all'
set -euo pipefail

SWIFT_WASM_SDK_URL=https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz
SWIFT_WASM_SDK_SHA256=5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12
NODE_VERSION=v24.22.3

export DEBIAN_FRONTEND=noninteractive
apt-get update
# QEMU runs the bare-metal images; the GCC cross packages are needed only for their libgcc.a.
apt-get install -y --no-install-recommends \
  curl ca-certificates xz-utils \
  qemu-system-arm qemu-system-misc \
  gcc-arm-none-eabi gcc-riscv64-unknown-elf
rm -rf /var/lib/apt/lists/*

# Swift SDK for WebAssembly (contains both the regular and the embedded SDK)
swift sdk install "$SWIFT_WASM_SDK_URL" --checksum "$SWIFT_WASM_SDK_SHA256"

# Node.js runs the .wasm builds (official binary archive, SHA256 verified)
case "$(uname -m)" in aarch64) na=arm64 ;; x86_64) na=x64 ;; *) echo "unsupported arch"; exit 1 ;; esac
f="node-${NODE_VERSION}-linux-${na}.tar.xz"
tmp=$(mktemp -d)
curl -fsSL "https://nodejs.org/dist/${NODE_VERSION}/${f}" -o "$tmp/$f"
curl -fsSL "https://nodejs.org/dist/${NODE_VERSION}/SHASUMS256.txt" -o "$tmp/SHASUMS256.txt"
(cd "$tmp" && grep " ${f}\$" SHASUMS256.txt | sha256sum -c -)
tar -xJf "$tmp/$f" -C /usr/local --strip-components=1
rm -rf "$tmp"

swift --version
swift sdk list
node --version
qemu-system-arm --version | head -1
qemu-system-riscv32 --version | head -1
