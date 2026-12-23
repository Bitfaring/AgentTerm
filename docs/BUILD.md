# Building

The released app for macOS and iOS is built from `client/apple`: see
[its development guide](../client/apple/docs/DEVELOPMENT.md). The rest is one Cargo workspace.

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

## The Android app

Needs JDK 21, the Android SDK with NDK 30, and Rust's `aarch64-linux-android` target.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-android-native.ps1   # once
cd client\android
.\gradlew.bat installDebug
```

There is no official libghostty-vt for Android: the script builds one from the official source, with a pinned Zig and the NDK.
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

macOS and Linux are not set up for the core yet.
