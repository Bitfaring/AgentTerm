# AgentTerm for Windows

A native Windows app and host in C++20. It speaks the same protocol as the Mac and iPhone apps (version 47, 0.16.0), so
an iPhone or a Mac pairs with a PC, and a PC pairs with a Mac or another PC.

## Build and run

Needs Windows 10 1809 or later, Visual Studio 2022 or its Build Tools with the C++ workload, CMake and Ninja
(`winget install Kitware.CMake Ninja-build.Ninja`), and Node.js for the tests that play a client.

```powershell
windows\scripts\build.ps1                    # AgentTerm Dev, into windows\build\dev, and the tests
windows\scripts\build.ps1 -Channel release   # the released name, port, link and data folder
windows\scripts\build.ps1 -Into check        # into windows\build\check, beside a build whose programs are in use
windows\build\dev\bin\AgentTerm.exe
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
| `app/` | `AgentTerm.exe`: the window, drawn with Direct2D; its terminal is libghostty-vt. It is a client of a host, this PC's or another's |
| `tests/` | `agentterm-tests` for the parts, and `*.test.mjs`, which play an iPhone against a real `agenttermd` |
| `third_party/` | Monocypher, nlohmann/json, and a QR code encoder |

## Other devices

Other devices reach the PC only after **Pair Device** > **Allow in Windows Firewall…**, which adds one inbound rule
for `agenttermd.exe` with an administrator's consent. Until that rule exists the host listens on `127.0.0.1` alone. The
connection is encrypted by AgentTerm on both ways, the local network and Tailscale. The keys of the computers this PC is
paired with are kept encrypted for the Windows user (DPAPI).

## The window

It is the Mac app's: the bar of places, the folders with their sessions, the tabs of the chosen folder, up to three
terminals beside each other, the line with what the agent has used, notices over the terminals, and the settings.

Closing it leaves the app in the notification area, by a switch in Settings > General; its menu there opens it, starts
an agent and quits it. The sessions run in the host either way.

| Keys | |
|---|---|
| Ctrl+Shift+T, Ctrl+Shift+1…9 | A new shell; a new session of an agent |
| Ctrl+Alt+1…9, Ctrl+Tab | A tab; the next one |
| Ctrl+Shift+PgUp, PgDn | Move the tab |
| Ctrl+Alt+arrows | The keyboard to another terminal of the split |
| Ctrl+Shift+O, Ctrl+Shift+S | Add a folder; show or hide the folders |
| Ctrl+Shift+W, Ctrl+Shift+F, Ctrl+, | End the session; find; settings |

## Not there yet

- What an agent is doing, notifications, and the Live Activity on the iPhone, for sessions that run on the PC: the host
  on Windows does not set up the agents' hooks, so Settings > Agent Hooks says so when Install is pressed. The window
  shows all of it for a Mac it is paired with.
- What each account has left, for the PC.
- A screen reader's view of the window.
- An installer, signing and updates.
- An agent typed into a shell is recognized by its program: one that runs as a plain `node.exe` is not.

## Trying it without touching your own

`AGENTTERM_STATE_DIR`, `AGENTTERM_PORT` and `AGENTTERM_HOME` give a run its own data, port and home folder.
`AGENTTERM_LOCAL_ADDRESS` and `AGENTTERM_TAILSCALE_ADDRESS` (for example `127.0.0.2`) stand in for the PC's addresses.
`AGENTTERM_QUIET=1` keeps the app out of the notification area; its window then quits when it is closed. The tests set
what they need of these.
