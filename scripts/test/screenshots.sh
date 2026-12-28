#!/usr/bin/env bash
# Takes the pictures of both apps again: the one of the Mac app in
# docs/screenshots (the README and the product page show it), and those
# of the iPhone app, four on an iPhone, three on an iPad (#88), three on an
# iPhone Duo and three on the Apple Watch paired with it, in
# fastlane/screenshots/en-US, named ipad-, duo- and watch-*.png (the App Store,
# which `make store-screenshots` sends them to, and the product page).
#
#   ./scripts/test/screenshots.sh                  # all, the iPhone's on "iPhone Air", the iPad's on "iPad Pro 13-inch (M5)"
#   ./scripts/test/screenshots.sh "iPhone Air"     # the iPhone's simulator by name, or by UDID
#   IPAD="iPad Pro 13-inch (M5)" ./scripts/test/screenshots.sh  # the iPad's
#   ONLY=mac ./scripts/test/screenshots.sh         # only the Mac's
#   ONLY=ios ./scripts/test/screenshots.sh         # only the iPhone app's, on the iPhone and the iPad
#   ONLY=iphone or ONLY=ipad                  # only those of one of them
#   ONLY=duo                                  # the iPhone Duo's and its watch's
#   KEEP=/some/folder ./scripts/test/screenshots.sh  # put them there instead, to look at first
#
# What they show is made up here and the same every time: a small project
# with changes, a second folder, and stand-in agents (scripts/test/demo-agent.py)
# that draw an agent's screen and report usage without any account. Nothing
# of the installed apps is touched: the app is built into a folder of its
# own, and the host, its port, its state, the home folder and the app's
# preferences are this script's. The Mac app is driven through accessibility,
# so the terminal this runs in has to be allowed under System Settings >
# Privacy & Security > Accessibility. The keychain of the simulator is reset,
# so anything paired in that simulator has to pair again.
#
# The App Store wants the iPhone's pictures at 1260 x 2736, which is the
# iPhone Air: another simulator gives pictures the store does not take. The
# iPad's it wants at 13 inches, 2064 x 2752, the iPad Pro 13-inch's; the
# iPhone Duo's inner screen is 2853 x 2007, and the watch's 416 x 496, a
# 46 mm Series 12's, which has to be paired with the iPhone Duo. fastlane
# tells them apart by their size.
set -euo pipefail

cd "$(dirname "$0")/../.."
# None of the installed app's variables reaches the tests (#207).
source scripts/lib/own-environment.sh
own_environment
source scripts/lib/cleanup.sh
source scripts/lib/test-log.sh
ONLY="${ONLY:-both}"
DO_MAC=yes DO_IPHONE=yes DO_IPAD=yes DO_DUO=yes
case "$ONLY" in
    both) ;;
    mac) DO_IPHONE="" DO_IPAD="" DO_DUO="" ;;
    ios) DO_MAC="" ;;
    iphone) DO_MAC="" DO_IPAD="" DO_DUO="" ;;
    ipad) DO_MAC="" DO_IPHONE="" DO_DUO="" ;;
    duo) DO_MAC="" DO_IPHONE="" DO_IPAD="" ;;
    *) echo "screenshots.sh: ONLY is mac, ios, iphone, ipad or duo" >&2; exit 2 ;;
esac
PORT=7790
WATCH_PORT=7791
ports_must_be_free "$PORT" "$WATCH_PORT"
ROOT="$PWD/.build/screenshots"
rm -rf "$ROOT"
STATE="$ROOT/state"
FAKE_HOME="$ROOT/home"
AGENTS="$ROOT/agents"
PROJECT="$ROOT/my-app"
WEBSITE="$ROOT/website"
SHOTS="$ROOT/shots"
LOG="$(mktemp)"
# The app's preferences are kept under its identifier, so it gets one of
# its own: with the development app's it would read and write that app's.
IDENTIFIER=com.manhpham.agentterm.screenshots
defaults delete "$IDENTIFIER" >/dev/null 2>&1 || true
mkdir -p "$STATE" "$FAKE_HOME" "$AGENTS" "$PROJECT/src" "$WEBSITE" "$SHOTS/mac" "$SHOTS/ios" "$SHOTS/ipad" "$SHOTS/duo" "$SHOTS/watch"

DEVICE="" IPAD_DEVICE="" DUO_DEVICE=""
if [ -n "$DO_IPHONE$DO_IPAD$DO_DUO" ]; then
    command -v xcodegen >/dev/null || { echo "screenshots.sh: xcodegen is not installed (brew install xcodegen)" >&2; exit 1; }
    source scripts/lib/simulator.sh
