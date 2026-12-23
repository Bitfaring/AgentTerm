#!/usr/bin/env bash
# Tests the iPhone app over the Rust core as a user would use it: in a simulator of its own, paired
# with a host of its own (another folder, port and home than any app's). Needs Tailscale to be on, as
# pairing does. SHOTS names a folder for pictures of the screens,
# DEVICE_TYPE another device, such as "iPad mini (A17 Pro)".
#
#   scripts/test-ios.sh [what `xcodebuild test` takes]
set -euo pipefail

cd "$(dirname "$0")/.."
kind="${DEVICE_TYPE:-iPhone 18 Pro}"
name="AgentTerm Trial, $kind"
cargo build --locked -p agenttermd
cargo run --locked -p agentterm-market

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

mkdir -p "$trial/home/bin" "$trial/home/project/src" "$trial/state"
# Without this file zsh asks questions first.
echo "export PATH=\"$trial/home/bin:\$PATH\"" >"$trial/home/.zshrc"
echo "the first line" >"$trial/home/project/notes.txt"
cp scripts/stand-in-claude.py "$trial/home/bin/claude"
export AGENTTERM_STATE_DIR="$trial/state" AGENTTERM_PORT="${AGENTTERM_PORT:-7792}"
# What an app opened from the Dock has, and nothing of the terminal this runs in.
env -i HOME="$trial/home" USER="$USER" SHELL=/bin/zsh TMPDIR="${TMPDIR:-/tmp}" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  AGENTTERM_STATE_DIR="$AGENTTERM_STATE_DIR" AGENTTERM_PORT="$AGENTTERM_PORT" target/debug/agenttermd run 2>"$trial/host.log" &
host=$!
for _ in $(seq 100); do
  if [ -f "$AGENTTERM_STATE_DIR/token" ] && nc -z 127.0.0.1 "$AGENTTERM_PORT"; then break; fi
  if ! kill -0 "$host" 2>/dev/null; then cat "$trial/host.log" >&2; exit 1; fi
  sleep 0.1
done

echo y | target/debug/agenttermd plugins add target/market/files-*.wasm >/dev/null

# Made by an earlier run of this script, if there is one.
device="$(xcrun simctl list devices available | grep -F "$name (" | grep -Eo '[0-9A-F-]{36}' | head -1 || true)"
if [ -z "$device" ]; then
  device="$(xcrun simctl create "$name" "$kind")"
else
  # As new: it would remember what the user allowed the app, which is asked only once.
  xcrun simctl shutdown "$device" 2>/dev/null || true
  xcrun simctl erase "$device"
fi
xcrun simctl bootstatus "$device" -b >/dev/null
# A keyboard that changes what it has typed.
xcrun simctl spawn "$device" defaults write .GlobalPreferences AppleKeyboards -array \
  "en_US@sw=QWERTY;hw=Automatic" "vi_VN-Telex@sw=QWERTY;hw=Automatic"

(cd client/swift/iOS && xcodegen --quiet)
build=(-project client/swift/iOS/AgentTerm.xcodeproj -scheme AgentTerm -destination "id=$device"
  -derivedDataPath "$PWD/target/ios" -quiet)
xcodebuild "${build[@]}" build-for-testing

# After the build: the code is good for five minutes. It is not printed.
link="$(target/debug/agenttermd pair | grep -Eo 'agentterm[a-z-]*://[^ ]+')"
result=0
TEST_RUNNER_PAIRING_LINK="$link" TEST_RUNNER_SHOTS="${SHOTS:-}" \
  xcodebuild "${build[@]}" test-without-building "$@" >"$trial/tests.log" 2>&1 || result=$?
sed -E 's,agentterm[a-z-]*://[^ ]*,(the link),g' "$trial/tests.log"
[ "$result" = 0 ]
