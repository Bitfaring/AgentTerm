//! `agenttermd`: the AgentTerm host, and the few commands to look after it from a terminal.

mod hook;

use std::{
    env,
    io::{self, ErrorKind, Write},
    process::ExitCode,
    sync::mpsc::Receiver,
    time::{Duration, Instant},
};

use agentterm_client::{Connection, Credential, Event, Identity, address_for_others, local};
use agentterm_host::{Config, Host, Included, Shell, to_wire};
use agentterm_plugin::HookCommand;
use agentterm_protocol::{
    Channel, ClientMessage, DeviceInfo, DeviceKind, Features, HostMessage, PairingLink, ServerMessage,
    TERMINAL,
    ui::{FromClient, FromHost, PLUGINS as PLUGINS_FEATURE, PluginInfo},
};
use qrcodegen::{QrCode, QrCodeEcc};

const CHANNEL: Channel = if cfg!(feature = "release-channel") {
    Channel::Release
} else {
    Channel::Dev
};
/// The message that says how devices reach the computer.
const NETWORKS: &str = "networks";
const PATIENCE: Duration = Duration::from_secs(10);
const USAGE: &str = "\
Usage: agenttermd [command]

  run            Run the host (this is what no command does)
  pair           Show a code that pairs a phone or another computer
  devices        List the paired devices
  remove <id>    Remove a paired device

  plugins                List the plugins
  plugins market         List those that can be installed
  plugins add <what>     Install one, from a file or by its id from the market
  plugins remove <id>    Remove one
  plugins on|off <id>    Let one run, or stop it";

/// Every plugin this build comes with, as a file that could as well be installed. `build.rs` makes
/// them.
const PLUGINS: &[&[u8]] = include!(concat!(env!("OUT_DIR"), "/plugins.rs"));

