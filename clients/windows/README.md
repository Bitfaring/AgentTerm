# AgentTerm for Windows

A native Windows app and host in C++20. It speaks the same protocol as the Mac and iPhone apps (version 48), so
an iPhone or a Mac pairs with a PC, and a PC pairs with a Mac or another PC.

## Build and run

Needs Windows 10 1809 or later, Visual Studio 2022 or its Build Tools with the C++ workload, CMake and Ninja
(`winget install Kitware.CMake Ninja-build.Ninja`), and Node.js for the tests that play a client.

```powershell
clients\windows\scripts\build.ps1                    # AgentTerm Dev, into clients\windows\build\dev, and the tests
clients\windows\scripts\build.ps1 -Channel release   # the released name, port, link and data folder
clients\windows\scripts\build.ps1 -Into check        # into clients\windows\build\check, beside a build whose programs are in use
clients\windows\scripts\build.ps1 -Sanitize          # the tests, stopping at memory used wrongly
clients\windows\build\dev\bin\AgentTerm.exe
```

With GNU make, `make` in the repository's folder lists the same as short commands: `make run`, `make test`,
`make build-release`, `make stop`.

The first build downloads libghostty-vt and Microsoft's ConPTY into `.native` (`fetch-native.ps1`).

| | Development | Release |
|---|---|---|
| Name | AgentTerm Dev | AgentTerm |
| Port | 7718 | 7717 |
| Link | `agentterm-dev://` | `agentterm://` |
| Data | `%LOCALAPPDATA%\AgentTerm Dev` | `%LOCALAPPDATA%\AgentTerm` |

## Layout

| Folder | What it is |
|---|---|
| `core/` | What both programs share: the protocol, the encrypted channel, WebSocket, pairing links, files, the firewall |
| `host/` | `agenttermd.exe`: the sessions (ConPTY), the devices, folders, tabs and settings. It outlives the window |
| `tool/` | `agenttermd-cli.exe`: what the agents' hooks and Claude Code's status line run, `setup`, which puts them there, and `pairing-link`. A console program beside the host, which is none |
| `app/` | `AgentTerm.exe`: the window, drawn with Direct2D; its terminal is libghostty-vt. It is a client of a host, this PC's or another's |
| `tests/` | `agentterm-tests` for the parts, and `*.test.mjs`, which play an iPhone against a real `agenttermd`; `agent.mjs` stands in for the agents |
| `third_party/` | Monocypher, nlohmann/json, and a QR code encoder |

## Other devices

Other devices reach the PC only after **Pair Device** > **Allow in Windows Firewall…**, which adds one inbound rule
for `agenttermd.exe` with an administrator's consent. Until that rule exists the host listens on `127.0.0.1` alone. The
link under the code can be copied into another computer's AgentTerm; `agenttermd-cli pairing-link` prints one in a
terminal, for a PC reached without its window. It works once and for five minutes. The
connection is encrypted by AgentTerm on both ways, the local network and Tailscale. The keys of the computers this PC is
paired with are kept encrypted for the Windows user (DPAPI).

## What an agent is doing

**Settings** > **Agent Hooks** > **Install** adds AgentTerm's hooks to an agent's own configuration, and **Remove** takes
them out: `~/.claude/settings.json`, `~/.codex/config.toml`, a file of AgentTerm's in `~/.copilot/hooks`, and an entry
in `~/.gemini/config/hooks.json`; nothing is added
before that. They tell the host what each agent does: the marks in the window, its notices, and the notifications and
the Live Activity of a paired iPhone. A notification is encrypted for that iPhone before it goes through AgentTerm's
relay to Apple; only the released build sends them.

