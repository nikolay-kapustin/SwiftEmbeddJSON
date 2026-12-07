#!/usr/bin/env bash
# Runs a command in the project container from the repository root:
#   Scripts/podman.sh swift test
#   Scripts/podman.sh Scripts/build.sh all
set -euo pipefail
IMAGE=${IMAGE:-localhost/swift-embedded-json-env:latest}
cd "$(dirname "$0")/.."
exec podman run --rm -v "$PWD":/work -w /work "$IMAGE" "$@"
