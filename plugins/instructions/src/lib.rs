//! A text every agent is told when it starts, whatever its folder.

use agentterm_agent_kit::INSTRUCTIONS;
use agentterm_plugin::{
    Event, Host, Plugin,
    ui::{Button, Color, Content, Input, Part},
};
use serde_json::json;

const KEPT: &str = "instructions.md";

pub struct Instructions {
    host: Host,
    text: String,
    panes: Vec<u64>,
    /// How often it was saved.
    revision: u32,
    said: Option<(String, Color)>,
}

agentterm_plugin::export!(Instructions);

impl Plugin for Instructions {
    fn start(host: Host) -> Self {
        let text = host.kept(KEPT).unwrap_or_default();
        host.say(INSTRUCTIONS, Some(json!(text)));
        Self {
            host,
            text,
            panes: Vec::new(),
            revision: 0,
            said: None,
        }
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Shown(shown) => {
                self.said = None;
                self.panes.push(shown.pane);
            }
            Event::Hidden { pane } => return self.panes.retain(|known| *known != pane),
            Event::Action(action) => {
                self.text = action.input("text").to_owned();
                self.revision += 1;
                self.host.say(INSTRUCTIONS, Some(json!(self.text)));
                self.said = Some(match self.host.keep(KEPT, Some(&self.text)) {
                    Ok(_) => ("Saved.".into(), Color::Green),
                    Err(reason) => (reason, Color::Orange),
                });
            }
            _ => return,
        }
        for pane in &self.panes {
            self.host.show(*pane, self.content());
        }
    }
}

impl Instructions {
    fn content(&self) -> Content {
        let text = |text: &str, color| Part::Text {
            text: text.into(),
            color: Some(color),
        };
        let mut parts = vec![
            text(
                "Every agent is told this when it starts here, in every folder.",
                Color::Dim,
            ),
            Part::Input(Input {
                id: "text".into(),
                value: self.text.clone(),
                revision: self.revision,
                hint: String::new(),
                lines: 14,
            }),
            Part::Buttons {
                buttons: vec![Button {
                    title: "Save".into(),
                    action: "save".into(),
                    is_main: true,
                    ..Button::default()
                }],
            },
        ];
        parts.extend(self.said.as_ref().map(|(said, color)| text(said, *color)));
        Content(parts)
    }
}
