//! What the plugins of coding agents have in common. An agent is a program in a session of the
//! terminal; each has a plugin of its own, which says how it is started and reads what it says of
//! itself. What it does is never guessed from the screen.

mod running;
mod state;

use std::{collections::BTreeMap, marker::PhantomData};

use agentterm_plugin::{
    Event as Told, Hook, Host, Plugin, Prepare, Prepared, SessionId, ShellKind,
    ui::{Color, Launcher, Look, Notice, NoticeButton},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use running::Running;
pub use state::{Reply, State, Wants};

/// What the user tells every agent, said by any plugin that lets them write it.
pub const INSTRUCTIONS: &str = "agents.instructions";
/// The MCP servers every agent is to have: a map of names to [`Server`].
pub const SERVERS: &str = "agents.servers";
/// What an agent did just now, for plugins that do something about it: a [`Happened`].
pub const HAPPENED: &str = "agents.happened";

/// Agents take a text that comes with Return as one paste, and do not send it.
const BEFORE_RETURN: u64 = 150;

/// What an agent says of itself, in the words of all of them.
#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    /// It goes on: with what the user said, or after a tool.
    Works {
        after: Option<String>,
    },
    Asks {
        state: State,
        /// By which the end of the work that was asked about is known.
        subject: String,
    },
    Is(State),
    /// Nothing happens. It may have been stopped, which no hook tells.
    Idles,
    Ends,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Happened {
    pub agent: String,
    pub session: SessionId,
    pub folder: String,
    /// `asks` or `done`.
    pub what: String,
    pub text: String,
    pub since: f64,
}

/// A program that speaks MCP over its input and output, or one that is reached at an address.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Server {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub command: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub args: Vec<String>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub env: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub url: String,
}

/// What other plugins give every agent.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Extras {
    pub instructions: String,
    pub servers: BTreeMap<String, Server>,
}

/// How a session is about to start.
pub struct Start<'a> {
    pub host: &'a Host,
    pub shell: ShellKind,
    pub extras: &'a Extras,
    /// What the user wrote after the command.
    pub rest: &'a str,
}

/// What is different for each agent.
pub trait Agent: 'static {
    /// The command that starts it, and the id of its launcher.
    const COMMAND: &'static str;
    const NAME: &'static str;
    const COLOR: Color;

    /// What is given to it before what the user wrote, each a whole word. An error leaves the
    /// agent without what could not be done; it is started all the same.
    fn arguments(start: &Start) -> Result<Vec<String>, String>;

    /// What is set in its environment, by the same rules.
    fn environment(_start: &Start) -> Result<Vec<(String, String)>, String> {
        Ok(Vec::new())
    }

    /// What a hook was told.
    fn read(_now: f64, _input: &Value) -> Option<Event> {
        None
    }

    /// Whether the agent hears the answer from its hook, which then waits for it.
    const ANSWERS: bool = false;

    /// What the hook writes to give the user's answer.
    fn answer(_input: &Value, _reply: &Reply) -> Option<Value> {
        None
    }

    /// What it had the terminal tell the user.
    fn rang(_now: f64, _text: &str) -> Option<Event> {
        None
    }
}

struct Session {
    running: Running,
    folder: String,
    /// What each hook that waits was told.
    inputs: BTreeMap<u64, Value>,
    /// The notice there is of it.
    notice: Option<String>,
}

pub struct AgentPlugin<A> {
    host: Host,
    /// Those a plugin gives, by the plugin.
    instructions: BTreeMap<String, String>,
    servers: BTreeMap<String, BTreeMap<String, Server>>,
    sessions: BTreeMap<SessionId, Session>,
    agent: PhantomData<A>,
}

impl<A: Agent> Plugin for AgentPlugin<A> {
    fn start(host: Host) -> Self {
        let plugin = Self {
            host,
            instructions: BTreeMap::new(),
            servers: BTreeMap::new(),
            sessions: BTreeMap::new(),
            agent: PhantomData,
        };
        plugin.look();
        plugin
    }

