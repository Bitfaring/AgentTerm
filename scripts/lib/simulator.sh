# shellcheck shell=bash
# Sourced by the iOS scripts to decide which simulator to use.
#
#   choose_simulator "<name or UDID, may be empty>" "<fallback name>"
#
# Sets SIM_UDID and SIM_NAME. With no name given it asks, when run from a
# terminal, and otherwise takes the booted simulator or the fallback.
# `SIMULATOR=<name or UDID>` in the environment counts as a given name.

# One line per available iPhone or iPad simulator (#88): UDID|name|state|runtime
list_simulators() {
    xcrun simctl list devices available | awk '
        /^-- / { runtime = $0; gsub(/^-- | --$/, "", runtime); next }
        match($0, /\([0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\)/) {
            name = substr($0, 1, RSTART - 1); gsub(/^ +| +$/, "", name)
            if (name !~ /^iPhone/ && name !~ /^iPad/) next
            udid = substr($0, RSTART + 1, RLENGTH - 2)
            state = ($0 ~ /\(Booted\)/) ? "Booted" : "Shutdown"
            print udid "|" name "|" state "|" runtime
        }'
}

# The watch simulator of the active pair an iPhone's simulator is in, if any.
#
#   watch_paired_with "<the iPhone's UDID>"
watch_paired_with() {
    xcrun simctl list pairs -j | /usr/bin/python3 -c '
import json, sys
pairs = json.load(sys.stdin)["pairs"].values()
print(next((p["watch"]["udid"] for p in pairs if p["phone"]["udid"] == sys.argv[1] and p["state"].startswith("(active")), ""))' "$1"
}

print_simulators() {
    list_simulators | awk -F'|' '{ printf "  %-22s %-12s %s%s\n", $2, $4, $1, ($3 == "Booted" ? "  (booted)" : "") }'
}

choose_simulator() {
    local wanted="${1:-${SIMULATOR:-}}" fallback="${2:-iPhone 17}" all line
    all="$(list_simulators)"
    if [ -z "$all" ]; then
        echo "No iPhone or iPad simulator is installed. Add one in Xcode > Settings > Components." >&2
        return 1
    fi

    if [ -n "$wanted" ]; then
        # A UDID, or a name. Among simulators of the same name the booted one wins.
        line="$(printf '%s\n' "$all" | awk -F'|' -v w="$wanted" '$1 == w' | head -1)"
        [ -n "$line" ] || line="$(printf '%s\n' "$all" | awk -F'|' -v w="$wanted" '$2 == w && $3 == "Booted"' | head -1)"
        [ -n "$line" ] || line="$(printf '%s\n' "$all" | awk -F'|' -v w="$wanted" '$2 == w' | head -1)"
        if [ -z "$line" ]; then
            echo "No simulator is called \"$wanted\". Available:" >&2
            print_simulators >&2
            return 1
        fi
    elif [ -t 0 ] && [ -t 1 ]; then
        # Asked from a terminal: show the list and let the user pick.
        local preferred count choice
        preferred="$(printf '%s\n' "$all" | awk -F'|' '$3 == "Booted" { print NR; exit }')"
        [ -n "$preferred" ] || preferred="$(printf '%s\n' "$all" | awk -F'|' -v w="$fallback" '$2 == w { print NR; exit }')"
        preferred="${preferred:-1}"
        count="$(printf '%s\n' "$all" | wc -l | tr -d ' ')"
        echo "Which simulator?"
        printf '%s\n' "$all" | awk -F'|' '{ printf "  %2d) %-22s %-12s%s\n", NR, $2, $4, ($3 == "Booted" ? " (booted)" : "") }'
        while :; do
            printf 'Number [%s]: ' "$preferred"
            read -r choice || choice=""
            choice="${choice:-$preferred}"
            case "$choice" in
                ''|*[!0-9]*) ;;
                *) [ "$choice" -ge 1 ] && [ "$choice" -le "$count" ] && break ;;
            esac
            echo "Enter a number from 1 to $count."
        done
        line="$(printf '%s\n' "$all" | sed -n "${choice}p")"
    else
        # Not a terminal (a script, CI): the booted simulator, or the fallback.
        line="$(printf '%s\n' "$all" | awk -F'|' '$3 == "Booted"' | head -1)"
        [ -n "$line" ] || line="$(printf '%s\n' "$all" | awk -F'|' -v w="$fallback" '$2 == w' | head -1)"
        [ -n "$line" ] || line="$(printf '%s\n' "$all" | head -1)"
    fi

    SIM_UDID="${line%%|*}"
    SIM_NAME="$(printf '%s' "$line" | cut -d'|' -f2)"
}

