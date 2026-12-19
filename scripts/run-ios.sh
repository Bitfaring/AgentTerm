#!/usr/bin/env bash
# Builds the iPhone app and opens it on a simulator.
#   scripts/run-ios.sh                    -> the first available iPhone simulator
#   scripts/run-ios.sh "iPhone 18 Pro"    -> that simulator
# The Xcode project is generated from apps/ios/project.yml (XcodeGen); open it to run the app
# on a device, with your own team for signing.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
ios="$root/apps/ios"
derived="$ios/build"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  sed -n 2,6p "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi
for tool in xcodegen xcrun; do
  command -v "$tool" >/dev/null || { echo "$tool is needed" >&2; exit 1; }
done

name="${1:-$(xcrun simctl list devices available | grep -m1 -o 'iPhone[^(]*' | sed 's/ *$//')}"
device="$(xcrun simctl list devices available | grep -F "$name (" | grep -m1 -oE '[0-9A-F-]{36}')"
if [[ -z "$device" ]]; then
  echo "no simulator named \"$name\"" >&2
  exit 1
fi

(cd "$ios" && xcodegen --quiet)
xcodebuild -project "$ios/AgentTerm.xcodeproj" -scheme AgentTerm -destination "id=$device" \
  -derivedDataPath "$derived" -quiet build
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl install "$device" "$derived/Build/Products/Debug-iphonesimulator/AgentTerm.app"
xcrun simctl launch --terminate-running-process "$device" com.manhpham.agentterm.dev
echo "running on $name; open Device Hub (or Simulator) in Xcode to see it"
