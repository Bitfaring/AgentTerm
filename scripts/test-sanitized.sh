#!/usr/bin/env bash
# Runs the package's tests with one of the compiler's sanitizers, which
# stops at mistakes a test that passes does not show.
#
#   ./scripts/test-sanitized.sh thread     # two threads at one value
#   ./scripts/test-sanitized.sh address    # memory used after it was freed, or past its end
#   ./scripts/test-sanitized.sh thread PTYProcessTests    # only some, as --filter takes
set -euo pipefail
cd "$(dirname "$0")/.."

SANITIZER="${1:-}"
case "$SANITIZER" in address | thread) ;; *) echo "usage: test-sanitized.sh address|thread [filter]" >&2; exit 2 ;; esac
WHICH=(--skip AgentTermMacUITests)
[ -z "${2:-}" ] || WHICH+=(--filter "$2")

LOG="$(mktemp "${TMPDIR:-/tmp}/agentterm-$SANITIZER.XXXXXX")"
STATUS=0
swift test --sanitize="$SANITIZER" --scratch-path ".build/$SANITIZER" "${WHICH[@]}" > "$LOG" 2>&1 || STATUS=$?
# What a sanitizer reports does not always fail the test it is found in.
if grep -qE "(WARNING|ERROR): (Thread|Address)Sanitizer" "$LOG"; then
    grep -A24 -E "(WARNING|ERROR): (Thread|Address)Sanitizer" "$LOG" | cut -c1-200 | head -120 >&2
    grep "^SUMMARY:" "$LOG" | sort | uniq -c >&2
    STATUS=1
fi
if [ "$STATUS" != 0 ]; then
    grep -E "error: |crashed|unexpected signal" "$LOG" | sort -u | cut -c1-300 | head -40 >&2 || tail -20 "$LOG" >&2
    echo "test-sanitized.sh: failed, full log in $LOG" >&2
    exit 1
fi
grep -E "Executed [1-9][0-9]* tests?" "$LOG" | tail -1 || { echo "test-sanitized.sh: no test ran, full log in $LOG" >&2; exit 1; }
rm -f "$LOG"