    fn on_event(&mut self, event: Told) {
        match event {
            // It may have been installed since.
            Told::DeviceCame {} => self.look(),
            Told::Heard { subject, from, value } => self.given(&subject, from, value),
            Told::Hook(hook) => self.heard(hook),
            Told::HookLeft { hook } => {
                for session in self.sessions.values_mut() {
                    session.inputs.remove(&hook);
                }
            }
            Told::Rang { session, text } => {
                if let Some(event) = A::rang(self.host.now(), &text) {
                    self.happened(session, None, event);
                }
            }
            Told::Typed { session, text } => {
                let now = self.host.now();
                if let Some(found) = self.sessions.get_mut(&session) {
                    let over = found.running.typed(now, &text);
                    self.tell(session, over);
                }
            }
            Told::Answered { notice, action, text } => self.answered(&notice, action.as_deref(), text),
            Told::Time { name } => {
                if let Some(session) = name.strip_prefix("return ").and_then(|id| id.parse().ok()) {
                    _ = self.host.type_in(session, "\r");
                }
            }
            Told::SessionEnded { session, .. } => {
                if let Some(ended) = self.sessions.remove(&session) {
                    for hook in ended.inputs.into_keys() {
                        self.host.answer_hook(hook, None);
                    }
                    if let Some(notice) = ended.notice {
                        self.host.end_notice(&notice);
                    }
                }
            }
            _ => {}
        }
    }

    fn prepare(&mut self, prepare: Prepare) -> Option<Prepared> {
        let command = prepare.command.trim();
        let rest = command.strip_prefix(A::COMMAND)?.trim();
        let extras = Extras {
            instructions: self
                .instructions
                .values()
                .cloned()
                .collect::<Vec<_>>()
                .join("\n\n"),
            servers: self.servers.values().flat_map(Clone::clone).collect(),
        };
        let start = Start {
            host: &self.host,
            shell: prepare.shell,
            extras: &extras,
            rest,
        };
        let missing = |reason: String| {
            self.host
                .log(&format!("it is started without what was to be added: {reason}"));
        };
        let arguments = A::arguments(&start).map_err(missing).unwrap_or_default();
        let env = A::environment(&start).map_err(missing).unwrap_or_default();
        // By its whole name on Windows: npm puts a `.ps1` beside the `.cmd`, which PowerShell
        // prefers and which Windows does not let it run until the user changes a policy.
        let program = match (prepare.shell, self.host.find(A::COMMAND)) {
            (ShellKind::PowerShell, Some(path)) => prepare.shell.call(&path),
            _ => A::COMMAND.to_owned(),
        };
        let mut words = vec![program];
        words.extend(arguments.iter().map(|word| prepare.shell.quote(word)));
        if !rest.is_empty() {
            words.push(rest.to_owned());
        }
        self.sessions.insert(
            prepare.session,
            Session {
                running: Running::default(),
                folder: prepare.folder,
                inputs: BTreeMap::new(),
                notice: None,
            },
        );
        Some(Prepared {
            command: Some(prepare.shell.plainly(&words.join(" "))),
            env,
            look: look::<A>(false),
        })
    }
}

fn look<A: Agent>(is_busy: bool) -> Look {
    Look {
        icon: "agent".into(),
        color: A::COLOR,
        is_busy,
        is_careful: true,
    }
}

impl<A: Agent> AgentPlugin<A> {
    fn look(&self) {
        let launcher = Launcher {
            id: A::COMMAND.into(),
            title: A::NAME.into(),
            icon: "agent".into(),
            color: A::COLOR,
            command: A::COMMAND.into(),
        };
        let is_there = self.host.find(A::COMMAND).is_some();
        self.host
            .set_launchers(is_there.then_some(launcher).into_iter().collect());
    }

    fn given(&mut self, subject: &str, from: String, value: Option<Value>) {
        match subject {
            INSTRUCTIONS => {
                self.instructions.remove(&from);
                if let Some(Value::String(text)) = value
                    && !text.trim().is_empty()
                {
                    self.instructions.insert(from, text);
                }
            }
            SERVERS => {
                let servers = value.and_then(|value| serde_json::from_value(value).ok());
                self.servers.insert(from, servers.unwrap_or_default());
            }
            _ => {}
        }
    }

    fn heard(&mut self, hook: Hook) {
        let input = serde_json::from_str(&hook.input).unwrap_or_default();
        let event = A::read(self.host.now(), &input);
        let session = hook.session.filter(|session| self.sessions.contains_key(session));
        let (Some(event), Some(session)) = (event, session) else {
            return self.host.answer_hook(hook.hook, None);
        };
        let waits = A::ANSWERS && matches!(event, Event::Asks { .. });
        if waits {
            if let Some(session) = self.sessions.get_mut(&session) {
                session.inputs.insert(hook.hook, input);
            }
        } else {
            self.host.answer_hook(hook.hook, None);
        }
        self.happened(session, waits.then_some(hook.hook), event);
    }

