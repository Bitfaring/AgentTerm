//! Tells clients which coding agents are installed, which one a session runs, and what it is doing,
//! and brings an agent the user's answer from any device.

pub mod claude;
mod running;
pub mod state;

use std::{
    collections::HashMap,
    fs, io,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread,
    time::Duration,
};

use agentterm_host::{ClientId, Core, Launch, Plugin, find_program, to_wire};
use agentterm_protocol::{CreateRequest, SessionId};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use running::Running;
use state::{Reply, State};

const FEATURE: &str = "agents";
const MESSAGE: &str = "agents";
/// What an agent is doing, in what is said of its session, and answers to it.
const STATE_FEATURE: &str = "agentState";
const STATE_FIELD: &str = "agentState";
/// From a device: an answer to what an agent asked, or to what it said last.
const REPLY: &str = "agentReply";
/// From a hook, a program an agent runs, and to it: what happened, and that it was heard.
pub const EVENT: &str = "agentEvent";
/// To a hook that waits: the user's answer, or without one that nobody waits for it any more.
pub const ANSWER: &str = "agentAnswer";
/// Agents take a text that comes with Return as one paste, and do not send it.
const BEFORE_RETURN: Duration = Duration::from_millis(150);

/// What a hook has to say.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Event {
    /// It goes on: with what the user said, or after a tool.
    Works {
        after: Option<String>,
    },
    /// The hook waits for the answer.
    Asks {
        state: State,
        subject: String,
    },
    Is(State),
    /// Nothing happens. It may have been stopped, which no hook tells.
    Idles,
    Ends,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Said {
    pub session: SessionId,
    pub event: Event,
}

#[derive(Deserialize)]
struct Answer {
    session: SessionId,
    since: f64,
    reply: Reply,
}

/// How an agent reaches this host: the program it runs, which is told where that is.
pub struct Hooks {
    pub program: PathBuf,
    pub port: u16,
    /// The host's folder, where the owner's token is.
    pub folder: PathBuf,
}

/// An agent that is a program in the terminal. Its id is the command that starts it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Agent {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Debug, Serialize)]
struct Found {
    id: String,
    name: String,
    /// `None` when it is not installed.
    #[serde(skip_serializing_if = "Option::is_none")]
    path: Option<PathBuf>,
}

type Search = fn(&str) -> Option<PathBuf>;

pub struct Agents {
    known: Vec<Agent>,
    search: Search,
    /// Empty until they were first looked for.
    found: Arc<Mutex<Vec<Found>>>,
    /// The settings Claude Code is started with, so that it says what it does.
    claude_settings: Option<PathBuf>,
    running: HashMap<SessionId, Running>,
}

impl Default for Agents {
    fn default() -> Self {
        let agent = |(id, name): (&str, &str)| Agent {
            id: id.into(),
            name: name.into(),
        };
        let known = [
            ("claude", "Claude Code"),
            ("codex", "Codex"),
            ("agy", "Antigravity"),
            ("copilot", "Copilot CLI"),
        ];
        Self::new(known.map(agent).to_vec())
    }
}

impl Agents {
    pub fn new(known: Vec<Agent>) -> Self {
        Self {
            known,
            search: find_program,
            found: Arc::default(),
            claude_settings: None,
            running: HashMap::new(),
        }
    }

    /// Has the agents say what they do. Nothing of the user's own settings is changed.
    pub fn with_hooks(mut self, hooks: &Hooks) -> io::Result<Self> {
        let args = [
            "hook".into(),
            "claude".into(),
            hooks.port.to_string(),
            to_wire(&hooks.folder),
        ];
        let settings = claude::settings(&hooks.program, &args);
        let file = hooks.folder.join("claude-settings.json");
        fs::create_dir_all(&hooks.folder)?;
        fs::write(&file, format!("{settings:#}\n"))?;
        self.claude_settings = Some(file);
        Ok(self)
    }

    fn tell(&self, core: &mut Core, session: SessionId, over: Vec<ClientId>) {
        for hook in over {
            core.send_named(hook, ANSWER, json!({}));
        }
        let state = self.running.get(&session).and_then(Running::state);
        core.describe(session, STATE_FIELD, state.map(|state| json!(state)));
    }

