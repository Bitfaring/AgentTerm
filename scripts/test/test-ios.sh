#!/usr/bin/env bash
# Runs the iPhone UI test in the iOS Simulator against two throwaway hosts.
#
#   ./scripts/test/test-ios.sh                   # asks which simulator
#   ./scripts/test/test-ios.sh "iPhone 17 Pro"   # a simulator by name, or by UDID
#   ./scripts/test/test-ios.sh --list            # show the simulators and stop
#   SHOTS=/some/folder ./scripts/test/test-ios.sh    # also save screenshots there
#   AGENTTERM_LAUNCH="Start Claude Code" ./scripts/test/test-ios.sh
#   LANE=1 ./scripts/test/test-ios.sh "iPhone 17"    # beside another run: a simulator and ports of its own
#
# The hosts use their own state folders and ports, so your real pairing,
# folders and sessions are not touched. The keychain of the simulator the test
# runs in is reset, so anything paired in that simulator has to pair again,
# and its software keyboard is shown even after a Mac's keyboard was typed on.
set -euo pipefail

cd "$(dirname "$0")/../.."
# None of the installed app's variables reaches the tests (#207).
source scripts/lib/own-environment.sh
own_environment AGENTTERM_LAUNCH
command -v xcodegen >/dev/null || { echo "test-ios.sh: xcodegen is not installed (brew install xcodegen)" >&2; exit 1; }
source scripts/lib/simulator.sh
source scripts/lib/cleanup.sh
source scripts/lib/test-log.sh
if [ "${1:-}" = "--list" ] || [ "${1:-}" = "-l" ]; then print_simulators; exit 0; fi
# The fallback is not the simulator run-ios.sh falls back to: this test
# resets the simulator's keychain, which unpairs the app you are trying out.
choose_test_simulator "${1:-}"
hold_simulator
# NARROW=only is for an iPad: on an iPhone the test returns at once, having
# checked nothing, which would be said to pass (#319).
if [ "${NARROW:-}" = only ] && [[ "$SIM_NAME" != iPad* ]]; then
    echo "test-ios.sh: NARROW=only narrows an iPad's window, and $SIM_NAME is not an iPad: name an iPad simulator (scripts/test/test-ios.sh --list shows them)" >&2
    exit 1
fi
DEVICE="$SIM_UDID"
# WATCH=only needs the watch simulator paired with this iPhone's.
if [ "${WATCH:-}" = only ]; then
    WATCH_DEVICE="$(watch_paired_with "$DEVICE")"
    [ -n "$WATCH_DEVICE" ] || { echo "test-ios.sh: no watch simulator is paired with $SIM_NAME: xcrun simctl pair <watch> $DEVICE" >&2; exit 1; }
fi
echo "Testing on $SIM_NAME ($SIM_UDID)."
# Runs beside each other take a lane each: 100 ports further on.
SHIFT=$((${LANE:-0} * 100))
PORT=$((7798 + SHIFT))
SECOND_PORT=$((7799 + SHIFT))
WATCH_PORT=$((7797 + SHIFT))
THIRD_PORT=$((7796 + SHIFT))
WEB_PORT=$((7795 + SHIFT))
ports_must_be_free "$PORT" "$SECOND_PORT" "$WATCH_PORT" "$THIRD_PORT" "$WEB_PORT"
STATE="$(mktemp -d)"
SECOND_STATE="$(mktemp -d)"
THIRD_STATE="$(mktemp -d)"
LOG="$(mktemp)"

hold_build
swift build --product agenttermd
AGENTTERMD="$(swift build --show-bin-path)/agenttermd"
# Something for the first host to show: a project, and folders to browse.
PROJECT="$STATE/project"
FAKE_HOME="$STATE/home"
mkdir -p "$PROJECT" "$FAKE_HOME/Projects/demo"
printf '["%s"]' "$PROJECT" > "$STATE/folders.json"
# BADSTATE=only: a settings file of a shape this build does not know.
# It also listens on a stand-in Tailscale address this Mac does not have, for
# the banner that says it cannot (REMOTE-36, #274).
TAILSCALE_STANDIN=""
if [ "${BADSTATE:-}" = only ]; then printf '{"keepAwake":"x"}' > "$STATE/settings.json"; TAILSCALE_STANDIN=127.0.0.2; fi

