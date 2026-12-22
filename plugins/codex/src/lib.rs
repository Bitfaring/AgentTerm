//! Codex has hooks as well, but they are read only from the user's own configuration, and are run
//! before its question is shown: one that waited for an answer from afar would keep the user at the
//! terminal waiting too. So it is asked to have the terminal tell the user, for this session only,
//! and what it asks is answered in the session.

use agentterm_agent_kit::{Agent, AgentPlugin, Event, Server, Start, State, Wants};
use agentterm_plugin::ui::Color;
use serde_json::{Value, json};

pub struct Codex;

agentterm_plugin::export!(AgentPlugin<Codex>);

/// How the notice of a request for leave starts.
const ASKS: [&str; 3] = ["Approval requested", "Codex wants to edit", "Plan mode prompt"];
const QUESTION: &str = "Question requested";

impl Agent for Codex {
    const COMMAND: &'static str = "codex";
    const NAME: &'static str = "Codex";
    const COLOR: Color = Color::Green;

    fn arguments(start: &Start) -> Result<Vec<String>, String> {
        let mut settings = vec![
            "tui.notifications=true".to_owned(),
            "tui.notification_method=\"osc9\"".into(),
            "tui.notification_condition=\"always\"".into(),
        ];
        if !start.extras.instructions.is_empty() {
            settings.push(format!(
                "developer_instructions={}",
                toml(&json!(start.extras.instructions))
            ));
        }
        for (name, server) in &start.extras.servers {
            settings.push(format!("mcp_servers.{name}={}", toml(&described(server))));
        }
        Ok(settings
            .into_iter()
            .flat_map(|setting| ["-c".into(), setting])
            .collect())
    }

    fn rang(now: f64, text: &str) -> Option<Event> {
        let is_question = ASKS
            .iter()
            .chain([&QUESTION])
            .any(|start| text.starts_with(start));
        Some(if is_question {
            Event::Asks {
                state: State::waiting(now, Wants::Look, text, Vec::new()),
                subject: text.into(),
            }
        } else {
            Event::Is(State::done(now, Some(text)))
        })
    }
}

fn described(server: &Server) -> Value {
    if server.url.is_empty() {
        json!({ "command": server.command, "args": server.args, "env": server.env })
    } else {
        json!({ "url": server.url })
    }
}

/// A value as TOML has it. What a shell may take for its own is written by its number: on Windows a
/// command goes through two of them, one of which ends it at a new line.
fn toml(value: &Value) -> String {
    match value {
        Value::Object(fields) => {
            let fields: Vec<_> = fields
                .iter()
                .map(|(name, value)| format!("{} = {}", toml(&json!(name)), toml(value)))
                .collect();
            format!("{{ {} }}", fields.join(", "))
        }
        Value::Array(items) => {
            let items: Vec<_> = items.iter().map(toml).collect();
            format!("[{}]", items.join(", "))
        }
        Value::String(text) => {
            let written = |c: char| {
                if c.is_ascii_alphanumeric() || " -_./:".contains(c) {
                    c.to_string()
                } else {
                    format!("\\U{:08x}", u32::from(c))
                }
            };
            format!("\"{}\"", text.chars().map(written).collect::<String>())
        }
        other => other.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_server_is_said_in_toml() {
        let server = Server {
            command: "C:/a b".into(),
            args: vec!["-y".into(), "a&\n\"".into()],
            ..Server::default()
        };
        assert_eq!(
            toml(&described(&server)),
            r#"{ "args" = ["-y", "a\U00000026\U0000000a\U00000022"], "command" = "C:/a b", "env" = {  } }"#
        );
    }

    #[test]
    fn what_it_asks_is_told_from_what_it_says_last() {
        let asked = Codex::rang(1.0, "Approval requested: rm -r build");
        assert!(matches!(asked, Some(Event::Asks { .. })));
        assert!(matches!(
            Codex::rang(1.0, "The tests pass."),
            Some(Event::Is(State::Done { .. }))
        ));
    }
}
