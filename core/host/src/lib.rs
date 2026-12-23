//! Keeps terminal sessions and lets devices use them. Plugins do everything else, and let the
//! devices in; it knows none of them.

mod arbiter;
mod awake;
mod connection;
mod devices;
mod files;
mod hub;
mod plugins;
mod programs;
mod rang;
mod reply;
mod session;
mod settings;
mod shell;

use std::{
    io,
    net::{Ipv4Addr, TcpListener, TcpStream},
    path::PathBuf,
    sync::{Arc, atomic::AtomicBool, mpsc},
    thread::{self, JoinHandle},
};

pub use arbiter::ClientId;
pub use files::{from_wire, to_wire};
pub use plugins::Included;
pub use shell::{Shell, find_program};

use agentterm_plugin::HookCommand;
use hub::{Event, Hub};
use serde::Serialize;

pub struct Config {
    /// Where the token and the paired devices are kept.
    pub folder: PathBuf,
    /// 0 for any that is free.
    pub port: u16,
    /// The computer's name, for people.
    pub name: String,
    pub release: String,
    pub home: PathBuf,
    /// The shells the user can choose from, the usual one first. That one runs all commands.
    pub shells: Vec<Shell>,
    /// Those it comes with. The user can remove any of them, and install others.
    pub plugins: Vec<Included>,
    /// The list of plugins that can be installed: an address, or a file.
    pub market: Option<String>,
    /// The program that carries what a plugin's hook is told to this host. Its arguments are
    /// followed by the plugin's id, and by those the plugin adds.
    pub hook: Option<HookCommand>,
}

/// Whether devices can reach the computer some way.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Reach {
    /// `url` is all a device needs to connect: `ws://name:port`, or a scheme of the network's own.
    Ready { url: String },
    /// Why not, in words for the user.
    Unavailable { reason: String },
}

/// A host that is running. It stops, and its sessions with it, when this is dropped.
pub struct Host {
    port: u16,
    events: mpsc::Sender<Event>,
    thread: Option<JoinHandle<()>>,
    listener: Option<JoinHandle<()>>,
}

impl Host {
    /// Fails when another host has the port: there is one for each computer and build. Without a
    /// plugin that lets devices in, only programs on this computer reach it.
    pub fn start(config: Config) -> io::Result<Self> {
        if config.shells.is_empty() {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "there is no shell"));
        }
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, config.port))?;
        let port = listener.local_addr()?.port();
        let (events, received) = mpsc::channel();
        let hub = Hub::new(config, port, events.clone())?;
        let thread = thread::Builder::new()
            .name("host".into())
            .spawn(move || hub.run(received))?;
        let is_over = Arc::new(AtomicBool::new(false));
        let listener = Some(connection::listen(listener, None, is_over, events.clone())?);
        Ok(Self {
            port,
            events,
            thread: Some(thread),
            listener,
        })
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    /// Blocks for as long as the host runs.
    pub fn wait(mut self) {
        if let Some(thread) = self.thread.take() {
            _ = thread.join();
        }
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        if let Some(thread) = self.thread.take() {
            _ = self.events.send(Event::Stop);
            _ = thread.join();
            // It waits for a connection, and sees at the next one that nobody takes any. The port is
            // free for another host after that.
            if TcpStream::connect((Ipv4Addr::LOCALHOST, self.port)).is_ok()
                && let Some(listener) = self.listener.take()
            {
                _ = listener.join();
            }
        }
    }
}
