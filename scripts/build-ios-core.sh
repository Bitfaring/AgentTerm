#!/usr/bin/env bash
# Builds the Rust core for the iPhone app. Xcode runs it before it compiles, with its own settings:
# PLATFORM_NAME, CONFIGURATION and BUILT_PRODUCTS_DIR.
set -euo pipefail

cd "$(dirname "$0")/.."
case "${PLATFORM_NAME:?is set by Xcode}" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  *) echo "error: there is no core for $PLATFORM_NAME" >&2; exit 1 ;;
esac
flags=(--locked -p agentterm-swift --target "$target")
profile=debug
if [ "${CONFIGURATION:?is set by Xcode}" = Release ]; then
  profile=release
  flags+=(--release --features release-channel)
fi

# Without Xcode's own environment: with its SDK, Cargo would build what runs on the Mac for the phone.
# The path is that of a shell, which Xcode does not have.
path="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/bin:/usr/bin:/bin"
env -i HOME="$HOME" PATH="$path" CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/target}" \
  IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}" cargo build "${flags[@]}"

mkdir -p "$BUILT_PRODUCTS_DIR/core"
cp "${CARGO_TARGET_DIR:-$PWD/target}/$target/$profile/libagentterm_swift.a" "$BUILT_PRODUCTS_DIR/core/"
