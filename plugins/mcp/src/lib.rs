//! One list of MCP servers, said to the plugins of agents, which give it to theirs.

use std::collections::BTreeMap;

use agentterm_agent_kit::{SERVERS, Server};
use agentterm_plugin::{
    Action, Event, Host, Plugin,
    ui::{Button, Color, Content, Input, Part},
};
use serde_json::json;

const KEPT: &str = "servers.json";

pub struct Mcp {
    host: Host,
    /// Each with whether it is on.
    servers: BTreeMap<String, (bool, Server)>,
    panes: Vec<u64>,
    problem: Option<String>,
    /// How often one was added: what was written goes then.
    added: u32,
}

agentterm_plugin::export!(Mcp);

impl Plugin for Mcp {
    fn start(host: Host) -> Self {
        let kept = host.kept(KEPT);
        let servers = kept.and_then(|kept| serde_json::from_str(&kept).ok());
        let mcp = Self {
            host,
            servers: servers.unwrap_or_default(),
            panes: Vec::new(),
            problem: None,
            added: 0,
        };
        mcp.say();
        mcp
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Shown(shown) => {
                self.panes.push(shown.pane);
                self.host.show(shown.pane, self.content());
            }
            Event::Hidden { pane } => self.panes.retain(|known| *known != pane),
            Event::Action(action) => {
                self.problem = self.act(&action).err();
                for pane in &self.panes {
                    self.host.show(*pane, self.content());
                }
            }
            _ => {}
        }
    }
}

impl Mcp {
    fn act(&mut self, action: &Action) -> Result<(), String> {
        let (what, name) = action.action.split_once(' ').unwrap_or((&action.action, ""));
        match what {
            "switch" => {
                if let Some((is_on, _)) = self.servers.get_mut(name) {
                    *is_on = action.is_on.unwrap_or(!*is_on);
                }
            }
            "remove" => _ = self.servers.remove(name),
            "add" => {
                let (name, server) = read(
                    action.input("name"),
                    action.input("command"),
                    action.input("environment"),
                )?;
                self.servers.insert(name, (true, server));
                self.added += 1;
            }
            _ => return Ok(()),
        }
        self.say();
        self.host
            .keep(KEPT, Some(&json!(self.servers).to_string()))
            .map(|_| ())
    }

    fn say(&self) {
        let on = self.servers.iter().filter(|(_, (is_on, _))| *is_on);
        let servers: BTreeMap<_, _> = on.map(|(name, (_, server))| (name, server)).collect();
        self.host.say(SERVERS, Some(json!(servers)));
    }

    fn content(&self) -> Content {
        let text = |text: &str, color| Part::Text {
            text: text.into(),
            color: Some(color),
        };
        let mut parts = Vec::new();
        for (name, (is_on, server)) in &self.servers {
            let detail = if server.url.is_empty() {
                let words = [&server.command].into_iter().chain(&server.args);
                words.cloned().collect::<Vec<_>>().join(" ")
            } else {
                server.url.clone()
            };
            parts.push(Part::Switch {
                action: format!("switch {name}"),
                title: name.clone(),
                detail,
                is_on: *is_on,
            });
            parts.push(Part::Buttons {
                buttons: vec![Button {
                    title: "Remove".into(),
                    action: format!("remove {name}"),
                    ask: Some(format!("Remove the server “{name}”?")),
                    ..Button::default()
                }],
            });
        }
        parts.push(Part::Heading {
            text: "Add a server".into(),
        });
        let input = |id: &str, hint: &str, lines| {
            Part::Input(Input {
                id: id.into(),
                hint: hint.into(),
                revision: self.added,
                lines,
                ..Input::default()
            })
        };
        parts.push(input("name", "Name", 1));
        parts.push(input("command", "Command, or https://…", 1));
        parts.push(text("Its environment, one NAME=value on each line:", Color::Dim));
        parts.push(input("environment", "", 3));
        parts.extend(self.problem.as_ref().map(|problem| text(problem, Color::Orange)));
        parts.push(Part::Buttons {
            buttons: vec![Button {
                title: "Add".into(),
                action: "add".into(),
                is_main: true,
                ..Button::default()
            }],
        });
        parts.push(text(
            "Agents that are started from now on have what is on.",
            Color::Dim,
        ));
        Content(parts)
    }
}

fn read(name: &str, command: &str, environment: &str) -> Result<(String, Server), String> {
    let (name, command) = (name.trim(), command.trim());
    let is_fit = |c: char| c.is_ascii_alphanumeric() || c == '-' || c == '_';
    if name.is_empty() || !name.chars().all(is_fit) {
        return Err("A name is of letters, digits, - and _.".into());
    }
    let is_address = command.starts_with("https://") || command.starts_with("http://");
    let mut words = if is_address { Vec::new() } else { words(command)? };
    if command.is_empty() {
        return Err("Say the command that starts it, or its address.".into());
    }
    let mut env = BTreeMap::new();
    for line in environment.lines().filter(|line| !line.trim().is_empty()) {
        let (name, value) = line
            .split_once('=')
            .ok_or("Each line of the environment is NAME=value.")?;
        env.insert(name.trim().to_owned(), value.trim().to_owned());
    }
    let server = Server {
        command: if is_address {
            String::new()
        } else {
            words.remove(0)
        },
        args: words,
        env,
        url: if is_address { command.into() } else { String::new() },
    };
    Ok((name.into(), server))
}

/// A command's words. What is in quotes is one, and a `\` is only itself, as in Windows' paths.
fn words(command: &str) -> Result<Vec<String>, String> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut quote = None;
    for c in command.chars() {
        match quote {
            Some(end) if c == end => quote = None,
            Some(_) => word.get_or_insert_default().push(c),
            None if c == '"' || c == '\'' => {
                quote = Some(c);
                word.get_or_insert_default();
            }
            None if c.is_whitespace() => words.extend(word.take()),
            None => word.get_or_insert_default().push(c),
        }
    }
    words.extend(word);
    match quote {
        Some(_) => Err("A quote in the command has no end.".into()),
        None => Ok(words),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_server_is_read_from_what_is_written() {
        let (name, server) = read(" files ", r#"npx -y "C:\a b\x" ''"#, "KEY=a=b\n\n").unwrap();
        assert_eq!((name.as_str(), server.command.as_str()), ("files", "npx"));
        assert_eq!(server.args, ["-y", r"C:\a b\x", ""]);
        assert_eq!(server.env["KEY"], "a=b");
        let (_, server) = read("web", "https://x.example/mcp", "").unwrap();
        assert_eq!(
            (server.command.as_str(), server.url.as_str()),
            ("", "https://x.example/mcp")
        );
        for (name, command, environment) in [
            ("a b", "x", ""),
            ("a", "", ""),
            ("a", "'x", ""),
            ("a", "x", "KEY"),
        ] {
            assert!(
                read(name, command, environment).is_err(),
                "{name} {command} {environment}"
            );
        }
    }
}
