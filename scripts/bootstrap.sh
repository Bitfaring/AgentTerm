#!/usr/bin/env bash
# Installs what is needed to build AgentTerm on macOS and Linux. What is there already is left as it
# is, so it can be run again. On Windows it is scripts/bootstrap.ps1.
set -euo pipefail

cd "$(dirname "$0")/.."

have() { command -v "$1" >/dev/null 2>&1; }

prepare_mac() {
  if ! xcodebuild -version >/dev/null 2>&1; then
    echo "[action]  Install Xcode from the App Store and open it once, then run this again." >&2
    exit 1
  fi
  echo "[ok]      $(xcodebuild -version | head -1)"
  if ! have brew; then
    echo "[action]  Install Homebrew from https://brew.sh, then run this again." >&2
    exit 1
  fi
  if have xcodegen; then echo "[ok]      xcodegen"; else brew install xcodegen; fi
  if ! have rustup && [ ! -x "$(brew --prefix)/opt/rustup/bin/rustup" ]; then brew install rustup; fi
  if ! have rustup; then
    # Homebrew does not link its programs.
    PATH="$(brew --prefix)/opt/rustup/bin:$PATH"
    echo "[action]  Put this in ~/.zshrc: export PATH=\"$(brew --prefix)/opt/rustup/bin:\$PATH\""
  fi
}

prepare_linux() {
  if have apt-get; then
    local package missing=()
    # What builds the app, and what tests it.
    for package in build-essential pkg-config libgtk-4-dev curl xz-utils xvfb zsh; do
      dpkg -s "$package" >/dev/null 2>&1 || missing+=("$package")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
      echo "[install] ${missing[*]}"
      sudo apt-get update -q
      sudo apt-get install -y "${missing[@]}"
    fi
    echo "[ok]      packages"
  elif pkg-config --exists 'gtk4 >= 4.14' 2>/dev/null; then
    echo "[ok]      GTK $(pkg-config --modversion gtk4)"
  else
    echo "[action]  Install GTK 4.14 or later and a C compiler, then run this again." >&2
    echo "          On Fedora: gcc pkgconf-pkg-config gtk4-devel" >&2
    exit 1
  fi
  if ! have rustup; then
    echo "[action]  Install Rust from https://rustup.rs, then run this again." >&2
    exit 1
  fi
}

# The NDK's version is the one the app names.
prepare_android() {
  local sdk="${ANDROID_HOME:-}" folder ndk
  for folder in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    if [ -z "$sdk" ] && [ -d "$folder" ]; then sdk="$folder"; fi
  done
  ndk="$(sed -n 's/^ *ndkVersion = "\(.*\)"$/\1/p' client/android/app/build.gradle.kts)"
  if [ -z "$sdk" ] || [ ! -d "$sdk/ndk/${ndk:?is not in build.gradle.kts}" ]; then
    echo "[action]  Only for the Android app: install NDK $ndk with Android Studio, then run this again."
    echo "          An SDK that is elsewhere is named by ANDROID_HOME."
    return
  fi
  echo "[ok]      Android NDK $ndk ($sdk)"
  rustup target add aarch64-linux-android
  ANDROID_NDK_HOME="$sdk/ndk/$ndk" scripts/fetch-native.sh android
}

system="$(uname -s)"
case "$system" in
  Darwin) prepare_mac ;;
  Linux) prepare_linux ;;
  *) echo "On Windows it is scripts/bootstrap.ps1" >&2; exit 1 ;;
esac
# Homebrew's rustup comes without a toolchain.
rustup show active-toolchain >/dev/null 2>&1 || rustup default stable
rustup target add wasm32-unknown-unknown
if [ "$system" = Darwin ]; then rustup target add aarch64-apple-ios aarch64-apple-ios-sim; fi
scripts/fetch-native.sh
prepare_android

echo
echo "Ready. 'make' lists what can be made."
