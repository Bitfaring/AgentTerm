#!/usr/bin/env bash
# Runs the Mac app and the iPhone app together on one host, and checks that
# each shows what the other did: sessions, an agent's own shell, and who is
# using a session.
#
#   ./scripts/test/test-both.sh                   # the simulator "iPhone Air"
#   ./scripts/test/test-both.sh "iPhone 17e"      # a simulator by name, or by UDID
#   SHOTS=/some/folder ./scripts/test/test-both.sh    # screenshots of both apps
#   BEHIND=1 ./scripts/test/test-both.sh              # while someone works at this Mac: the Mac app takes
#                                                # neither the keyboard nor their display
#
# It goes in three parts: the Mac app does things, the iPhone app finds them
# and does its own, the Mac app finds those. The Mac app is driven through
# accessibility, so the terminal this runs in has to be allowed under System
# Settings > Privacy & Security > Accessibility. Nothing of the installed
# apps is touched: the host, its port, its state, the home folder and the Mac
# app's preferences are the test's own. The keychain of the simulator the
# test runs in is reset, so anything paired in that simulator has to pair again.
set -euo pipefail

cd "$(dirname "$0")/../.."
# None of the installed app's variables reaches the tests (#207).
source scripts/lib/own-environment.sh
own_environment
command -v xcodegen >/dev/null || { echo "test-both.sh: xcodegen is not installed (brew install xcodegen)" >&2; exit 1; }
source scripts/lib/simulator.sh
source scripts/lib/cleanup.sh
source scripts/lib/test-log.sh
# It resets the simulator's keychain: never the booted one by default (#311).
choose_test_simulator "${1:-}"
hold_simulator
DEVICE="$SIM_UDID"
echo "Testing on this Mac and on $SIM_NAME ($SIM_UDID)."
PORT=7795
ports_must_be_free "$PORT"
ROOT="$(mktemp -d)"
STATE="$ROOT/state"
PROJECT="$ROOT/project"
FAKE_HOME="$ROOT/home"
AGENTS="$ROOT/agents"
# Where a shell writes its size down: the phone's list does not say it.
SIZES="$ROOT/sizes"
LOG="$(mktemp)"
# The Mac app as a bundle, under an identifier of
# its own: its preferences are not those of an AgentTerm the user runs.
IDENTIFIER=com.manhpham.agentterm.both
mkdir -p "$STATE" "$PROJECT" "$FAKE_HOME" "$AGENTS" "$SIZES"

swift build --build-tests
BIN="$(swift build --show-bin-path)"
IDENTIFIER="$IDENTIFIER" OUT="$ROOT/app" CONFIG=debug CHANNEL=dev ./scripts/build/bundle-mac.sh > "$LOG" 2>&1 || { tail -20 "$LOG" >&2; echo "test-both.sh: the Mac app did not build" >&2; exit 1; }
MAC_APP="$ROOT/app/AgentTerm Dev.app/Contents/MacOS/AgentTerm"

printf '["%s"]' "$PROJECT" > "$STATE/folders.json"
# Stand-ins for the agents: the installed ones are signed in to someone's
# accounts.
printf '#!/bin/sh\necho "stand-in claude started: $*"\nexec cat\n' > "$AGENTS/claude"
printf '#!/bin/sh\necho "stand-in codex started: $*"\nexec cat\n' > "$AGENTS/codex"
chmod +x "$AGENTS/claude" "$AGENTS/codex"

HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_STATE_DIR="$STATE" "$BIN/agenttermd" --port "$PORT" --local-only --no-account-usage --home "$FAKE_HOME" --agents "$AGENTS" > "$STATE/daemon.log" 2>&1 &
DAEMON=$!
MAC=""
cleanup() {
    local status=$?
    release_simulator
    # The app first, and gone before its host is stopped: an app that
    # loses its host starts the one in its bundle (#221).
    stop_then_remove "$MAC"
    stop_then_remove "$DAEMON"
    stop_what_is_left "$PORT" "$ROOT"
    stop_then_remove "" "$ROOT"
    defaults delete "$IDENTIFIER" >/dev/null 2>&1 || true
    exit "$status"
}
trap cleanup EXIT
for _ in $(seq 1 50); do [ -s "$STATE/token" ] && break; sleep 0.1; done
[ -s "$STATE/token" ] || { echo "test-both.sh: the host did not start" >&2; cat "$STATE/daemon.log" >&2; exit 1; }

