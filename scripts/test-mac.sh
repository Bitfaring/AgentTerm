#!/usr/bin/env bash
# Tests the Mac app over the Rust core, with a host of its own: another folder, port and home than
# any app's. SHOTS names a folder for a picture of what was drawn.
#
#   scripts/test-mac.sh [what `swift test` takes]
set -euo pipefail

cd "$(dirname "$0")/.."
cargo build --locked -p agenttermd -p agentterm-swift
cargo run --locked -p agentterm-market
export MARKET="$PWD/target/market"

trial="$(mktemp -d)"
host=""
clean_up() {
  if [ -n "$host" ]; then
    kill "$host" 2>/dev/null || true
    wait "$host" 2>/dev/null || true
  fi
  rm -rf "$trial"
}
trap clean_up EXIT

mkdir -p "$trial/home/bin"
export TRIAL_HOME="$trial/home"
# Without this file zsh asks questions first.
echo "export PATH=\"$trial/home/bin:\$PATH\"" >"$trial/home/.zshrc"
cp scripts/stand-in-claude.py "$trial/home/bin/claude"
export AGENTTERM_STATE_DIR="$trial/state" AGENTTERM_PORT="${AGENTTERM_PORT:-7791}"
mkdir "$AGENTTERM_STATE_DIR"
# The shell is named: a runner's account may have another, that does not read the file above.
# All that an app opened from the Dock has is here, and nothing of the terminal this runs in.
env -i HOME="$trial/home" USER="$USER" SHELL=/bin/zsh TMPDIR="${TMPDIR:-/tmp}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  AGENTTERM_STATE_DIR="$AGENTTERM_STATE_DIR" AGENTTERM_PORT="$AGENTTERM_PORT" target/debug/agenttermd run 2>"$trial/host.log" &
host=$!
for _ in $(seq 100); do
  if [ -f "$AGENTTERM_STATE_DIR/token" ] && nc -z 127.0.0.1 "$AGENTTERM_PORT"; then break; fi
  if ! kill -0 "$host" 2>/dev/null; then cat "$trial/host.log" >&2; exit 1; fi
  sleep 0.1
done

# Swift does not see that the core is another one, and would not link the tests anew.
binaries="$(swift build --package-path client/swift --show-bin-path)"
rm -rf "$binaries/AgentTermMacTests.xctest" "$binaries/AgentTermMac"
swift test --package-path client/swift "$@"
