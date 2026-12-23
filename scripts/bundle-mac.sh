#!/usr/bin/env bash
# Builds the Mac app over the Rust core into dist/mac. It is signed ad hoc, which is enough to run
# it on the Mac that built it.
#
#   scripts/bundle-mac.sh                          a development build, "AgentTerm Dev"
#   CONFIG=release scripts/bundle-mac.sh           the same, optimized
#   CHANNEL=release CONFIG=release scripts/bundle-mac.sh    AgentTerm itself
#   OUT=/some/folder IDENTIFIER=com.example.app scripts/bundle-mac.sh    a copy for a trial
#
# CHANNEL decides the name, the identifier, the folder, the port and the links: the two builds never
# share anything.
set -euo pipefail

cd "$(dirname "$0")/.."
config="${CONFIG:-debug}"
channel="${CHANNEL:-dev}"
version="${VERSION:-$(sed -n 's/^version = "\(.*\)"$/\1/p' daemon/Cargo.toml)}"
cargo_flags=()
case "$config" in
  debug) ;;
  release) cargo_flags+=(--release) ;;
  *) echo "CONFIG is debug or release" >&2; exit 2 ;;
esac
case "$channel" in
  dev) name="AgentTerm Dev" identifier="com.manhpham.agentterm.dev" scheme="agentterm-dev" ;;
  release)
    name="AgentTerm" identifier="com.manhpham.agentterm" scheme="agentterm"
    cargo_flags+=(--features "agenttermd/release-channel,agentterm-swift/release-channel")
    ;;
  *) echo "CHANNEL is dev or release" >&2; exit 2 ;;
esac
identifier="${IDENTIFIER:-$identifier}"
app="${OUT:-dist/mac}/$name.app"

cargo build --locked -p agenttermd -p agentterm-swift ${cargo_flags[@]+"${cargo_flags[@]}"}
core="$PWD/target/$config"
swift_flags=(--package-path client/swift -c "$config" --product AgentTermMac)
binaries="$(swift build "${swift_flags[@]}" --show-bin-path)"
# Swift does not see that the core is another one, and would not link the app anew.
if [ "$core/libagentterm_swift.a" -nt "$binaries/AgentTermMac" ]; then rm -f "$binaries/AgentTermMac"; fi
AGENTTERM_CORE="$core" swift build "${swift_flags[@]}"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchAgents"
cp "$binaries/AgentTermMac" "$app/Contents/MacOS/AgentTerm"
cp "$core/agenttermd" "$app/Contents/MacOS/agenttermd"
cp client/apple/assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

# What macOS says when a program in a session wants something: it holds the terminal responsible for
# what runs in it, and refuses without asking when there is no such text.
wants=""
want() { wants+="  <key>$1</key><string>A program running in $name wants to $2.</string>"$'\n'; }
want NSAppleEventsUsageDescription "control another app"
want NSCameraUsageDescription "use the camera"
want NSMicrophoneUsageDescription "use the microphone"
want NSSpeechRecognitionUsageDescription "use speech recognition"
want NSLocalNetworkUsageDescription "use the local network"
want NSBluetoothAlwaysUsageDescription "use Bluetooth"
want NSCalendarsFullAccessUsageDescription "access your calendars"
want NSContactsUsageDescription "access your contacts"
want NSRemindersFullAccessUsageDescription "access your reminders"
want NSPhotoLibraryUsageDescription "access your photos"
want NSLocationUsageDescription "use your location"
want NSDesktopFolderUsageDescription "access files in your Desktop folder"
want NSDocumentsFolderUsageDescription "access files in your Documents folder"
want NSDownloadsFolderUsageDescription "access files in your Downloads folder"
want NSRemovableVolumesUsageDescription "access files on a removable volume"
want NSNetworkVolumesUsageDescription "access files on a network volume"
want NSAudioCaptureUsageDescription "record this Mac's audio"
want NSSystemAdministrationUsageDescription "administer this Mac"

readonly PLIST_HEAD='<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">'

cat >"$app/Contents/Info.plist" <<PLIST
$PLIST_HEAD
<dict>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleExecutable</key><string>AgentTerm</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>$identifier.pair</string>
    <key>CFBundleURLSchemes</key><array><string>$scheme</string></array>
  </dict></array>
$wants</dict>
</plist>
PLIST

# For "Start when you log in", which the user turns on in the app's settings. What it runs starts the
# host and ends; the host is not of its group, and stays when this is turned off.
cat >"$app/Contents/Library/LaunchAgents/host.plist" <<PLIST
$PLIST_HEAD
<dict>
  <key>Label</key><string>$identifier.host</string>
  <key>BundleProgram</key><string>Contents/MacOS/AgentTerm</string>
  <key>ProgramArguments</key><array><string>AgentTerm</string><string>--host</string></array>
  <key>RunAtLoad</key><true/>
  <key>AbandonProcessGroup</key><true/>
</dict>
</plist>
PLIST

plutil -lint -s "$app/Contents/Info.plist" "$app/Contents/Library/LaunchAgents/host.plist"
entitlements=client/apple/assets/AgentTerm.entitlements
codesign --force --sign - --entitlements "$entitlements" "$app/Contents/MacOS/agenttermd"
codesign --force --sign - --entitlements "$entitlements" "$app"
echo "Built $app"
