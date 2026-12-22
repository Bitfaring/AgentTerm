//! What host and plugin say to each other, in JSON. What the other side does not know it ignores,
//! so a plugin runs in releases older and newer than the one it was built for.

use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Content, Launcher, Look, Notice},
};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

/// To the plugin.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Message {
    Start {},
    Event(Event),
    /// Answered with a [`Prepared`], or nothing.
    Prepare(Prepare),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Event {
    SessionStarted {
        session: SessionInfo,
    },
    SessionEnded {
        session: SessionId,
        status: i32,
    },
    /// In a session of the plugin's own.
    Typed {
        session: SessionId,
        text: String,
    },
    /// A program in a session of the plugin's own had the terminal tell the user something.
    Rang {
        session: SessionId,
        text: String,
    },
    /// Someone has opened AgentTerm, here or on another device.
    DeviceCame {},
    /// Someone looks at a view: [`crate::Host::show`] says what it holds, until it is hidden.
    Shown(Shown),
    Hidden {
        pane: u64,
    },
    Action(Action),
    /// A notice was answered: with one of its buttons, or a text.
    Answered {
        notice: String,
        #[serde(default)]
        action: Option<String>,
        #[serde(default)]
        text: Option<String>,
    },
    /// The time asked for with [`crate::Host::after`] has come.
    Time {
        name: String,
    },
    /// Another program ran the plugin's hook, and waits for [`crate::Host::answer_hook`].
    Hook(Hook),
    /// It does not wait any more.
    HookLeft {
        hook: u64,
    },
    /// Another plugin said something of a subject in the manifest's `hears`. `None` takes back
    /// what it said before.
    Heard {
        subject: String,
        from: String,
        value: Option<Value>,
    },
    FoldersChanged {},
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Shown {
    /// One look at a view, by one device. Two may look at the same one.
    pub pane: u64,
    pub view: String,
    /// The same for all the panes of one device's window.
    #[serde(default)]
    pub window: u64,
    /// The session beside it, which says the folder too.
    #[serde(default)]
    pub session: Option<SessionInfo>,
}

/// The user clicked something in a view.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Action {
    pub pane: u64,
    pub action: String,
    /// Of a switch.
    pub is_on: Option<bool>,
    /// What is written in the view's inputs, by their id.
    pub inputs: Map<String, Value>,
}

impl Action {
    pub fn input(&self, id: &str) -> &str {
        self.inputs.get(id).and_then(Value::as_str).unwrap_or_default()
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Hook {
    pub hook: u64,
    /// The one the program runs in.
    #[serde(default)]
    pub session: Option<SessionId>,
    pub args: Vec<String>,
    /// All the program was given to read.
    pub input: String,
}

/// A session with one of the manifest's commands is about to start.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Prepare {
    pub session: SessionId,
    pub command: String,
    pub folder: String,
    pub shell: ShellKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ShellKind {
    PowerShell,
    #[serde(other)]
    Posix,
}

impl ShellKind {
    /// The text as one word of a command, whatever is in it. PowerShell hands a `"` on only after a
    /// `\`, except that newer ones do so by themselves for some programs: [`Self::plainly`].
    pub fn quote(self, text: &str) -> String {
        match self {
            Self::PowerShell => format!("'{}'", text.replace('\'', "''").replace('"', "\\\"")),
            Self::Posix => format!("'{}'", text.replace('\'', "'\\''")),
        }
    }

    /// The command, run so that every PowerShell hands its words on as [`Self::quote`] wrote them.
    pub fn plainly(self, command: &str) -> String {
        match self {
            Self::PowerShell if command.contains("\\\"") => {
                format!("$PSNativeCommandArgumentPassing = 'Legacy'; {command}")
            }
            _ => command.to_owned(),
        }
    }

    /// What starts a program whose place is known.
    pub fn call(self, program: &str) -> String {
        match self {
            Self::PowerShell => format!("& {}", self.quote(program)),
            Self::Posix => self.quote(program),
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Prepared {
    /// Instead of the command asked for.
    pub command: Option<String>,
    pub env: Vec<(String, String)>,
    pub look: Look,
}

/// To the host. Each is answered with `{"ok": …}` or `{"error": "why"}`.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Call {
    // What is shown
    Launchers {
        launchers: Vec<Launcher>,
    },
    Show {
        pane: u64,
        content: Content,
    },
    Reveal {
        pane: u64,
        view: String,
    },
    Notice {
        notice: Notice,
    },
    EndNotice {
        id: String,
    },
    Look {
        session: SessionId,
        look: Look,
    },
    // Sessions and folders
    Sessions {},
    Folders {},
    Paste {
        session: SessionId,
        text: String,
    },
    Type {
        session: SessionId,
        text: String,
    },
    StartSession {
        pane: Option<u64>,
        command: Option<String>,
        title: Option<String>,
        folder: Option<String>,
    },
    // Programs and files
    Find {
        program: String,
    },
    Run(Run),
    ReadFile {
        path: String,
    },
    WriteFile {
        path: String,
        text: String,
    },
    ListFolder {
        path: String,
    },
    // The plugin's own
    Keep {
        name: String,
        text: Option<String>,
    },
    Kept {
        name: String,
    },
    After {
        name: String,
        millis: u64,
    },
    Now {},
    Log {
        text: String,
    },
    /// The last thing it says: why it panics. `export!` says it.
    Broke {
        reason: String,
    },
    HookCommand {},
    AnswerHook {
        hook: u64,
        output: Option<String>,
    },
    Say {
        subject: String,
        value: Option<Value>,
    },
    // Networks
    Listen {
        address: String,
    },
    Reach {
        url: Option<String>,
        reason: Option<String>,
    },
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Run {
    pub program: String,
    pub args: Vec<String>,
    pub folder: Option<String>,
    pub input: String,
    pub env: Vec<(String, String)>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Output {
    /// `None` when it was stopped.
    pub status: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

impl Output {
    pub fn is_ok(&self) -> bool {
        self.status == Some(0)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Entry {
    pub name: String,
    pub is_folder: bool,
    pub size: u64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct HookCommand {
    pub program: String,
    /// What the plugin adds follows these, and is in [`Hook::args`].
    pub args: Vec<String>,
}
