//! Keeps terminal sessions and lets devices use them. Plugins extend it, and networks bring
//! devices to it; it knows none of either.

mod arbiter;
mod connection;
mod devices;
mod files;
mod hub;
mod network;
mod plugin;
mod reply;
mod session;
mod shell;

use std::{
    io,
    net::{Ipv4Addr, TcpListener, TcpStream},
    path::PathBuf,
    sync::mpsc,
    thread::{self, JoinHandle},
};

pub use agentterm_pty::Launch;
pub use agentterm_websocket::Stream;
pub use arbiter::ClientId;
pub use files::{from_wire, to_wire};
pub use hub::Core;
pub use network::{Door, Network, Reach, Stopped};
pub use plugin::{Area, Plugin, View};
pub use shell::{Shell, find_program};

use hub::{Event, Hub};

pub struct Config {
    /// Where the token, the paired devices and the folders are kept.
    pub folder: PathBuf,
    /// 0 for any that is free.
    pub port: u16,
    /// The computer's name, for people.
    pub name: String,
    pub release: String,
    pub home: PathBuf,
    pub shell: Shell,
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
    /// network, only programs on this computer reach it.
    pub fn start(
        config: Config,
        plugins: Vec<Box<dyn Plugin>>,
        networks: Vec<Box<dyn Network>>,
    ) -> io::Result<Self> {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, config.port))?;
        let port = listener.local_addr()?.port();
        let (events, received) = mpsc::channel();
        let hub = Hub::new(config, plugins, events.clone())?;
        let thread = thread::Builder::new()
            .name("host".into())
            .spawn(move || hub.run(received))?;
        let listener = Some(network::listen(listener, true, events.clone())?);
        for network in networks {
            let door = Door {
                name: network.name().to_owned(),
                port,
                events: events.clone(),
            };
            thread::Builder::new()
                .name(door.name.clone())
                .spawn(move || network.run(door))?;
        }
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
