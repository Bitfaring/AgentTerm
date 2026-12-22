//! `agenttermd`: the AgentTerm host, and the few commands to look after it from a terminal.

use std::{
    env, fs,
    io::{self, ErrorKind},
    path::PathBuf,
    process::ExitCode,
    sync::mpsc::Receiver,
    time::{Duration, Instant},
};

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_host::{Config, Host, Network, Plugin, Shell};
use agentterm_plugin_agents::Agents;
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
fn plugins() -> Vec<Box<dyn Plugin>> {
    vec![Box::new(Agents::default())]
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
        folder: folder()?,
        port: port()?,
        name: computer_name(),
        release: env!("CARGO_PKG_VERSION").into(),
        home: home()?,
        shell: Shell::of_the_user(),
    };
    let port = config.port;
    let host = Host::start(config, plugins(), networks()).map_err(|error| match error.kind() {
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
    let url = host.ask(None, |message| match message {
        HostMessage::Other { name, body } if name == "networks" => reachable_at(body),
        _ => None,
    })??;
    let code = host.ask(Some(ClientMessage::CreatePairingCode), |message| match message {
        HostMessage::Core(ServerMessage::PairingCode { code, .. }) => Some(code.clone()),
        _ => None,
    })?;
    let link = PairingLink {
        url,
        code,
        name: computer_name(),
    }
    .to_url(CHANNEL);
    let code = QrCode::encode_text(&link, QrCodeEcc::Low).map_err(io::Error::other)?;
    println!("{}\n{link}\n\nGood once, for five minutes.", drawn(&code));
    Ok(())
}

/// `None` while no network has said anything yet.
fn reachable_at(networks: &serde_json::Value) -> Option<io::Result<String>> {
    let said: Vec<_> = networks["networks"].as_object()?.iter().collect();
    if let Some(url) = said.iter().find_map(|(_, reach)| reach["ready"]["url"].as_str()) {
        return Some(Ok(url.to_owned()));
    }
    let reasons: Vec<&str> = said
        .iter()
        .filter_map(|(_, reach)| reach["unavailable"]["reason"].as_str())
        .collect();
    (!reasons.is_empty()).then(|| Err(io::Error::other(reasons.join(" "))))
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
        let token = fs::read_to_string(folder()?.join("token")).map_err(not_running)?;
        let identity = Identity {
            name: "agenttermd".into(),
            kind: if cfg!(windows) {
                DeviceKind::Windows
            } else {
                DeviceKind::Other
            },
            features: Features::new([TERMINAL]),
        };
        let url = format!("ws://127.0.0.1:{}", port()?);
        let (connection, events) =
            Connection::open(&url, Credential::Token(token.trim().into()), identity).map_err(not_running)?;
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

fn folder() -> io::Result<PathBuf> {
    if let Some(folder) = env::var_os("AGENTTERM_STATE_DIR") {
        return Ok(folder.into());
    }
    let base = if cfg!(windows) {
        env::var_os("LOCALAPPDATA").map(PathBuf::from)
    } else {
        data_folder()
    };
    let base =
        base.ok_or_else(|| io::Error::new(ErrorKind::NotFound, "this account has no folder for data"))?;
    Ok(base.join(CHANNEL.app_name()))
}

fn data_folder() -> Option<PathBuf> {
    if cfg!(target_os = "macos") {
        return Some(home().ok()?.join("Library/Application Support"));
    }
    env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| Some(home().ok()?.join(".local/share")))
}

fn port() -> io::Result<u16> {
    match env::var("AGENTTERM_PORT") {
        Ok(port) => port
            .parse()
            .map_err(|_| io::Error::new(ErrorKind::InvalidInput, "AGENTTERM_PORT is not a port")),
        Err(_) => Ok(CHANNEL.default_port()),
    }
}

fn home() -> io::Result<PathBuf> {
    let variable = if cfg!(windows) { "USERPROFILE" } else { "HOME" };
    env::var_os(variable)
        .map(PathBuf::from)
        .ok_or_else(|| io::Error::new(ErrorKind::NotFound, format!("{variable} is not set")))
}

fn computer_name() -> String {
    let named = env::var(if cfg!(windows) { "COMPUTERNAME" } else { "HOSTNAME" }).ok();
    let kernel = || {
        fs::read_to_string("/proc/sys/kernel/hostname")
            .ok()
            .map(|name| name.trim().to_owned())
    };
    named
        .or_else(kernel)
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "This computer".into())
}
