//! Counts, and keeps the count. docs/PLUGINS.md goes through it.

use agentterm_plugin::{
    Event, Host, Plugin, Prepare, Prepared,
    ui::{Button, Content, Look, Part},
};

struct Example {
    host: Host,
    count: u32,
    /// Those who look at the view.
    panes: Vec<u64>,
}

impl Example {
    fn show(&self) {
        let text = Part::Text {
            text: format!("Pressed {} times.", self.count),
            color: None,
        };
        let button = |title: &str, action: &str, is_main| Button {
            title: title.into(),
            action: action.into(),
            is_main,
            ..Button::default()
        };
        let buttons = vec![button("Press", "press", true), button("Break", "break", false)];
        let content = Content(vec![text, Part::Buttons { buttons }]);
        for pane in &self.panes {
            self.host.show(*pane, content.clone());
        }
    }
}

impl Plugin for Example {
    fn start(host: Host) -> Self {
        let count = host.kept("count").and_then(|kept| kept.parse().ok());
        Self {
            host,
            count: count.unwrap_or(0),
            panes: Vec::new(),
        }
    }

    fn on_event(&mut self, event: Event) {
        match event {
            Event::Shown(shown) => {
                self.panes.push(shown.pane);
                self.show();
            }
            Event::Hidden { pane } => self.panes.retain(|known| *known != pane),
            Event::Action(action) if action.action == "press" => {
                self.count += 1;
                if let Err(reason) = self.host.keep("count", Some(&self.count.to_string())) {
                    self.host.log(&reason);
                }
                self.show();
            }
            // What a plugin does wrong ends the plugin, and nothing else.
            Event::Action(action) if action.action == "break" => panic!("the example was broken on purpose"),
            _ => {}
        }
    }

    /// `example` is no program: a session that runs it says the count.
    fn prepare(&mut self, _prepare: Prepare) -> Option<Prepared> {
        Some(Prepared {
            command: Some(format!("echo counted {}", self.count)),
            look: Look {
                icon: "star".into(),
                ..Look::default()
            },
            ..Prepared::default()
        })
    }
}

agentterm_plugin::export!(Example);
