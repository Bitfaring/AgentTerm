//! The Antigravity CLI reads hooks only from the user's own configuration and the project's, which
//! AgentTerm does not write in. So it is started, and says nothing of what it does.

use agentterm_agent_kit::{Agent, AgentPlugin, Start};
use agentterm_plugin::ui::Color;

pub struct Antigravity;

agentterm_plugin::export!(AgentPlugin<Antigravity>);

impl Agent for Antigravity {
    const COMMAND: &'static str = "agy";
    const NAME: &'static str = "Antigravity";
    const COLOR: Color = Color::Blue;

    fn arguments(_start: &Start) -> Result<Vec<String>, String> {
        Ok(Vec::new())
    }
}
