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
# In the place of Claude Code: asks as it does, through the hook it was given, and says the answer.
cat >"$trial/home/bin/claude" <<'AGENT'
#!/usr/bin/env python3
import json, subprocess, sys

settings = json.load(open(sys.argv[sys.argv.index("--settings") + 1]))


def tell(event, **what):
    hook = settings["hooks"][event][0]["hooks"][0]
    told = json.dumps({"hook_event_name": event, "session_id": "trial", **what})
    return subprocess.run([hook["command"], *hook["args"]], input=told, capture_output=True, text=True).stdout


answer = tell("PermissionRequest", tool_name="Bash", tool_input={"command": "rm -r build"})
print("heard:", json.loads(answer)["hookSpecificOutput"]["decision"]["behavior"], flush=True)
tell("Stop", last_assistant_message="It is built.")
input()
AGENT
chmod +x "$trial/home/bin/claude"
export AGENTTERM_STATE_DIR="$trial/state" AGENTTERM_PORT="${AGENTTERM_PORT:-7791}"
mkdir "$AGENTTERM_STATE_DIR"
HOME="$trial/home" target/debug/agenttermd run 2>"$trial/host.log" &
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
