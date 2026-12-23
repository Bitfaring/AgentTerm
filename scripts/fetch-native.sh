#!/usr/bin/env bash
# Puts libghostty-vt, which the Rust core links, into .native (ignored by git), for macOS and Linux.
# On a Mac it is the official build, for macOS, iOS and the iOS simulator. There is none for Linux
# and Android: those are built from the official source, with a Zig that is used for nothing else.
# Downloads are pinned by SHA-256, so a changed one is never used.
#
#   scripts/fetch-native.sh            for this computer (and for iOS, on a Mac)
#   scripts/fetch-native.sh android    for Android, on Linux and on a Mac
set -euo pipefail

readonly VERSION="1.1.0"
readonly ZIG_VERSION="0.17.0"
readonly MINIMUM_ANDROID_API=26
readonly RELEASE="https://release.files.ghostty.org/libghostty-vt/$VERSION"
readonly XCFRAMEWORK_SHA256="b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a"
readonly SOURCE_SHA256="e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570"
readonly PACKAGES_SHA256="a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8"
readonly ZIG_X86_64_SHA256="1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026"
readonly ZIG_AARCH64_SHA256="9e8d11661d4ae3bd57702a3832781e23ad151dde5798e16a5ccd503f65234ff8"
readonly ZIG_MAC_SHA256="b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a"

native="$(cd "$(dirname "$0")/.." && pwd)/.native"
work=""

clean_up() {
  if [ -n "$work" ]; then rm -rf "$work"; fi
}
trap clean_up EXIT

sha256_of() {
  if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1
}

# download <url> <sha256> <file>
download() {
  echo "Downloading $1"
  # Goes on where a connection was lost: a slow one never brings the largest of them in one piece.
  curl -fsSL --retry 20 --retry-all-errors --retry-delay 2 --speed-limit 1000 --speed-time 30 -C - -o "$3" "$1"
  local actual
  actual="$(sha256_of "$3")"
  if [ "$actual" != "$2" ]; then
    echo "$1: the download's SHA-256 is $actual, not the pinned one" >&2
    exit 1
  fi
}

# put <library> <system> <architecture>
put() {
  local folder="$native/ghostty-vt-$2/$3"
  mkdir -p "$folder"
  cp "$1" "$folder/libghostty-vt.a"
  echo "libghostty-vt $VERSION for $2 $3 is in $folder"
}

fetch_for_apple() {
  download "$RELEASE/ghostty-vt-$VERSION.xcframework.zip" "$XCFRAMEWORK_SHA256" "$work/xcframework.zip"
  ditto -x -k "$work/xcframework.zip" "$work"
  local framework="$work/ghostty-vt.xcframework" architecture
  # One processor in each file, which is what Rust links.
  for architecture in arm64 x86_64; do
    lipo "$framework/macos-arm64_x86_64/libghostty-vt.a" -thin "$architecture" -output "$work/$architecture.a"
    put "$work/$architecture.a" macos "${architecture/arm64/aarch64}"
  done
  put "$framework/ios-arm64/libghostty-vt-fat.a" ios aarch64
  put "$framework/ios-arm64-simulator/libghostty-vt-fat.a" ios-simulator aarch64
}

# build <system> <architecture>, from the source. Needs the Android NDK for Android.
build() {
  local system="$1" architecture="$2" zig zig_sha256
  case "$(uname -s) $(uname -m)" in
    "Linux x86_64") zig=x86_64-linux zig_sha256="$ZIG_X86_64_SHA256" ;;
    "Linux aarch64") zig=aarch64-linux zig_sha256="$ZIG_AARCH64_SHA256" ;;
    "Darwin arm64") zig=aarch64-macos zig_sha256="$ZIG_MAC_SHA256" ;;
    *) echo "It is not built on $(uname -s) $(uname -m)" >&2; exit 1 ;;
  esac
  zig="zig-$zig-$ZIG_VERSION"
  download "https://ziglang.org/download/$ZIG_VERSION/$zig.tar.xz" "$zig_sha256" "$work/zig.tar.xz"
  download "$RELEASE/libghostty-vt-$VERSION.tar.gz" "$SOURCE_SHA256" "$work/source.tar.gz"
  download "$RELEASE/libghostty-vt-$VERSION-deps.tar.gz" "$PACKAGES_SHA256" "$work/packages.tar.gz"
  local archive target
  for archive in zig.tar.xz source.tar.gz packages.tar.gz; do tar -xf "$work/$archive" -C "$work"; done
  case "$system" in
    android) target="$architecture-linux-android.$MINIMUM_ANDROID_API" ;;
    linux) target="$architecture-linux-gnu" ;;
  esac
  # With its target named it is for any processor of that kind, not only for the one it is built on.
  (cd "$work/libghostty-vt-$VERSION" &&
    ZIG_GLOBAL_CACHE_DIR="$work/zig-cache" "$work/$zig/zig" build -Demit-lib-vt "-Dtarget=$target" \
      -Doptimize=ReleaseFast -Dstrip=true --system "$work/libghostty-vt-$VERSION-deps" --prefix "$work/out")
  put "$work/out/lib/libghostty-vt.a" "$system" "$architecture"
}

wanted="${1:-$(uname -s)}"
stamp="$native/ghostty-vt.$wanted.version"
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$VERSION" ]; then
  echo "libghostty-vt $VERSION for $wanted: already here"
  exit 0
fi
mkdir -p "$native"
work="$(mktemp -d "$native/work.XXXXXX")"
case "$wanted" in
  Darwin) fetch_for_apple ;;
  Linux) build linux "$(uname -m)" ;;
  android)
    : "${ANDROID_NDK_HOME:?names the folder of the Android NDK}"
    build android aarch64
    ;;
  *) echo "Usage: scripts/fetch-native.sh [android]. On Windows it is scripts/fetch-native.ps1" >&2; exit 1 ;;
esac
echo "$VERSION" >"$stamp"
