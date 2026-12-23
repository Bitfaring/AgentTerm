<div align="center">

# AgentTerm

**A native Mac terminal for coding agents, with a built-in browser and MCP tools, and an iPhone remote.**

[![CI](https://github.com/Bitfaring/AgentTerm/actions/workflows/ci.yml/badge.svg)](https://github.com/Bitfaring/AgentTerm/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Bitfaring/AgentTerm?include_prereleases&label=release)](https://github.com/Bitfaring/AgentTerm/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platforms](https://img.shields.io/badge/platforms-macOS%2014%2B%20%7C%20iOS%2017%2B-lightgrey)
[![Discord](https://img.shields.io/badge/Discord-join-5865F2?logo=discord&logoColor=white)](https://discord.gg/Ksagmsd6j)

<img src="client/apple/docs/screenshots/mac.png" alt="AgentTerm on macOS: an agent beside the page it opened in AgentTerm's browser and the shell it runs commands in" width="900">

</div>

Run Claude Code, Codex, Antigravity and GitHub Copilot CLI on your Mac, each in a real terminal that keeps running
when the window is closed. The shells and browser pages the agents use are tabs you can watch and take over, and
your iPhone reaches the same sessions over [Tailscale](https://tailscale.com).

## Features

- **Every agent, one click**, in a project folder or a new Git worktree, with what each one is doing at a glance:
  working, asking, waiting for permission or done, and what its account has left.
- **Sessions that keep running** with the app closed, plus **schedules** and **handoff** to another agent when
  one runs out of quota.
- **Built-in MCP server and Chromium browser**: agents open shells and pages you can see, type in and take over.
- **Git, files and history** beside the terminal: stage, commit, push, edit files, preview Markdown, resume a past
  conversation.
- **Inbox, notifications and a Live Activity** on the Mac and the iPhone at once, end-to-end encrypted.
- **SSH hosts and a second Mac**, one click each.
- **iPhone remote**: pair with a QR code for the same sessions, folders, Git, files and browser, with a key bar
  made for prompts.

<p>
<img src="client/apple/fastlane/screenshots/en-US/01-sessions.png" alt="Sessions on iPhone" width="190">
<img src="client/apple/fastlane/screenshots/en-US/02-terminal.png" alt="Terminal on iPhone" width="190">
<img src="client/apple/fastlane/screenshots/en-US/04-git.png" alt="Git changes on iPhone" width="190">
<img src="client/apple/fastlane/screenshots/en-US/07-browser.png" alt="The Mac's browser on iPhone" width="190">
</p>

## Install

**Mac**, with [Homebrew](https://brew.sh):

```sh
brew tap bitfaring/tap
brew trust bitfaring/tap     # Homebrew 7 and later
brew install --cask agentterm
```

Update with `brew upgrade --cask agentterm`. Or download `AgentTerm-<version>.dmg` from
[Releases](https://github.com/Bitfaring/AgentTerm/releases) and drag it to Applications. The app is signed,
notarized and built for Apple silicon.

**iPhone**: [AgentTerm on the App Store](https://apps.apple.com/us/app/agentterm-ai-coding-anywhere/id6833452372).

You need macOS 14 or later, iOS 17 or later, at least one agent CLI on the Mac, and
[Tailscale](https://tailscale.com) on both devices, signed in to the same account.

## Getting started

1. Open AgentTerm on the Mac and add a project folder. An onboarding sets up the agents' hooks and MCP server,
   macOS permissions and pairing; every step can be skipped and done later in Settings.
2. Start an agent with its button in the toolbar.
3. Click **Pair Device** and scan the code with the iPhone app.

## Compatibility

Use the Mac app and the iPhone app from the same row, and restart the host when the Mac app offers to.

| Mac app | iPhone app | Protocol |
|---|---|---|
| 0.15.2 | 0.15.2 | 45 |
| 0.15.1 | 0.15.1 | 45 |
| 0.15.0 | 0.15.0 | 40 |
| 0.14.x | 0.14.x | 39 |
| 0.13.x | 0.13.x | 36 |
| 0.12.x | 0.12.x | 32 |
| 0.11.x | 0.11.x | 31 |
| 0.10.x | 0.10.x | 28 |
| 0.8.x, 0.9.x | 0.8.x, 0.9.x | 22 |
| 0.7.x | 0.7.x | 15 |
| 0.6.x | 0.6.x | 7 |
| 0.4.x, 0.5.x | 0.4.x, 0.5.x | 6 |
| 0.2.x, 0.3.x | 0.2.x, 0.3.x | 5 |
| 0.1.x | 0.1.x | 4 |

## Security and privacy

- The host listens only on `127.0.0.1` and the Mac's Tailscale address. Each iPhone pairs with a one-time code and
  gets its own token, which the Mac can revoke.
- Terminals, files and pages travel between your devices over Tailscale only. Push notifications go through a small
  relay, encrypted for your iPhone alone; the relay keeps nothing.
- Account usage is read from each agent's sign-in and sent only to the service that issued it
  (`agenttermd --no-account-usage` turns it off).
- Released apps can send crash reports and feature counts through Firebase, each behind a switch asked at first
  launch, never terminal content, prompts or file names. A build from source sends nothing and has no relay.

Details in [SECURITY.md](SECURITY.md) and the [privacy policy](https://bitfaring.com/products/agentterm/privacy/).

## What is being built

The next AgentTerm is one light core in Rust for every platform, with everything beyond the terminal and remote access as a
plugin. It lives beside the released app until it replaces it, and is not released yet. The features above are the
released app's.

| | State |
|---|---|
| Windows | The window, the terminal, tabs, pairing, plugins in panels around the terminal, installing them |
| Android | The remote: pairing, sessions, the terminal, a page for each plugin's view, notifications that can be answered |
| macOS | The window, as on Windows. The released Swift app is still the one to use |
| iOS | The remote, as on Android. The released Swift app is still the one to use |
| Linux | The window, as on Windows. Tried by its tests only, not on a desktop yet |

## Layout

| Folder | Holds |
|---|---|
| `core/` | The terminal, sessions and remote access, without a window |
| `plugins/` | One crate for each plugin: Tailscale and Claude Code, which it comes with, and those of the market |
| `market/` | Builds the market, where plugins are installed from |
| `daemon/` | `agenttermd`, the host that keeps the sessions |
| `client/` | The apps: `windows`, `android`, `linux`, `swift` for the Mac and the iPhone, and `apple` with the released Swift app and all that belongs to it |
| `scripts/` | What the core and the apps on it need to build |
| `docs/` | The architecture, and the rules for working here |

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): the core, plugins, networks and the protocol
- [docs/PLUGINS.md](docs/PLUGINS.md): using, writing and publishing plugins
- [docs/BUILD.md](docs/BUILD.md): building and testing the core, Windows and Android
- The released app: [what it does](client/apple/docs/SPEC.md), [design](client/apple/docs/DESIGN.md),
  [development](client/apple/docs/DEVELOPMENT.md), [testing](client/apple/docs/TESTING.md) and
  [releasing](client/apple/docs/RELEASE.md)
- [Issues](https://github.com/Bitfaring/AgentTerm/issues), [support](https://bitfaring.com/products/agentterm/support/)
  and [Discord](https://discord.gg/Ksagmsd6j): questions, bugs and ideas

## License

[MIT](LICENSE). Third-party software is listed in [THIRD_PARTY_NOTICES.md](client/apple/THIRD_PARTY_NOTICES.md).
