//! What another program runs to tell a plugin something. All it was given to read goes to the
//! plugin, and what the plugin answers is written out.

use std::{
    env, fs,
    io::{self, Read},
    path::Path,
    time::Duration,
};

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_protocol::{
    ClientMessage, DeviceKind, Features, HostMessage,
    ui::{FromClient, FromHost, PLUGINS},
};

/// The program goes on without us after this. A plugin that has heard it may take its time: it may
/// be asking the user.
const PATIENCE: Duration = Duration::from_secs(2);

/// Without a host there is nobody to tell.
pub fn run(port: &str, folder: &str, plugin: &str, args: &[String]) {
    let mut input = Vec::new();
    if io::stdin().read_to_end(&mut input).is_err() {
        return;
    }
    let hook = FromClient::PluginHook {
        plugin: plugin.into(),
        session: env::var("AGENTTERM_SESSION").ok().and_then(|id| id.parse().ok()),
        args: args.to_vec(),
        input: String::from_utf8_lossy(&input).into_owned(),
    };
    if let Some(output) = tell(port, folder, hook) {
        println!("{output}");
    }
}

fn tell(port: &str, folder: &str, hook: FromClient) -> Option<String> {
    let token = fs::read_to_string(Path::new(folder).join("token")).ok()?;
    let identity = Identity {
        name: "hook".into(),
        kind: DeviceKind::Other,
        features: Features::new([PLUGINS]),
    };
    let credential = Credential::Token(token.trim().to_owned());
    let (mut connection, events) =
        Connection::open(&format!("ws://127.0.0.1:{port}"), credential, identity).ok()?;
    let (name, body) = hook.into_named();
    connection.send(&ClientMessage::Other { name, body });
    let mut is_heard = false;
    loop {
        let event = if is_heard {
            events.recv().ok()?
        } else {
            events.recv_timeout(PATIENCE).ok()?
        };
        match event {
            Event::Message(HostMessage::Other { name, body }) => match FromHost::read(&name, body) {
                Some(FromHost::HookHeard {}) => is_heard = true,
                Some(FromHost::HookAnswer { output }) => return output,
                _ => {}
            },
            Event::Closed => return None,
            _ => {}
        }
    }
}