(cd clients/ios && xcodegen generate --quiet)
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl keychain "$DEVICE" reset
software_keyboard "$DEVICE"
XCODEBUILD=(xcodebuild -project clients/ios/AgentTerm.xcodeproj -scheme AgentTerm
    -destination "platform=iOS Simulator,id=$DEVICE"
    -derivedDataPath .build/ios -skipPackagePluginValidation)
if ! "${XCODEBUILD[@]}" build-for-testing > "$LOG" 2>&1; then
    grep -E "error:|BUILD FAILED" "$LOG" | cut -c1-300 >&2 || tail -5 "$LOG" >&2
    echo "test-both.sh: build failed, full log in $LOG" >&2
    exit 1
fi

# The Mac app, starting from no preferences. A host it would start by itself
# listens on 127.0.0.1 only, as the script's own does (#221).
defaults delete "$IDENTIFIER" >/dev/null 2>&1 || true
if [ -n "${BEHIND:-}" ]; then
    # Its window on the Mac's own display, as macOS writes a place down: the
    # window, then its screen.
    FRAME="$(osascript -l JavaScript -e '
        ObjC.import("AppKit"); ObjC.import("CoreGraphics");
        const own = $.NSScreen.screens.js.find((screen) => $.CGDisplayIsBuiltin(screen.deviceDescription.objectForKey("NSScreenNumber").js));
        const room = own ? own.visibleFrame : null;
        room ? [room.origin.x, room.origin.y, Math.min(1440, room.size.width), Math.min(860, room.size.height),
            room.origin.x, room.origin.y, room.size.width, room.size.height].map(Math.trunc).join(" ") + " " : ""')"
    if [ -n "$FRAME" ]; then defaults write "$IDENTIFIER" "NSWindow Frame main" "$FRAME"; fi
    export AGENTTERM_UI_BEHIND=1 AGENTTERM_STAY_BEHIND=1
fi
HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" AGENTTERM_STATE_DIR="$STATE" AGENTTERM_PORT="$PORT" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_NO_SYSTEM_NOTIFICATIONS=1 AGENTTERM_LOCAL_ONLY=1 "$MAC_APP" > "$STATE/mac.log" 2>&1 &
MAC=$!

export AGENTTERM_CROSS_PID="$MAC" AGENTTERM_CROSS_APP="AgentTerm Dev" AGENTTERM_CROSS_PORT="$PORT" AGENTTERM_CROSS_TOKEN="$STATE/token"
export AGENTTERM_CROSS_SIZES="$SIZES" TEST_RUNNER_AGENTTERM_CROSS_SIZES="$SIZES"
if [ -n "${SHOTS:-}" ]; then mkdir -p "$SHOTS"; export AGENTTERM_SHOT_DIR="$SHOTS" TEST_RUNNER_AGENTTERM_SHOT_DIR="$SHOTS"; fi

part() {
    # $1: what it is called, the rest: the command. Its log is shown only when it fails.
    local name="$1"
    shift
    if "$@" > "$LOG" 2>&1; then
        # A part whose tests all skipped themselves checked nothing (#309).
        if why="$(nothing_checked "$LOG")"; then
            tail -3 "$LOG" >&2
            echo "test-both.sh: nothing was checked in: $name: $why. Full log in $LOG" >&2
            exit 1
        fi
        echo "  passed: $name"
    else
        grep -E "error:|Test Case .* failed|XCTAssert|crashed with signal|encountered an error|TEST FAILED" "$LOG" | cut -c1-700 >&2 || tail -5 "$LOG" >&2
        echo "test-both.sh: failed in: $name. Full log in $LOG" >&2
        exit 1
    fi
}

part "the Mac app first" swift test --skip-build --filter "AgentTermMacUITests.CrossTests/testPart1"

TEST_RUNNER_AGENTTERM_PAIR_URL="$(AGENTTERM_STATE_DIR="$STATE" "$BIN/agenttermd" pairing-link --port "$PORT" --host 127.0.0.1 --name "First Mac")"
export TEST_RUNNER_AGENTTERM_PAIR_URL
export TEST_RUNNER_AGENTTERM_LAUNCH="Start Shell"
export TEST_RUNNER_AGENTTERM_WITH_MAC=1
part "the iPhone app, finding what the Mac did" "${XCODEBUILD[@]}" test-without-building -only-testing:AgentTermUITests/CrossTests

part "the Mac app, finding what the iPhone did" swift test --skip-build --filter "AgentTermMacUITests.CrossTests/testPart2"

echo "Both apps passed."
rm -f "$LOG"
