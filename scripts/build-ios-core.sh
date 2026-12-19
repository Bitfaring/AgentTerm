#!/usr/bin/env bash
# Builds the Rust core for the iPhone app: the client half of at-ffi only (no emulator, no PTY,
# DESIGN section 3), as a static library per platform.
#   scripts/build-ios-core.sh                  -> device and simulator
#   scripts/build-ios-core.sh iphonesimulator  -> one platform (what Xcode's build phase passes)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
platform="${1:-all}"

case "$platform" in
  iphoneos) targets=(aarch64-apple-ios) ;;
  iphonesimulator) targets=(aarch64-apple-ios-sim) ;;
  all) targets=(aarch64-apple-ios aarch64-apple-ios-sim) ;;
  *)
    echo "usage: $0 [iphoneos|iphonesimulator]" >&2
    exit 2
    ;;
esac

# Xcode runs this with its own environment: cargo may not be on PATH, and an iOS SDKROOT breaks
# the build scripts, which run on the Mac.
export PATH="$HOME/.cargo/bin:$PATH"
unset SDKROOT
export IPHONEOS_DEPLOYMENT_TARGET=17.0

cd "$root/core"
for target in "${targets[@]}"; do
  cargo build --release -p at-ffi --no-default-features --target "$target"
done
