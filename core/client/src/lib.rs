//! A connection to an AgentTerm host, on this computer or another.

pub mod local;
mod running;
pub mod start;

use std::{
    io,
    net::{TcpStream, ToSocketAddrs},
    sync::mpsc::{self, Receiver, RecvTimeoutError, Sender},
    thread,
    time::Duration,
};

use agentterm_protocol::{
    ClientMessage, DeviceKind, Features, Frame, FrameKind, HostMessage, Joiner, ServerMessage, SessionId,
    split_message,
};
use agentterm_websocket::{self as websocket, Message, Reader, Role, Stream};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
/// A quiet connection is asked for a sign of life this often, and given up after the second.
const PING_EVERY: Duration = Duration::from_secs(20);
const SILENCE: Duration = Duration::from_secs(50);
const LARGEST_MESSAGE: usize = 64 * 1024 * 1024;

/// How a client says who it is.
#[derive(Clone, Debug)]
pub enum Credential {
    /// This device's token, from an earlier pairing, or the computer's own.
    Token(String),
    /// A pairing code: `paired` answers with the token to keep.
    Code(String),
}

#[derive(Clone, Debug)]
pub struct Identity {
    pub name: String,
    pub kind: DeviceKind,
    pub features: Features,
}

#[derive(Debug)]
pub enum Event {
    Message(HostMessage),
    Output {
        session: SessionId,
        bytes: Vec<u8>,
    },
    /// The last event: the host closed the connection, or it was lost.
    Closed,
}

pub struct Connection {
    out: Sender<Vec<u8>>,
    stream: Box<dyn Stream>,
    next_message: u32,
}

impl Connection {
    /// Connects to a `ws://host:port` and signs in. Blocks until the host has answered.
    pub fn open(
        url: &str,
        credential: Credential,
        identity: Identity,
    ) -> io::Result<(Self, Receiver<Event>)> {
        let address = url
            .strip_prefix("ws://")
            .map(|rest| rest.trim_end_matches('/'))
            .ok_or_else(|| {
                io::Error::new(
                    io::ErrorKind::Unsupported,
                    "this app does not know that kind of address",
                )
            })?;
        Self::over(Box::new(reach(address)?), address, credential, identity)
    }

    /// The same on a connection made any other way, to the host it is called `address` there.
    pub fn over(
        mut stream: Box<dyn Stream>,
        address: &str,
        credential: Credential,
        identity: Identity,
    ) -> io::Result<(Self, Receiver<Event>)> {
        stream.set_read_timeout(Some(CONNECT_TIMEOUT))?;
        stream.set_write_timeout(Some(SILENCE))?;
        websocket::connect(&mut stream, address)?;
        stream.set_read_timeout(Some(SILENCE))?;

        let (out, to_write) = mpsc::channel::<Vec<u8>>();
        let (events, received) = mpsc::channel();
        let writer = stream.try_clone()?;
        thread::Builder::new()
            .name("client writer".into())
            .spawn(move || write_all(writer, to_write))?;
        let (reader, pongs) = (stream.try_clone()?, out.clone());
        thread::Builder::new()
            .name("client reader".into())
            .spawn(move || {
                read_all(reader, &pongs, &events);
                _ = events.send(Event::Closed);
            })?;

        let mut connection = Self {
            out,
            stream,
            next_message: 0,
        };
        let Identity { name, kind, features } = identity;
        let kind = Some(kind);
        connection.send(&match credential {
            Credential::Token(token) => ClientMessage::Hello {
                token,
                client: name,
                kind,
                features,
            },
            Credential::Code(code) => ClientMessage::Pair {
                code,
                device: name,
                kind,
                features,
            },
        });
        Ok((connection, received))
    }

    /// Nothing is sent once the connection is closed, which `Event::Closed` says.
    pub fn send(&mut self, message: &ClientMessage) {
        let json = message.encode();
        match split_message(&json, self.next_message) {
            Some(frames) => {
                self.next_message = self.next_message.wrapping_add(1);
                frames
                    .into_iter()
                    .for_each(|frame| self.transmit(Message::Binary(frame)));
            }
            None => self.transmit(Message::Text(json)),
        }
    }

    pub fn input(&self, session: SessionId, bytes: &[u8]) {
        self.transmit(Message::Binary(
            Frame {
                kind: FrameKind::Input,
                session,
                payload: bytes,
            }
            .encode(),
        ));
    }

    fn transmit(&self, message: Message) {
        transmit(&self.out, message);
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        self.stream.shutdown();
    }
}

fn reach(address: &str) -> io::Result<TcpStream> {
    let mut last = io::Error::new(io::ErrorKind::NotFound, "the computer's name leads nowhere");
    for address in address.to_socket_addrs()? {
        match TcpStream::connect_timeout(&address, CONNECT_TIMEOUT) {
            Ok(stream) => {
                stream.set_nodelay(true)?;
                return Ok(stream);
            }
            Err(error) => last = error,
        }
    }
    Err(last)
}

fn transmit(out: &Sender<Vec<u8>>, message: Message) {
    if let Ok(bytes) = websocket::encode(&message, Role::Client) {
        _ = out.send(bytes);
    }
}

fn write_all(mut stream: Box<dyn Stream>, to_write: Receiver<Vec<u8>>) {
    loop {
        let bytes = match to_write.recv_timeout(PING_EVERY) {
            Ok(bytes) => bytes,
            Err(RecvTimeoutError::Timeout) => {
                websocket::encode(&Message::Ping(Vec::new()), Role::Client).unwrap_or_default()
            }
            Err(RecvTimeoutError::Disconnected) => break,
        };
        if stream.write_all(&bytes).is_err() {
            break;
        }
    }
    stream.shutdown();
}

fn read_all(stream: Box<dyn Stream>, out: &Sender<Vec<u8>>, events: &Sender<Event>) {
    let mut reader = Reader::new(io::BufReader::new(stream), Role::Client, LARGEST_MESSAGE);
    let mut joiner = Joiner::new(LARGEST_MESSAGE);
    while let Ok(message) = reader.read() {
        let json = match message {
            Message::Text(json) => json,
            Message::Binary(bytes) => match Frame::decode(&bytes) {
                Some(Frame {
                    kind: FrameKind::Output,
                    session,
                    payload,
                }) => {
                    if events
                        .send(Event::Output {
                            session,
                            bytes: payload.to_vec(),
                        })
                        .is_err()
                    {
                        return;
                    }
                    continue;
                }
                Some(piece) => match joiner.add(&piece) {
                    Some(Ok(json)) => json,
                    _ => continue,
                },
                None => continue,
            },
            Message::Ping(payload) => {
                transmit(out, Message::Pong(payload));
                continue;
            }
            Message::Pong(_) => continue,
            Message::Close => return,
        };
        // One that cannot be read says nothing this release could act on.
        if let Ok(message) = ServerMessage::decode(&json)
            && events.send(Event::Message(message)).is_err()
        {
            return;
        }
    }
}

/// Where other devices reach a host, from what its networks say: the address, or why there is
/// none. `None` while no network has said anything yet.
pub fn address_for_others(networks: &serde_json::Value) -> Option<Result<String, String>> {
    let said: Vec<_> = networks["networks"].as_object()?.values().collect();
    if let Some(url) = said.iter().find_map(|reach| reach["ready"]["url"].as_str()) {
        return Some(Ok(url.to_owned()));
    }
    let reasons: Vec<&str> = said
        .iter()
        .filter_map(|reach| reach["unavailable"]["reason"].as_str())
        .collect();
    (!reasons.is_empty()).then(|| Err(reasons.join(" ")))
}
