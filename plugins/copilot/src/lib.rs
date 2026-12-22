//! Copilot CLI is given a plugin of its own kind for the session, which has it run the hook. Its
//! hook for permissions is asked before its rules are, so that it says nothing of whether the user
//! is asked. That is told by its notifications, which take no answer: it is given in the session.

use agentterm_agent_kit::{Agent, AgentPlugin, Event, Start, State, Wants};
use agentterm_plugin::{HookCommand, ui::Color};
use serde_json::{Map, Value, json};

pub struct Copilot;

agentterm_plugin::export!(AgentPlugin<Copilot>);

/// Seconds.
const LONGEST_TELLING: u32 = 5;

impl Agent for Copilot {
    const COMMAND: &'static str = "copilot";
    const NAME: &'static str = "Copilot CLI";
    const COLOR: Color = Color::Purple;

    fn arguments(start: &Start) -> Result<Vec<String>, String> {
        let keep = |name: &str, value: Value| start.host.keep(name, Some(&value.to_string()));
        let about = json!({
            "name": "agentterm",
            "description": "Tells AgentTerm what Copilot is doing",
            "version": "0.1.0",
            "hooks": "hooks.json",
        });
        keep("hooks.json", hooks(&start.host.hook_command()?))?;
        let file = keep("plugin.json", about)?;
        let folder = file.trim_end_matches("/plugin.json");
        let mut words = vec![format!("--plugin-dir={folder}")];
        if !start.extras.servers.is_empty() {
            let servers: Map<String, Value> = start
                .extras
                .servers
                .iter()
                .map(|(name, server)| {
                    let mut server = json!(server);
                    server["type"] = json!(if server["url"].is_null() { "local" } else { "http" });
                    server["tools"] = json!(["*"]);
                    (name.clone(), server)
                })
                .collect();
            let file = keep("servers.json", json!({ "mcpServers": servers }))?;
            words.push(format!("--additional-mcp-config=@{file}"));
        }
        Ok(words)
    }

    /// It looks for `AGENTS.md` in each of these folders.
    fn environment(start: &Start) -> Result<Vec<(String, String)>, String> {
        const FILE: &str = "AGENTS.md";
        let text = Some(start.extras.instructions.as_str()).filter(|text| !text.is_empty());
        let file = start.host.keep(FILE, text)?;
        let folder = file.trim_end_matches(FILE).trim_end_matches('/');
        let variable = ("COPILOT_CUSTOM_INSTRUCTIONS_DIRS".into(), folder.into());
        Ok(text.map(|_| variable).into_iter().collect())
    }

    fn read(now: f64, input: &Value) -> Option<Event> {
        Some(match input["hook_event_name"].as_str()? {
            "UserPromptSubmit" => Event::Works { after: None },
            // It asks one thing at a time, and does not say which of its notices this is about.
            "PostToolUse" | "PostToolUseFailure" => Event::Works { after: None },
            "Stop" => Event::Is(State::done(now, None)),
            "SessionEnd" => Event::Ends,
            "Notification" => {
                let text = input["message"].as_str().unwrap_or_default();
                match input["notification_type"].as_str()? {
                    "permission_prompt" | "elicitation_dialog" => Event::Asks {
                        state: State::waiting(now, Wants::Look, text, Vec::new()),
                        subject: text.into(),
                    },
                    _ => return None,
                }
            }
            _ => return None,
        })
    }
}

fn hooks(command: &HookCommand) -> Value {
    let hook = |event: &str| {
        let hook = json!({
            "type": "command",
            "exec": command.program,
            "args": command.args,
            "timeoutSec": LONGEST_TELLING,
        });
        (event.to_owned(), json!([hook]))
    };
    let events = [
        "UserPromptSubmit",
        "PostToolUse",
        "PostToolUseFailure",
        "Notification",
        "Stop",
        "SessionEnd",
    ];
    json!({ "version": 1, "hooks": events.map(hook).into_iter().collect::<Map<_, _>>() })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_what_waits_for_the_user_is_a_question() {
        let told = |kind: &str| {
            Copilot::read(
                1.0,
                &json!({ "hook_event_name": "Notification", "notification_type": kind, "message": "Run ls?" }),
            )
        };
        assert!(matches!(told("permission_prompt"), Some(Event::Asks { .. })));
        assert_eq!(told("shell_completed"), None);
    }
}
