# Building

The released app for macOS and iOS is built from `client/apple`: see
[its development guide](../client/apple/docs/DEVELOPMENT.md). The rest is one Cargo workspace.

## With make

The `Makefile` has a target for all that is below, by the same names on each system. `make` alone lists them.

```sh
make bootstrap       # once: what this computer needs to build
make build-windows   # or build-macos, build-linux, build-ios, build-android; also release-* and run-*
make check           # before a commit
```

It needs GNU make. On Windows, where there is none at first,
`powershell -ExecutionPolicy Bypass -File scripts\bootstrap.ps1` installs it with the rest. The targets run the commands below,
which work without it too.

## The core and the Windows app

Needs Windows 10 or 11, Rust and the Visual Studio C++ build tools.

```powershell
rustup target add wasm32-unknown-unknown                             # once
powershell -ExecutionPolicy Bypass -File scripts\fetch-native.ps1   # once
cargo build -p agenttermd -p agentterm-windows
.\target\debug\AgentTerm.exe
```

`fetch-native.ps1` downloads libghostty-vt and ConPTY, each pinned by version and SHA-256, into `.native/`. The build puts them
beside the programs, which need them there.

The build of `agenttermd` builds the plugins it comes with too, for WebAssembly, into `target/plugins`, and puts them in the program:
those named in `daemon/build.rs`. `cargo run -p agentterm-market` builds all of them into `target/market`, to be installed from there. [PLUGINS.md](PLUGINS.md) says how one is written.

A build is a development build: port 7718 and the folder `AgentTerm Dev` in `%LOCALAPPDATA%`. With
`--features agenttermd/release-channel,agentterm-windows/release-channel` it is a release, on port 7717 and in `AgentTerm`. The two
never share anything. `AGENTTERM_PORT` and `AGENTTERM_STATE_DIR` give a trial a host of its own.

A program that runs cannot be written over: stop the host first, or build elsewhere with `CARGO_TARGET_DIR`.

## The Mac app

Needs macOS 14 or later, Xcode and Rust. With Homebrew's `rustup`, its programs are in `/opt/homebrew/opt/rustup/bin`.

```sh
rustup target add wasm32-unknown-unknown   # once
scripts/fetch-native.sh                    # once
scripts/bundle-mac.sh                      # builds dist/mac/AgentTerm Dev.app
open "dist/mac/AgentTerm Dev.app"
```

It is signed ad hoc, which is enough on the Mac that built it. `CONFIG=release` optimizes it, and `CHANNEL=release` makes it
AgentTerm itself. For a trial, `OUT` and `IDENTIFIER` make a copy elsewhere with an identifier of its own, whose program is started
with `AGENTTERM_PORT` and `AGENTTERM_STATE_DIR`.

`scripts/test-mac.sh` tests it with a real host in a folder of its own; `SHOTS=/some/folder` leaves pictures of the window there.
What goes in `client/swift` is formatted with `xcrun swift-format format -i -r Package.swift Sources Tests iOS/AgentTerm iOS/Tests`, in that
folder.

## The iPhone app

Needs what the Mac app needs, an Xcode with iOS, and `brew install xcodegen`: the Xcode project is made from
`client/swift/iOS/project.yml` and is not kept in Git.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim   # once
scripts/fetch-native.sh                                     # once
cd client/swift/iOS && xcodegen && open AgentTerm.xcodeproj
```

Xcode builds the core by itself, with `scripts/build-ios-core.sh`. For an iPhone, choose a team under Signing & Capabilities. A
debug build is "AgentTerm Dev" and pairs with a development host.

`scripts/test-ios.sh` uses the app as a user would, in a simulator that it makes for itself and with a real host in a folder of its
own. Tailscale has to be on. `SHOTS=/some/folder` leaves pictures, and `DEVICE_TYPE="iPad mini (A17 Pro)"` tries another device.

## The Linux app

Needs Rust, a C compiler and GTK 4.14 or later with what is needed to build with it: Ubuntu 24.04 has it.

```sh
sudo apt-get install build-essential pkg-config libgtk-4-dev   # once; on Fedora gcc pkgconf-pkg-config gtk4-devel
rustup target add wasm32-unknown-unknown                       # once
scripts/fetch-native.sh                                        # once
cargo build -p agenttermd -p agentterm-linux
./target/debug/agentterm-linux
```

`scripts/bundle-linux.sh` makes a package of it for Debian and Ubuntu in `dist/linux`, with the icon and the pairing links, which
`sudo apt-get install ./dist/linux/agentterm-dev_*.deb` installs. `CONFIG=release` optimizes it, and `CHANNEL=release` makes it
AgentTerm itself. The package runs where the C library is as new as where it was built, or newer.

`scripts/test-linux.sh` tests it with a real host in a folder of its own, on a display that nobody sees: it needs `xvfb` and `zsh`.
`SHOTS=/some/folder` leaves pictures of the window there. CI does that on each pull request that touches it, and keeps the pictures
and the package for two weeks.

From a Mac or a PC the app can be checked and not linked: GTK is not there. `DOCS_RS=1 cargo check` on a copy of `client/linux/src`
whose `target_os = "linux"` is another says all that the compiler has to say.

## The host on macOS and Linux

`agenttermd` runs without a window too, and a phone or another computer's app can be paired with it. Needs Rust, and on a Mac
Xcode's command line tools.

```sh
rustup target add wasm32-unknown-unknown   # once
scripts/fetch-native.sh                    # once
cargo run -p agenttermd                    # the host
cargo run -p agenttermd -- pair            # in another terminal: a code for the other device
```

On a Mac `fetch-native.sh` downloads the official libghostty-vt, for iOS too. There is none for Linux, so there it is built from
the official source, with a pinned Zig that it downloads for that.

## The Android app

Needs JDK 21, the Android SDK with NDK 30, and Rust's `aarch64-linux-android` target.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-android-native.ps1   # once
cd client\android
.\gradlew.bat installDebug
```

There is no official libghostty-vt for Android: the script builds one from the official source, with a pinned Zig and the NDK.
On Linux and on a Mac with Apple's processor it is `scripts/fetch-native.sh android`, with `ANDROID_NDK_HOME` set; then
`./gradlew installDebug`, with `ANDROID_HOME` and `JAVA_HOME` set (Android Studio brings a JDK in `Contents/jbr/Contents/Home`).
A debug build is "AgentTerm Dev" and pairs with a development host.

For the emulator on a PC, once: `rustup target add x86_64-linux-android` and
`scripts\build-android-native.ps1 -Architectures x86_64`. From then on a debug build holds both processors; a release is for arm64
only. In Android Studio, open the folder `client\android`.

## Before a commit

```powershell
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

On Linux, after a change of the Linux app or of the core, also `scripts/test-linux.sh`. On a Mac, after a change of the Mac app or of the core, also `scripts/test-mac.sh`; of the iPhone app or of what it shares
with the Mac's, `scripts/test-ios.sh`.

CI does the same on Windows, macOS and Linux, tests the Mac and Linux apps, builds the iPhone and Android apps, and lints the workflows and `scripts/*.sh`. A pull request
runs only the jobs that its files can break; `main` runs all of them.
