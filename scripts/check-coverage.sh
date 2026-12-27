#!/usr/bin/env bash
# Fails when the tests reach less of the code than they did.
#
#   ./scripts/check-coverage.sh            # runs the tests, then checks
#   ./scripts/check-coverage.sh --no-run   # checks what the last run left
#
# Only what `swift test` can reach is counted: the protocol, the client, the
# host and the terminal. The Mac app's windows and the iPhone app are tested
# by driving them (docs/TESTING.md), which leaves no figures. The least each
# may have is a little under what it has; raise it when it has more.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD=.build/coverage
[ "${1:-}" = --no-run ] || swift test --enable-code-coverage --scratch-path "$BUILD" --skip AgentTermMacUITests
REPORT="$(swift test --show-codecov-path --scratch-path "$BUILD")"
[ -s "$REPORT" ] || { echo "check-coverage.sh: no figures at $REPORT" >&2; exit 1; }

python3 - "$REPORT" "$PWD/Sources/" <<'PYTHON'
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
