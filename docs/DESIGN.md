# AgentTerm 2 design

**Status: proposal, written 2026-12-19. Not approved yet.** Nothing here is built. Section 2 lists what the owner
has decided, what this document proposes and still needs a yes, and what only a measurement can settle.

v2 is a new project, started from nothing in a repository of its own; no code of v1 is carried over. AgentTerm 1
(0.15.2, the `Bitfaring/AgentTerm` repository) is described in its [SPEC](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/SPEC.md) and
[DESIGN](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/DESIGN.md); what v1 learned is cited from there, at commit `89e52e9`, and called "v1" below, its
issues "v1 #n". The principles named below are v1's ([`principles.md`](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/rules/principles.md)), kept for v2
until the owner says otherwise.

## 1. What v2 is

A terminal. It opens tabs, each a shell, on macOS, Windows and Linux, and those tabs can be watched and typed into
from an iPhone, an Android phone or a browser. That is all of it.

Goals, in the order they win when they conflict:

1. **Faster and lighter than macOS's Terminal, on every figure** (the owner's requirement, 2026-12-19), and
   then than every other terminal on the same machine, shown by measurement and kept by a gate (section 12).
2. **A correct terminal.** What Claude Code, Codex, vim, tmux and htop draw is drawn right, Vietnamese is typed
   right, on every platform.
3. **Everywhere.** Hosts: macOS, Windows, Linux. Viewers: iPhone, iPad, Android, any current browser.
4. **Native.** Each platform's own UI toolkit, text stack and GPU API. No WebView shell, no cross-platform UI kit.

Cut from v1, with no replacement: the MCP server, agent hooks, system prompt injection, agent state and the Inbox,
notifications and the Live Activity, the Git pane, Files and the editor, worktrees, submodules, schedules, handoff,
history, usage, the browser, SSH hosts, the relay, Firebase. v1's `Sources/` is about 49,700 lines; the modules
that are a terminal (`CAgentTermPTY`, `AgentTermTerminal`, `AgentTermClient`) are about 2,600 of them.

## 2. Decisions

### Made by the owner, 2026-12-19

| | Decision |
|---|---|
| Scope | Terminal, tabs, remote from iPhone and Android, hosts on several platforms. Nothing else. |
| Priority | Performance and low memory come first. |
| UI | Native on every platform. (Tauri + React was dropped the same day; Flutter earlier, after it broke Vietnamese Telex on iOS in a spike.) |
| Core | Rust. |
| macOS | AppKit + Metal. |
| Windows | C++ on Win32. |
| Android | Kotlin. |
| Browser | A browser is a client too. |
| Where | A new folder and repository, `agenttermv2`, started from nothing (D5). |
| Processes | **A background service holds the sessions, as v1's host did (owner, 2026-12-19, replacing D4's "no daemon").** `agenttermd` owns every PTY, emulator and the remote host; the desktop app is a client of it over a socket only the user can open, so quitting or crashing the app ends no shell, and opening it again brings every tab back. Closing one tab (⌘W) ends that tab's shell, as in any terminal. The service starts at login (a launch agent on macOS, which launchd starts again should it crash); there is no switch for it. |
| Requirement | Faster and lighter than macOS's Terminal on every figure; the technology is chosen by measurement (the owner left the choice to it, 2026-12-19). |
| Emulator | libghostty-vt, chosen on the M0 figures (D2). |
| Who reaches whom | Every desktop app (macOS, Windows, Linux) is both a host and a client: a tab can show a session of another desktop. iPhone and Android reach all three hosts. "Linux" is Linux in general (Ubuntu is the example), not one distribution. (Owner, 2026-12-19; this takes "a desktop viewing another desktop" out of D8.) |
| Several copies of the app | One host per machine and build (owner, 2026-12-19). Opening the app again brings the running copy forward (macOS does so itself; Windows with a named mutex, Linux with a lock file). A copy started anyway (`open -n`) is a plain terminal: it does not host, and says so. Devices pair with the machine: the host has a random id kept in its folder, sent in `welcome`, so a client knows the machine when its address changes. A development build has its own port and folders, so it runs beside the release. |

### Proposed here: each needs the owner's yes

