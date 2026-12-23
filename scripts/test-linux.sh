#!/usr/bin/env bash
# Tests the Linux app with a display and a host of its own: another folder, port and home than any
# app's. Needs xvfb and zsh. SHOTS names a folder for pictures of the window.
set -euo pipefail

cd "$(dirname "$0")/.."
cargo build --locked -p agenttermd -p agentterm-linux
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

mkdir -p "$trial/home/bin" "$trial/state" "$trial/run"
chmod 700 "$trial/run"
export TRIAL_HOME="$trial/home"
# Without this file zsh asks questions first.
echo "export PATH=\"$trial/home/bin:\$PATH\"" >"$trial/home/.zshrc"
cp scripts/stand-in-claude.py "$trial/home/bin/claude"
export AGENTTERM_STATE_DIR="$trial/state" AGENTTERM_PORT="${AGENTTERM_PORT:-7791}"
# All that an app opened from the desktop has is here, and nothing of the terminal this runs in.
env -i HOME="$trial/home" USER="${USER:-$(id -un)}" SHELL="$(command -v zsh)" LANG=C.UTF-8 PATH=/usr/local/bin:/usr/bin:/bin \
  AGENTTERM_STATE_DIR="$AGENTTERM_STATE_DIR" AGENTTERM_PORT="$AGENTTERM_PORT" target/debug/agenttermd run 2>"$trial/host.log" &
host=$!
for _ in $(seq 100); do
  if [ -f "$AGENTTERM_STATE_DIR/token" ] && (exec 3<>"/dev/tcp/127.0.0.1/$AGENTTERM_PORT") 2>/dev/null; then break; fi
  if ! kill -0 "$host" 2>/dev/null; then cat "$trial/host.log" >&2; exit 1; fi
  sleep 0.1
done

# Built with the cargo of the user, and run with a home of its own. No desktop is spoken to.
if [ -n "${SHOTS:-}" ]; then mkdir -p "$SHOTS"; SHOTS="$(cd "$SHOTS" && pwd)"; export SHOTS; fi
env HOME="$trial/home" CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" \
  XDG_RUNTIME_DIR="$trial/run" XDG_CONFIG_HOME="$trial/home/.config" DBUS_SESSION_BUS_ADDRESS=disabled: \
  GDK_BACKEND=x11 GSK_RENDERER=cairo GSETTINGS_BACKEND=memory GTK_A11Y=none \
  xvfb-run --auto-servernum --server-args "-screen 0 1400x900x24" \
  cargo test --locked -p agentterm-linux -- --include-ignored --nocapture
