#!/usr/bin/env bash
# Builds libghostty-vt from Ghostty's official release tag into core/third_party/libghostty-vt/<version>.
# The emulator is a C library built with Zig (docs/DESIGN.md, D2). Our Rust bindings are generated
# from the headers of the exact version built here, so the two never disagree.
#
#   scripts/build-libghostty-vt.sh [--target <zig target>]
set -euo pipefail

readonly VERSION="1.1.0"      # tag vt-1.1.0, 2026-12-10
readonly ZIG_SERIES="0.17."   # each libghostty-vt release needs exactly one Zig major.minor
readonly REPO="https://github.com/ghostty-org/ghostty.git"

root="$(cd "$(dirname "$0")/.." && pwd)"
target=""
if [ "${1:-}" = "--target" ]; then target="${2:?--target needs a value}"; fi

command -v zig >/dev/null || { echo "zig not found: brew install zig" >&2; exit 1; }
zig_version="$(zig version)"
case "$zig_version" in
  "$ZIG_SERIES"*) ;;
  *) echo "libghostty-vt $VERSION needs Zig ${ZIG_SERIES}x, found $zig_version" >&2; exit 1 ;;
esac

out="$root/core/third_party/libghostty-vt/$VERSION${target:+-$target}"
src="$root/core/third_party/src/ghostty-vt-$VERSION"

if [ ! -f "$src/build.zig" ]; then
  mkdir -p "$(dirname "$src")"
  git clone --quiet --depth 1 --branch "vt-$VERSION" "$REPO" "$src"
fi

args=(build -Demit-lib-vt=true -Doptimize=ReleaseFast -Dcpu=baseline -Demit-xcframework=false
      -Dapp-runtime=none --prefix "$out")
if [ -n "$target" ]; then args+=("-Dtarget=$target"); fi
(cd "$src" && zig "${args[@]}")

echo "built libghostty-vt $VERSION (commit $(git -C "$src" rev-parse --short HEAD)) into $out"
ls "$out/lib" "$out/include/ghostty"