| # | Proposal | Why | What it costs | The other choice |
|---|---|---|---|---|
| D1 | **Linux: GTK 4, written in Rust (`gtk4-rs`), the terminal drawn with OpenGL in a `GtkGLArea`; no libadwaita.** | GTK is the nearest thing Linux has to a native toolkit, it is what Ghostty uses there, and Procyon's Linux app is GTK 4 already. It gives Wayland and X11, input methods (ibus, fcitx5: Telex), clipboard and scaling. In Rust the app links the core with no bridge and reuses the OpenGL renderer Android and the browser need anyway. | GTK's fixed memory is the largest of the three desktop shells (reports of about 20 MB for an empty GTK 4 window, more with some GL drivers: not measured by us). | No toolkit, straight on Wayland and X11 as Alacritty, kitty and foot do: least memory, but input methods, clipboard, decorations and scaling are then ours to write, twice. Taken only if the M6 measurement says GTK cannot meet the budget. |
| D2 | **Decided 2026-12-19 on the M0 figures ([MEASUREMENTS.md](MEASUREMENTS.md)): twice the throughput of `alacritty_terminal`, a third to a fifteenth of its memory, and compression of idle scrollback (100,000 lines: 101.8 MiB to 20.9 MiB). The emulator is libghostty-vt 1.x (MIT), a C library built with Zig, inside the Rust core, behind a trait.** | It is the emulator of Ghostty, with a C ABI stable from 1.0 (2026-11-06), and it has what a shared core needs in one place: parser, screen, scrollback, reflow, key and mouse encoders (Kitty keyboard protocol), selection, search, a render-state API, a formatter. Writing our own to that quality is years of corner cases. | Zig 0.17 joins the build of the desktop core. On Windows the library is gnu ABI: the MSVC app links it as a DLL through its import library. The Rust bindings on crates.io are third-party and unstable, so we generate our own from the C headers. "Core in Rust" then means: our code is Rust, the emulator inside it is not. | `alacritty_terminal` 0.26 (Apache-2.0, pure Rust): simpler build, no key encoder, no formatter, and a larger cell. M0 measures both; the trait keeps the choice open. |
| D3 | **Only the host emulates. Remote clients get the screen, not the bytes.** (This replaces what was said earlier in chat, a VT core compiled to WASM in the browser.) | One emulator per session instead of two or three; a phone or a browser holds a screenful of cells and no emulator; a program that floods output costs a remote client nothing; the web client stays small. It also removes v1's hardest problems by construction (section 9). | Earlier lines are fetched from the host a page at a time (as v1's iPhone already does). A new sync protocol to design and test. | v1's way: send the PTY's bytes, emulate again on every client. |
| D4 | **Replaced by the owner on 2026-12-19: a background service holds the sessions** (see "Processes" above; first decided as one process, no daemon). | Sessions outlive the app: a quit, a crash or an update of the app ends no shell, and the phone reaches the Mac with the app closed. One host per machine falls out of it: every copy of the app is a client of the same service. | A second program to start, watch and update (v1's "a host that stopped", "a host from another copy of the app" come back and are handled as v1 does). The local window reads the screen through the protocol instead of in-process memory: selection, scrollback, search, mouse and links go through the protocol, which phones need anyway; latency and memory are measured against the budgets once it works. | One process, sessions ending with the app (the first decision). |
| D5 | **Decided by the owner on 2026-12-19: a new folder and repository, `agenttermv2`, started from nothing.** v1 stays in its own repository, untouched. Later the same day the owner chose how v2 ships: it replaces v1 in v1's repository (`Bitfaring/AgentTerm`, public, by a pull request to `main`; v1 stays in its history) and takes v1's ids, so it is the next version of the same apps: `com.manhpham.agentterm` for the released Mac and iPhone apps, `com.manhpham.agentterm.dev` for an iPhone development build, and `com.manhpham.agentterm` for the Android app once it exists. Still no migration: v1's state is not read, and devices pair again (principle 6). | | v1's history, releases and watchers stay with v1. | |
| D6 | **Browsers reach the host over plain HTTP inside Tailscale by default; HTTPS through Tailscale Serve is a switch.** | Plain HTTP needs no setup and is encrypted by WireGuard. HTTPS gives a secure context (the async Clipboard API, installing as a PWA, WebGPU), but a machine that gets a certificate has its name published in the public Certificate Transparency log, so it is the user's call. | Without HTTPS: copy and paste go through the older browser paths, and no PWA install. | HTTPS only. |
| D7 | **No telemetry and no crash upload in 2.0.** A crash is written to a local file the app offers to show. | v1's Firebase is one of the things being cut, and "what is sent off the machine" is always the owner's decision. | Crashes are learned of only when someone reports them. | Keep crash reporting. |
| D8 | **Left out of 2.0:** split panes, images (Kitty graphics, sixel), ligatures across cells, search from a remote client, keeping the computer awake, notifications, a headless host on a server. (A desktop viewing another desktop was listed here until the owner put it in, 2026-12-19.) | Each is real work, and none is "terminal, tabs, remote". | Keeping the computer awake is the one remote access misses most: a sleeping Mac cannot be reached. It is the first candidate to come back. | Add any of them to 2.0. |
| D9 | **Order: macOS → iPhone → browser → Android → Windows → Linux.** | macOS and iPhone exist in v1 and are used daily. The browser client is where the OpenGL renderer is written; Android and Linux then reuse it. | Windows and Linux hosts come last. There is no Linux machine among the three in use: Linux needs a VM or a machine. | Windows before the phones. |
| D10 | **Oldest systems:** macOS 14, iOS 17 (as v1), Windows 10 1809 (the first with ConPTY; to be confirmed in M5), Android 10, GTK 4.12, browsers with WebGL 2. | | | |

### Settled only by measuring (M0, before any app is written)

1. libghostty-vt against `alacritty_terminal`, in the core: bytes per second taken in, memory for a session with 0,
   10,000 and 100,000 lines, whether the library's scrollback compression is usable from the C API.
2. Terminal.app, Ghostty, Alacritty and iTerm2 on the owner's Mac: memory with 1 and 10 tabs, with 100,000 lines,
   idle CPU, start-up, throughput. These replace the provisional figures of section 12.
3. Typing Vietnamese into a view we draw ourselves, on macOS, iOS, Android and in a browser (section 11).
4. Reading scrollback rows by position for several viewers at once, and counting rows dropped at the top
   (section 7).

## 3. Architecture

```
                         the desktop (macOS | Windows | Linux)
 ┌─────────────────────────────────────────────────────────────────────────────┐
 │ the app: windows, tabs, menus, text input, glyph rasterizer, GPU backend     │
 │   view (at-client) ◄── screen sync ──┐        keys, text, mouse ──┐          │
 └──────────────────────────────────────┼────────────────────────────┼──────────┘
                 local socket, only this user (no token)              │
 ┌──────────────────────────────────────┴────────────────────────────▼──────────┐
 │ agenttermd, the service (Rust), started at login, kept running by the system │
 │   session ◄── emulator ◄── PTY ◄── zsh, pwsh, claude, …                      │
 │   host: pairing, devices, WebSocket on the Tailscale address (when turned on)│
 └─────────────────┬─────────────────────────────────────────────────────────────┘
                   │ screen sync: binary, the latest state only (inside Tailscale)
        ┌──────────┼─────────────┬──────────────────────────┐
     iPhone      Android       browser               another desktop's app
   Swift, Metal  Kotlin, GLES  TypeScript, wasm,     (macOS | Windows | Linux):
                               WebGL 2               a remote tab beside local ones
   the core's view and client crates only: no emulator, no PTY
```

The service holds every session of the machine (D4): the app is one of its clients, through a socket only the user
can open, and a phone is another, over Tailscale. Closing the app ends no shell; opening it again shows the same
tabs. A tab of another desktop is drawn by the same renderer as one of this machine's, through the same client.
(A measured run, `AGENTTERM_PERF=1`, keeps its sessions in the app, so the figures are of the terminal alone.)

Five rules everything below follows from:

1. **One emulator per session, on the host. Everything else is a view.** The window on the desktop and a phone
   across the world read the same screen; neither parses terminal output.
2. **A view nobody looks at costs nothing.** A tab that is not shown, with no remote client on it, has no screen
   copy, no GPU memory and no frame work: its output is parsed and that is all.
3. **The latest state, never a backlog.** A viewer is sent what the screen is now. A slow link gets fewer frames,
   not older ones, and nothing queues without bound.
4. **The local window pays as little as it can for the service.** Binary messages over a local socket and one
   emulator, in the service, never a second one in the app. (v1's Mac app reached its own terminals through JSON
   over a loopback WebSocket and a second emulator.) What this costs in latency and memory is measured against
   the budgets (section 12).
5. **Nothing runs on a timer.** Work starts when a byte arrives, a key is pressed or a frame is due. At rest the
   process does not wake.

## 4. The core

A Cargo workspace. Nothing in it draws, and nothing in it knows a UI toolkit.

| Crate | Runs on | Role |
|---|---|---|
| `at-pty` | hosts | Starts a program on a pseudo terminal: `openpty`, `fork`, `setsid`, `TIOCSCTTY`, `exec` on Unix (`rustix`, `libc`); ConPTY on Windows (`windows-sys`). Resize, hang up, exit status. |
| `at-vt` | hosts | The `Emulator` trait and its libghostty-vt implementation, over bindings generated from the C headers (`bindgen`). |
| `at-session` | hosts | A session: PTY + emulator + I/O thread. Windows and tabs as data. The size arbiter. The screen copy views read (section 7). |
| `at-proto` | everywhere | The sync protocol: message types, binary encoding. No I/O, no allocation on decode. |
| `at-host` | hosts | Listeners, WebSocket server (`tungstenite`), pairing and the device registry, the web client's files, Tailscale lookup. |
| `at-view` | everywhere | What a viewer holds: lines, selection, link detection, the glyph atlas, the frame builder that turns rows into GPU instances. Fed by a session in the same process, or by `at-client`. |
| `at-client` | every app | Connects to a host, reconnects, keeps a view in step. Desktops use it for remote tabs. |
| `at-render-gl` | Linux, Android, browser | The OpenGL ES 3.0 / WebGL 2 backend, once, on `glow`. |
| `at-ffi` | Apple, Windows | The C ABI, `agentterm.h` (written by `cbindgen`). |
| `at-jni`, `at-web` | Android, browser | The same surface through JNI (`jni`) and `wasm-bindgen`. |

- **No async runtime.** A thread per session and a thread per remote connection (there are a handful), blocking
  I/O. No tokio: its size and its memory buy nothing at this scale.
- **No serializer framework on hot paths.** The protocol is written by hand; the configuration file (TOML) is read
  at start and when Settings saves.
- **One C ABI, not UniFFI.** The hot path hands out pointers to buffers, which a marshalling layer would copy.
  Swift imports the header, C++ includes it. This is the pattern of Procyon's `procyon.h`.
- **A fault stays in its session.** Each session's thread catches a panic at its top: that tab says its session
  failed and why, the others go on (principle 3).

Callbacks from the core to the shell, each callable from any thread: a view became dirty (schedule a frame),
rasterize a glyph, the title changed, the bell rang, set the clipboard, open a link, a session ended.

## 5. Sessions and pseudo terminals

What v1 learned is kept as it stands ([v1 DESIGN](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/DESIGN.md#pseudo-terminals), "Pseudo terminals"):

- The PTY must be the child's controlling terminal (`setsid`, `TIOCSCTTY`), or zsh and everything started through
  it gets no `SIGWINCH`. Between `fork` and `exec` only async-signal-safe calls. Every descriptor but the terminal
  is closed in the child; a failed `exec` is reported through a close-on-exec pipe.
- Programs get the environment of a login shell (`$SHELL -l`), `TERM=xterm-256color`, `COLORTERM=truecolor`, and a
  UTF-8 locale when none is set. v2 adds `TERM_PROGRAM=AgentTerm` and its version.
- A session is created at the size its view will have, worked out from the font before the view exists, or zsh
  leaves a stray `%` on the first line.
- Closing a tab hangs the session up (`SIGHUP`, then `SIGKILL` after 3 s). The app asks first when a program other
  than the shell is running in it.
- Windows: ConPTY; the default program is PowerShell 7 when installed, else Windows PowerShell.

One I/O thread per session reads the PTY and feeds the emulator at once, under the session's lock. There is no
buffer between them that could grow: when the emulator is busy the PTY fills and the program waits, as in any
terminal (v1 needed a rule for this, v1 #327). Writes never block the reader: on Unix the thread polls the PTY for
both directions; on Windows, where ConPTY's pipes are synchronous, a second thread writes.

A window is an ordered list of tabs; a tab is one session. No splits (D8).

## 6. The emulator

`at-vt` is the only place that knows which emulator is in use:

```
trait Emulator {
    fn feed(&mut self, bytes: &[u8]);                 // PTY output in
    fn resize(&mut self, cols: u16, rows: u16);       // with reflow
    fn encode_key(&self, key: KeyEvent, out: &mut Vec<u8>);     // by the program's current modes
    fn encode_mouse(&self, mouse: MouseEvent, out: &mut Vec<u8>);
    fn paste(&self, text: &str, out: &mut Vec<u8>);   // bracketed when asked for, checked for unsafe content
    fn snapshot(&mut self, into: &mut ScreenBuf);     // changed rows of the active screen
    fn read_rows(&self, from: RowIndex, count: u32, into: &mut Vec<Line>);   // scrollback
    fn search(&self, query: &str, from: RowIndex) -> Option<Match>;
    fn set_colors(&mut self, theme: &Theme);          // what colour queries are answered with
    fn idle(&mut self);                               // compress what is not visible
}
```

Because keys and the mouse are encoded here, on the host, with the modes the program has set, every viewer on
every platform sends the same thing for the same key, and a remote client needs no knowledge of terminal modes.
Because only this emulator exists, only it answers the program's questions (cursor position, device attributes,
colours): v1's rule about which of several emulators may answer is gone.

Supported in 2.0, as far as the library does: xterm's 256 and true colour, UTF-8 and grapheme clusters, wide
characters and emoji, the alternate screen, scroll regions, bracketed paste, focus reports, mouse reports,
synchronized output, the Kitty keyboard protocol, titles (OSC 0, 2), the working directory (OSC 7: a new tab opens
where the current one is), hyperlinks (OSC 8), and writing the clipboard (OSC 52, to the viewer that drives, with
a size limit; reading it is refused).

Scrollback is limited by memory, not by lines: 10 MB a tab by default (provisional), compressed while the session
is idle if the library offers it (M0).

## 7. The screen a view reads

A session with at least one viewer keeps a `ScreenBuf`: the rows of the active screen, in a format of our own that
every renderer and the protocol share.

- A `Line` is cells plus a flag for "wraps into the next". A cell is 16 bytes: the character (a code point, or an
  index into the line's table of grapheme clusters), foreground and background as *symbolic* colours (default,
  palette index, or RGB), flags (bold, italic, underline kind, strike, wide, …), a link id. Colours stay symbolic
  so that each viewer applies its own theme, light on the Mac and dark on the phone.
- Each line carries the **generation** it last changed in. `snapshot` runs when a viewer is due a frame and the
  session is dirty, at most once per display frame, copies only the rows the emulator marks changed and stamps
  them with the session's next generation. A viewer remembers the generation it has; what it needs is every line
  with a larger one. The local window and the remote clients use the same numbers.
- Rows are numbered from the first line the session ever wrote (`RowIndex`), so a row keeps its number when the
  screen scrolls. A viewer scrolled back reads rows by number with `read_rows`, into a cache of its own, the local
  window through a call and a remote client through a message. The emulator's single viewport is never moved:
  several viewers scroll independently.
- A resize reflows every line. That starts a new **epoch**: viewers drop their cache and take the screen again.

With no viewer, there is no `ScreenBuf`, `snapshot` is never called, and the session costs only the emulator's
own state (rule 2).

## 8. Rendering

All text is drawn by the GPU. The CPU rasterizes a glyph once; after that a frame is two draw calls.

```
 ScreenBuf / decoded rows ─► at-view: frame builder ─► instance buffers ─► backend ─► screen
                                  │        ▲
                                  ▼        │ bitmap
                             glyph atlas ──┴── platform rasterizer (once per glyph, cached)
```

- **Frame builder (`at-view`, shared).** Turns the visible lines into two buffers of fixed-layout records: a grid
  of cell backgrounds, and one instance per glyph (position, atlas rectangle, colour, flags), plus the cursor,
  selection, underlines and the text being composed. Only changed rows are rebuilt. The shell gets pointers to the
  buffers and uploads them as they are.
- **Glyph atlas (`at-view`, shared).** Two textures, grey for text and colour for emoji, packed in shelves, least
  recently used glyphs evicted. One atlas per process and font size, shared by every tab and window. Box drawing,
  block elements, Braille and Powerline shapes are drawn by the core itself so they meet exactly at every size.
- **Rasterizer (platform).** A glyph is asked for by grapheme cluster and style, and drawn by the platform's own
  text stack, which also picks fallback fonts: Core Text on Apple systems, DirectWrite on Windows, Pango with
  FreeType on Linux, `android.graphics` on Android, a 2D canvas in the browser. Text therefore looks the way the
  platform draws text. Shaping is per cluster; ligatures across cells are not in 2.0 (D8).
- **Backends.** Three, each a few hundred lines: create the pipeline, upload two buffers and the atlas's changed
  rectangles, draw, present.

  | Backend | Written in | Used by |
  |---|---|---|
  | Metal | Swift | macOS, iOS |
  | Direct3D 11 | C++ | Windows (the design of Windows Terminal's AtlasEngine: DirectWrite rasterizes, Direct3D places) |
  | OpenGL ES 3.0 / WebGL 2 | Rust (`glow`) | Linux, Android, browser |

- **Pacing.** A view asks for a frame when the core says it is dirty; the platform's display clock (display link,
  DXGI waitable swap chain, GTK frame clock, Choreographer, `requestAnimationFrame`) runs only while frames are
  due and stops after the last one. A blinking cursor is the one timer, and only in the focused window. A tab that
  is not shown holds no drawable, no instance buffers and no clock. (Ghostty 1.4's release notes give the size of
  this: with 20 hidden tabs, GPU memory fell from about 385 MiB to 18 MiB once hidden tabs released theirs.)

For comparison: macOS's own Terminal draws text on the CPU. Its binary on macOS 27.3 links Core Text and Core
Graphics and no Metal, and draws with `CTFontDrawGlyphsWithAdvances` inside `-[TTView drawAttributedString:…
inContext:…]` (checked with `otool -L` and `nm -u` on 2026-12-19). Only the finished window is composited by the
GPU.

## 9. Remote

### Transport and trust

Kept from v1 ([v1 DESIGN](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/DESIGN.md#pairing-and-security), "Pairing and security"), which the owner approved:

- All remote traffic goes through Tailscale. The host listens on the machine's Tailscale address only, chosen as
  v1 chooses it (the interface Tailscale says is its own; another VPN's tunnel in the same range is never taken),
  and never on the local network.
- A pairing code is shown as a QR code or a link, works once, for five minutes, and only while the pairing screen
  is open. It is never typed (owner, 2026-12-19): a phone scans the QR code; a computer, which has no camera
  pointed at the other screen, pastes the link.
- A client keeps its device tokens where only the user can read them: on a Mac in `~/.agentterm/tokens.json`
  (mode 0600, folder 0700; another build in `~/.agentterm/builds/<bundle id>/`), as `~/.ssh` keeps keys, since the
  keychain asks again for every new signature of a development build (owner, 2026-12-19); on iPhone and iPad in
  the keychain. Pairing gives the device a token of its own. The host keeps only the SHA-256 of device tokens, lists
  the devices with when each last connected, and removes one on request, closing its connections.
- A token is required although Tailscale already encrypts: other devices of a tailnet can reach the port, and the
  port is shell access. Comparison is constant time. A connection that has not signed in within 10 seconds is
  closed.

Changed:

- There is no local token and no loopback control port: the desktop UI is in the process. Every connection is a
  remote device, wherever it comes from.
- The default port is 7720, not v1's 7717, and the protocol's number starts at 100, so a v1 app and a v2 app never
  mistake each other, and a development build has a port and folders of its own (principle 7).
- **Browsers.** The same listener serves the web client's files and its WebSocket at
  `http://<tailscale name>:<port>/`. A browser pairs as a device does: the link carries the code, the token is
  kept in the page's storage for that origin. The page loads nothing from anywhere else and says so in a strict
  Content Security Policy; the host checks `Host` and `Origin` on every request.
- **HTTPS for browsers (off by default, D6).** When turned on, the app runs `tailscale serve --bg` to a second
  listener on 127.0.0.1, which gives `https://<machine>.<tailnet>.ts.net`. Tailscale's documentation states that
  Serve requires HTTPS certificates to be enabled for the tailnet, and that the names of machines given a
  certificate are published in the public Certificate Transparency log; the switch says so before it does
  anything. Connections arriving that way
  are not trusted more for coming from loopback: they sign in with a device token like any other. Whether Serve
  passes WebSocket upgrades is not stated in its documentation and is tried in M3.

### The protocol

Binary WebSocket messages: a type byte, then fields as varints and length-prefixed UTF-8.

| From a client | Meaning |
|---|---|
| `pair(code, device)` / `hello(protocol, token, device)` | First message. `device` is a name and a kind (iphone, ipad, android, browser, mac, windows, linux). |
| `list` | The windows, tabs and their sessions. Pushed again whenever they change. |
| `open(size, cwd?)` / `close(session)` | A new tab in the host's front window; close one. |
| `attach(session, size, epoch?, generation?)` / `detach(session)` | Start or stop viewing. With what the client already has, the host sends only what changed since. |
| `ack(session, generation)` | The client has drawn that frame. |
| `key(session, key, modifiers, action)` | A key, by name. The host encodes it. |
| `text(session, utf8, paste)` / `submit(session, utf8)` | Typed or composed text; pasted text; a message from the compose field, which the host types and then sends Return for (section 11). |
| `mouse(session, …)` / `scroll(session, …)` | For programs that asked for the mouse. |
| `resize(session, size)` / `take_control(session, size, theme)` | The grid that fits this client; "this client is being used". |
| `rows(session, epoch, from, count)` | Earlier lines. |

| From the host | Meaning |
|---|---|
| `welcome(protocol, host, host_id)` / `paired(token)` | `host_id` is the machine's, the same across addresses and restarts. |
| `tabs(…)` | Windows, tabs, titles, working directories, sizes, who drives. |
| `frame(session, epoch, generation, first_row, size, cursor, changed lines)` | The screen, as the lines that changed since the generation the client acknowledged. |
| `rows(session, epoch, from, lines)` | The answer to `rows`. |
| `resized(session, size, driver)` | The session's grid, and whose it is. |
| `ended(session, status)` / `bell(session)` / `clipboard(session, text)` / `error(code, words)` | |

A line travels as runs of (style, text). Cell widths are decided by the host and travel with the run, so no client
carries Unicode width tables. Whether messages are also compressed is decided by the bandwidth measured in M2
(deflate, which every client has without added code).

### Why this cannot fall behind

The host holds at most one unacknowledged `frame` per client and session. When the `ack` comes, the next frame is
built from the screen as it is *then*. Whatever was drawn and overwritten in between is never sent. So:

- A program that prints without end costs a remote client its frame rate and nothing more. v1 sent every byte,
  and needed a limit of 8 MB unsent, a note of where each client was, and a catch-up from the scrollback (v1 #270).
- Attaching sends one screen. v1 writes out the lines above it first, up to 10,000 of them (81 ms and 1 MB for
  those, measured).
- Reconnecting after a change of network sends the lines that changed while the client was away. v1 kept the last
  1 MB of raw output per session for this.
- Lines that scrolled past between two frames are in the scrollback, fetched if the user scrolls to them.

### Size with several viewers

v1's rule and its reasons hold unchanged ("Terminal size with several clients"): the viewer being used wins. Each
viewer reports the grid that fits it; the driver is the one that last took control or typed; attaching or
resizing never takes control unless it is the only viewer; reports are debounced by 120 ms; a viewer that does not
drive shows the driver's grid, centered with a dimmed surround where it is smaller than the view, scaled down
where it is larger. tmux's rule, the smallest viewer, stays rejected.

Who drives is shown, as in v1. `resized` names the driving device, so a viewer that does not drive shows a badge
"<device> is using this tab"; a click or a tap takes control back. The host's paired-device list says, for each
device, whether it is connected, how many tabs it views and which one it drives: Pair a Device and Background
Service show it.

Simpler than v1: there is one emulator, so "every client's emulator takes the foreign grid", "answers are passed
on only from the driver" and "replies are not counted as typing" have nothing left to say.

## 10. The shells

Each is a thin native program around the core: windows, tabs, menus, settings, pairing, text input, the
rasterizer and a GPU backend.

| | Language, toolkit | GPU | Text | Emulates |
|---|---|---|---|---|
| macOS | Swift, AppKit | Metal | Core Text | yes |
| Windows | C++20, Win32 (MSVC, CMake) | Direct3D 11 | DirectWrite | yes |
| Linux | Rust, GTK 4 | OpenGL | Pango, FreeType | yes |
| iPhone, iPad | Swift, UIKit | Metal | Core Text | no |
| Android | Kotlin, Views | OpenGL ES 3.0 | `android.graphics` | no |
| Browser | TypeScript + the core as wasm | WebGL 2 | 2D canvas | no |

**macOS.** Remote work has two buttons at the trailing end of every window's titlebar, one per side, as v1's
header (owner, 2026-12-19). *Computers*, the client: a popover lists the paired computers (Mac, Linux, Windows) with
their state and tabs, opens one or a new one, forgets one, and pairs another by its link. A tab of another computer
names that computer there, in orange. *Pair Device*, the host: the QR code and the pairing link, renewed while the
window is open, and the devices paired with this Mac. Opening it turns remote access on, and it stays on, with no
switch. Both explain what to do while Tailscale is not installed, signed in or connected, and check again by
themselves. There is no Remote menu.

Quitting with tabs open asks first (owner, 2026-12-19): the tabs keep running in the background, with their
programs, and opening the app brings them back; the question offers Quit, End All Tabs and Quit, and Cancel, with
"Don't ask again", which Settings turns back on. The app menu's Background Service window (owner, 2026-12-19) shows
whether the service runs (its process and since when), whether it starts at login, its tabs, connected devices
and remote access, opens its log, and restarts it after a question, since restarting ends every tab.

AppKit throughout: no SwiftUI in the app, so its runtime is never loaded (M1 measures whether that
matters; if it does not, Settings may use it). One `NSView` on a `CAMetalLayer` per window, implementing
`NSTextInputClient`. Tabs are the system's window tabs, which give dragging a tab out, merging windows and the
tab overview for nothing; if M1 shows a hidden system tab cannot be brought under its budget, the tab strip is
drawn by us instead. What iOS shares with the Mac (the Metal renderer, the glyph atlas, connections to hosts, paired
computers) lives in `apps/macos/Sources/AgentTerm/Shared` and is compiled into both apps; the core is linked as a
static library per platform (`scripts/build-ios-core.sh` builds `at-ffi` without its `session` feature: a phone has
no emulator and no PTY). A Swift package and an XCFramework may replace this once a third Apple app needs them.

**iPhone and iPad.** UIKit, laid out as v1's app (owner, 2026-12-19): dark, computers → tabs → terminal, the
last computer opened at launch. The Metal backend of the Mac; a key bar for what a touch
keyboard lacks; the compose field of v1 (section 11); pairing by scanning the code. Needs Tailscale, as v1.

**Android.** Kotlin with plain Views, no Compose (three small screens do not earn a second UI runtime). The
terminal is a `SurfaceView` whose render thread calls `at-render-gl` through JNI; glyphs are drawn by
`android.graphics` on request and cached. A custom `InputConnection` for input methods.

**Browser.** Static files the host serves: a small TypeScript shell (DOM for the lists, a hidden text field for
input methods, touch handling) and the wasm of `at-proto`, `at-view` and `at-render-gl`. No emulator is
downloaded.

**Windows.** One window class, a custom caption holding the tab strip (as Procyon does its caption), Direct3D 11
on a flip-model swap chain with DirectComposition, DirectWrite for glyphs and for the chrome's text. Input methods
through TSF. The core is a static library for the MSVC target; libghostty-vt is its published Windows DLL.
x86-64 first: the library builds for ARM64 but does not test it.

**Linux.** A GTK 4 application in Rust: `GtkApplicationWindow`, a header bar holding the tab strip (GTK widgets, so
they follow the theme and the screen reader), a `GtkGLArea` for the terminal, `GtkIMContext` for input methods,
GDK for the clipboard and the primary selection. GDK chooses Wayland or X11. The renderer is `at-render-gl`,
called directly: on Linux the app and the core are one Rust program with no bridge. Glyphs come from Pango, so
they use the fonts and the hinting the desktop is set to.

Words the user reads are written once, in the core, and shown by every shell (principle 9). Colours, spacing and
type sizes come from one `design/tokens.json`, generated into each shell's language, as Procyon does.

## 11. Typing, and Vietnamese

v1's requirements stand ([v1 SPEC](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/SPEC.md#vietnamese-input-requirements), "Vietnamese input requirements"): bytes reach the PTY
unchanged, the locale is UTF-8, text being composed is shown at the cursor and only the final text is committed,
and tools that retype with backspaces (EVKey, OpenKey, Unikey) give the right result.

v2 draws its own text view on every platform, so on each the platform's input protocol is implemented by us and
tried in a spike before the shell is built:

| Platform | Protocol | Tried with |
|---|---|---|
| macOS | `NSTextInputClient` | built-in Telex and VNI, EVKey, OpenKey |
| Windows | TSF | built-in Telex, Unikey, EVKey |
| Linux | `GtkIMContext` | ibus-bamboo, fcitx5-unikey |
| iOS | `UITextInput` | the system Vietnamese keyboards |
| Android | `InputConnection` | Gboard Vietnamese, Laban Key |
| Browser | a hidden text field's composition events | Chrome, Safari, Firefox, desktop and mobile |

On phones and in mobile browsers the compose field stays the default way to write prose, as in v1: a native text
field, sent whole with `submit`, so composition never meets the terminal. What v1 measured about agents holds and
moves into the host: text longer than 64 characters or of several lines goes inside bracketed paste when the
program asked for it, and Return follows 80 ms later, or agents take the Return for part of a paste.

Each release is checked by hand against the matrix {input method} × {zsh, Claude Code, Codex} on every platform.

## 12. Memory and performance

Where memory goes, and what keeps it small:

| | |
|---|---|
| Processes | One. v1: the app, the host, and two emulators per session shown. |
| A session nobody views | The emulator's state only. No screen copy, no GPU memory. |
| Scrollback | Limited by bytes; compressed while idle if the library allows. The cell is the emulator's, not ours. |
| The screen copy | 16 bytes a cell, visible rows only, only for viewed sessions. |
| GPU | One atlas per process. A swap chain per window, not per tab. Hidden tabs hold nothing. |
| Threads | One per session, with a small stack; one per remote connection. No pool, no runtime. |
| Remote clients | A screenful of lines and a bounded cache of earlier ones. No emulator. |
| Code | No WebView, no UI kit, no async runtime, no serializer. Link-time optimization, symbols stripped. |

**Budgets.** Each is a ceiling the release build must stay under on the owner's MacBook Pro, and only ever gets
tighter. Where macOS's Terminal was measured ([MEASUREMENTS.md](MEASUREMENTS.md), 2026-12-19, its own figure in
the second column), the budget is below it: that is the requirement. v1's figures are from its
[PERFORMANCE.md](https://github.com/Bitfaring/AgentTerm/blob/89e52e9/docs/PERFORMANCE.md).

| What | Terminal.app, measured | v2 budget |
|---|---|---|
| 100,000 lines (15.4 MiB) shown with `cat` | 0.61 s (about 25 MiB/s) | 0.15 s |
| One more window, one empty tab | +24.6 MiB | 8 MiB |
| 10,000 lines of scrollback, session idle | +2.5 MiB | 2.5 MiB, compressed (measured 2.45 MiB for the emulator alone) |
| 100,000 lines of scrollback, session idle | +26.2 MiB | 22 MiB, compressed (measured 20.9 MiB for the emulator alone) |
| Memory given back after a window closes | none (345 → 385 MiB) | all but 2 MiB |
| Each further tab in a window, hidden, empty | not measured (Terminal's tabs are windows) | 0.5 MiB; no GPU memory |
| Processes on the desktop | 1 | 1 |
| 12,000 lines (1.84 MiB) taken in by the emulator | not measurable | 5 ms (measured 3.7 ms; v1: 10 ms) |
| Key pressed → frame presented, local | not measured yet | within one display frame; the app's own share under 4 ms at the 99th percentile |
| Wake-ups at rest, cursor not blinking | not measured yet | 0 a second |
| Launch → prompt on screen (warm) | not measured yet | 150 ms |
| Attaching a remote client to a session with 10,000 lines | (v1: 81 ms, 1 MB sent) | first frame built within 5 ms, under 16 KB sent |
| A remote client while the program floods output | (v1: every byte, cut off at 8 MB unsent) | at most 60 frames and 150 KB a second; typing still answered |
| A remote client on an idle session | | nothing sent but a ping every 30 s |
| Web client, downloaded | | 300 KB compressed |
| After 200 tabs opened and closed | | within 15% of what it was after the first 20 |

Rows marked "not measured yet" get Terminal.app's figure, and a budget below it, before M1 is done.

**The gate.** `perf/budgets.toml` holds the budgets; `perf/` holds a harness that drives the core without a
window (recorded output replayed into sessions, a scripted remote client) and a script per shell for what needs
the real app (memory, launch, frames). A change that takes any figure over its budget does not merge. The figures
of every release are written into `docs/PERFORMANCE.md`.

## 13. Repository and build

```
core/            the Cargo workspace (section 4)
apps/macos/      Swift package AgentTermKit, the AppKit app
apps/ios/        the UIKit app (Xcode project generated by XcodeGen, as in v1)
apps/android/    Gradle, Kotlin
apps/windows/    CMake, C++20
apps/linux/      the GTK app, a crate of the workspace
apps/web/        TypeScript shell, wasm glue
design/          tokens.json and its generators
perf/            budgets, harness, recorded sessions
docs/            this file, then SPEC, TESTING, PERFORMANCE
```

Toolchains: Rust (1.100.1 on the MacBook Pro this was written on) with targets for each platform; Zig 0.17 for libghostty-vt (the
library's `build.zig.zon` asks for 0.17.0, and the major and minor version must match); Xcode; MSVC and CMake;
the Android NDK (`cargo-ndk`); `wasm-bindgen`. Versions of the crates named here, as `cargo info` gave them on
2026-12-19, are in section 17. `make` at the top builds, tests and measures each part, as in v1.

CI stays GitHub Actions (the repository is public): the core's tests on macOS, Windows and Linux; each shell's
build; the performance gate on a fixed runner for the figures that do not need a display.

## 14. Testing

- **Core.** Unit tests. Recorded terminal output replayed into a session and compared with the expected screen.
  The size arbiter's cases, taken over from v1's tests. PTY tests on each host OS (controlling terminal, resize
  signal, locale; ConPTY). The protocol: every message there and back, and its decoder fuzzed.
- **End to end, no window.** A host and a scripted client over a real WebSocket: attach, flood, slow client,
  dropped connection, two viewers of different sizes, pairing, a removed device.
- **Renderers.** Each backend draws fixed screens off screen; the pictures are compared with kept ones. Box
  drawing is checked to the pixel.
- **Shells.** Driven through `virtual-device-mcp` (the Mac, iOS simulators, Android emulators) for the paths a
  user takes: open, type, tabs, pair, reconnect.
- **By hand, each release.** The typing matrix of section 11.
- **Isolation.** A build under test has its own name, port, folders and tokens, and touches nothing of the
  installed app (principle 7).

## 15. Milestones

Each ends with something usable, tested and inside its budgets. No dates here: they are the owner's to set.

| | What | Done when |
|---|---|---|
| M0 | The four measurements of section 2, and the core's skeleton with one session and no window. | The emulator is chosen on figures; the budgets are real; each typing spike has a verdict. |
| M1 | Core and the macOS app: tabs, Metal, typing, selection, copy and paste, scrollback, search, links, settings, the gate. | The owner uses it as the daily terminal on the Mac. |
| M2 | Remote: host, pairing, the protocol; the iPhone and iPad app; remote tabs in the macOS app. | The iPhone does what v1's does for a terminal, inside the remote budgets; one Mac opens a tab on another. v2 can replace v1 (D5: what happens to v1 is the owner's call). |
| M3 | The browser client and the OpenGL backend. | A paired browser on a phone and on a desktop. |
| M4 | Android. | |
| M5 | Windows: host and remote tabs. | Windows reaches the Mac and the Mac reaches Windows. |
| M6 | Linux: host and remote tabs. | The same with Linux. |
| M7 | 2.0: packaging, signing, stores, the documents. | |

## 16. Risks

| Risk | What is done about it |
|---|---|
| The emulator is someone else's, built with another toolchain. | It sits behind one trait; its C ABI is declared stable and versioned; M0 builds it for the three hosts before anything depends on it, and measures the pure-Rust alternative beside it. |
| Rows by number: the emulator may not say how many rows it dropped at the top, and several viewers must read scrollback without moving its one viewport. | Tried in M0 with the library's tracked grid references. If it cannot be done, the host keeps its own log of scrolled-off lines and the emulator keeps only the screen. |
| Typing Vietnamese into a view we draw, six times over. | A spike per platform before its shell; the compose field on phones takes composition away from the terminal altogether. |
| GTK's fixed memory. | Measured on a real machine in M6 against the budget; the no-toolkit shell is the fallback (D1). |
| Six shells to keep alike. | Everything that can be shared is in the core: the screen, the frame builder, the atlas, key encoding, the words. A shell is input, a rasterizer and a few hundred lines of GPU code. |
| The service stops or crashes, taking its sessions (D4). | launchd starts it again; the app says what ended, as v1 does. |
| No Linux machine in use. | A VM for building and testing; the memory figure needs real hardware once. |

## 17. Sources, checked 2026-12-19

- libghostty-vt: version 1.1.0 (tag `vt-1.1.0`, 2026-12-10; `vt-1.0.0`, 2026-11-06); "The C ABI is stable from
  1.0"; MIT; built and tested for Linux, macOS, iOS, Android, FreeBSD, Windows (gnu ABI), WebAssembly; Zig is
  required to build, minimum 0.17.0; published builds are an XCFramework, wasm files and Windows zips:
  <https://libghostty.tip.ghostty.org/>, <https://github.com/ghostty-org/ghostty/tags>,
  <https://github.com/ghostty-org/ghostty/blob/main/PACKAGING-LIBGHOSTTY.md>,
  <https://github.com/ghostty-org/ghostty/blob/main/build.zig.zon>,
  <https://github.com/ghostty-org/ghostty/tree/main/include/ghostty/vt>.
  Not found in what was read: bytes per cell, how scrollback is limited, whether one terminal can feed several
  render states. These are M0's to find.
- Its Rust bindings (`libghostty-vt` 0.2.2, third-party, "API is not yet stable", every type `!Send` and
  `!Sync`): <https://github.com/uzaaft/libghostty-rs>, <https://docs.rs/libghostty-vt/latest/libghostty_vt/>.
- Ghostty 1.4.0 (2026-10-27): scrollback that is not visible is compressed while idle, 70% to 90% less physical
  memory for typical text, on macOS and 64-bit Linux; hidden tabs release their GPU resources:
  <https://ghostty.org/docs/install/release-notes/1-4-0>. Ghostty on Linux uses GTK 4:
  <https://ghostty.org/docs/about>.
- Tailscale Serve and HTTPS certificates: <https://tailscale.com/docs/features/tailscale-serve>,
  <https://tailscale.com/docs/reference/tailscale-cli/serve>,
  <https://tailscale.com/docs/how-to/set-up-https-certificates>.
- Secure contexts (the async Clipboard API and WebGPU need one; WebGL does not):
  <https://developer.mozilla.org/en-US/docs/Web/Security/Secure_Contexts/features_restricted_to_secure_contexts>.
- Windows Terminal's AtlasEngine (DirectWrite and Direct2D rasterize, Direct3D places): the commit that
  introduced it, microsoft/terminal #11623.
- GTK 4 memory: only anecdotes were found (an empty window at about 20 MB in a 2022 r/GTK thread, "GTK4 memory
  usage unexpectedly high"; others far higher, depending on the GL driver). Not a figure to design by.
- Crates, from `cargo info`: `alacritty_terminal` 0.26.0 (Apache-2.0), `vte` 0.15.0, `portable-pty` 0.9.0 (MIT,
  not used: `at-pty` is a few hundred lines of our own), `rustix` 1.1.6, `windows-sys` 0.101.0, `tungstenite`
  0.30.0, `glow` 0.18.0, `gtk4` 0.11.5 (MIT), `cbindgen` 0.29.4, `bindgen` 0.73.2, `jni` 0.22.5, `cargo-ndk`
  4.1.2, `wasm-bindgen` 0.2.130, `toml` 1.2.3.
- macOS Terminal: `otool -L` and `nm -u` on `/System/Applications/Utilities/Terminal.app` (macOS 27.3).
- v1: `docs/DESIGN.md`, `docs/SPEC.md`, `docs/PERFORMANCE.md` of `Bitfaring/AgentTerm` at `89e52e9`.
