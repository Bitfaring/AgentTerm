# Plugins

A plugin is one `.wasm` file, the same for every platform. It runs on the computer, next to the sessions; what it shows is drawn
by whichever app looks at it: the Windows window, a phone. Everything AgentTerm does beyond a terminal and remote access is a
plugin, and those it comes with are built, removed and put back as any other.

## Using them

In the Windows app: **Plugins**, at the bottom of the bar at the left. In a terminal:

```
agenttermd plugins                 those that are installed
agenttermd plugins market          those that can be installed
agenttermd plugins add <what>      install one, from a file or by its id from the market
agenttermd plugins remove <id>     remove one
agenttermd plugins on|off <id>     let one run, or stop it
```

A `.wasm` file can also be dropped on the window. Before anything is installed, AgentTerm says what the plugin may do and asks.
Only the computer's owner manages plugins: a paired device uses what they show, and cannot install one.

What a plugin kept stays when it is removed, for when it is installed again.

AgentTerm comes with Tailscale and Claude Code. The others are installed from [the market](#the-market).

| Plugin | What it does |
|---|---|
| Tailscale | Lets paired devices reach this computer over the tailnet |
| Claude Code | Starts it, says what it asks or that it is done, and brings answers from any device |
| Codex, Copilot CLI | Start them, and say when they ask or are done. They are answered in their own session |
| Antigravity | Starts it. It says nothing: its hooks can be set only in the user's own files |
| Files | The files of the open terminal's folder: to read and to edit |
| Git | What changed, the history, and staging, committing, pulling and pushing |
| MCP servers | One list of servers that every agent is given |
| Instructions | One text that every agent is told |
| Hooks | Runs the user's commands when an agent asks or is done |

## What a plugin can do

It has no memory but its own and nothing to call but the host, which refuses what its manifest does not ask for. One that breaks
or hangs is stopped, alone, with the reason in the list of plugins.

A program that a plugin may run can do all that program can, so `needs.run` is a question of trust. AgentTerm says so before the
plugin is installed.

## Writing one

`core/plugin/example` is a whole plugin to start from. It needs Rust and
`rustup target add wasm32-unknown-unknown`.

```toml
[lib]
crate-type = ["cdylib"]

[dependencies]
agentterm-plugin = { git = "https://github.com/Bitfaring/AgentTerm" }
```

```rust
use agentterm_plugin::{Event, Host, Plugin, ui::{Content, Part}};

struct Hello(Host);

impl Plugin for Hello {
    fn start(host: Host) -> Self {
        Self(host)
    }

    fn on_event(&mut self, event: Event) {
        if let Event::Shown(shown) = event {
            let text = Part::Text { text: "Hello.".into(), color: None };
            self.0.show(shown.pane, Content(vec![text]));
        }
    }
}

agentterm_plugin::export!(Hello);
```

```
cargo build --release --target wasm32-unknown-unknown
agenttermd plugins add target/wasm32-unknown-unknown/release/hello.wasm
```

In this repository `cargo build --profile plugin` makes smaller files.

### The manifest

`plugin.json`, beside the crate's `Cargo.toml`. It becomes part of the `.wasm` file.

```json
{
  "id": "hello",
  "name": "Hello",
  "version": "0.1.0",
  "description": "Says hello.",
  "needs": {},
  "views": [{ "id": "hello", "title": "Hello", "icon": "star", "area": "right" }],
  "hears": []
}
```

The ids of a plugin and its views never change: what the user chose is kept by them. `needs` is what it may do:

| Need | Allows |
|---|---|
| `"commands": ["codex"]` | Sessions that run these commands are the plugin's: it changes how they start, sees what is typed there and what the program rings (OSC 9), and types there itself |
| `"run": ["git"]` | Running these programs |
| `"files": "read"` or `"write"` | Reading the user's files, or writing them too |
| `"sessions": true` | Typing in every session, and starting others |
| `"network": true` | Letting paired devices reach the computer at an address the plugin says |

A need that a release does not know makes it refuse the plugin, rather than run it without.

### Views

A window has five areas: `left`, `right`, `top`, `bottom` and `center`. A view says where it goes, and the user may move it. On a
phone each view is a page. One in the center is opened from another view, with `Host::reveal`.

A view says what it holds as a list of parts, from top to bottom, and each app draws them with its own controls: `Heading`,
`Text`, `Row` (of a list, or a tree by its `depth`), `Buttons`, `Input`, `Switch` and `Code`. What the user does comes back as an
`Action`, with all that is written in the view's inputs.

`Event::Shown` begins a look at a view, by one device; `Event::Hidden` ends it. Two devices may look at once, beside different
sessions: keep what is shown for each `pane`. When the session goes to another folder the look ends and begins again, with the same
`pane` and the new `cwd`.

Icons go by name: `agent`, `terminal`, `computer`, `folder`, `phone`, `add`, `remove`, `close`, `check`, `up`, `home`, `file`, `refresh`,
`undo`, `edit`, `search`, `settings`, `book`, `server`, `link`, `history`, `star`, `warning`, `bolt`, `branch`, `download`, `upload`, `open`.

### Events and calls

The events are `agentterm_plugin::Event`, and what can be asked of the host is `agentterm_plugin::Host`; both are documented where
they are written, in `core/plugin/src`. They come one at a time, on a thread of the plugin's own: a call may take its time without
holding up a session. One event may take about ten seconds of computing, and a program that is run two minutes.

- `Host::set_launchers` adds what can be started, beside a terminal.
- `Host::notify` tells the user something on every device. A question can have buttons and a field for a text. Mark a button that
  gives leave with `is_careful`: a device then offers it only where it shows the whole text.
- `Host::say` tells other plugins something of a subject; they get it as `Event::Heard` when their `hears` names it. The agents'
  subjects are in `plugins/agent-kit`: `agents.instructions`, `agents.servers` and `agents.happened`.
- `Host::keep` and `Host::kept` are for the plugin's own small files.

### Hooks

`Host::hook_command` gives a command for another program to run. What that program writes to it arrives as `Event::Hook`, and
`Host::answer_hook` says what the command prints. Until then it waits. If anything goes wrong it prints nothing and succeeds: it
must never stop the program that ran it.

### Compatibility

What a plugin does not know in a message it ignores, and so does the host: fields and events are added, never changed. A plugin so
runs in releases older and newer than its own, except where it needs what one does not have.

## The market

The code of every plugin in the market is in this repository, in `plugins`. The files are not: `.github/workflows/market.yml` builds
them whenever `main` changes and puts them on GitHub Pages, with the list AgentTerm reads:
<https://bitfaring.github.io/AgentTerm/market/plugins.json>. The list names each file and its SHA-256, and a file that is not the
listed one is not installed.

To have a plugin in the market, open a pull request that adds its folder to `plugins`. The folder's name is the plugin's id, and the
crate is `agentterm-<id>`. To publish a change, raise `version` in `plugin.json`: AgentTerm offers a version newer than the one that is
installed, also of a plugin it came with.

`cargo run -p agentterm-market` builds the same into `target/market`. `"market"` in `plugins.json`, in the host's folder, names
another list, by an `https` address or as a file: that one to try it, or a company's own.
