//! Tells clients which coding agents are installed, and which one a session runs.

use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use agentterm_host::{ClientId, Core, Launch, Plugin, find_program, to_wire};
use agentterm_protocol::CreateRequest;
use serde::Serialize;
use serde_json::{Map, Value, json};

const FEATURE: &str = "agents";
const MESSAGE: &str = "agents";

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
        }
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

fn list(agents: &[Found]) -> Value {
    let said = |agent: &Found| json!({ "id": agent.id, "name": agent.name, "path": agent.path.as_deref().map(to_wire) });
    json!({ "agents": agents.iter().map(said).collect::<Vec<_>>() })
}

impl Plugin for Agents {
    fn features(&self) -> Vec<String> {
        vec![FEATURE.into()]
    }

    fn messages(&self) -> Vec<String> {
        vec![MESSAGE.into()]
    }

    fn on_message(&mut self, core: &mut Core, client: ClientId, _name: &str, body: Value) {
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
        if cfg!(windows)
            && let Some(path) = (self.search)(id)
            && let Some(line) = launch.args.last_mut()
        {
            *line = powershell_line(&path, rest).into();
        }
        Map::from_iter([("agent".into(), json!(agent.id))])
    }
}

/// npm installs a `.ps1` beside the `.cmd`, which PowerShell prefers and which Windows does not let
/// it run until the user changes a policy. The full name leaves no choice.
fn powershell_line(program: &Path, rest: &str) -> String {
    format!("& '{}' {rest}", program.display().to_string().replace('\'', "''"))
        .trim_end()
        .to_owned()
}

#[cfg(test)]
mod tests {
    use agentterm_protocol::TermSize;

    use super::*;

    fn prepared(command: Option<&str>) -> (Map<String, Value>, Launch) {
        let mut agents = Agents {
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
    fn other_commands_are_left_alone() {
        for command in [None, Some("claudette"), Some("npm run claude")] {
            let (said, launch) = prepared(command);
            assert!(said.is_empty());
            assert_eq!(launch.args[1], command.unwrap_or_default());
        }
    }
}
