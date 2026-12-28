#!/usr/bin/env bash
# Tests the iPhone's terminal on its own, in a simulator (clients/ios/Tests/AgentTermPhoneTests).
#
#   ./scripts/test/test-phone-terminal.sh                     # the simulator "iPhone Air"
#   ./scripts/test/test-phone-terminal.sh "iPhone 17e"
#   ./scripts/test/test-phone-terminal.sh --with-app          # builds the app and its extensions too
#
# No app is installed and nothing is paired or reset, so it needs no host and
# leaves the simulator as it was. Without the simulator named, as on CI, the
# first iPhone there is.
set -euo pipefail
cd "$(dirname "$0")/../.."

WITH_APP=""
if [ "${1:-}" = --with-app ]; then WITH_APP=1; shift; fi
NAME="${1:-iPhone Air}"
command -v xcodegen >/dev/null || { echo "test-phone-terminal.sh: xcodegen is required (brew install xcodegen)" >&2; exit 1; }

DEVICE="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
phones = [d for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"].startswith("iPhone")]
named = [d for d in phones if d["name"] == sys.argv[1]]
print((named or phones or [{"udid": ""}])[0]["udid"])' "$NAME")"
[ -n "$DEVICE" ] || { echo "test-phone-terminal.sh: no iPhone simulator" >&2; exit 1; }

LOG="$(mktemp "${TMPDIR:-/tmp}/agentterm-phone.XXXXXX")"
(cd clients/ios && xcodegen generate --quiet)
XCODEBUILD=(xcodebuild -project clients/ios/AgentTerm.xcodeproj -derivedDataPath .build/ios -skipPackagePluginValidation)
run() {
    if ! "${XCODEBUILD[@]}" "$@" > "$LOG" 2>&1; then
        grep -E "error:|failed" "$LOG" | sort -u | cut -c1-400 | head -40 >&2 || tail -20 "$LOG" >&2
        echo "test-phone-terminal.sh: failed, full log in $LOG" >&2
        exit 1
    fi
}
if [ -n "$WITH_APP" ]; then
    run -scheme AgentTerm -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build-for-testing
    echo "The iPhone app builds."
fi
run -scheme AgentTermPhoneTests -destination "platform=iOS Simulator,id=$DEVICE" CODE_SIGNING_ALLOWED=NO test
grep -E "Executed [1-9][0-9]* test" "$LOG" | tail -1 || { echo "test-phone-terminal.sh: no test ran, full log in $LOG" >&2; exit 1; }
rm -f "$LOG"
