#!/usr/bin/env bash
# Installs one of the tools CI checks the code with, in the version and with
# the checksum of scripts/check/pinned-versions.txt.
#
#   ./scripts/check/install-tool.sh actionlint|swiftlint|periphery <folder>
#
# For CI: on your own Mac, `brew install actionlint shellcheck swiftlint periphery`.
set -euo pipefail
cd "$(dirname "$0")/../.."

[ $# -eq 2 ] || { echo "usage: install-tool.sh actionlint|swiftlint|periphery <folder>" >&2; exit 2; }
TOOL="$1"
INTO="$2"
# shellcheck source=scripts/check/pinned-versions.txt
. scripts/check/pinned-versions.txt

case "$TOOL" in
actionlint)
    URL="https://github.com/rhysd/actionlint/releases/download/v$ACTIONLINT_VERSION/actionlint_${ACTIONLINT_VERSION}_linux_amd64.tar.gz"
    SUM="$ACTIONLINT_LINUX_SHA256" ;;
swiftlint)
    URL="https://github.com/realm/SwiftLint/releases/download/$SWIFTLINT_VERSION/swiftlint_linux_amd64.zip"
    SUM="$SWIFTLINT_LINUX_SHA256" ;;
periphery)
    URL="https://github.com/peripheryapp/periphery/releases/download/$PERIPHERY_VERSION/periphery-$PERIPHERY_VERSION.zip"
    SUM="$PERIPHERY_SHA256" ;;
*) echo "install-tool.sh: no tool called $TOOL" >&2; exit 2 ;;
esac

mkdir -p "$INTO"
FILE="$INTO/${URL##*/}"
curl -fsSL --retry 5 --retry-all-errors -o "$FILE" "$URL"
if command -v sha256sum >/dev/null; then CHECK=(sha256sum -c -); else CHECK=(shasum -a 256 -c -); fi
echo "$SUM  $FILE" | "${CHECK[@]}"
case "$FILE" in
*.tar.gz) tar xzf "$FILE" -C "$INTO" ;;
*.zip) unzip -o -q -d "$INTO" "$FILE" ;;
esac
rm "$FILE"
# SwiftLint's own needs a Swift toolchain beside it, this one nothing.
if [ -f "$INTO/$TOOL-static" ]; then mv -f "$INTO/$TOOL-static" "$INTO/$TOOL"; fi
chmod +x "$INTO/$TOOL"
"$INTO/$TOOL" "$([ "$TOOL" = actionlint ] && echo -version || echo version)" | head -1
