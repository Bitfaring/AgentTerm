#!/usr/bin/env bash
# Runs the package's tests with one of the compiler's sanitizers, which
# stops at mistakes a test that passes does not show.
#
#   ./scripts/test/test-sanitized.sh thread     # two threads at one value
#   ./scripts/test/test-sanitized.sh address    # memory used after it was freed, or past its end
#   ./scripts/test/test-sanitized.sh thread PTYProcessTests    # only some, as --filter takes
set -euo pipefail
cd "$(dirname "$0")/../.."

SANITIZER="${1:-}"
case "$SANITIZER" in address | thread) ;; *) echo "usage: test-sanitized.sh address|thread [filter]" >&2; exit 2 ;; esac
WHICH=(--skip AgentTermMacUITests)
[ -z "${2:-}" ] || WHICH+=(--filter "$2")

LOG="$(mktemp "${TMPDIR:-/tmp}/agentterm-$SANITIZER.XXXXXX")"
STATUS=0

# The processes a process started, and theirs.
descendants() {
    local child
    for child in $(pgrep -P "$1"); do
        echo "$child"
        descendants "$child"
    done
}

swift test --sanitize="$SANITIZER" --scratch-path ".build/$SANITIZER" "${WHICH[@]}" > "$LOG" 2>&1 &
TESTS=$!
# A test that waits forever says nothing by itself: which one it is, and
# where its threads are, is shown before it is stopped. Without this a CI job
# runs into its time limit and leaves no trace of why.
QUIET_LIMIT="${QUIET_LIMIT:-600}"
while kill -0 "$TESTS" 2>/dev/null; do
    sleep 5
    if [ $(($(date +%s) - $(stat -f %m "$LOG"))) -ge "$QUIET_LIMIT" ]; then
        # The log is written in blocks, so its end may be from some tests
        # before: which one waits is in the call graph.
        echo "test-sanitized.sh: nothing happened for $QUIET_LIMIT s, some time after:" >&2
        tail -5 "$LOG" | cut -c1-300 >&2
        RUNNING="$(descendants "$TESTS")"
        for process in $RUNNING; do
            case "$(ps -o comm= -p "$process")" in
                *xctest | *agenttermd) sample "$process" 2 2>/dev/null | sed -n '/^Call graph/,/^Total number/p' | cut -c1-220 | head -250 >&2 ;;
            esac
        done
        # shellcheck disable=SC2086 # one word for each process
        kill -9 "$TESTS" $RUNNING 2>/dev/null || true
        break
    fi
done
wait "$TESTS" 2>/dev/null || STATUS=$?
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