fi
if [ -n "$DO_IPHONE" ]; then
    choose_simulator "${1:-iPhone Air}" "iPhone Air"
    DEVICE="$SIM_UDID"
    hold_simulator
    echo "The iPhone's pictures are taken on $SIM_NAME ($SIM_UDID)."
fi
if [ -n "$DO_IPAD" ]; then
    choose_simulator "${IPAD:-iPad Pro 13-inch (M5)}" "iPad Pro 13-inch (M5)"
    IPAD_DEVICE="$SIM_UDID"
    hold_simulator
    echo "The iPad's pictures are taken on $SIM_NAME ($SIM_UDID)."
fi

if [ -n "$DO_DUO" ]; then
    choose_simulator "${DUO:-iPhone Duo}" "iPhone Duo"
    DUO_DEVICE="$SIM_UDID"
    WATCH_DEVICE="$(watch_paired_with "$DUO_DEVICE")"
    [ -n "$WATCH_DEVICE" ] || { echo "screenshots.sh: no watch simulator is paired with $SIM_NAME: xcrun simctl pair <watch> $DUO_DEVICE" >&2; exit 1; }
    hold_simulator
    echo "The iPhone Duo's pictures are taken on $SIM_NAME ($SIM_UDID), the watch's on $WATCH_DEVICE."
fi

# The demo project: one change staged, one file changed, one new.
# A prompt of the demo's own, not the name of the Mac taking the pictures.
echo "PROMPT='%1~ %# '" > "$FAKE_HOME/.zshrc"

git -C "$PROJECT" init -q -b main
git -C "$PROJECT" config user.name demo
git -C "$PROJECT" config user.email demo@example.com
git -C "$PROJECT" config commit.gpgsign false
cat > "$PROJECT/src/Parser.swift" <<'SWIFT'
import Foundation

struct Parser {
    func parse(_ text: String) -> [String] {
        text.split(separator: ",").map(String.init)
    }
}
SWIFT
printf '# my-app\n\nA small demo project.\n\n## Usage\n\nRun `swift run`.\n' > "$PROJECT/README.md"
git -C "$PROJECT" add . && git -C "$PROJECT" commit -q -m init
cat > "$PROJECT/src/Parser.swift" <<'SWIFT'
import Foundation

