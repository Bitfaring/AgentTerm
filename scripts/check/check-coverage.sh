#!/usr/bin/env bash
# Fails when the tests reach less of the code than they did.
#
#   ./scripts/check/check-coverage.sh            # runs the tests, then checks
#   ./scripts/check/check-coverage.sh --no-run   # checks what the last run left
#
# Only what `swift test` can reach is counted: the protocol, the client, the
# host and the terminal. The Mac app's windows and the iPhone app are tested
# by driving them (docs/TESTING.md), which leaves no figures. The least each
# may have is a little under what it has; raise it when it has more.
set -euo pipefail
cd "$(dirname "$0")/../.."

BUILD=.build/coverage
PROFILES=$BUILD/profiles
REPORT=$BUILD/coverage.json
if [ "${1:-}" != --no-run ]; then
    swift build --build-tests --enable-code-coverage --scratch-path "$BUILD"
    PRODUCTS="$(swift build --show-bin-path --scratch-path "$BUILD")"
    rm -rf "$PROFILES"
    mkdir -p "$PROFILES"
    objects=()
    for bundle in "$PRODUCTS"/*Tests.xctest; do
        name="$(basename "$bundle" .xctest)"
        [ "$name" != AgentTermMacUITests ] || continue
        LLVM_PROFILE_FILE="$PWD/$PROFILES/%p-%m.profraw" xcrun xctest "$bundle"
        objects+=(-object "$bundle/Contents/MacOS/$name")
    done
    [ ${#objects[@]} -gt 0 ] || { echo "check-coverage.sh: no tests in $PRODUCTS" >&2; exit 1; }
    # Merged here and not by `swift test`, which gives up over one file that
    # is cut short: the tests kill hosts on purpose, some as they write theirs.
    xcrun llvm-profdata merge -sparse --failure-mode=all "$PROFILES"/*.profraw -o "$BUILD/coverage.profdata"
    xcrun llvm-cov export -summary-only -instr-profile "$BUILD/coverage.profdata" "${objects[@]}" > "$REPORT"
fi
[ -s "$REPORT" ] || { echo "check-coverage.sh: no figures at $REPORT" >&2; exit 1; }

python3 - "$REPORT" "$PWD/clients/Sources/" <<'PYTHON'
import json, sys

least = {"AgentTermProtocol": 90, "AgentTermClient": 78, "AgentTermHost": 89, "AgentTermTerminal": 54}
report, sources = sys.argv[1:]
lines = {name: [0, 0] for name in least}
for file in json.load(open(report))["data"][0]["files"]:
    name = file["filename"].removeprefix(sources).split("/")[0]
    if name in lines:
        lines[name][0] += file["summary"]["lines"]["covered"]
        lines[name][1] += file["summary"]["lines"]["count"]
failed = False
for name, (covered, count) in lines.items():
    share = 100 * covered / count if count else 0
    print(f"{name}: {share:.1f}% of {count} lines (at least {least[name]}%)")
    if share < least[name]:
        print(f"::error::the tests reach {share:.1f}% of {name}, less than {least[name]}%")
        failed = True
sys.exit(failed)
PYTHON