While an agent works, the tip of its mark says what it is at, "Running a command · 2 subagents", and one whose turn
ended early says why: a limit, a sign-in, an error, or that it was interrupted (docs/DESIGN.md, "What the agent is
doing"). Hooks set up by a release before 2.0 do not tell this: **Install** again adds the events that are missing.

Questions an agent asks in one call are told one after another, "Question 2 of 3", as its terminal shows them, and the
answer to the last submits them all (docs/DESIGN.md, "Several questions in one call").

Codex asks to review the hooks the next time it starts. It cannot run a program whose path has a space, so AgentTerm
gives it the folder's short name, and says so when Windows keeps none.

## What a device opens of the PC

An iPhone sends pictures to an agent, reads Markdown files and pictures, and opens pages of the PC's own web servers
(docs/DESIGN.md, docs/CONTRACT.md).

- A picture is kept in `pictures` in the data folder while its session runs; only the Windows user can open it. Codex
  takes a path for a picture only without a space, so where the folder's has one, as with a user called "An Nguyen",
  the path is the one with Windows' short names, and where the drive keeps none, a folder of the user's own in
  `C:\ProgramData`.
- A path is looked for in the folder of the program in front, then the session's. Windows does not say which program
  that is: it is the one started last in the session's shells. At PowerShell's own prompt it is the folder PowerShell
  was started in, as it keeps the one it shows to itself.
- A path on another computer (`\\server\share`) is not opened, as that signs in there, unless the session's folder is on
  it.
- The host connects to `127.0.0.1` and `::1` only, and never to its own port. The ports it names are those of programs
  the sessions started; a server inside WSL or a container is none of them, though its page opens all the same when
  Windows passes its port on.

## The window

It is the Mac app's: the bar of places, the folders with their sessions, the tabs of the chosen folder, up to three
terminals beside each other, the line with what the agent has used, notices over the terminals, and the settings.

The first time, an onboarding goes through folders, permissions, the agents' hooks and the iPhone; Settings > General
shows it again. Every control is reached with Tab where no terminal has the keyboard, and is read by a screen reader
through UI Automation (`app/Accessibility.cpp`): what the window draws and what it tells come from the same list.

Closing it leaves the app in the notification area, by a switch in Settings > General; its menu there opens it, starts
an agent, restarts the host and quits it. The sessions run in the host either way.

The microphone over the terminal opens Windows' voice typing, which writes at the cursor; the speaker reads the answer of
an agent that is done, with the voices of Windows' own settings. Settings > Speech has the switch that reads each answer
by itself, and the ways to add languages and voices.

They are the Mac's, with Control for Command. A program in the terminal does not get those the window takes: in Claude
Code, Ctrl+T, Ctrl+O, Ctrl+W, Ctrl+A and Ctrl+F do what is said here. Ctrl+C copies only while text is chosen.

| Keys | |
|---|---|
| Ctrl+T, Ctrl+Shift+1…9 | A new shell; a new session of an agent |
| Ctrl+1…9 (or Ctrl+Alt+1…9) | A tab |
| Ctrl+Tab, Ctrl+Shift+Tab (or Ctrl+Shift+], Ctrl+Shift+[) | The next tab; the one before |
| Ctrl+Shift+PgUp, PgDn | Move the tab |
| Ctrl+Shift+R | Read the agent's answer aloud, or stop |
| Ctrl+Alt+arrows | The keyboard to another terminal of the split |
| Ctrl+O, Ctrl+Shift+S | Add a folder; show or hide the folders |
| Ctrl+W, Ctrl+F, Ctrl+, | End the session; find; settings |
| Ctrl+C, Ctrl+V, Ctrl+A | Copy what is chosen; paste; choose all |

## Not there yet

- A signature on the installer (docs/RELEASE.md, "Windows"), and updates by itself: another version is installed over
  the one that is there.
- Reports from a released build, until the relay that passes them on has its key (relay/README.md).
- An agent typed into a shell is recognized by its program: one that runs as a plain `node.exe` is not.

## What an account has left

While an agent has a session, the host asks that agent's own service what the account has used, with the sign-in the
agent keeps on this PC: Claude Code's `.credentials.json`, Codex's `auth.json`, Antigravity's in the Credential
Manager, and `gh auth token` for Copilot CLI. It goes to that service only, over HTTPS, and is neither renewed, kept
nor logged.

## The installer

`clients\windows\scripts\package.ps1` makes it (docs/RELEASE.md, "Windows"). It needs Inno Setup
(`winget install JRSoftware.InnoSetup`). A crash of the app is noted in `crash.txt` in its data folder, as numbers
only, and written in `app.log` when it is opened again; `clients\windows\scripts\crash-place.ps1` names its places.

## Trying it without touching your own

`AGENTTERM_STATE_DIR`, `AGENTTERM_PORT` and `AGENTTERM_HOME` give a run its own data, port and home folder.
`AGENTTERM_LOCAL_ADDRESS` and `AGENTTERM_TAILSCALE_ADDRESS` (for example `127.0.0.2`) stand in for the PC's addresses.
`AGENTTERM_GRACE_SECONDS` shortens how long the host waits before it tells other devices, and `AGENTTERM_PUSH_RELAY`, in
a development build, names a stand-in for the relay on `127.0.0.1`, as
`AGENTTERM_ACCOUNT_SERVICE` does for the agents' services and `AGENTTERM_REPORTS_SERVICE` for the relay's reports.
`AGENTTERM_NO_ONBOARDING=1` leaves the onboarding out. `AGENTTERM_QUIET=1` keeps the app out of the notification area; its window then quits when it is closed. The tests set
what they need of these.
