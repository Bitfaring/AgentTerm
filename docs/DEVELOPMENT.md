# Developing AgentTerm

How to build, run and test AgentTerm from source, and how the code is laid
out. For what the product does see [SPEC.md](SPEC.md), for the architecture
and protocol [DESIGN.md](DESIGN.md), and for releasing [RELEASE.md](RELEASE.md).

## Build and run

`make` lists shortcuts for everything below (`make run`, `make test`,
`make test-ios`, `make release`, ...). The version of both apps is the one
line in the `VERSION` file; `make bump V=0.3.0` changes it.

You need Xcode 16 or later (Swift 5.10+), and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) for the iPhone app.

```sh
git clone https://github.com/Bitfaring/AgentTerm.git
cd AgentTerm
./scripts/run-mac.sh              # build and open the Mac app
```

A build made this way is **AgentTerm Dev**: an app of its own with its own
data, port and pairing links, so it can run next to the released app without
touching its sessions.

```sh
./scripts/run-mac.sh --release        # optimized build
./scripts/run-mac.sh --keep-sessions  # do not restart the daemon
./scripts/bundle-mac.sh               # only build the app bundle in dist/
```

iPhone, in the iOS Simulator:

```sh
brew install xcodegen
./scripts/run-ios.sh              # asks which simulator to use
./scripts/run-ios.sh "iPhone 17"  # or name one (a UDID works too)
./scripts/pair-ios.sh "iPhone 17" # pair it with the app running on this Mac
```

All three in one go, the Mac app, the iPhone app and the pairing:

```sh
./scripts/run-all.sh "iPhone 17"  # or: make run-all SIM="iPhone 17"
```

The simulator has no camera, so `pair-ios.sh` pairs with a link instead of the
QR code. On a real iPhone, run `xcodegen` in `iOS/`, open
`iOS/AgentTerm.xcodeproj`, pick your team under Signing and run.

## Formatting and lint

The code is formatted with [swift-format](https://github.com/swiftlang/swift-format),
which comes with Xcode; its settings are in `.swift-format`.

```sh
make format     # rewrite the Swift files in place
make lint       # report what is off, change nothing; CI runs this and fails on any finding
make check      # lint, build and test
```

## What CI holds a change to

`.github/workflows/ci.yml` runs on every pull request and on `main`; on
another branch with `gh workflow run ci.yml --ref <branch>`. Its last job,
**Quality gate**, passes only when every other one did.

| Gate | What it stops | On your Mac |
|---|---|---|
| Formatting | Code swift-format would write otherwise | `make lint` |
| SwiftLint | Mistakes, not style: which rules and why is in `.swiftlint.yml` | `swiftlint lint --strict` |
| Workflows and scripts | What actionlint and shellcheck find | `actionlint`, `shellcheck --severity=warning scripts/*.sh` |
| Unused code | Swift code neither app, the host nor a test uses | `scripts/unused-code.sh` |
| Build and test | A failing test, or tests that reach less of the code than they did | `scripts/check-coverage.sh` |
| Release build | What only the optimized build shows | `swift build -c release` |
| Address and thread sanitizer | Memory used wrongly, two threads at one value | `scripts/test-sanitized.sh address`, `... thread` |
| iPhone app | The iPhone app or an extension that does not build; its terminal's tests | `scripts/test-phone-terminal.sh --with-app` |
| Windows | The Windows app and host that do not build, for development or for release; a failing test; memory used wrongly | On a PC: `windows\scripts\build.ps1`, `... -Channel release`, `... -Sanitize` |

The checks that need a Mac share four machines, since GitHub gives this plan
five at once and cancels a job that waited 15 minutes for one: formatting,
tests and release build are in the job "Build and test", unused code in "iPhone
app, and unused code". A job shown as cancelled with no steps got no machine:
`gh run rerun <run> --failed`.

Beside it, `security.yml` looks for secrets in the history and at what a pull
request changes in the dependencies, and `codeql.yml` analyses the code.
Every action is pinned to a commit, which Dependabot moves on. It does not see
the two libraries the Windows app is built with: their versions and digests are
in `windows/scripts/fetch-native.ps1`, and are moved on by hand.

`make quality` runs the first four, about a minute and a half. They need
`brew install swiftlint shellcheck actionlint periphery xcodegen`; CI takes the
versions in `scripts/pinned-versions.txt`.

Code Periphery reports and that has to stay gets `// periphery:ignore - <why>`
above it. The least coverage of each part is in `scripts/check-coverage.sh`: it
is raised when the tests reach more, and lowered only with a reason.

## Trying the permission prompts again

`make reset-permissions` takes back every macOS privacy permission given to
AgentTerm Dev (`scripts/reset-macos-permissions.sh --released` includes the
released app), so the prompts and Settings > Permissions can be tried from
the start.

## Tests

```sh
swift test                # protocol, PTY, host server, end to end
./scripts/test-ios.sh     # iPhone UI test against throwaway hosts
```

`test-ios.sh` resets the keychain of the simulator it runs in, so an app
paired there has to pair again.

## How it works

```
 Mac app ─────┐
              ├── WebSocket (JSON + binary frames) ── agenttermd ── PTYs ── claude, codex, agy, copilot
 iPhone app ──┘         127.0.0.1 / the ways turned on
```

| Path | What it is |
|---|---|
| `Sources/AgentTermProtocol` | Wire protocol shared by the host and every client |
| `Sources/AgentTermHost` | macOS only: PTYs, sessions and their screens ([libghostty-vt](https://github.com/ghostty-org/ghostty)), WebSocket server, agent detection, usage |
| `Sources/agenttermd` | The host daemon |
| `Sources/AgentTermClient` | WebSocket client for macOS and iOS |
| `Sources/AgentTermTerminal` | Terminal view bound to a session: the app's own on the Mac ([libghostty-vt](https://github.com/ghostty-org/ghostty)), [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) on the iPhone |
| `Sources/AgentTermTelemetry` | The closed list of events the apps may report, and the user's choices about it; links no service |
| `Sources/AgentTermFirebase` | Firebase behind it, used only by a released build that was given a config file |
| `Sources/AgentTermMac` | The macOS app: its window with AppKit (`Window/`), Settings and the sheets with SwiftUI |
| `iOS/` | The iPhone app (SwiftUI) and its UI test; the Xcode project is generated from `project.yml` |
| `scripts/` | Build, run, test and release scripts |
| `packaging/homebrew/` | The Homebrew cask, published to [Bitfaring/homebrew-tap](https://github.com/Bitfaring/homebrew-tap) by each release |

## Contributing

Issues and pull requests are welcome. Before opening a pull request, run
`make check` (lint, build and test), and `./scripts/test-ios.sh` if you touched the
iPhone app. Commit messages follow
[Conventional Commits](https://www.conventionalcommits.org).