    fn heard(&mut self, core: &mut Core, hook: ClientId, said: Said) {
        // Anyone else would speak for an agent.
        if !core.is_owner(hook) || !core.sessions().any(|session| session.id == said.session) {
            return;
        }
        core.send_named(hook, EVENT, json!({}));
        let over = self
            .running
            .entry(said.session)
            .or_default()
            .hear(hook, said.event);
        self.tell(core, said.session, over);
    }

    fn reply(&mut self, core: &mut Core, client: ClientId, answer: Answer) {
        let session = answer.session;
        let Some(running) = self.running.get_mut(&session) else {
            return core.error(client, GONE, None);
        };
        if let Some(hook) = running.take_ask(answer.since) {
            if core.clients().contains(&hook) {
                core.send_named(hook, ANSWER, json!({ "reply": answer.reply }));
            } else {
                core.error(client, GONE, None);
            }
        } else if let Reply::Text(text) = answer.reply
            && running.is_done_since(answer.since)
            && !text.trim().is_empty()
        {
            running.work();
            core.paste(session, &text);
            core.background(
                || thread::sleep(BEFORE_RETURN),
                move |core, ()| core.write(session, b"\r"),
            );
        } else {
            return core.error(client, GONE, None);
        }
        self.tell(core, session, Vec::new());
    }

    /// Looks for them off the host's thread, a disk may sleep, and tells those `to` returns.
    fn look(&self, core: &Core, to: impl FnOnce(&Core) -> Vec<ClientId> + Send + 'static) {
        let (known, search, found) = (self.known.clone(), self.search, self.found.clone());
        let work = move || {
            known
                .into_iter()
                .map(|a| Found {
                    path: search(&a.id),
                    id: a.id,
                    name: a.name,
                })
                .collect()
        };
        core.background(work, move |core, agents: Vec<Found>| {
            for client in to(core) {
                core.send_named(client, MESSAGE, list(&agents));
            }
            *found.lock().unwrap() = agents;
        });
    }
}

const GONE: &str = "The agent does not wait for this any more. Open the session to see it.";

fn list(agents: &[Found]) -> Value {
    let said = |agent: &Found| json!({ "id": agent.id, "name": agent.name, "path": agent.path.as_deref().map(to_wire) });
    json!({ "agents": agents.iter().map(said).collect::<Vec<_>>() })
}

impl Plugin for Agents {
    fn features(&self) -> Vec<String> {
        vec![FEATURE.into(), STATE_FEATURE.into()]
    }

    fn messages(&self) -> Vec<String> {
        vec![MESSAGE.into(), EVENT.into(), REPLY.into()]
    }

    fn on_message(&mut self, core: &mut Core, client: ClientId, name: &str, body: Value) {
        match name {
            EVENT => {
                if let Ok(said) = serde_json::from_value(body) {
                    self.heard(core, client, said);
                }
                return;
            }
            REPLY => {
                return match serde_json::from_value(body) {
                    Ok(answer) => self.reply(core, client, answer),
                    Err(_) => core.error(client, "malformed message", None),
                };
            }
            _ => {}
        }
        if body["refresh"].as_bool() == Some(true) || self.found.lock().unwrap().is_empty() {
            self.look(core, move |_| vec![client]);
        } else {
            core.send_named(client, MESSAGE, list(&self.found.lock().unwrap()));
        }
    }

    fn on_client(&mut self, core: &mut Core, client: ClientId) {
        if !core.client_has(client, FEATURE) {
            return;
        }
        self.on_message(core, client, MESSAGE, Value::Null);
    }

