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
| `core/pty` | Starting a program on a pseudo terminal: ConPTY on Windows, the system's own on macOS and Linux |
| `core/host` | Sessions, clients, pairing, sizes, and running plugins |
| `core/client` | A connection to a host, on this computer or another |
| `core/model` | What a window shows and does, without the window: paired computers, the connection, the session on screen, views |
| `core/desktop` | What a computer's window remembers, decides and says, however it is drawn: the folder, tabs, views and settings. The Windows, Linux and Mac apps are drawn over it |
| `core/plugin` | What a plugin is written with, and an example |
| `plugins/*` | One crate for each plugin, those AgentTerm comes with and those of the market, and `agent-kit` for what agents share. They depend on `core/plugin`; nothing in `core` depends on them |
| `market` | Builds the market: the files of every plugin in `plugins` and the list of them, which are on GitHub Pages |
| `daemon` | `agenttermd`: the host, with the files of the plugins it comes with |
| `client/windows` | The Windows app: Win32, Direct2D and DirectWrite over `core/desktop` and the model |
| `client/android` | The Android app: Kotlin over `client/android/bridge`, which gives it the model |
| `client/linux` | The Linux app: GTK 4, and Pango and GSK for the terminal. No library of a desktop's own, so it is the same on all of them |
| `client/swift` | The Mac app over this core: SwiftUI and AppKit, and Core Text for the terminal. `AgentTermKit` in it is what the iPhone app in `iOS` has in common with it. `bridge` gives them the model, and the Mac app `core/desktop`, as C functions |
| `client/apple` | The released app for macOS and iOS, in Swift, with its own scripts, docs and release files |

What is the same on every platform is written once, in `core`. An app holds only what its platform needs. All but `client/apple`
builds on the core; `client/apple` stays until the apps over the core take its place.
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

A plugin is one WebAssembly file, for every platform. The host runs it with an interpreter (wasmi), each on a thread of its own.
[PLUGINS.md](PLUGINS.md) says how one is used and written. Why it is so:

- **WebAssembly, not a library or a program**: one file for Windows, macOS, Linux and both kinds of processor; nothing it can do
  that the host did not give it; and one that breaks takes nothing with it. An interpreter is slower than compiled code, and that
  does not matter: a plugin never touches what is typed or drawn.
- **Those AgentTerm comes with are the same kind of file.** They have no way in that others lack, and each can be removed. When
  something cannot be done as a plugin, what a plugin can do is extended.
- **What it may do is asked of the user**, from its manifest, before it is installed. What is agreed to is named by the file's
  SHA-256, so what is installed is what was looked at.
- **Views are described, not drawn.** A plugin says what a view holds and hears what the user does in it; each app draws it with
  its own controls. One plugin so works on every platform, looks native, and cannot slow the terminal's drawing.
- **Areas**, as in VS Code: `left`, `right`, `top`, `bottom` and `center`. The user may move a view. On a phone each is a page.
- **Plugins do not know each other.** They say things of a subject, and hear of those they name.
- **Only the owner manages plugins**, on the computer itself. A paired device cannot install what runs on another computer.

**Bytes that are not a terminal's** (a file being copied, a web page of the other computer) are not built yet. JSON is the wrong
place for them, and they must never hold up what is typed. The core will give plugins channels: a new kind of binary frame,
each channel with a limit on what is under way, sent after terminal output. A release that does not know the kind ignores it.

## Agents

Each agent is a plugin, over `plugins/agent-kit`. What an agent does is never guessed from the screen: it says it itself. The user's
own settings of an agent are not touched, so each is told how when it is started, with a file or words of AgentTerm's own.

| Agent | How it says what it does | Answered from |
|---|---|---|
| Claude Code | Hooks, in a file given with `--settings` | Any device |
| Codex | Notifications it rings in the terminal (OSC 9), turned on with `-c` | Its session |
| Copilot CLI | Hooks, in a plugin of its own given with `--plugin-dir` | Its session |
| Antigravity | It does not: its hooks can be set only in the user's files | Its session |

- A hook is `agenttermd hook`. It tells the host over the loopback port with the owner's token, and a paired device cannot
  speak for an agent. Whatever goes wrong in it, the agent goes on.
- When Claude Code asks something, its hook waits, and brings back the answer that any device gives. The question is on the
  terminal's screen meanwhile: whoever answers first is heard. A late answer reaches nobody. Nothing is typed blindly.
- A device offers to give leave only where it shows the whole of what is agreed to.

Tried with Claude Code 2.1.355. Codex, Copilot CLI and Antigravity are written from their documentation and not tried with the
real programs yet.

## Networks

The host does not know how a device reaches it. That is a plugin with the need `network`: it asks the host to listen at an address
of this computer (`Host::listen`), and says at which URL that is reached (`Host::set_reach`).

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
  That is the core's work, with an established protocol and library, never one of our own making.

## What is ours and what is not

