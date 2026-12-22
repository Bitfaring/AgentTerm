//! `agenttermd`: the AgentTerm host, and the few commands to look after it from a terminal.

mod hook;

use std::{
    env,
    io::{self, ErrorKind},
    process::ExitCode,
    sync::mpsc::Receiver,
    time::{Duration, Instant},
};

use agentterm_client::{Connection, Credential, Event, Identity, address_for_others, local};
use agentterm_host::{Config, Host, Network, Plugin, Shell};
use agentterm_plugin_agents::{Agents, Hooks};
use agentterm_protocol::{
    Channel, ClientMessage, DeviceInfo, DeviceKind, Features, HostMessage, PairingLink, ServerMessage,
    TERMINAL,
};
use agentterm_tailscale::Tailscale;
use qrcodegen::{QrCode, QrCodeEcc};

const CHANNEL: Channel = if cfg!(feature = "release-channel") {
    Channel::Release
} else {
    Channel::Dev
};
const PATIENCE: Duration = Duration::from_secs(10);
const USAGE: &str = "\
Usage: agenttermd [command]

  run            Run the host (this is what no command does)
  pair           Show a code that pairs a phone or another computer
  devices        List the paired devices
  remove <id>    Remove a paired device";

/// What this build is made of. Another agent, plugin or network is one more line.
fn plugins(config: &Config) -> Vec<Box<dyn Plugin>> {
    let hooks = env::current_exe().map(|program| Hooks {
        program,
        port: config.port,
        folder: config.folder.clone(),
    });
    let agents = hooks
        .and_then(|hooks| Agents::default().with_hooks(&hooks))
        .unwrap_or_else(|error| {
            eprintln!("agenttermd: what agents are doing will not be known: {error}");
            Agents::default()
        });
    vec![Box::new(agents)]
}

fn networks() -> Vec<Box<dyn Network>> {
    vec![Box::new(Tailscale)]
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let result = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] | ["run"] => run(),
        ["pair"] => pair(),
        ["devices"] => devices(),
        ["remove", id] => remove(id),
        // For the agents, which run it themselves. It must never stop one, whatever happens to it.
        ["hook", agent, port, folder] => {
            hook::run(agent, port, folder);
            Ok(())
        }
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("agenttermd: {error}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> io::Result<()> {
    let config = Config {
        folder: local::folder(CHANNEL)?,
        port: local::port(CHANNEL)?,
        name: local::computer_name(),
        release: env!("CARGO_PKG_VERSION").into(),
        home: local::home()?,
        shell: Shell::of_the_user(),
    };
    let port = config.port;
    let plugins = plugins(&config);
    let host = Host::start(config, plugins, networks()).map_err(|error| match error.kind() {
        ErrorKind::AddrInUse => io::Error::new(
            error.kind(),
            format!("port {port} is taken: is it running already?"),
        ),
        _ => error,
    })?;
    eprintln!("agenttermd: running on port {}", host.port());
    host.wait();
    Ok(())
}

fn pair() -> io::Result<()> {
    let mut host = Local::connect()?;
    let url = host
        .ask(None, |message| match message {
            HostMessage::Other { name, body } if name == "networks" => address_for_others(body),
            _ => None,
        })?
        .map_err(io::Error::other)?;
    let code = host.ask(Some(ClientMessage::CreatePairingCode), |message| match message {
        HostMessage::Core(ServerMessage::PairingCode { code, .. }) => Some(code.clone()),
        _ => None,
    })?;
    let link = PairingLink {
        url,
        code,
        name: local::computer_name(),
    }
    .to_url(CHANNEL);
    let code = QrCode::encode_text(&link, QrCodeEcc::Low).map_err(io::Error::other)?;
    println!("{}\n{link}\n\nGood once, for five minutes.", drawn(&code));
    Ok(())
}

/// Two rows of the code in one line of text. The light parts are drawn, for terminals are dark.
fn drawn(code: &QrCode) -> String {
    const QUIET: i32 = 2;
    let is_light = |x: i32, y: i32| !code.get_module(x, y);
    let edge = code.size() + QUIET;
    let line = |y: i32| -> String {
        let cell = |x: i32| match (is_light(x, y), y + 1 < edge && is_light(x, y + 1)) {
            (true, true) => '█',
            (true, false) => '▀',
            (false, true) => '▄',
            (false, false) => ' ',
        };
        (-QUIET..edge).map(cell).chain(['\n']).collect()
    };
    (-QUIET..edge).step_by(2).map(line).collect()
}

fn devices() -> io::Result<()> {
    let found = Local::connect()?.devices(ClientMessage::ListDevices)?;
    if found.is_empty() {
        println!("No device is paired.");
    }
    for device in found {
        let state = if device.is_connected {
            "connected"
        } else {
            "not connected"
        };
        println!("{}  {} ({state})", device.id, device.name);
    }
    Ok(())
}

fn remove(id: &str) -> io::Result<()> {
    let mut host = Local::connect()?;
    if !host
        .devices(ClientMessage::ListDevices)?
        .iter()
        .any(|device| device.id == id)
    {
        return Err(io::Error::new(
            ErrorKind::NotFound,
            "no paired device has that id",
        ));
    }
    host.devices(ClientMessage::RevokeDevice { id: id.into() })?;
    println!("Removed.");
    Ok(())
}

/// This computer's own host, as its owner.
struct Local {
    connection: Connection,
    events: Receiver<Event>,
}

impl Local {
    fn connect() -> io::Result<Self> {
        let not_running = |_| {
            io::Error::new(
                ErrorKind::NotConnected,
                "it is not running: start it with `agenttermd run`",
            )
        };
        let (url, token) = local::access(CHANNEL).map_err(not_running)?;
        let identity = Identity {
            name: "agenttermd".into(),
            kind: if cfg!(windows) {
                DeviceKind::Windows
            } else {
                DeviceKind::Other
            },
            features: Features::new([TERMINAL]),
        };
        let (connection, events) =
            Connection::open(&url, Credential::Token(token), identity).map_err(not_running)?;
        let mut local = Self { connection, events };
        // What the host says by itself comes first, the devices last of the core's.
        local.ask(None, |message| {
            matches!(message, HostMessage::Core(ServerMessage::Devices { .. })).then_some(())
        })?;
        Ok(local)
    }

    fn devices(&mut self, message: ClientMessage) -> io::Result<Vec<DeviceInfo>> {
        self.ask(Some(message), |message| match message {
            HostMessage::Core(ServerMessage::Devices { devices }) => Some(devices.clone()),
            _ => None,
        })
    }

    fn ask<T>(
        &mut self,
        message: Option<ClientMessage>,
        answer: impl Fn(&HostMessage) -> Option<T>,
    ) -> io::Result<T> {
        if let Some(message) = message {
            self.connection.send(&message);
        }
        let deadline = Instant::now() + PATIENCE;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            match self.events.recv_timeout(left) {
                Ok(Event::Message(HostMessage::Core(ServerMessage::Error { text, .. }))) => {
                    return Err(io::Error::other(text));
                }
                Ok(Event::Message(message)) => {
                    if let Some(answer) = answer(&message) {
                        return Ok(answer);
                    }
                }
                Ok(Event::Output { .. }) => {}
                Ok(Event::Closed) | Err(_) => {
                    return Err(io::Error::new(ErrorKind::TimedOut, "the host did not answer"));
                }
            }
        }
    }
}
