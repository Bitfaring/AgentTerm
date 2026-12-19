#!/usr/bin/env bash
# Builds AgentTerm.app and starts it.
#   scripts/run-macos.sh               build, then open the app
#   scripts/run-macos.sh --no-build    open the last build
#   scripts/run-macos.sh --restart     quit a running copy first (its tabs close)
#   scripts/run-macos.sh --foreground  run in this terminal, with the app's log here
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/apps/macos/build/AgentTerm.app"
bundle_id="dev.agentterm.AgentTerm2"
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
