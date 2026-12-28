#!/usr/bin/env bash
# Finds Swift code that nothing uses, with Periphery.
#
#   ./scripts/check/unused-code.sh
#
# Both sides are looked at: the package as the Mac builds it, with the host
# and the tests, and the iPhone app. What they share is reported only when
# neither of them uses it. Code that has to stay all the same is told so
# where it is: `// periphery:ignore`, with the reason.
set -euo pipefail
cd "$(dirname "$0")/../.."

command -v periphery >/dev/null || { echo "unused-code.sh: periphery is required (brew install periphery)" >&2; exit 1; }
command -v xcodegen >/dev/null || { echo "unused-code.sh: xcodegen is required (brew install xcodegen)" >&2; exit 1; }

OUT="$(mktemp -d "${TMPDIR:-/tmp}/agentterm-unused.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
OPTIONS=(--skip-build --retain-swift-ui-previews --retain-objc-accessible --retain-codable-properties --disable-redundant-public-analysis
    --relative-results --disable-update-check --quiet)

# build <what> <command...>: its output only when it fails.
build() {
    local what="$1"
    shift
    if ! "$@" > "$OUT/build.log" 2>&1; then
        grep -E "error:" "$OUT/build.log" | head -20 >&2 || tail -20 "$OUT/build.log" >&2
        echo "unused-code.sh: building $what failed" >&2
        exit 1
    fi
}

# findings <name> <periphery options...>: one "file:line:column: what" a line.
# A scan that did not work must not pass for one that found nothing.
findings() {
    local name="$1"
    shift
    if ! periphery scan "${OPTIONS[@]}" "$@" > "$OUT/$name.txt" 2>&1; then
        tail -5 "$OUT/$name.txt" >&2
        echo "unused-code.sh: looking through $name failed" >&2
        exit 1
    fi
    { grep -E '^[^ ]+:[0-9]+:[0-9]+: warning: ' "$OUT/$name.txt" || true; } | sed 's/ warning: / /' | sort -u > "$OUT/$name"
}

# Build folders of their own: the usual one of the package has no index.
build "the package" swift build --build-tests --scratch-path .build/periphery --enable-index-store
INDEX="$(find .build/periphery -type d -path '*index/store' | head -1)"
[ -n "$INDEX" ] || { echo "unused-code.sh: the package's build left no index" >&2; exit 1; }
(cd clients/ios && xcodegen generate --quiet)
build "the iPhone app" xcodebuild -project clients/ios/AgentTerm.xcodeproj -scheme AgentTerm -destination "generic/platform=iOS Simulator" \
    -derivedDataPath .build/periphery-ios -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=YES build-for-testing

findings mac --index-store-path "$INDEX"
findings iphone --project clients/ios/AgentTerm.xcodeproj --schemes AgentTerm --index-store-path .build/periphery-ios/Index.noindex/DataStore

SHARED='^clients/Sources/AgentTerm(Protocol|Client|Terminal|Telemetry|Firebase)/'
{
    grep -vE "$SHARED" "$OUT/mac" || true
    grep -vE "$SHARED" "$OUT/iphone" || true
    # The Mac's own terminal is not in the iPhone's build at all. The
    # iPhone's also answers what only the Mac asks, so it is not looked at.
    grep -E '^clients/Sources/AgentTermTerminal/Mac/' "$OUT/mac" || true
    comm -12 "$OUT/mac" "$OUT/iphone"
} | sort -u > "$OUT/unused"

if [ -s "$OUT/unused" ]; then
    cat "$OUT/unused"
    echo "unused-code.sh: nothing uses the code above. Delete it." >&2
    exit 1
fi
echo "No unused code."