What others have solved is taken from them: the emulator (libghostty-vt), the pseudo terminal (ConPTY), the private network
(Tailscale), encryption. What is written here is what joins them: sessions that outlive a connection, several devices in one
session, native apps on each platform, and plugins that show agents and their work.

## The Windows app

The window is only a view. When no host answers, it starts `agenttermd run` from its own folder, without a console, and talks
to it as any other device does. Closing the window ends no session: opening it again shows them as they were. It draws when
something changed, not all the time.

It is laid out as the Mac app was: a tool bar with the computer in use, what can be started and pairing; a narrow bar of places
at the left, whose list is shut at first; tabs over the terminal; and a panel at the right for what plugins show, which a button
in the tool bar opens and shuts. It opens as little more than a terminal. Each screen is pictured in
[`docs/screens`](screens/README.md), which the other apps are held against.

**Opening is kept light.** The processor draws (Direct3D's WARP) until there is much to draw, 40 pictures a second for two
seconds; only then is the graphics card's driver loaded, on another thread. Measured on 2026-12-23 with a release build on
Windows 11, an RTX 5070 Ti and a warm start:

| | Card from the start | Processor first |
|---|---|---|
| The window is there after | 160 ms | 30 to 50 ms |
| Private memory of the window's program | 62 MB | 13 MB |
| Processor during a flood of output, 3440 × 1400 at 144 Hz | 0.8 cores | 3.8 cores, 1.2 with the card taken over |

The host answers 130 ms after the program is started, and holds 9.5 MB.

## The Mac app

It does what the Windows app does, in the same words and places, and as a Mac app where the two systems differ:

- Closing the window leaves the app in the Dock, and quitting it ends no session: the host is a program of its own.
- The keys are Command's (`⌘T`, `⌘O`, `⌘W`, `⌘1` to `⌘9`, `⌘B`), so that Control is the program's in the terminal. Option is Alt
  there, with a switch for those who type characters with it. Links open with `⌘`+click.
- What an input method composes, as Telex does for Vietnamese, is drawn at the cursor and typed when it is done.
- The tool bar is as high as AppKit's own (52 points), over which there is an empty `NSToolbar`: that is what places the window's
  three buttons. Moved by hand, AppKit puts them back whenever the title changes.
- "Start when you log in" is a launch agent in the app, which macOS lists under Login Items. It runs `AgentTerm --host`, which
  starts the host and ends; so turning it off never stops a host with sessions.

Measured on 2026-12-24 with a release build on a Mac mini: the window's program holds 30 MB and the host 12 MB, and neither uses
the processor while nothing happens; after two million lines of output the window's program holds 38 MB.

The core calls back on any thread. `Core` in `AgentTermKit` brings that to the main one, many changes at once as one.

What the window decides is decided by `core/desktop`: `WindowModel` tells it by name what the user did, shows what it then says as
JSON, and does itself only what is AppKit's. The words of the apps in Swift are in `Words.swift`, which the iPhone app has too.

## The Linux app

It does what the Windows app does, in the same words and places, and as Linux has it where the two differ:

- It needs GTK 4.14, that of Ubuntu 24.04, and no library of GNOME's or KDE's: the controls are GTK's own in the app's colors, and
  the icons are lines drawn by the app, and are written once for it and the Android app in `client/icons`. Dialogs are layers in the window; folders and files are chosen in the desktop's own dialogs.
- What is held with Control alone is the program's, as in every terminal there: copying and pasting are `Ctrl+Shift+C` and `V`, a
  new terminal is `Ctrl+Shift+T`. What is selected is pasted with the middle button.
- GTK's input methods, which IBus and Fcitx are, hear each key first. What they compose is drawn at the cursor.
- The terminal is one widget. A run of characters is one node that the graphics card draws; nothing is drawn while nothing changes.
- "Start when you log in" is a file in `~/.config/autostart` that runs the app with `--host`, as on a Mac.
- A link opened in a browser and a notification that is clicked reach the window that is there: the app runs once.

The core calls back on any thread. `window.rs` brings that to GTK's, many changes at once as one, and each part of the window is made
anew only when what it is made from is another.

## The iPhone app

It does what the Android app does, in the same words, on iPhone and iPad: `client/swift/iOS`. A phone runs no host and no plugin:
it shows the views that the computer's plugins describe, each as a page, and sends back what is touched.

- The terminal is drawn as on the Mac, by the same code. A tap brings the keyboard, a drag scrolls, two fingers change the size of
  the text, and a long press selects words.
- Its keyboard is told only of the line that is being typed. One that changes what it has typed, as Telex does, makes the app rub
  out what is different and type the rest.
- iOS pauses an app some 30 seconds after it was left. Until then a question of an agent is a notification that can be answered
  where it is; after that nothing is heard until the app is opened. More would need a relay that pushes, as the released app has.
- A pairing link that is opened never pairs by itself: the user is asked, with the computer's name.
- The tokens of paired computers are in the app's own folder, which is left out of backups.

## The folder to work in

The Windows and Mac apps open as VS Code does: first a folder is chosen, and only then is there a terminal, in that folder. Each new
terminal and agent starts there, whatever folder another terminal went to since. It is asked at every start, with the last eight
of that computer to choose from; sessions that still run are tabs meanwhile, and opening one takes its folder.
Another one is opened with Ctrl+Shift+O (`⌘O` on a Mac), or in a new window. The `+` beside the tabs only asks what to start in
this one: one of the agents there are, or a terminal of any of the computer's shells, the one chosen in the settings first.

The iPhone app asks for a folder before the first thing is started on a computer, and keeps it for that computer until another is
chosen: a phone ends apps by itself all the time, and to be asked each time would be in the way.

The Android app is laid out as the released iPhone app is. A computer's screen has its folders, those with sessions first and then
those that were worked in, each with its sessions, the views of the plugins as one page with a choice at its top, and a round
button for each thing that can be started there, the agents first. It is so the folder that says where something starts, and none
has to be chosen before. The button with a computer on it goes to the list of computers. A pairing is ended from that list or from the
settings. A session is ended from the list of sessions or from the menu of its own, never from its tab, which a thumb would hit;
all of these ask first. The iPhone app over this core is still laid out as the Android app was before.

Under a terminal there is a field to write a message in with all that the phone's keyboard does. It is sent as pasted text, and Enter
a moment after it: agents take a burst that ends in Enter as pasted, and would wait. While the agent asks something nothing is
sent from there, or it would be taken as the answer: what it asks, `asked` in the model's state, stands in the field's place.

There can be many windows, each for a folder of its own. The button at the tool bar's left opens an empty one, as Ctrl+Shift+N
does (`⌘N` on a Mac), and a folder that is opened while this window has another gets a window by itself. A
window has tabs for the sessions that were opened in it and for those of its folder; its list of sessions has all of the
computer's, so that none is out of reach, and one that is opened from there gets a tab. On Windows each window is a program of its
own; on Linux and the Mac one program has them all. They share the files of the app: a window writes there only what was changed in
it, and a new one begins as the one it was opened from. A font chosen in one window is not taken by those that are open already.

A window can be split in two halves, beside each other or one above the other, and in no more: the buttons are at the right of
the tabs, the keys Ctrl+Shift+D and Ctrl+Shift+E (`⌘D` and `⇧⌘D` on a Mac), and Ctrl+Shift+J (`⌘]`) goes to the other half.
Each half has tabs of its own, a terminal of its own size and its own place for a view, and a session is in one of them only. A new half
begins with a terminal in it. What is started, typed or opened goes to the half in use, which has a line over its tabs and is
the one that was clicked last. The button of the way the window is split already makes it one again, with the tabs of both, and so
does the end of the last thing in a half. The core has both sessions on screen at once: `App::on` is the app as one half has it.
How the window is split is not remembered.

The folder belongs to the window, not to the host, which only knows where each session is. On this computer it is chosen in
the system's own dialog. Of another computer the host lists the folders (`listFolders`), names only, for a paired device: that could
type `cd` and `dir` anyway. A folder that is gone is an error, never silently another one.

## Links

`Terminal::link_at` finds the address at a place: the one a program gave its text (OSC 8), or one that is written there, also over
the end of a line. Only `http` and `https` are ever opened, on the device the user is at. With the mouse it is Ctrl+click (`⌘`+click on a Mac), and
the whole address shows first; on a phone a long press offers it beside what is selected.

## Settings

The dialog has one line for each, those of the terminal first; what one is for shows under the pointer. All of them hold at once,
and what is typed first is saved when the dialog is closed.

- **The window's own** are kept beside it: font, size, cursor, whether the task bar lights up, whether the host starts at login
  (an entry of the user's own `Run` key, which starts `AgentTerm.exe --host`, and a launch agent on a Mac; off until asked for). The Android app keeps its
  font size and cursor too.
- **The host's own** hold for whoever starts a session, a phone too: the shell, what is typed first in a new one, and whether the
  computer stays awake while there are sessions (off until asked for). They are in `settings.json` of the host's folder. Only the
  owner sees and changes them, on the computer itself: what is typed first runs on it.

The host goes on while no window is open, and so does the one from before an update. "Restart" in the dialog ends it, after asking,
with every session, and starts the one beside the app. It is found by its port and ended as a program, not asked by a message, which
an older one might not know; a program of another name that has the port is left alone. A phone cannot do it.

`create` can name another of the host's shells for one terminal. One that is not there is an error, never silently another one.

Agents and commands of plugins always run through the usual shell, PowerShell on Windows, so that a plugin need not know which
one the user likes.

## Where a session is

A session has the folder its shell is in, not only the one it was started in: on a phone a new session starts in the folder of
the one on screen, and the views beside a session follow it. PowerShell, Command Prompt, Git Bash, zsh, bash and fish are started with a prompt around the user's own that says the
folder to the host first (`ESC ] 7703 ; mark ; folder BEL`). The mark is a random secret of that session. Without it, text that is merely
printed could name a folder, and Git runs in it by itself. A shell that says nothing keeps the folder it was started in.
