#!/usr/bin/env bash
# Builds AgentTerm.app and starts it.
#   scripts/run-macos.sh               build, then open the app
#   scripts/run-macos.sh --no-build    open the last build
#   scripts/run-macos.sh --restart     quit a running copy first (its tabs close)
#   scripts/run-macos.sh --foreground  run in this terminal, with the app's log here
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/apps/macos/build/AgentTerm.app"
bundle_id="com.manhpham.agentterm"
# The id builds had before they took v1's (2026-12-19).
old_bundle_id="dev.agentterm.AgentTerm2"
should_build=1
should_restart=0
in_foreground=0

for arg in "$@"; do
  case "$arg" in
    --no-build) should_build=0 ;;
    --restart) should_restart=1 ;;
    --foreground) in_foreground=1 ;;
    -h | --help)
      sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "unknown option: $arg (see --help)" >&2
      exit 2
      ;;
  esac
done

if [[ $should_build == 1 ]]; then
  "$root/scripts/build-macos.sh"
elif [[ ! -d "$app" ]]; then
  echo "no build at $app: run without --no-build" >&2
  exit 1
fi

# Once, after the id changed: the service of the old id would hold port 7720, so it is stopped
# (its tabs end) and its folder, with the paired devices and the host id, becomes the new one's.
old_agent="$HOME/Library/LaunchAgents/$old_bundle_id.agenttermd.plist"
if [[ -f $old_agent ]]; then
  echo "moving AgentTerm from $old_bundle_id to $bundle_id: the old service stops, its tabs end"
  # Not asked to quit: its tabs end with the service anyway, and the quit question would wait.
  pkill -f "$app/Contents/MacOS/AgentTerm\$" 2>/dev/null || true
  launchctl bootout "gui/$(id -u)/$old_bundle_id.agenttermd" 2>/dev/null || true
  rm -f "$old_agent"
  support="$HOME/Library/Application Support"
  if [[ -d "$support/$old_bundle_id" && ! -e "$support/$bundle_id" ]]; then
    rm -f "$support/$old_bundle_id/agenttermd.sock"
    mv "$support/$old_bundle_id" "$support/$bundle_id"
  fi
fi

if pgrep -qf "$app/Contents/MacOS/AgentTerm"; then
  if [[ $should_restart == 1 ]]; then
    osascript -e "tell application id \"$bundle_id\" to quit"
    for _ in $(seq 50); do
      pgrep -qf "$app/Contents/MacOS/AgentTerm" || break
      sleep 0.1
    done
  else
    # A second copy would run as a plain terminal, not the remote host (DESIGN section 2).
    echo "AgentTerm is already running the previous build: quit it, or pass --restart" >&2
    exit 1
  fi
fi

if [[ $in_foreground == 1 ]]; then
  exec "$app/Contents/MacOS/AgentTerm"
fi
open "$app"