# For a test that resets the simulator's keychain (#311): with no name given,
# from a terminal it asks, saying so; otherwise it takes "iPhone Air", never
# the booted simulator, which is most likely the one in use.
#
#   choose_test_simulator "<name or UDID, may be empty>"
choose_test_simulator() {
    if [ -z "${1:-}" ] && [ -z "${SIMULATOR:-}" ]; then
        if [ -t 0 ] && [ -t 1 ]; then
            echo "This test resets the chosen simulator's keychain: an app paired there has to pair again."
            choose_simulator "" "iPhone Air"
        else
            choose_simulator "iPhone Air" "iPhone Air"
        fi
    else
        choose_simulator "${1:-}" "iPhone Air"
    fi
}

# Two test runs on one simulator undo each other (#342): each uninstalls the
# app, resets the keychain and launches the app again, so the other's app is
# killed at whatever step it was ("Test crashed with signal kill"). A run
# holds the simulator for as long as it lasts, and a second one is refused,
# naming the first. A hold left by a run that is gone is taken over.
#
#   hold_simulator              after choosing one; adds to SIM_LOCKS
#   release_simulator           in the script's cleanup: lets go of all
hold_simulator() {
    local lock="${TMPDIR:-/tmp}/agentterm-simulator-$SIM_UDID.lock" holder
    if ! mkdir "$lock" 2>/dev/null; then
        holder="$(cat "$lock/pid" 2>/dev/null || true)"
        if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
            echo "$(basename "$0"): $SIM_NAME ($SIM_UDID) is in use by another test run, pid $holder: $(ps -o command= -p "$holder" 2>/dev/null | cut -c1-160). Wait for it to end, or stop it, then run this again." >&2
            exit 1
        fi
        rm -rf "$lock"
        mkdir "$lock" 2>/dev/null || { echo "$(basename "$0"): $SIM_NAME ($SIM_UDID) was just taken by another test run. Run this again once it has ended." >&2; exit 1; }
    fi
    echo "$$" > "$lock/pid"
    SIM_LOCKS="${SIM_LOCKS:-} $lock"
}

release_simulator() {
    local lock
    for lock in ${SIM_LOCKS:-}; do
        if [ "$(cat "$lock/pid" 2>/dev/null || true)" = "$$" ]; then rm -rf "$lock"; fi
    done
    return 0
}

# Runs beside each other, each on a simulator of its own, build into one
# folder: one at a time, the next waits. The first builds, and for the others
# there is nothing left to.
#
#   hold_build       before building
#   release_build    once built, and in the script's cleanup
hold_build() {
    local lock="$PWD/.build/ios-build.lock" holder
    mkdir -p .build
    while ! mkdir "$lock" 2>/dev/null; do
        holder="$(cat "$lock/pid" 2>/dev/null || true)"
        if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then rm -rf "$lock"; else sleep 0.5; fi
    done
    echo "$$" > "$lock/pid"
    BUILD_LOCK="$lock"
}

release_build() {
    if [ -n "${BUILD_LOCK:-}" ]; then rm -rf "$BUILD_LOCK"; fi
    BUILD_LOCK=""
}

# Shows the software keyboard in a simulator, as on a device with no
# keyboard attached. Once a Mac's keyboard has been typed on in an iPad's
# simulator, iPadOS remembers it and shrinks its own keyboard to a small
# bar: a test's steps with the keyboard up then have none to look at.
#
# Nor is that enough on an iPad (#144): iPadOS also shrinks it by itself
# while the Simulator has the Mac's keyboard connected, whatever it last
# saw (AutomaticMinimizationEnabled, on by default). With that off the
# keyboard is up: 1 run of 1, against none of 4 without it (2026-11-18).
software_keyboard() {
    xcrun simctl spawn "$1" defaults write com.apple.keyboard.preferences HardwareKeyboardLastSeen -bool false
    xcrun simctl spawn "$1" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false
}
