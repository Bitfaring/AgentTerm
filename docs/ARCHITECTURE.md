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
| `daemon` | `agenttermd`: the host with the plugins it is built with |
| `client/windows` | The Windows app: Win32, Direct2D and DirectWrite over the model |
| `client/android` | The Android app: Kotlin over `client/android/bridge`, which gives it the model |
| `client/apple` | The released app for macOS and iOS, in Swift, with its own scripts, docs and release files |

What is the same on every platform is written once, in `core`. An app holds only what its platform needs. All but `client/apple`
builds on the core; the Swift app moves onto it later.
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

## Agents

`plugins/agents` says which agents are installed, which one a session runs, and what it is doing. That is never guessed from the
screen: an agent says it itself, through its hooks.

- Claude Code is started with `--settings` and a file of the host's own, on top of the user's settings, which are not touched. A
  session whose command has `--settings` already, or in which the user types `claude`, says nothing.
- A hook is `agenttermd hook`. It tells the host over the loopback port with the owner's token, and a paired device cannot
  speak for an agent. Whatever goes wrong in it, the agent goes on.
- When the agent asks something, its hook waits, and brings back the answer that any device gives (`agentReply`). The question
  is on the terminal's screen meanwhile: whoever answers first is heard. An answer names its question by its time, so a late
  one reaches nobody. Nothing is typed blindly.
- A device shows `agentState` as it likes. The phone gives leave from a notification only for what it shows whole.

Tried with Claude Code 2.1.355. Codex, Antigravity and Copilot CLI start, but do not say yet what they do.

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

## The Windows app

The window is only a view. When no host answers, it starts `agenttermd run` from its own folder, without a console, and talks
to it as any other device does. Closing the window ends no session: opening it again shows them as they were. It draws when
something changed, not all the time.
