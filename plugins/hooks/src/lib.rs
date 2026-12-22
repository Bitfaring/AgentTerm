//! Commands of the user's that run when an agent asks something or is done.

use std::collections::BTreeMap;

use agentterm_agent_kit::Happened;
use agentterm_plugin::{
    Event, Host, Plugin, Run,
    ui::{Button, Color, Content, Input, Part},
};
use serde_json::json;

const KEPT: &str = "commands.json";
/// Seconds. What happened before was told while this did not run.
const NEWS: f64 = 10.0;
/// What [`Happened::what`] can be, and how the user is asked for its command.
const MOMENTS: [(&str, &str); 2] = [
    ("asks", "When an agent asks you something:"),
    ("done", "When an agent is done:"),
];

pub struct Hooks {
    host: Host,
    commands: BTreeMap<String, String>,
    panes: Vec<u64>,
    revision: u32,
    said: Option<(String, Color)>,
}

agentterm_plugin::export!(Hooks);

impl Plugin for Hooks {
    fn start(host: Host) -> Self {
        let kept = host.kept(KEPT);
        Self {
            host,
            commands: kept
                .and_then(|kept| serde_json::from_str(&kept).ok())
                .unwrap_or_default(),
            panes: Vec::new(),
            revision: 0,
            said: None,
        }
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Heard {
                value: Some(value), ..
            } => {
                let Ok(happened) = serde_json::from_value::<Happened>(value) else {
                    return;
                };
                if self.host.now() - happened.since > NEWS {
                    return;
                }
                let command = self.commands.get(&happened.what).map(|command| command.trim());
                let Some(command) = command.filter(|command| !command.is_empty()) else {
                    return;
                };
                self.said = self
                    .run(command, &happened)
                    .err()
                    .map(|reason| (reason, Color::Orange));
            }
            Event::Shown(shown) => self.panes.push(shown.pane),
            Event::Hidden { pane } => return self.panes.retain(|known| *known != pane),
            Event::Action(action) => {
                self.revision += 1;
                for (moment, _) in MOMENTS {
                    self.commands.insert(moment.into(), action.input(moment).into());
                }
                self.said = Some(
                    match self.host.keep(KEPT, Some(&json!(self.commands).to_string())) {
                        Ok(_) => ("Saved.".into(), Color::Green),
                        Err(reason) => (reason, Color::Orange),
                    },
                );
            }
            _ => return,
        }
        for pane in &self.panes {
            self.host.show(*pane, self.content());
        }
    }
}

impl Hooks {
    fn run(&self, command: &str, happened: &Happened) -> Result<(), String> {
        let (program, before) = match self.host.find("powershell") {
            Some(_) => ("powershell", ["-NoProfile", "-Command"].as_slice()),
            None => ("sh", ["-c"].as_slice()),
        };
        let mut args: Vec<String> = before.iter().map(|arg| (*arg).to_owned()).collect();
        args.push(command.into());
        // What the agent said is given beside the command, never in it, where it would be run.
        let output = self.host.run(Run {
            program: program.into(),
            args,
            folder: Some(happened.folder.clone()),
            env: vec![
                ("AGENTTERM_AGENT".into(), happened.agent.clone()),
                ("AGENTTERM_EVENT".into(), happened.what.clone()),
                ("AGENTTERM_TEXT".into(), happened.text.clone()),
                ("AGENTTERM_FOLDER".into(), happened.folder.clone()),
            ],
            ..Run::default()
        })?;
        if output.is_ok() {
            return Ok(());
        }
        let said = output.stderr.trim();
        Err(if said.is_empty() {
            "The command failed, and did not say why.".into()
        } else {
            said.to_owned()
        })
    }

    fn content(&self) -> Content {
        let text = |text: &str, color| Part::Text {
            text: text.into(),
            color: Some(color),
        };
        let mut parts = Vec::new();
        for (moment, title) in MOMENTS {
            parts.push(text(title, Color::Dim));
            parts.push(Part::Input(Input {
                id: moment.into(),
                value: self.commands.get(moment).cloned().unwrap_or_default(),
                revision: self.revision,
                hint: "Command".into(),
                lines: 1,
            }));
        }
        parts.push(Part::Buttons {
            buttons: vec![Button {
                title: "Save".into(),
                action: "save".into(),
                is_main: true,
                ..Button::default()
            }],
        });
        parts.extend(self.said.as_ref().map(|(said, color)| text(said, *color)));
        let about = "The command runs in the agent's folder, and finds AGENTTERM_AGENT, AGENTTERM_EVENT, \
            AGENTTERM_TEXT and AGENTTERM_FOLDER in its environment.";
        parts.push(text(about, Color::Dim));
        Content(parts)
    }
}
