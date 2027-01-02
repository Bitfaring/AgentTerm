<div align="center">

# AgentTerm

**A native terminal for coding agents on Mac and Windows, and an iPhone remote for it.**

[![CI](https://github.com/Bitfaring/AgentTerm/actions/workflows/ci.yml/badge.svg)](https://github.com/Bitfaring/AgentTerm/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Bitfaring/AgentTerm?include_prereleases&label=release)](https://github.com/Bitfaring/AgentTerm/releases)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platforms](https://img.shields.io/badge/platforms-macOS%2014%2B%20%7C%20Windows%2010%2B%20%7C%20iOS%2017%2B-lightgrey)
[![Discord](https://img.shields.io/badge/Discord-join-5865F2?logo=discord&logoColor=white)](https://discord.gg/Ksagmsd6j)

<img src="docs/screenshots/mac.png" alt="AgentTerm on macOS: an agent with a shell below it, and the sessions of each project folder" width="900">

</div>

Run Claude Code, Codex, Antigravity and GitHub Copilot CLI on your Mac or PC, each in a real terminal that keeps running
when the window is closed. Your iPhone reaches the same sessions on your own network, or from anywhere over
[Tailscale](https://tailscale.com).

## Features

- **Every agent, one click**, in a project folder, with what each one is doing at a glance: working, asking, waiting
  for permission or done, and what its account has left.
- **Sessions that keep running** with the app closed, in tabs and split panes on the Mac.
- **Light**: the Mac app draws its own terminals, only what changed in them, and does nothing while nothing happens
  ([figures](docs/PERFORMANCE.md)).
- **iPhone remote**: pair with a QR code for the sessions of all your computers in one list, those that wait for you
  first, with a key bar made for prompts.
- **Connects by itself**: scan one code. The iPhone reaches the computer directly on your own network, and over Tailscale
  from anywhere else. No account with us, and encrypted from one device to the other.
- **Told when an agent is done or needs you**, on the Mac and the iPhone at once, with Allow and Deny in the
  notification, widgets and a Live Activity.
- **AgentTerm Pro**, bought in the iPhone app, adds the Apple Watch, widgets, Siri and Shortcuts, and more than two
  computers. Everything else is free.
- **Without opening the app**: ask Siri which agents are waiting and answer them, on the iPhone or the Apple Watch, and
  carry a session from one device to the other with Handoff.
- **Talk and listen**: say what an agent is to do, and hear its answer. On the Mac and the iPhone (macOS 26, iOS 26)
  what you say is turned into text on the device, and the voice and its speed are yours to pick.
- **Your terminal, your way**: font, size, cursor and scrollback, set on each device for itself.
- **A second computer**, one click away, a Mac or a PC.

<p>
<img src="fastlane/screenshots/en-US/01-sessions.png" alt="Sessions on iPhone" width="190">
<img src="fastlane/screenshots/en-US/02-terminal.png" alt="Terminal on iPhone" width="190">
<img src="fastlane/screenshots/en-US/03-usage.png" alt="What each account has left, on iPhone" width="190">
<img src="fastlane/screenshots/en-US/04-widgets.png" alt="Widgets on the iPhone's home screen" width="190">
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

**Windows**: run `AgentTerm-<version>-windows-setup.exe` from
[Releases](https://github.com/Bitfaring/AgentTerm/releases). It installs for you alone and asks for no administrator. It
is not signed, so SmartScreen warns of it: **More info** > **Run anyway**.

**iPhone**: [AgentTerm on the App Store](https://apps.apple.com/us/app/agentterm-ai-coding-anywhere/id6833452372).

You need macOS 14 or later or Windows 10 1809 or later, iOS 17 or later and at least one agent CLI on the computer. To
reach it from outside its network, also Tailscale on both devices.

## Getting started

1. Open AgentTerm on the Mac and add a project folder. An onboarding sets up the agents' hooks, macOS
   permissions and pairing; every step can be skipped and done later in Settings.
2. Start an agent with its button in the toolbar.
3. Click **Pair Device** and scan the code with the iPhone app.

## Compatibility

Use the apps from the same row, and restart the host when the app on the computer offers to. The Windows app begins with
1.0.0.

| Mac app | iPhone app | Protocol |
|---|---|---|
| 2.0.x | 2.0.x | 48 |
| 1.0.x | 1.0.x | 47 |
| 0.16.0 | 0.16.0 | 47 |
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

- The host listens on `127.0.0.1`, on the local network and on Tailscale; each of the last two has a switch under
  Pair Device. Only paired devices get an answer. Each iPhone pairs with a one-time code and
  gets its own token, which the computer can revoke.
- What your terminals show goes straight between your devices, encrypted from one to the other by AgentTerm. Push
  notifications go through a small relay, encrypted for your iPhone alone; the relay keeps nothing.
- Account usage is read from each agent's sign-in and sent only to the service that issued it
  (`agenttermd --no-account-usage` turns it off).
- Released apps can send crash reports and feature counts through Firebase, each behind a switch asked at first
  launch, never terminal content, prompts or file names. A build from source sends nothing and has no relay.

Details in [SECURITY.md](SECURITY.md) and the [privacy policy](https://bitfaring.com/products/agentterm/privacy/).

## Documentation

- [docs/SPEC.md](docs/SPEC.md): everything the product does
- [docs/DESIGN.md](docs/DESIGN.md): architecture, and why it is so
- [docs/CONTRACT.md](docs/CONTRACT.md): the protocol, for writing a client or a host for another system
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md): build from source, tests, code layout, contributing
- [clients/windows/README.md](clients/windows/README.md): the Windows app
- [docs/TESTING.md](docs/TESTING.md) and [docs/RELEASE.md](docs/RELEASE.md): how it is tested and released
- [Issues](https://github.com/Bitfaring/AgentTerm/issues), [support](https://bitfaring.com/products/agentterm/support/)
  and [Discord](https://discord.gg/Ksagmsd6j): questions, bugs and ideas

## License

[MIT](LICENSE). Third-party software is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
