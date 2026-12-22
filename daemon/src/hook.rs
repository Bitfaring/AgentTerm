//! What an agent runs to say what it does. It tells the host, and when the agent asks something it
//! waits for the user's answer from any device and hands it over.

use std::{
    env, fs,
    io::{self, Read},
    path::Path,
    time::Duration,
};

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_plugin_agents::{ANSWER, EVENT, Event as Happened, Said, claude, state::Reply};
use agentterm_protocol::{ClientMessage, DeviceKind, Features, HostMessage};
use serde_json::{Value, json};

/// An agent goes on without us after this.
const PATIENCE: Duration = Duration::from_secs(2);

/// Without a host, or in a terminal that is not one of its sessions, there is nobody to tell.
pub fn run(agent: &str, port: &str, folder: &str) {
    let session = env::var("AGENTTERM_SESSION").ok().and_then(|id| id.parse().ok());
    let (Some(session), "claude") = (session, agent) else {
        return;
    };
    let mut input = Vec::new();
    if io::stdin().read_to_end(&mut input).is_err() {
        return;
    }
    let Ok(input) = serde_json::from_slice::<Value>(&input) else {
        return;
    };
    let Some(event) = claude::read(&input) else { return };
    if let Some(reply) = tell(port, folder, Said { session, event })
        && let Some(answer) = claude::answer(&input, &reply)
    {
        println!("{answer}");
    }
}

fn tell(port: &str, folder: &str, said: Said) -> Option<Reply> {
    let waits = matches!(said.event, Happened::Asks { .. });
    let token = fs::read_to_string(Path::new(folder).join("token")).ok()?;
    let identity = Identity {
        name: "agent".into(),
        kind: DeviceKind::Other,
        features: Features::new([""; 0]),
    };
    let credential = Credential::Token(token.trim().to_owned());
    let (mut connection, events) =
        Connection::open(&format!("ws://127.0.0.1:{port}"), credential, identity).ok()?;
    connection.send(&ClientMessage::Other {
        name: EVENT.into(),
        body: json!(said),
    });
    let mut is_heard = false;
    loop {
        let event = if is_heard {
            events.recv().ok()?
        } else {
            events.recv_timeout(PATIENCE).ok()?
        };
        match event {
            Event::Message(HostMessage::Other { name, .. }) if name == EVENT => {
                if !waits {
                    return None;
                }
                is_heard = true;
            }
            Event::Message(HostMessage::Other { name, mut body }) if name == ANSWER => {
                return serde_json::from_value(body["reply"].take()).ok();
            }
            Event::Closed => return None,
            _ => {}
        }
    }
}