# A host that died on the first Mac before the one started here, with two
# sessions: the first host has to tell the phone (HOST-8). What a host
# leaves behind while it runs is a marker that names its process and its
# sessions; a process that is gone stands for the one that died.
sh -c 'exit 0' &
DEAD=$!
wait "$DEAD" || true
printf '{"pid":%s,"startedAt":%s,"sessions":[{"name":"build","cwd":"%s"},{"name":"tests","cwd":"%s"}]}' \
    "$DEAD" "$(date +%s)" "$PROJECT" "$PROJECT" > "$STATE/host-$PORT.json"

# Stand-ins for the agents, as the screenshots have (scripts/test/demo-agent.py):
# none of the installed ones is started, and Antigravity's session has the
# note the test reads (IOS-9).
AGENTS="$STATE/agents"
mkdir -p "$AGENTS"
for agent in claude codex agy copilot; do cp scripts/test/demo-agent.py "$AGENTS/$agent"; chmod +x "$AGENTS/$agent"; done
# QUESTIONS=only has Claude Code's ask three questions in one call and take the
# keys of its form (QUESTION-7, #382).
FORM_ANSWERS="$STATE/form-answers.json"
if [ "${QUESTIONS:-}" = only ]; then
    cp scripts/test/demo-form.py "$AGENTS/claude"
    export AGENTTERM_DEMO_FORM_AFTER=4 AGENTTERM_DEMO_FORM_ANSWERS="$FORM_ANSWERS"
fi

# Two hosts with their own state, standing in for two Macs.
# NOTNOW=only has the stand-in Claude Code say, a few seconds after it starts,
# that its turn is done: a notice after Not Now asks nothing of iOS (NOTIFY-2).
DONE_AFTER=""
if [ "${NOTNOW:-}" = only ]; then DONE_AFTER=8; fi
# ASK=only has it ask a question with choices a while after it starts, time
# enough for the test to write a prompt first (IOS-12, #232).
ASK_AFTER=""
if [ "${ASK:-}" = only ] || [ "${SIRI:-}" = only ] || [ "${WATCH:-}" = only ] || [ "${WIDGET:-}" = only ]; then ASK_AFTER=15; fi
# LOCK=only has it ask once the app is locked and out of sight (IOS-36).
if [ "${LOCK:-}" = only ]; then ASK_AFTER=45; export AGENTTERM_ALERT_DELAY=1; fi
# PROMPTS=only has it write down each size its terminal is given (IOS-37).
DEMO_SIZES=""
if [ "${PROMPTS:-}" = only ]; then DEMO_SIZES=1; fi
# STATES=only has it work, a step for each line it is sent (WORK-7).
if [ "${STATES:-}" = only ]; then export AGENTTERM_DEMO_WORK=1; fi
# FILES=only has it show files of its folder and a web server's address, and
# keep what it is sent (IOS-39 to IOS-41).
WEB_SERVER=""
if [ "${FILES:-}" = only ]; then
    command -v node >/dev/null || { echo "test-ios.sh: FILES=only needs node (brew install node)" >&2; exit 1; }
    export AGENTTERM_DEMO_FILES="$WEB_PORT"
    mkdir -p "$PROJECT/docs/shots"
    cp scripts/test/demo-files/plan.md scripts/test/demo-files/other.md "$PROJECT/docs/"
    cp docs/screenshots/mac.png "$PROJECT/docs/shots/chart.png"
    node scripts/test/demo-web.mjs "$WEB_PORT" &
    WEB_SERVER=$!