struct Parser {
    /// Splits a line on commas, trimming the spaces around each field.
    func parse(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
SWIFT
git -C "$PROJECT" add src/Parser.swift
cat > "$PROJECT/src/ParserTests.swift" <<'SWIFT'
import XCTest

final class ParserTests: XCTestCase {
    func testFieldsAreTrimmed() {
        XCTAssertEqual(Parser().parse("a, b ,c"), ["a", "b", "c"])
    }
}
SWIFT
git -C "$WEBSITE" init -q -b main
printf '["%s","%s"]' "$PROJECT" "$WEBSITE" > "$STATE/folders.json"
for agent in claude codex agy copilot; do cp scripts/test/demo-agent.py "$AGENTS/$agent"; chmod +x "$AGENTS/$agent"; done

# The app as it is released, but for its name: built into a folder of its
# own, since dist may hold a copy that is running.
IDENTIFIER="$IDENTIFIER" OUT="$ROOT/app" CONFIG=debug CHANNEL=dev ./scripts/build/bundle-mac.sh > "$LOG" 2>&1 || { tail -20 "$LOG" >&2; echo "screenshots.sh: the app did not build" >&2; exit 1; }
APP="$ROOT/app/AgentTerm Dev.app/Contents/MacOS"
swift build --build-tests > "$LOG" 2>&1 || { grep -E "error:" "$LOG" | cut -c1-300 >&2 || tail -5 "$LOG" >&2; echo "screenshots.sh: the tests did not build" >&2; exit 1; }

HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_STATE_DIR="$STATE" AGENTTERM_DEMO_TOOL="$APP/agenttermd" AGENTTERM_DEMO_STATES=1 "$APP/agenttermd" --port "$PORT" --local-only --no-account-usage --home "$FAKE_HOME" --agents "$AGENTS" > "$STATE/daemon.log" 2>&1 &
DAEMON=$!
MAC=""
cleanup() {
    local status=$?
    if declare -F release_simulator >/dev/null; then release_simulator; fi
    # The app first, and gone before its host is stopped: an app that
    # loses its host starts the one in its bundle (#221).
    stop_then_remove "$MAC"
    stop_then_remove "$DAEMON"
    stop_what_is_left "$PORT" "$ROOT"
    stop_then_remove "" "$ROOT"
    defaults delete "$IDENTIFIER" >/dev/null 2>&1 || true
    # It answers the watch on a port the next run needs.
    [ -n "${DUO_DEVICE:-}" ] && xcrun simctl terminate "$DUO_DEVICE" com.manhpham.agentterm.dev 2>/dev/null || true
    local device
    for device in ${DEVICE:-} ${IPAD_DEVICE:-} ${DUO_DEVICE:-}; do
        xcrun simctl status_bar "$device" clear 2>/dev/null || true
        xcrun simctl ui "$device" appearance light 2>/dev/null || true
        xcrun simctl location "$device" clear 2>/dev/null || true
    done
    exit "$status"
}
trap cleanup EXIT
for _ in $(seq 1 50); do [ -s "$STATE/token" ] && break; sleep 0.1; done
[ -s "$STATE/token" ] || { echo "screenshots.sh: the host did not start" >&2; cat "$STATE/daemon.log" >&2; exit 1; }
sleep 0.5

export AGENTTERM_SHOTS_PORT="$PORT" AGENTTERM_SHOTS_TOKEN="$STATE/token" AGENTTERM_SHOTS_OUT="$SHOTS/mac"
export AGENTTERM_SHOTS_PROJECT="$PROJECT" AGENTTERM_SHOTS_WEBSITE="$WEBSITE" AGENTTERM_SHOTS_HOME="$FAKE_HOME"

part() {
    local name="$1"
    shift
    if "$@" > "$LOG" 2>&1; then
        # A part whose tests all skipped themselves took no picture (#309).
        if why="$(nothing_checked "$LOG")"; then
            tail -3 "$LOG" >&2
            echo "screenshots.sh: nothing was taken in: $name: $why. Full log in $LOG" >&2
            exit 1
        fi
        echo "  done: $name"
    else
        grep -E "error:|Test Case .* failed|XCTAssert|crashed with signal|encountered an error|TEST FAILED" "$LOG" | cut -c1-900 >&2 || tail -5 "$LOG" >&2
        echo "screenshots.sh: failed in: $name. Full log in $LOG" >&2
        exit 1
    fi
}

# A build, which runs no test: only whether it worked is looked at.
build() {
    local name="$1"
    shift
    if ! "$@" > "$LOG" 2>&1; then
        grep -E "error:|BUILD FAILED" "$LOG" | cut -c1-900 >&2 || tail -5 "$LOG" >&2
        echo "screenshots.sh: failed in: $name. Full log in $LOG" >&2
        exit 1
    fi
    echo "  done: $name"
}

if [ -n "$DO_MAC" ]; then
    # The pictures are of the window at work, not of the onboarding, which
    # opens when the stand-in agents say they are not set up (#155): asked
    # not to show, in this copy's own preferences.
    defaults write "$IDENTIFIER" onboarding.hidden -bool true
    HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" AGENTTERM_STATE_DIR="$STATE" AGENTTERM_PORT="$PORT" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_NO_SYSTEM_NOTIFICATIONS=1 AGENTTERM_LOCAL_ONLY=1 "$APP/AgentTerm" > "$STATE/mac.log" 2>&1 &
    MAC=$!
    AGENTTERM_SHOTS_PID="$MAC" part "the Mac app's pictures" swift test --skip-build --filter "AgentTermMacUITests.ScreenshotTests/testPart1"
    kill "$MAC" 2>/dev/null || true
    MAC=""
    sleep 1
else
    # The session the Mac's part would have left.
    export AGENTTERM_SHOTS_FIRST=1
fi

# The iPhone app's pictures on one simulator: paired with the host by a
# link of its own (a pairing code is good once), into a folder.
pictures_on() {
    local device="$1" what="$2" into="$3"
    xcrun simctl bootstatus "$device" -b >/dev/null
    xcrun simctl keychain "$device" reset
    # With it go the widgets an earlier run put on the home screen.
    xcrun simctl uninstall "$device" com.manhpham.agentterm.dev || true
    software_keyboard "$device"
    # Named as the store names it: the iPad shows the app's name in its
    # status bar. Its identifier stays the development build's.
    local xcodebuild=(xcodebuild -project clients/ios/AgentTerm.xcodeproj -scheme AgentTerm
        -destination "platform=iOS Simulator,id=$device"
        -derivedDataPath .build/ios -skipPackagePluginValidation APP_DISPLAY_NAME=AgentTerm)
    build "building the app for the $what" "${xcodebuild[@]}" build-for-testing
    # The status bar the App Store's pictures have.
    xcrun simctl status_bar "$device" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
    TEST_RUNNER_AGENTTERM_PAIR_URL="$(AGENTTERM_STATE_DIR="$STATE" "$APP/agenttermd" pairing-link --port "$PORT" --host 127.0.0.1 --name "MacBook Pro")"
    export TEST_RUNNER_AGENTTERM_PAIR_URL
    export TEST_RUNNER_AGENTTERM_SCREENSHOTS=1 TEST_RUNNER_AGENTTERM_SHOT_DIR="$into"
    # The home screen has a map of where the simulator is: not where the
    # Mac taking the pictures is.
    xcrun simctl location "$device" set 37.7749,-122.4194
    # The widgets are light or dark with the system, the app always dark.
    xcrun simctl ui "$device" appearance dark
    # Nothing on the simulator's pasteboard (#143): the Simulator copies the
    # Mac's there, and the keyboard offers to paste it, in the picture, with
    # what the user last copied. The simulator's own is emptied, the Mac's
    # is not touched. One copied on the Mac while the pictures are taken
    # comes back: they are looked at before they are committed.
    xcrun simctl pbcopy "$device" < /dev/null
    part "the $what's pictures" "${xcodebuild[@]}" test-without-building -only-testing:AgentTermUITests/ScreenshotTests/testThePictures
}

# The watch's, asked of the app the iPhone Duo was just paired with, over
# this Mac's loopback (SimulatedWatchLink).
pictures_on_the_watch() {
    xcrun simctl bootstatus "$WATCH_DEVICE" -b >/dev/null
    xcrun simctl uninstall "$WATCH_DEVICE" com.manhpham.agentterm.dev.watchkitapp || true
    local xcodebuild=(xcodebuild -project clients/ios/AgentTerm.xcodeproj -scheme AgentTermWatch
        -destination "platform=watchOS Simulator,id=$WATCH_DEVICE"
        -derivedDataPath .build/ios -skipPackagePluginValidation APP_DISPLAY_NAME=AgentTerm)
    build "building the app for the watch" "${xcodebuild[@]}" build-for-testing
    SIMCTL_CHILD_AGENTTERM_WATCH_PORT="$WATCH_PORT" SIMCTL_CHILD_AGENTTERM_PRO=1 \
        xcrun simctl launch --terminate-running-process "$DUO_DEVICE" com.manhpham.agentterm.dev >/dev/null
    export TEST_RUNNER_AGENTTERM_WATCH_PORT="$WATCH_PORT" TEST_RUNNER_AGENTTERM_SHOT_DIR="$SHOTS/watch"
    part "the watch's pictures" "${xcodebuild[@]}" test-without-building -only-testing:AgentTermWatchUITests/WatchTests/testThePictures
}

if [ -n "$DO_IPHONE$DO_IPAD$DO_DUO" ]; then
    part "the sessions for the iPhone and the iPad" swift test --skip-build --filter "AgentTermMacUITests.ScreenshotTests/testPart2"
    (cd clients/ios && xcodegen generate --quiet)
    [ -z "$DO_IPHONE" ] || pictures_on "$DEVICE" "iPhone" "$SHOTS/ios"
    [ -z "$DO_IPAD" ] || pictures_on "$IPAD_DEVICE" "iPad" "$SHOTS/ipad"
    if [ -n "$DO_DUO" ]; then
        TEST_RUNNER_AGENTTERM_HINGE=open pictures_on "$DUO_DEVICE" "iPhone Duo" "$SHOTS/duo"
        pictures_on_the_watch
    fi
fi

MAC_OUT="${KEEP:+$KEEP/mac}"
IOS_OUT="${KEEP:+$KEEP/ios}"
MAC_OUT="${MAC_OUT:-docs/screenshots}"
IOS_OUT="${IOS_OUT:-fastlane/screenshots/en-US}"
mkdir -p "$MAC_OUT" "$IOS_OUT"
[ -z "$DO_MAC" ] || cp "$SHOTS/mac/"*.png "$MAC_OUT/"
[ -z "$DO_IPHONE" ] || cp "$SHOTS/ios/"*.png "$IOS_OUT/"
# Beside the iPhone's, in the folder fastlane sends: it tells them apart
# by their size, and puts each device's in the order of their names.
if [ -n "$DO_IPAD" ]; then
    for picture in "$SHOTS/ipad/"*.png; do cp "$picture" "$IOS_OUT/ipad-$(basename "$picture")"; done
fi
if [ -n "$DO_DUO" ]; then
    for of in duo watch; do
        for picture in "$SHOTS/$of/"*.png; do cp "$picture" "$IOS_OUT/$of-$(basename "$picture")"; done
    done
fi
echo "The pictures are in ${KEEP:-docs/screenshots and fastlane/screenshots/en-US}. Look at them before they are committed."
rm -f "$LOG"