/// The list of plugins that can be installed. `plugins.json` in the host's folder names another.
const MARKET: &str = "https://bitfaring.github.io/AgentTerm/market/plugins.json";

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let result = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] | ["run"] => run(),
        ["pair"] => pair(),
        ["devices"] => devices(),
        ["remove", id] => remove(id),
        ["plugins"] => list_plugins(),
        ["plugins", "market"] => market(),
        ["plugins", "add", what] => add_plugin(what),
        ["plugins", "remove", id] => change_plugin(id, FromClient::PluginRemove { id: id.into() }),
        ["plugins", how @ ("on" | "off"), id] => {
            let is_on = how == "on";
            change_plugin(id, FromClient::PluginSwitch { id: id.into(), is_on })
        }
        // For other programs, such as agents, which run it themselves. It must never stop one,
        // whatever happens to it.
        ["hook", port, folder, plugin, ..] => {
            hook::run(port, folder, plugin, &args[4..]);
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
    let (folder, port) = (local::folder(CHANNEL)?, local::port(CHANNEL)?);
    let hook = HookCommand {
        program: to_wire(&env::current_exe()?),
        args: vec!["hook".into(), port.to_string(), to_wire(&folder)],
    };
    let shells = Shell::of_the_user(&folder);
    let config = Config {
        folder,
        port,
        name: local::computer_name(),
        release: env!("CARGO_PKG_VERSION").into(),
        home: local::home()?,
        shells,
        plugins: PLUGINS.iter().map(|file| Included::File(file)).collect(),
        market: Some(MARKET.into()),
        hook: Some(hook),
    };
    let host = Host::start(config).map_err(|error| match error.kind() {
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
    // A network that is not ready yet is said once it is.
    let url = match host.address.take() {
        Some(url) => url,
        None => host.ask(None, |message| match message {
            HostMessage::Other { name, body } if name == NETWORKS => address_for_others(body),
            _ => None,
        })?,
    }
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

// Plugins

fn list_plugins() -> io::Result<()> {
    let plugins = Local::connect()?.plugins(None)?;
    if plugins.is_empty() {
        println!("There is no plugin.");
    }
    for plugin in plugins {
        let state = match plugin.problem {
            Some(problem) => format!("stopped: {problem}"),
            None if plugin.is_on => "on".into(),
            None => "off".into(),
        };
        println!("{}  {} {} ({state})", plugin.id, plugin.name, plugin.version);
    }
    Ok(())
}

fn market() -> io::Result<()> {
    let mut host = Local::connect()?;
    let (plugins, problem) = host.ask_plugins(FromClient::PluginMarket {}, |message| match message {
        FromHost::PluginMarket { plugins, problem } => Some((plugins, problem)),
        _ => None,
    })?;
    for plugin in &plugins {
        println!(
            "{}  {} {}: {}",
            plugin.id, plugin.name, plugin.version, plugin.description
        );
    }
    match problem {
        Some(problem) => Err(io::Error::other(problem)),
        None if plugins.is_empty() => {
            println!("There is nothing that is not installed.");
            Ok(())
        }
        None => Ok(()),
    }
}

fn add_plugin(what: &str) -> io::Result<()> {
    let mut host = Local::connect()?;
    let file = std::path::absolute(what).ok().filter(|file| file.is_file());
    let look = FromClient::PluginLook {
        file: file.as_deref().map(to_wire),
        id: file.is_none().then(|| what.to_owned()),
    };
    let offered = host.ask_plugins(look, |message| match message {
        FromHost::PluginLook { plugin } => Some(plugin),
        _ => None,
    })?;
    println!("{} {}: {}", offered.name, offered.version, offered.description);
    if let Some(old) = &offered.replaces {
        println!("It takes the place of version {old}.");
    }
    if !offered.may.is_empty() {
        println!("It may:");
        offered.may.iter().for_each(|what| println!("  - {what}"));
    }
    print!("Install it? [y/N] ");
    io::stdout().flush()?;
    let mut answer = String::new();
    io::stdin().read_line(&mut answer)?;
    if !matches!(answer.trim(), "y" | "Y" | "yes") {
        println!("Not installed.");
        return Ok(());
    }
    let plugins = host.plugins(Some(FromClient::PluginInstall {
        sha256: offered.sha256,
    }))?;
    let installed = plugins.into_iter().find(|plugin| plugin.id == offered.id);
    match installed.map(|plugin| plugin.problem) {
        Some(None) => println!("Installed."),
        Some(Some(problem)) => return Err(io::Error::other(problem)),
        None => return Err(io::Error::other("it could not be installed")),
    }
    Ok(())
}

fn change_plugin(id: &str, how: FromClient) -> io::Result<()> {
    let mut host = Local::connect()?;
    if !host.plugins(None)?.iter().any(|plugin| plugin.id == id) {
        return Err(io::Error::new(ErrorKind::NotFound, "no plugin has that id"));
    }
    host.plugins(Some(how))?;
    println!("Done.");
    Ok(())
}

/// This computer's own host, as its owner.
struct Local {
    connection: Connection,
    events: Receiver<Event>,
    /// As it was when this came.
    plugins: Vec<PluginInfo>,
    /// Where other devices reach it, or why they do not, as it was said last.
    address: Option<Result<String, String>>,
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
            } else if cfg!(target_os = "macos") {
                DeviceKind::Mac
            } else {
                DeviceKind::Linux
            },
            features: Features::new([TERMINAL, PLUGINS_FEATURE]),
        };
        let (connection, events) =
            Connection::open(&url, Credential::Token(token), identity).map_err(not_running)?;
        let mut local = Self {
            connection,
            events,
            plugins: Vec::new(),
            address: None,
        };
        // What the host says by itself comes first, the plugins last of it.
        local.plugins = local.plugins_said(None)?;
        Ok(local)
    }

    /// Those there are, after a change if one is asked for.
    fn plugins(&mut self, change: Option<FromClient>) -> io::Result<Vec<PluginInfo>> {
        if let Some(change) = change {
            self.plugins = self.plugins_said(Some(change))?;
        }
        Ok(self.plugins.clone())
    }

    fn plugins_said(&mut self, change: Option<FromClient>) -> io::Result<Vec<PluginInfo>> {
        self.ask(change.map(other), |message| match read(message)? {
            FromHost::Plugins { plugins } => Some(plugins),
            _ => None,
        })
    }

    fn ask_plugins<T>(
        &mut self,
        message: FromClient,
        answer: impl Fn(FromHost) -> Option<T>,
    ) -> io::Result<T> {
        self.ask(Some(other(message)), |message| answer(read(message)?))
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
                    if let HostMessage::Other { name, body } = &message
                        && name == NETWORKS
                    {
                        self.address = address_for_others(body);
                    }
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

fn other(message: FromClient) -> ClientMessage {
    let (name, body) = message.into_named();
    ClientMessage::Other { name, body }
}

fn read(message: &HostMessage) -> Option<FromHost> {
    match message {
        HostMessage::Other { name, body } => FromHost::read(name, body.clone()),
        HostMessage::Core(_) => None,
    }
}