fi
# ALLOW=only has it ask to run a command, twice (HOME-5).
ALLOW_AFTER=""
if [ "${ALLOW:-}" = only ]; then ALLOW_AFTER=10; fi
HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_STATE_DIR="$STATE" AGENTTERM_DEMO_SIZES="$DEMO_SIZES" AGENTTERM_DEMO_ALLOW_AFTER="$ALLOW_AFTER" AGENTTERM_DEMO_DONE_AFTER="$DONE_AFTER" AGENTTERM_DEMO_ASK_AFTER="$ASK_AFTER" AGENTTERM_DEMO_TOOL="$AGENTTERMD" AGENTTERM_TAILSCALE_ADDRESS="$TAILSCALE_STANDIN" "$AGENTTERMD" --port "$PORT" --local-only --no-account-usage --home "$FAKE_HOME" --agents "$AGENTS" > "$STATE/daemon.log" 2>&1 &
DAEMON=$!
# The second one says it is of an older release, to see the phone's warning.
# Neither asks the agents' services, nor runs in the home of the person
# running the tests (#310).
HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_STATE_DIR="$SECOND_STATE" "$AGENTTERMD" --port "$SECOND_PORT" --local-only --no-account-usage --home "$FAKE_HOME" --agents "$AGENTS" --protocol-version 1 > "$SECOND_STATE/daemon.log" 2>&1 &
SECOND_DAEMON=$!
# PRO=only needs a third computer: two are free (PRO-2).
THIRD_DAEMON=""
if [ "${PRO:-}" = only ]; then
    HOME="$FAKE_HOME" ZDOTDIR="$FAKE_HOME" CFFIXED_USER_HOME="$FAKE_HOME" AGENTTERM_STATE_DIR="$THIRD_STATE" "$AGENTTERMD" --port "$THIRD_PORT" --local-only --no-account-usage --home "$FAKE_HOME" --agents "$AGENTS" > "$THIRD_STATE/daemon.log" 2>&1 &
    THIRD_DAEMON=$!
fi
# HOME-4: once the test has seen both computers, the second goes out of
# reach, for the phone to say so while the first one's sessions stay.
( while [ ! -f "$SECOND_STATE/gone" ]; do sleep 0.3; done; kill "$SECOND_DAEMON" ) &
GONE_WATCH=$!
TAKEOVER_PID=""
OFFLINE_WATCH=""
LEAK_LOOKS=""
cleanup() {
    local status=$?
    release_build
    release_simulator
    # It answers the watch on a port the next run needs.
    if [ "${WATCH:-}" = only ]; then xcrun simctl terminate "$DEVICE" com.manhpham.agentterm.dev 2>/dev/null || true; fi
    stop_then_remove "$DAEMON $SECOND_DAEMON $THIRD_DAEMON $WEB_SERVER $GONE_WATCH $TAKEOVER_PID $OFFLINE_WATCH $LEAK_LOOKS"
    # Whatever else is on the hosts' ports or runs from their folders (#221).
    stop_what_is_left "$PORT $SECOND_PORT $THIRD_PORT" "$STATE" "$SECOND_STATE" "$THIRD_STATE"
    stop_then_remove "" "$STATE" "$SECOND_STATE" "$THIRD_STATE"
    exit "$status"
}
trap cleanup EXIT
for _ in $(seq 1 50); do [ -s "$STATE/token" ] && [ -s "$SECOND_STATE/token" ] && break; sleep 0.1; done
[ -s "$STATE/token" ] && [ -s "$SECOND_STATE/token" ] || { echo "test-ios.sh: the hosts did not start" >&2; cat "$STATE/daemon.log" "$SECOND_STATE/daemon.log" >&2; exit 1; }

(cd clients/ios && xcodegen generate --quiet)
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl keychain "$DEVICE" reset
software_keyboard "$DEVICE"

# TEST_RUNNER_ variables are handed to the test process without the prefix.
XCODEBUILD=(xcodebuild -project clients/ios/AgentTerm.xcodeproj -scheme AgentTerm
    -destination "platform=iOS Simulator,id=$DEVICE"
    -derivedDataPath .build/ios -skipPackagePluginValidation)

# Build first: a pairing link only lives five minutes, and a clean build can
# take longer than that.
if ! "${XCODEBUILD[@]}" build-for-testing > "$LOG" 2>&1; then
    grep -E "error:|BUILD FAILED" "$LOG" | cut -c1-300 >&2 || tail -5 "$LOG" >&2
    echo "test-ios.sh: build failed, full log in $LOG" >&2
    exit 1
fi

if [ "${WATCH:-}" = only ]; then
    WATCH_XCODEBUILD=(xcodebuild -project clients/ios/AgentTerm.xcodeproj -scheme AgentTermWatch
        -destination "platform=watchOS Simulator,id=$WATCH_DEVICE"
        -derivedDataPath .build/ios -skipPackagePluginValidation)
    xcrun simctl bootstatus "$WATCH_DEVICE" -b >/dev/null
    if ! "${WATCH_XCODEBUILD[@]}" build-for-testing > "$LOG" 2>&1; then
        grep -E "error:|BUILD FAILED" "$LOG" | cut -c1-300 >&2 || tail -5 "$LOG" >&2
        echo "test-ios.sh: the watch's build failed, full log in $LOG" >&2
        exit 1
    fi
