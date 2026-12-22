//! How devices reach this computer. Each way (Tailscale, a tunnel, a relay of one's own) is a
//! crate that implements [`Network`]. The host only takes the connections it is handed.

use std::{
    io,
    net::{SocketAddr, TcpListener},
    sync::mpsc::Sender,
    thread::{self, JoinHandle},
};

use agentterm_websocket::Stream;
use serde::Serialize;

use crate::{connection, hub::Event};

/// Whether devices can reach the computer this way.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Reach {
    /// `url` is all a device needs to connect: `ws://name:port`, or a scheme of the network's own.
    Ready { url: String },
    /// Why not, in words for the user.
    Unavailable { reason: String },
}

pub trait Network: Send {
    /// Its own, and never changed: "tailscale".
    fn name(&self) -> &str;

    /// Runs on a thread of its own for as long as the host does: lets devices in through `door`,
    /// and says there how the computer is reached whenever that changes.
    fn run(self: Box<Self>, door: Door);
}

/// The host, as a network sees it. Whoever comes in here is another device, wherever the bytes
/// come from: a tunnel's come from this computer itself, and must not count as its owner's.
pub struct Door {
    pub(crate) name: String,
    pub(crate) port: u16,
    pub(crate) events: Sender<Event>,
}

/// The host has stopped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Stopped;

impl Door {
    /// The host's port, for a network whose addresses are this computer's.
    pub fn port(&self) -> u16 {
        self.port
    }

    /// Hands over a connection on which a client is about to speak WebSocket.
    pub fn accept(&self, stream: Box<dyn Stream>) -> Result<(), Stopped> {
        connection::open(stream, false, self.events.clone())
    }

    /// Takes connections on one address, for as long as the thread it returns runs.
    pub fn listen(&self, address: SocketAddr) -> io::Result<JoinHandle<()>> {
        if address.ip().is_unspecified() {
            let problem = "a network listens on its own address, never on all of them";
            return Err(io::Error::new(io::ErrorKind::InvalidInput, problem));
        }
        listen(TcpListener::bind(address)?, false, self.events.clone())
    }

    pub fn report(&self, reach: Reach) -> Result<(), Stopped> {
        self.events
            .send(Event::Network(self.name.clone(), reach))
            .map_err(|_| Stopped)
    }
}

pub(crate) fn listen(
    listener: TcpListener,
    is_local: bool,
    events: Sender<Event>,
) -> io::Result<JoinHandle<()>> {
    thread::Builder::new().name("listener".into()).spawn(move || {
        while let Ok((stream, _)) = listener.accept() {
            // Keys and their echo are small, and each is wanted at once.
            _ = stream.set_nodelay(true);
            if connection::open(Box::new(stream), is_local, events.clone()).is_err() {
                break;
            }
        }
    })
}
