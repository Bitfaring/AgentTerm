#!/usr/bin/env bash
# Builds the Linux app into dist/linux, as a package for Debian and Ubuntu.
#
#   scripts/bundle-linux.sh                          a development build, "AgentTerm Dev"
#   CONFIG=release scripts/bundle-linux.sh           the same, optimized
#   CHANNEL=release CONFIG=release scripts/bundle-linux.sh    AgentTerm itself
#
# CHANNEL decides the name, the identifier, the folder, the port and the links: the two builds never
# share anything, and can be installed beside each other.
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
  dev) name="AgentTerm Dev" package="agentterm-dev" identifier="com.manhpham.agentterm.dev" ;;
  release)
    name="AgentTerm" package="agentterm" identifier="com.manhpham.agentterm"
    cargo_flags+=(--features "agenttermd/release-channel,agentterm-linux/release-channel")
    ;;
  *) echo "CHANNEL is dev or release" >&2; exit 2 ;;
esac

cargo build --locked -p agenttermd -p agentterm-linux ${cargo_flags[@]+"${cargo_flags[@]}"}

tree="dist/linux/$package"
rm -rf "$tree"
# The app starts the host that is beside it.
install -Dm755 "target/$config/agentterm-linux" "$tree/usr/lib/$package/agentterm"
install -Dm755 "target/$config/agenttermd" "$tree/usr/lib/$package/agenttermd"
mkdir -p "$tree/usr/bin"
ln -s "../lib/$package/agentterm" "$tree/usr/bin/$package"
install -Dm644 client/linux/icon.png "$tree/usr/share/icons/hicolor/512x512/apps/$identifier.png"
install -Dm644 LICENSE "$tree/usr/share/doc/$package/copyright"

mkdir -p "$tree/usr/share/applications"
cat >"$tree/usr/share/applications/$identifier.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=$name
Comment=Terminals and coding agents that go on when the window is closed
Exec=$package %u
Icon=$identifier
Categories=System;TerminalEmulator;Development;
Keywords=terminal;shell;agent;
MimeType=x-scheme-handler/$package;
StartupNotify=true
StartupWMClass=$identifier
DESKTOP

mkdir -p "$tree/DEBIAN"
cat >"$tree/DEBIAN/control" <<CONTROL
Package: $package
Version: $version
Architecture: $(dpkg --print-architecture)
Maintainer: Bitfaring <https://github.com/Bitfaring/AgentTerm>
Section: utils
Priority: optional
Homepage: https://bitfaring.com/products/agentterm/
Depends: libgtk-4-1 (>= 4.14), libc6 (>= $(ldd --version | sed -n '1s/.* //p'))
Description: Terminals that go on when the window is closed
 A terminal for coding agents. Its sessions go on without the window, and are
 used from a phone or another computer it is paired with.
CONTROL

package_file="dist/linux/${package}_${version}_$(dpkg --print-architecture).deb"
dpkg-deb --root-owner-group --build "$tree" "$package_file" >/dev/null
echo "Built $package_file"
