#!/usr/bin/env bash
# Builds AgentTerm.app for macOS: the Rust core (release), the Swift app, then the bundle, with
# the background service agenttermd beside the app's own program.
#   scripts/build-macos.sh            -> apps/macos/build/AgentTerm.app
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/apps/macos/build"
app="$out/AgentTerm.app"
version="0.1.0"

if [[ ! -f "$root/core/third_party/libghostty-vt/1.1.0/lib/libghostty-vt.a" ]]; then
  echo "libghostty-vt is missing: run scripts/build-libghostty-vt.sh first" >&2
  exit 1
fi

(cd "$root/core" && cargo build --release -p at-ffi -p at-daemon)
(cd "$root/apps/macos" && swift build -c release)
bin="$(cd "$root/apps/macos" && swift build -c release --show-bin-path)/AgentTerm"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/AgentTerm"
strip -x "$app/Contents/MacOS/AgentTerm"
cp "$root/core/target/release/agenttermd" "$app/Contents/MacOS/agenttermd"
strip -x "$app/Contents/MacOS/agenttermd"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AgentTerm</string>
  <key>CFBundleIdentifier</key><string>dev.agentterm.AgentTerm2</string>
  <key>CFBundleName</key><string>AgentTerm</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Pairing link</string>
      <key>CFBundleURLSchemes</key><array><string>agentterm</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/agenttermd"
codesign --force --sign - "$app"
echo "built $app ($(du -sh "$app" | cut -f1))"