fi

release_build

TEST_RUNNER_AGENTTERM_PAIR_URL="$(AGENTTERM_STATE_DIR="$STATE" "$AGENTTERMD" pairing-link --port "$PORT" --host 127.0.0.1 --name "First Mac")"
export TEST_RUNNER_AGENTTERM_PAIR_URL
TEST_RUNNER_AGENTTERM_SECOND_PAIR_URL="$(AGENTTERM_STATE_DIR="$SECOND_STATE" "$AGENTTERMD" pairing-link --port "$SECOND_PORT" --host 127.0.0.1 --name "Second Mac")"
export TEST_RUNNER_AGENTTERM_SECOND_PAIR_URL
export TEST_RUNNER_AGENTTERM_SECOND_GONE_MARK="$SECOND_STATE/gone"
if [ -n "$THIRD_DAEMON" ]; then
    TEST_RUNNER_AGENTTERM_THIRD_PAIR_URL="$(AGENTTERM_STATE_DIR="$THIRD_STATE" "$AGENTTERMD" pairing-link --port "$THIRD_PORT" --host 127.0.0.1 --name "Third Mac")"
    export TEST_RUNNER_AGENTTERM_THIRD_PAIR_URL
fi
export TEST_RUNNER_AGENTTERM_LAUNCH="${AGENTTERM_LAUNCH:-Start Shell}"
export TEST_RUNNER_AGENTTERM_TEST_PROJECT=1
# Not with BADSTATE=only, whose banner of the settings is a second one.
[ "${BADSTATE:-}" = only ] || export TEST_RUNNER_AGENTTERM_EXPECT_HOST_DIED=1
if [ -n "${SHOTS:-}" ]; then mkdir -p "$SHOTS"; export TEST_RUNNER_AGENTTERM_SHOT_DIR="$SHOTS"; fi
# LANDSCAPE=only looks at the app with the phone on its side and nothing else.
if [ "${LANDSCAPE:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_LANDSCAPE=1; fi
# SCROLL=only measures how smoothly a long terminal scrolls, and nothing else.
if [ "${SCROLL:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_SCROLL=1; fi
# IDLE=only measures how long the steps around a session's menu wait for the
# app to be idle (#65), and nothing else. The figures are in the log.
if [ "${IDLE:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_IDLE=1; fi
# MENU=only counts how often a touch on an entry of a folder's menu is lost
# (#83), MENU_ROUNDS times (20 by default), and nothing else. The figures
# are in the log.
# MENU=after does the same where the whole test chooses it once, after
# everything before it.
if [ "${MENU:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_MENU=1; fi
if [ "${MENU:-}" = after ]; then export TEST_RUNNER_AGENTTERM_MENU_AFTER=1; fi
# MENU=terminal counts the same on the terminal's menu, with the keyboard up
# (MENU_KEYBOARD=down: with it down), and nothing else.
if [ "${MENU:-}" = terminal ]; then export TEST_RUNNER_AGENTTERM_ONLY_TERMINAL_MENU=1 TEST_RUNNER_AGENTTERM_MENU_KEYBOARD="${MENU_KEYBOARD:-up}"; fi
if [ -n "${MENU:-}" ]; then export TEST_RUNNER_AGENTTERM_MENU_ROUNDS="${MENU_ROUNDS:-20}"; fi
# MENU_HOLD=4 keeps the finger on the entry 4 seconds rather than tapping it.
if [ -n "${MENU_HOLD:-}" ]; then export TEST_RUNNER_AGENTTERM_MENU_HOLD="$MENU_HOLD"; fi
# TOUCHES=/some/file has the app write down every touch it receives (#83).
if [ -n "${TOUCHES:-}" ]; then export TEST_RUNNER_AGENTTERM_TOUCH_LOG="$TOUCHES"; fi
# ASK=only writes a prompt in a stand-in Claude Code's session, answers the
# question it asks meanwhile from the place to answer, then sends the prompt
# (IOS-12), and nothing else. What the stand-in received is checked after.
if [ "${ASK:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_ASK=1; fi
# QUESTIONS=only answers three questions asked in one call from the place to
# answer (QUESTION-7), and nothing else. What the form took is checked after.
if [ "${QUESTIONS:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_QUESTIONS=1; fi
# ALLOW=only has a stand-in Claude Code ask to run a command twice, allowed
# and then refused from the list of sessions (HOME-5), and nothing else.
if [ "${ALLOW:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_ALLOW=1; fi
# ARRANGE=only puts sessions in another order, from a row's menu and by
# dragging one onto another (HOME-3), and nothing else.
if [ "${ARRANGE:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_ARRANGE=1; fi
# PROMPTS=only saves prompts, puts them in the message field, and puts other
# keys in the bar over the keyboard (IOS-33 to IOS-35, IOS-37), and nothing else.
if [ "${PROMPTS:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_PROMPTS=1 TEST_RUNNER_AGENTTERM_SIZES="$FAKE_HOME/.demo-agent/claude-sizes"; fi
# STATES=only reads what a working agent is at, in the list and over its
# terminal (WORK-7), and nothing else.
if [ "${STATES:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_STATES=1; fi
# FILES=only reads files whose paths are touched in a terminal, opens a page
# of a web server of the computer's, and sends pictures (IOS-39 to IOS-41),
# and nothing else. What the agent received is checked after.
if [ "${FILES:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_FILES="$WEB_PORT"; fi
# LOCK=only locks the app with the simulator's Face ID and answers a stand-in
# Claude Code from a notification meanwhile (IOS-36), and nothing else.
if [ "${LOCK:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_LOCK=1; fi
# PRO=only has the test store sell AgentTerm Pro when a third computer is paired
# (PRO-2), and nothing else.
if [ "${PRO:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_PRO=1; fi
# SIRI=only answers a stand-in Claude Code's question through the app's
# intents, with the app not running (SIRI-3), and nothing else.
if [ "${SIRI:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_SIRI=1; fi
# WATCH=only leaves a stand-in Claude Code that asks and has the watch's app
# answer it; then the Mac, Pro and the iPhone's app go, one after another,
# for the watch to say so (WATCH-4), and nothing else.
if [ "${WATCH:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_WATCH=1; fi
# NOTE=only reads a stand-in agent's note on its row (IOS-9), and nothing else.
if [ "${NOTE:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_NOTE=1; fi
# OFFLINE=only opens a shell, has it touch a file at which the host is
# stopped, and then sends a message and types keys with the Mac gone (IOS-18,
# #280), and nothing else.
if [ "${OFFLINE:-}" = only ]; then
    ( while [ ! -f "$STATE/gone" ]; do sleep 0.2; done; kill "$DAEMON" ) &
    OFFLINE_WATCH=$!
    export TEST_RUNNER_AGENTTERM_GONE_MARK="$STATE/gone"
    export TEST_RUNNER_AGENTTERM_ONLY_OFFLINE=1
fi
# BADLINK=only opens a pairing link whose code the first host refuses, with
# the first Mac on screen (PAIR-12, #279), and nothing else.
if [ "${BADLINK:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_BADLINK=1; fi
# WIDGET=only puts both widgets on the home screen (WIDGET-3), touches a
# session in one with the app not running (WIDGET-6), and nothing else.
if [ "${WIDGET:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_WIDGET=1; fi
# BADSTATE=only starts the first host on a settings file it cannot read
# (HOST-16, #273), for the phone's banner to be seen, and nothing else.
if [ "${BADSTATE:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_BADSTATE=1; fi
# NARROW=only narrows the iPad's window and looks at the list (IPAD-2), and
# nothing else; on an iPhone it is refused above (#319).
if [ "${NARROW:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_NARROW=1; fi
# Every run starts from the app installed afresh (#236): a run that left
# a Live Activity on (a NOTNOW run's agent, done) had iOS launch the app in
# the background once the next run installed it again, to say the activity
# ended; the test's launch then brought that process to the front, without
# the variables the test launches it with, and the first screen did not
# show, every time. Installed afresh, nothing of an earlier run is left,
# and iOS was not asked whether the app may notify.
xcrun simctl uninstall "$DEVICE" com.manhpham.agentterm.dev || true
# NOTNOW=only answers Not Now on the first screen, pairs, and checks that
# iOS is not asked and the app's notifications are off (NOTIFY-2), and
# nothing else.
if [ "${NOTNOW:-}" = only ]; then
    export TEST_RUNNER_AGENTTERM_ONLY_NOT_NOW=1
fi
# LEAK=only opens and closes every screen, twice and then LEAK_ROUNDS times
# more (5 by default), and compares what the app holds after each (PERF-25),
# and nothing else. LEAK_DIR=/some/folder keeps what `heap` and `leaks` said, and a
# memory graph of each.
if [ "${LEAK:-}" = only ]; then
    MARKS="$STATE/marks"
    LOOKS="${LEAK_DIR:-$MARKS}"
    mkdir -p "$MARKS" "$LOOKS"
    (
        for name in first last; do
            while [ ! -f "$MARKS/$name" ]; do sleep 0.2; done
            # The app in this simulator, not the one in another.
            pid="$(pgrep -f "/Devices/$DEVICE/.*/AgentTerm\.app/AgentTerm( |\$)" | head -1)"
            heap -s "$pid" > "$LOOKS/heap-$name.txt" 2>/dev/null || true
            leaks "$pid" > "$LOOKS/leaks-$name.txt" 2>/dev/null || true
            # Who holds what stayed: leaks --trace=<address> on this.
            [ -z "${LEAK_DIR:-}" ] || leaks --outputGraph="$LOOKS/$name.memgraph" "$pid" >/dev/null 2>&1 || true
            touch "$MARKS/$name.done"
        done
    ) &
    LEAK_LOOKS=$!
    export TEST_RUNNER_AGENTTERM_LEAK_MARKS="$MARKS" TEST_RUNNER_AGENTTERM_LEAK_ROUNDS="${LEAK_ROUNDS:-5}"
fi
# PAGES=only checks that a long session's earlier lines come a page at a time.
if [ "${PAGES:-}" = only ]; then export TEST_RUNNER_AGENTTERM_ONLY_HISTORY=1; fi
# TAKEOVER=1 has something play the Mac: once the phone has a session open,
# it is taken at a Mac's size, with output to scroll through. TAKEOVER=only
# checks nothing else.
if [ -n "${TAKEOVER:-}" ]; then
    export TEST_RUNNER_AGENTTERM_EXPECT_MAC_TAKEOVER=1
    [ "$TAKEOVER" = only ] && export TEST_RUNNER_AGENTTERM_ONLY_MAC_TAKEOVER=1
    AGENTTERM_STATE_DIR="$STATE" "$AGENTTERMD" take-control --port "$PORT" --after 8 --hold 60 --type 'seq 1 400' > "$STATE/takeover.log" 2>&1 &
    TAKEOVER_PID=$!
fi

if "${XCODEBUILD[@]}" test-without-building > "$LOG" 2>&1; then
    # A run whose test skipped itself, or ran none, checked nothing (#319).
    if why="$(nothing_checked "$LOG")"; then
        tail -3 "$LOG" >&2
        echo "test-ios.sh: nothing was checked: $why. Full log in $LOG" >&2
        exit 1
    fi
    if [ "${TAKEOVER:-}" = only ]; then echo "iOS UI test passed (Mac takeover only)."; rm -f "$LOG"; exit 0; fi
    if [ "${LANDSCAPE:-}" = only ]; then echo "iOS UI test passed (landscape only)."; rm -f "$LOG"; exit 0; fi
    if [ "${PAGES:-}" = only ]; then echo "iOS UI test passed (paged history only)."; rm -f "$LOG"; exit 0; fi
    if [ "${NOTNOW:-}" = only ]; then echo "iOS UI test passed (Not Now only)."; rm -f "$LOG"; exit 0; fi
    if [ "${IDLE:-}" = only ]; then grep -E "MEASURE idle" "$LOG" | sed 's/^.*MEASURE //' | cut -c1-200; echo "iOS UI test passed (idle waits measured)."; rm -f "$LOG"; exit 0; fi
    if [ "${NOTE:-}" = only ]; then echo "iOS UI test passed (a note read only)."; rm -f "$LOG"; exit 0; fi
    if [ "${WIDGET:-}" = only ]; then echo "iOS UI test passed (the widgets only)."; rm -f "$LOG"; exit 0; fi
    if [ "${BADLINK:-}" = only ]; then echo "iOS UI test passed (a refused pairing link only)."; rm -f "$LOG"; exit 0; fi
    if [ "${BADSTATE:-}" = only ]; then echo "iOS UI test passed (a state file the host could not read only)."; rm -f "$LOG"; exit 0; fi
    if [ "${OFFLINE:-}" = only ]; then echo "iOS UI test passed (typing while the Mac is gone only)."; rm -f "$LOG"; exit 0; fi
    if [ "${PRO:-}" = only ]; then echo "iOS UI test passed (AgentTerm Pro only)."; rm -f "$LOG"; exit 0; fi
    if [ "${ARRANGE:-}" = only ]; then echo "iOS UI test passed (the order of the sessions only)."; rm -f "$LOG"; exit 0; fi
    if [ "${STATES:-}" = only ]; then echo "iOS UI test passed (what an agent is at only)."; rm -f "$LOG"; exit 0; fi
    if [ "${PROMPTS:-}" = only ]; then echo "iOS UI test passed (prompts and the key bar only)."; rm -f "$LOG"; exit 0; fi
    if [ "${FILES:-}" = only ]; then
        python3 scripts/test/check-pictures.py "$FAKE_HOME/.demo-agent/claude-input" "What is in this picture?"
        [ ! -e "$PROJECT/ran-by-the-shell" ] && [ ! -e "$FAKE_HOME/ran-by-the-shell" ] || { echo "test-ios.sh: a message for an agent that had ended was run by the shell" >&2; exit 1; }
        echo "iOS UI test passed (files, a web page and pictures only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${LOCK:-}" = only ]; then
        INPUT="$FAKE_HOME/.demo-agent/claude-input"
        grep -qF 'INPUT "\u001b[B\n"' "$INPUT" || { echo "test-ios.sh: the agent did not get the answer given while the app was locked; it received:" >&2; cat "$INPUT" >&2; exit 1; }
        echo "iOS UI test passed (App Lock only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${ALLOW:-}" = only ]; then
        ANSWERS="$FAKE_HOME/.demo-agent/claude-allowed"
        [ "$(cat "$ANSWERS" 2>/dev/null | tr '\n' ' ')" = "ALLOWED DENIED " ] || { echo "test-ios.sh: the agent was not told what the list was; it received:" >&2; cat "$ANSWERS" >&2; exit 1; }
        echo "iOS UI test passed (Allow and Deny in the list only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${QUESTIONS:-}" = only ]; then
        [ "$(cat "$FORM_ANSWERS" 2>/dev/null)" = '[["Blue"], ["Ham", "Olive", "Basil"], ["Large"]]' ] \
            || { echo "test-ios.sh: the questions were not answered as they were on the iPhone; the form has:" >&2; cat "$FORM_ANSWERS" >&2; exit 1; }
        echo "iOS UI test passed (several questions only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${SIRI:-}" = only ]; then
        INPUT="$FAKE_HOME/.demo-agent/claude-input"
        grep -qF 'INPUT "\u001b[B\n"' "$INPUT" && grep -qF 'add tests for it' "$INPUT" || { echo "test-ios.sh: the agent did not get what Siri was told; it received:" >&2; cat "$INPUT" >&2; exit 1; }
        echo "iOS UI test passed (Siri only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${WATCH:-}" = only ]; then
        xcrun simctl uninstall "$WATCH_DEVICE" com.manhpham.agentterm.dev.watchkitapp || true
        # The iPhone's app, answering the watch over this Mac's loopback:
        # the simulators' own link does not work (SimulatedWatchLink).
        phone_answers() {
            SIMCTL_CHILD_AGENTTERM_WATCH_PORT="$WATCH_PORT" SIMCTL_CHILD_AGENTTERM_PRO="$1" \
                xcrun simctl launch --terminate-running-process "$DEVICE" com.manhpham.agentterm.dev >/dev/null
        }
        for round in Answer MacGone NoPro PhoneGone; do
            case "$round" in
                Answer) phone_answers 1 ;;
                MacGone) stop_then_remove "$DAEMON" ;;
                NoPro) phone_answers 0 ;;
                PhoneGone) xcrun simctl terminate "$DEVICE" com.manhpham.agentterm.dev ;;
            esac
            if ! TEST_RUNNER_AGENTTERM_WATCH_PORT="$WATCH_PORT" "${WATCH_XCODEBUILD[@]}" test-without-building \
                -only-testing:"AgentTermWatchUITests/WatchTests/test$round" > "$LOG" 2>&1 || nothing_checked "$LOG" >&2; then
                grep -E "error:" "$LOG" | cut -c1-3000 >&2 || tail -5 "$LOG" >&2
                echo "test-ios.sh: the watch's test failed ($round), full log in $LOG" >&2
                exit 1
            fi
        done
        INPUT="$FAKE_HOME/.demo-agent/claude-input"
        grep -qF 'INPUT "\u001b[B\n"' "$INPUT" || { echo "test-ios.sh: the agent did not get the watch's answer; it received:" >&2; cat "$INPUT" >&2; exit 1; }
        echo "iOS UI test passed (the watch only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${ASK:-}" = only ]; then
        # IOS-12: the answer went in while the stand-in asked, as the keys of
        # its second choice; the prompt only after the question was over.
        INPUT="$FAKE_HOME/.demo-agent/claude-input"
        line() { { grep -nF -- "$1" "$INPUT" 2>/dev/null || true; } | head -1 | cut -d: -f1; }
        asked="$(line ASKED)"
        answered="$(line ANSWERED)"
        answer="$(line 'INPUT "\u001b[B\n"')"
        prompt="$(line 'add tests for the JSON parser first')"
        if [ -z "$asked" ] || [ -z "$answered" ] || [ -z "$answer" ] || [ -z "$prompt" ] \
            || [ "$answer" -le "$asked" ] || [ "$answer" -ge "$answered" ] || [ "$prompt" -le "$answered" ]; then
            echo "test-ios.sh: the prompt and the answer did not go where they were meant to; the stand-in received:" >&2
            cat "$INPUT" >&2 2>/dev/null || echo "(nothing)" >&2
            exit 1
        fi
        echo "iOS UI test passed (prompt and answer only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${LEAK:-}" = only ]; then
        python3 scripts/test/compare-heaps.py "$LOOKS/heap-first.txt" "$LOOKS/heap-last.txt" "$LOOKS/leaks-last.txt" "${LEAK_ROUNDS:-5}"
        echo "iOS UI test passed (nothing stays of what was closed only)."; rm -f "$LOG"; exit 0
    fi
    if [ "${NARROW:-}" = only ]; then grep -E "MEASURE narrow" "$LOG" | sed 's/^.*MEASURE //'; echo "iOS UI test passed (the window narrowed only)."; rm -f "$LOG"; exit 0; fi
    if [ -n "${MENU:-}" ]; then grep -E "MEASURE menu" "$LOG" | sed 's/^.*MEASURE //' | cut -c1-200; echo "iOS UI test passed (menu touches counted)."; rm -f "$LOG"; exit 0; fi
    if [ "${SCROLL:-}" = only ]; then grep -E "Measured \[|average:" "$LOG" | cut -c1-300; echo "iOS UI test passed (scrolling measured)."; rm -f "$LOG"; exit 0; fi
    # TAB-6: the test pinned an agent's session that still runs. The order and
    # the pins are the phone's own.
    if grep -qs '"pinned":\["s:' "$STATE/tabs.json"; then echo "test-ios.sh: the phone's pin went to the host" >&2; exit 1; fi
    # A gesture that had to be made again (#83) is said, though the test passed.
    grep -E "MEASURE gesture" "$LOG" | sed 's/^.*MEASURE //' | cut -c1-200 || true
    grep -E "Test Case .* (passed|failed)|Executed [0-9]+ test" "$LOG" | tail -3
    echo "iOS UI test passed."
    rm -f "$LOG"
else
    grep -E "error:|Test Case .* failed|XCTAssert|crashed with signal|encountered an error|BUILD FAILED|TEST FAILED" "$LOG" | cut -c1-300 >&2 || tail -5 "$LOG" >&2
    echo "test-ios.sh: failed, full log in $LOG" >&2
    exit 1
fi
