# The core and its plugins

The direction the owner set on 2026-12-22. Where it disagrees with an older document or principle, this file wins.

## What AgentTerm is

A light, fast terminal on every platform, whose sessions can be used from any other device, and which plugins extend.

1. **The core is a terminal and remote access, nothing else.** It does not know the name of an agent, Git or MCP.
2. **Light and fast come first.** A feature that costs speed or memory when it is not used belongs in a plugin.
3. **Every platform.** Windows, macOS and Linux are hosts and clients; iPhone, iPad and Android are clients. A computer opens
   another computer's sessions the same way a phone does.
4. **Everything else is a plugin**: each agent, Git, files, MCP, hooks, system prompts.
5. **Releases work together.** An update of one app never forces an update of another.

## Layout

| Folder | Holds |
|---|---|
| `core/protocol` | Messages, frames, features, pairing links. No I/O |
| `core/websocket` | The part of WebSocket that is used, over any blocking stream |
| `core/vt` | The terminal emulator (libghostty-vt) behind a small safe interface |
| `core/pty` | Starting a program on a pseudo terminal: ConPTY on Windows |
| `core/host` | Sessions, clients, pairing, sizes, and the interfaces plugins and networks are written to |
| `core/client` | A connection to a host, on this computer or another |
| `core/model` | What a window shows and does, without the window: paired computers, the connection, the session on screen |
| `networks/*` | One crate for each way devices reach a computer: Tailscale for now |
| `plugins/*` | One crate each. They depend on `core/host`; nothing in `core` depends on them or on a network |
| `android` | The Android app: Kotlin over `android/bridge`, which gives it the model |
| `daemon` | `agenttermd`: the host with the plugins it is built with |

All of it is Rust. The Swift app beside it is AgentTerm for macOS and iOS as released; it moves onto this core later.
Each platform's window is native and thin: Win32, SwiftUI and AppKit, GTK, Android views.

## Compatibility without a version number

A protocol number made every change a new version for everything. It is replaced by three rules:

1. **What is not known is ignored**: a field, a message, a kind of device.
2. **What exists never changes.** Fields are added, always optional. None is renamed, removed or given another meaning.
3. **What is new has a name.** Each side says its features when it connects (`terminal`, `git`...), and uses only those the
   other side has too. A plugin names its own. A change the other side could not live with is a new name, `git.2`,
   offered beside `git`; no other plugin notices.

`core/protocol/tests/samples` holds what each released app sends. A folder is added with every release and never edited. If a
later change cannot read one, `cargo test` fails: nobody has to remember.

Nothing is owed to AgentTerm 0.15.2 and earlier, which speak another protocol: the owner decided on 2026-12-22 that their apps are
replaced, not served. The rules bind from the first release of this core. Until then the samples may be edited.

## Plugins

A plugin is a Rust crate that implements `Plugin` and is given to the host when it starts. It may:

- take messages by name: one the core does not know goes to the plugin that claimed it;
- change how a session is started (its command, its environment) and add fields to what is said of a session;
- hear when a session starts and ends;
- write to a session, send messages to clients, and work off the host's thread;
- show views in the areas of the window.

**Areas.** As in VS Code, a window has fixed places: `left`, `right`, `top`, `bottom` and `center`. A plugin says which
view goes where; the user may move it. On a phone each area is a page.

**Views are described, not drawn.** A plugin says what a view holds (a list, a tree, text, a diff, a form, buttons) and hears what
the user does in it. Each app draws it with its own controls. One plugin so works on every platform, looks native, and cannot
slow the terminal's drawing. What a description can hold is settled with the first app that draws one.

Plugins are built in for now. They talk to the host only through this interface, so that one can later run as a process of
its own without being rewritten.

**Bytes that are not a terminal's** (a file being copied, a web page of the other computer) are not built yet. JSON is the wrong
place for them, and they must never hold up what is typed. The core will give plugins channels: a new kind of binary frame,
each channel with a limit on what is under way, sent after terminal output. A release that does not know the kind ignores it.

## Networks

The host does not know how a device reaches it. A network is a crate that implements `Network`: it hands the host connections,
each a `Stream` of bytes, and says at which URL the computer is reached. What the bytes went through is its own business:

| Network | How | State |
|---|---|---|
| Tailscale | Listens on the computer's tailnet address | Built |
| Cloudflare Mesh | Listens on the computer's Mesh address, as with Tailscale | Possible |
| Cloudflare Tunnel | `cloudflared` brings connections to a local port of the network's own | Needs encryption first |
| A relay of one's own | The host dials out to the server, which joins it to devices | Needs encryption first |

Two rules hold for every one of them:

- **Whoever comes in through a network is another device**, also when the bytes come from this computer, as a tunnel's do. The
  computer's own token is good only on the host's own loopback port.
- **No server in the middle may read a session.** Tailscale encrypts from end to end. A tunnel or relay that ends the
  encryption itself could read the terminal and the tokens, so none ships before sessions are encrypted from device to host.
  That goes around `Stream`, with an established protocol and library, never one of our own making.

## What is ours and what is not

What others have solved is taken from them: the emulator (libghostty-vt), the pseudo terminal (ConPTY), the private network
(Tailscale), encryption. What is written here is what joins them: sessions that outlive a connection, several devices in one
session, native apps on each platform, and plugins that show agents and their work.

## Native libraries

`scripts/fetch-native.ps1` downloads libghostty-vt and ConPTY for Windows, each pinned by version and SHA-256, into
`.native/`. For Android there is no official build: `scripts/build-android-native.ps1` makes one from the official source, with
a pinned Zig and the Android NDK. macOS and Linux are not set up yet.

## The Android app

Needs JDK 21, the Android SDK with NDK 30, and Rust's `aarch64-linux-android` target.

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-android-native.ps1   # once
cd android
.\gradlew.bat installDebug
```

A debug build is "AgentTerm Dev" and pairs with a development host.
