# AgentTerm 2

A small, fast terminal: tabs of shells on macOS, Windows and Linux, which an iPhone, an Android phone or a browser
can watch and type into over [Tailscale](https://tailscale.com). Nothing else.

**Status: early.** The macOS app runs: tabs, the remote host, and tabs of another computer. The iPhone and iPad
app pairs with a computer and shows and types into its tabs. Its shells live in a
background service, `agenttermd`, which starts at login: quitting the app ends none of them, and opening it again
shows the same tabs. Not yet in the app's own tabs: selecting and copying, scrollback, find and links. What is
planned and why: [`docs/DESIGN.md`](docs/DESIGN.md).

- Core in Rust; native shells: AppKit + Metal (macOS), UIKit + Metal (iOS), C++ Win32 + Direct3D 11 (Windows),
  GTK 4 + OpenGL (Linux, proposed), Kotlin + OpenGL ES (Android), WebGL 2 (browser).
- Performance and memory come first, kept by a performance gate.

## Run on macOS

```sh
scripts/build-libghostty-vt.sh   # once: the emulator library (needs Zig)
scripts/run-macos.sh             # build, then open the app; --help for the options
```

## Run on iPhone

```sh
scripts/run-ios.sh               # build, then open the app on a simulator (needs XcodeGen)
```

AgentTerm 2 replaces AgentTerm 1, the Mac terminal for coding agents with an iPhone remote, in this repository;
AgentTerm 1 stays in its history and its releases. MIT License: [`LICENSE`](LICENSE).