    fn prepare(&mut self, request: &CreateRequest, launch: &mut Launch) -> Map<String, Value> {
        let command = request.command.as_deref().unwrap_or_default().trim();
        let (id, rest) = command.split_once(char::is_whitespace).unwrap_or((command, ""));
        let Some(agent) = self.known.iter().find(|agent| agent.id == id) else {
            return Map::new();
        };
        // The user's own choice of settings is left alone: only one can be given.
        let settings = self
            .claude_settings
            .as_ref()
            .filter(|_| id == "claude" && !rest.contains("--settings"))
            .map(|file| to_wire(file));
        if let Some(line) = launch.args.last_mut() {
            if cfg!(windows) {
                if let Some(path) = (self.search)(id) {
                    *line = powershell_line(&path, settings.as_deref(), rest).into();
                }
            } else if let Some(file) = settings {
                let file = file.replace('\'', "'\\''");
                *line = format!("{id} --settings '{file}' {rest}").trim_end().into();
            }
        }
        Map::from_iter([("agent".into(), json!(agent.id))])
    }

    fn on_input(&mut self, core: &mut Core, session: SessionId, bytes: &[u8]) {
        if let Some(running) = self.running.get_mut(&session) {
            let over = running.typed(bytes);
            self.tell(core, session, over);
        }
    }

    fn on_session_end(&mut self, core: &mut Core, session: SessionId, _status: i32) {
        if let Some(mut running) = self.running.remove(&session) {
            let over = running.typed(b"\x03");
            self.tell(core, session, over);
        }
    }
}

/// npm installs a `.ps1` beside the `.cmd`, which PowerShell prefers and which Windows does not let
/// it run until the user changes a policy. The full name leaves no choice.
fn powershell_line(program: &Path, settings: Option<&str>, rest: &str) -> String {
    let quoted = |text: &str| format!("'{}'", text.replace('\'', "''"));
    let settings = settings.map_or(String::new(), |file| format!("--settings {} ", quoted(file)));
    format!("& {} {settings}{rest}", quoted(&program.display().to_string()))
        .trim_end()
        .to_owned()
}

#[cfg(test)]
mod tests {
    use agentterm_protocol::TermSize;

    use super::*;

    fn prepared(command: Option<&str>) -> (Map<String, Value>, Launch) {
        prepared_with(command, None)
    }

    fn prepared_with(command: Option<&str>, settings: Option<PathBuf>) -> (Map<String, Value>, Launch) {
        let mut agents = Agents {
            claude_settings: settings,
            search: |_| Some("C:\\it's here\\claude.cmd".into()),
            ..Agents::default()
        };
        let request = CreateRequest {
            command: command.map(Into::into),
            cwd: None,
            title: None,
            size: TermSize::DEFAULT,
            typed: None,
            request_id: None,
            extra: Map::new(),
        };
        let mut launch = Launch {
            program: "powershell.exe".into(),
            args: vec!["-Command".into(), command.unwrap_or_default().into()],
            env: Vec::new(),
            cwd: "C:\\".into(),
            cols: 80,
            rows: 24,
        };
        (agents.prepare(&request, &mut launch), launch)
    }

    #[test]
    fn a_session_says_which_agent_it_runs() {
        let (said, launch) = prepared(Some("claude --resume abc"));
        assert_eq!(said["agent"], "claude");
        if cfg!(windows) {
            assert_eq!(launch.args[1], "& 'C:\\it''s here\\claude.cmd' --resume abc");
        }
    }

    #[test]
    fn claude_code_is_told_whom_to_tell_unless_the_user_gives_settings() {
        let settings = Some("C:/state/claude-settings.json".into());
        let (_, launch) = prepared_with(Some("claude -c"), settings.clone());
        let line = launch.args[1].to_str().unwrap();
        assert!(
            line.ends_with(" --settings 'C:/state/claude-settings.json' -c"),
            "{line}"
        );
        let (_, launch) = prepared_with(Some("claude --settings mine.json"), settings.clone());
        assert!(!launch.args[1].to_str().unwrap().contains("state"));
        let (_, launch) = prepared_with(Some("codex"), settings);
        assert!(!launch.args[1].to_str().unwrap().contains("state"));
    }

    #[test]
    fn other_commands_are_left_alone() {
        for command in [None, Some("claudette"), Some("npm run claude")] {
            let (said, launch) = prepared(command);
            assert!(said.is_empty());
            assert_eq!(launch.args[1], command.unwrap_or_default());
        }
    }
}
