#!/usr/bin/env bash
# Runs the Mac app's UI tests: the app is started against a host of its own,
# with stand-in agents, and driven through accessibility.
#
#   ./scripts/test/test-mac.sh                # all of them
#   ./scripts/test/test-mac.sh TabsTests      # one class, or any name `swift test --filter` takes
#   SHOTS=/some/folder ./scripts/test/test-mac.sh   # a picture of the window for each test that fails
#   SHOTS=/some/folder ALL_SHOTS=1 ./scripts/test/test-mac.sh   # one for each test, at its end
#   BEHIND=1 ./scripts/test/test-mac.sh       # while someone works at this Mac: the app takes neither
#                                        # the keyboard nor their display; tests that need it in front are skipped
#
# The terminal this runs in has to be allowed under System Settings >
# Privacy & Security > Accessibility. No pointer is moved and no key is sent:
# the tests press and read the app's own elements, as VoiceOver does.
# Nothing of the installed app is touched: the host, its port, its state,
# the home folder and the app's preferences are all the tests' own.
set -euo pipefail

cd "$(dirname "$0")/../.."
# None of the installed app's variables reaches the tests (#207).
source scripts/lib/own-environment.sh
own_environment AGENTTERM_REAL_AGENTS AGENTTERM_MAC_UI_PORT AGENTTERM_FLOOD_FILE AGENTTERM_HEAP_DIR
swift build --build-tests
export AGENTTERM_MAC_UI=1
# Some tests need the app bundle (HostReleaseTests): built here, never into
# dist/ where a copy may be running, under an identifier of its own so that
# its preferences are the tests' only.
# Always: a filter that names one of its tests by itself would skip it.
TEST_BUNDLE_DIR="$PWD/.build/uitest-app"
CONFIG=debug OUT="$TEST_BUNDLE_DIR" IDENTIFIER=com.manhpham.agentterm.uitest ./scripts/build/bundle-mac.sh > /dev/null
export AGENTTERM_TEST_BUNDLE="$TEST_BUNDLE_DIR/AgentTerm Dev.app"
if [ -n "${SHOTS:-}" ]; then mkdir -p "$SHOTS"; export AGENTTERM_SHOT_DIR="$SHOTS"; fi
if [ -n "${ALL_SHOTS:-}" ]; then export AGENTTERM_SHOT_ALWAYS=1; fi
if [ -n "${BEHIND:-}" ]; then export AGENTTERM_UI_BEHIND=1; fi
# MEASURE=1 runs the measurements of the app's main thread (#21), which the
# tests otherwise skip, and prints their figures: nothing fails on a figure.
if [ -n "${MEASURE:-}" ]; then export AGENTTERM_MEASURE_UI=1; fi
# RELEASE_APP=1 runs the tests on a release build of the app (#178), for
# figures of the build users run; the host and the tests stay debug.
if [ -n "${RELEASE_APP:-}" ]; then swift build -c release --product AgentTermMac > /dev/null; swift build -c release --product agenttermd > /dev/null; export AGENTTERM_RELEASE_APP=1; fi
FILTER="AgentTermMacUITests"
if [ -n "${1:-}" ]; then FILTER="AgentTermMacUITests\..*$1"; fi
# The half of the test with the iPhone app is run by test-both.sh.
LOG="$(mktemp)"
# Stopped in the middle, by Control-C or by `kill`, the run ends what its
# tests started, apps and hosts included: left behind, the app bundled for
# the tests and its host kept a test's port, which a later run then met
# (#179). Run in the background and waited for, so that the signal is
# taken at once, not when the tests are over.
source scripts/lib/cleanup.sh
source scripts/lib/test-log.sh
TESTS=""
stop_the_tests() {
    trap - INT TERM
    if [ -n "$TESTS" ]; then
        # Every one of them: an app does not end with the test that
        # started it, nor a host with its app.
        local all alive="" pid
        all="$TESTS $(descendants_of "$TESTS" | tr '\n' ' ')"
        kill $all 2>/dev/null || true
        for _ in $(seq 1 50); do
            alive=""
            for pid in $all; do kill -0 "$pid" 2>/dev/null && alive="$alive $pid"; done
            [ -z "$alive" ] && break
            sleep 0.1
        done
        [ -n "$alive" ] && kill -9 $alive 2>/dev/null
    fi
    # And what is no longer anybody's child: a host the bundled app started.
    left_behind > /dev/null 2>&1 || true
    echo "test-mac.sh: stopped; what the tests started was ended. Log in $LOG" >&2
    exit 130
}
# What a test starts and must have ended by the time it is over: the app
# under test, its host, the bundle's processes (a host the bundled
# app started by itself), all of them told apart by their paths.
LEFT_BEHIND="$TEST_BUNDLE_DIR/|/AgentTermMacUITest( |\$)|agentterm-mac-ui-"
# Anything of them still running once the tests are over is a test that
# did not end what it started (#185): it is said, ended, and the run fails.
left_behind() {
    local left=""
    for _ in $(seq 1 50); do
        left="$(pgrep -f "$LEFT_BEHIND" || true)"
        [ -z "$left" ] && return 0
        sleep 0.1
    done
    echo "test-mac.sh: the tests left these running, now ended:" >&2
    ps -o pid=,command= -p "$(echo $left | tr ' ' ',')" | cut -c1-200 >&2 || true
    kill $left 2>/dev/null || true
    sleep 1
    pgrep -f "$LEFT_BEHIND" | xargs kill -9 2>/dev/null || true
    return 1
}
trap stop_the_tests INT TERM
swift test --skip-build --filter "$FILTER" --skip "CrossTests" > "$LOG" 2>&1 &
TESTS=$!
PASSED=0
wait "$TESTS" && PASSED=1
if ! left_behind; then
    echo "test-mac.sh: failed, full log in $LOG" >&2
    exit 1
fi
if [ "$PASSED" -eq 1 ]; then
    # A name that matches no test runs none, and tests that all skipped
    # themselves checked nothing, which `swift test` takes for a pass: it is
    # not one, and is said (#137, #309).
    if why="$(nothing_checked "$LOG")"; then
        tail -3 "$LOG" >&2
        echo "test-mac.sh: nothing was checked: $why. Full log in $LOG" >&2
        exit 1
    fi
    grep -E "^MEASURE " "$LOG" | sed 's/^MEASURE //' || true
    grep -E "Test Case .* (passed|skipped)|Executed [1-9][0-9]* test" "$LOG" | sed 's/^Test Case .-\[AgentTermMacUITests\.//; s/\]. / /' | uniq
    echo "Mac UI tests passed."
    rm -f "$LOG"
else
    # Nothing of the kind when the run ended some other way: what it said
    # last is given instead, and the log is named all the same.
    grep -E "error:|Test Case .* failed" "$LOG" | cut -c1-600 >&2 || tail -3 "$LOG" >&2
    echo "test-mac.sh: failed, full log in $LOG" >&2
    exit 1
fi