    fn happened(&mut self, session: SessionId, hook: Option<u64>, event: Event) {
        let now = self.host.now();
        if let Some(found) = self.sessions.get_mut(&session) {
            let over = found.running.hear(now, hook, event);
            self.tell(session, over);
        }
    }

    /// Says how the session is now, and lets those hooks go that wait for nothing any more.
    fn tell(&mut self, id: SessionId, over: Vec<u64>) {
        let Some(session) = self.sessions.get_mut(&id) else {
            return;
        };
        for hook in over {
            session.inputs.remove(&hook);
            self.host.answer_hook(hook, None);
        }
        let state = session.running.state();
        self.host
            .set_look(id, look::<A>(matches!(state, Some(State::Working { .. }))));
        let notice = state.and_then(|state| notice::<A>(id, state));
        let is_new = notice.as_ref().map(|notice| &notice.id) != session.notice.as_ref();
        if !is_new {
            return;
        }
        if let Some(old) = session.notice.take() {
            self.host.end_notice(&old);
        }
        if let Some(notice) = notice {
            session.notice = Some(notice.id.clone());
            let happened = Happened {
                agent: A::NAME.into(),
                session: id,
                folder: session.folder.clone(),
                what: if notice.is_question { "asks" } else { "done" }.into(),
                text: notice.text.clone(),
                since: notice.since,
            };
            self.host.say(HAPPENED, Some(json!(happened)));
            self.host.notify(notice);
        }
    }

    fn answered(&mut self, notice: &str, action: Option<&str>, text: Option<String>) {
        let now = self.host.now();
        let found = self
            .sessions
            .iter_mut()
            .find(|(_, session)| session.notice.as_deref() == Some(notice));
        // One that is over reaches nobody.
        let Some((id, session)) = found else { return };
        let id = *id;
        let reply = match (action, text) {
            (Some("allow"), _) => Reply::Allow(true),
            (Some("deny"), _) => Reply::Allow(false),
            (Some(action), _) => match action.strip_prefix("choose ").and_then(|n| n.parse().ok()) {
                Some(choice) => Reply::Choice(choice),
                None => return,
            },
            (None, Some(text)) if !text.trim().is_empty() => Reply::Text(text),
            _ => return,
        };
        match session.running.state() {
            Some(State::Waiting { since, .. }) => {
                let since = *since;
                if let Some(hook) = session.running.take_ask(now, since) {
                    let input = session.inputs.remove(&hook).unwrap_or_default();
                    let output = A::answer(&input, &reply).map(|answer| answer.to_string());
                    self.host.answer_hook(hook, output);
                }
            }
            Some(State::Done { .. }) => {
                let Reply::Text(text) = reply else { return };
                session.running.work(now);
                if self.host.paste(id, &text).is_ok() {
                    self.host.after(&format!("return {id}"), BEFORE_RETURN);
                }
            }
            _ => return,
        }
        self.tell(id, Vec::new());
    }
}

/// Named by its time, so that an answer that comes late answers nothing else.
fn notice<A: Agent>(session: SessionId, state: &State) -> Option<Notice> {
    let button = |title: &str, action: String, is_careful| NoticeButton {
        title: title.into(),
        action,
        is_careful,
    };
    let mut notice = Notice {
        id: format!("{session}-{:.0}", state.since() * 1000.0),
        session: Some(session),
        since: state.since(),
        ..Notice::default()
    };
    match state {
        State::Working { .. } => return None,
        State::Waiting {
            wants, text, choices, ..
        } => {
            notice.is_question = true;
            notice.text = text.clone();
            match wants {
                Wants::Permission => {
                    notice.title = format!("{} asks for permission", A::NAME);
                    notice.buttons = vec![
                        button("Allow", "allow".into(), true),
                        button("Deny", "deny".into(), false),
                    ];
                    notice.input = Some("Say what to do instead".into());
                }
                Wants::Answer => {
                    notice.title = format!("{} has a question", A::NAME);
                    let choices = choices.iter().enumerate();
                    notice.buttons = choices
                        .map(|(number, choice)| button(choice, format!("choose {number}"), false))
                        .collect();
                    notice.input = Some("Answer".into());
                }
                Wants::Look => notice.title = format!("{} waits for you", A::NAME),
            }
        }
        State::Done { said, .. } => {
            notice.title = format!("{} is done", A::NAME);
            notice.text = said.clone().unwrap_or_default();
            notice.input = Some("Say what is next".into());
        }
    }
    Some(notice)
}
