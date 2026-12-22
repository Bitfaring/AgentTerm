//! What an AgentTerm window shows and does, without the window. Each platform's app draws
//! [`State`] and [`Screen`] with its own controls, and tells this what the user did.

mod computers;
mod link;
mod session;

use std::{
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard},
    thread,
    time::Duration,
};

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_protocol::{
    ClientMessage, CreateRequest, DeviceKind, DirectoryListing, Features, HostMessage, PairingLink,
    ServerMessage, SessionId, SessionInfo, TERMINAL, TermSize,
};
pub use agentterm_vt::{Cell, Cursor, Key, Modifiers, Screen, flags};
use serde::{Deserialize, Serialize};
use serde_json::Map;

pub use computers::Computer;
use computers::Computers;
use session::OpenSession;

/// Between tries to reach a computer that went away.
const RETRY: [Duration; 4] = [
    Duration::from_millis(500),
    Duration::from_secs(2),
    Duration::from_secs(5),
    Duration::from_secs(15),
];

/// What has to be drawn again.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Change {
    State,
    Screen,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Status {
    /// No computer was chosen.
    #[default]
    Idle,
    Connecting,
    Connected,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Agent {
    pub id: String,
    pub name: String,
    /// Where it is on the computer; `None` when it is not installed there.
    #[serde(default)]
    pub path: Option<String>,
}

/// Everything a window shows but the terminal itself.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct State {
    pub computers: Vec<Computer>,
    /// The id of the one in use.
    pub current: Option<String>,
    pub status: Status,
    /// Why it is not connected, or what the computer refused, in words.
    pub message: Option<String>,
    pub sessions: Vec<SessionInfo>,
    pub folders: Vec<String>,
    pub agents: Vec<Agent>,
    /// The folder being looked at, when one is being chosen.
    pub directory: Option<DirectoryListing>,
    /// The session on screen.
    pub open: Option<SessionId>,
    /// Whether it has this window's size; else who it is used by.
    pub is_ours: bool,
    pub used_by: Option<String>,
}

struct Inner {
    state: State,
    computers: Computers,
    connection: Option<Connection>,
    /// Counts the connections asked for: a thread that serves an earlier one stops.
    attempt: u64,
    session: Option<OpenSession>,
    /// What this window has room for.
    size: TermSize,
    next_request: i64,
    /// The session was opened here, and is used here unless somebody else uses it.
    wants_size: bool,
    /// This device's name.
    device: String,
}

struct Shared {
    inner: Mutex<Inner>,
    device: String,
    kind: DeviceKind,
    changed: Box<dyn Fn(Change) + Send + Sync>,
}

#[derive(Clone)]
pub struct App(Arc<Shared>);

impl App {
    /// `changed` is called on any thread, and must not call back into this.
    pub fn new(
        folder: PathBuf,
        device: String,
        kind: DeviceKind,
        changed: impl Fn(Change) + Send + Sync + 'static,
    ) -> Self {
        let (computers, problem) = Computers::load(folder.join("computers.json"));
        let state = State {
            computers: computers.list().to_vec(),
            message: problem,
            ..State::default()
        };
        let inner = Inner {
            state,
            computers,
            connection: None,
            attempt: 0,
            session: None,
            size: TermSize::DEFAULT,
            next_request: 1,
            wants_size: false,
            device: device.clone(),
        };
        Self(Arc::new(Shared {
            inner: Mutex::new(inner),
            device,
            kind,
            changed: Box::new(changed),
        }))
    }

    pub fn state(&self) -> State {
        self.lock().state.clone()
    }

    /// Pairs with the computer a scanned or pasted link leads to.
    pub fn pair(&self, link: &str) {
        match PairingLink::parse(link.trim()) {
            Some(link) => link::pair(self, link),
            None => self
                .update(|inner| inner.state.message = Some("That is not an AgentTerm pairing link.".into())),
        }
    }

    pub fn connect(&self, computer: &str) {
        let found = self
            .lock()
            .computers
            .list()
            .iter()
            .find(|known| known.id == computer)
            .cloned();
        if let Some(computer) = found {
            link::connect(self, computer);
        }
    }

    pub fn disconnect(&self) {
        self.update(Inner::leave);
    }

    pub fn forget(&self, computer: &str) {
        self.update(|inner| {
            if inner.state.current.as_deref() == Some(computer) {
                inner.leave();
            }
            inner.state.message = inner
                .computers
                .remove(computer)
                .err()
                .map(|error| error.to_string());
            inner.state.computers = inner.computers.list().to_vec();
        });
    }

    pub fn dismiss_message(&self) {
        self.update(|inner| inner.state.message = None);
    }

    /// Starts a session, a shell without a command, and puts it on screen.
    pub fn create(&self, command: Option<&str>, title: Option<&str>, cwd: Option<&str>) {
        self.update(|inner| {
            let request = CreateRequest {
                command: command.map(Into::into),
                cwd: cwd.map(Into::into),
                title: title.map(Into::into),
                size: inner.size,
                typed: None,
                request_id: Some(inner.next_request),
                extra: Map::new(),
            };
            inner.next_request += 1;
            inner.send(&ClientMessage::Create(request));
        });
    }

    pub fn open(&self, session: SessionId) {
        self.update(|inner| {
            inner.close();
            let size = inner.size;
            inner.wants_size = true;
            inner.send(&ClientMessage::Attach {
                session,
                size,
                have: None,
                history: None,
            });
        });
    }

    /// Takes the session off the screen. It goes on.
    pub fn close(&self) {
        self.update(Inner::close);
    }

    pub fn end(&self, session: SessionId) {
        self.lock().send(&ClientMessage::Kill { session });
    }

    pub fn list_directory(&self, path: Option<&str>) {
        self.lock().send(&ClientMessage::ListDirectory {
            path: path.map(Into::into),
        });
    }

    pub fn leave_directory(&self) {
        self.update(|inner| inner.state.directory = None);
    }

    pub fn add_folder(&self, path: &str) {
        self.lock().send(&ClientMessage::AddFolder { path: path.into() });
    }

    pub fn remove_folder(&self, path: &str) {
        self.lock()
            .send(&ClientMessage::RemoveFolder { path: path.into() });
    }

    // The terminal

    /// The room this window has. The session follows when it is this window's.
    pub fn resize(&self, cols: i64, rows: i64) {
        let mut inner = self.lock();
        let size = TermSize::new(cols, rows).clamped();
        if inner.size == size {
            return;
        }
        inner.size = size;
        if let Some(session) = inner.state.open {
            inner.send(&ClientMessage::Resize { session, size });
        }
    }

    pub fn take_control(&self) {
        self.lock().take_control();
    }

    pub fn text(&self, text: &str, modifiers: Modifiers) {
        self.input(|session| {
            let encoded: Result<Vec<Vec<u8>>, _> = text
                .chars()
                .map(|c| session.terminal.encode_character(c, modifiers))
                .collect();
            encoded.map(|parts| parts.concat())
        });
    }

    pub fn key(&self, key: Key, modifiers: Modifiers) {
        self.input(|session| session.terminal.encode_key(key, modifiers));
    }

    pub fn paste(&self, text: &str) {
        self.input(|session| session.terminal.encode_paste(text));
    }

    fn input(&self, encode: impl FnOnce(&OpenSession) -> Result<Vec<u8>, agentterm_vt::Error>) {
        let mut inner = self.lock();
        let Some(session) = &mut inner.session else { return };
        let (id, encoded) = (session.id, encode(session));
        session.terminal.scroll_to_bottom();
        let Ok(bytes) = encoded else { return };
        // The size of whoever types: asked for first, so that the program answers at that size.
        if !inner.state.is_ours {
            inner.take_control();
        }
        if let Some(connection) = &inner.connection {
            connection.input(id, &bytes);
        }
    }

    /// Up into the lines above for a negative number.
    pub fn scroll(&self, lines: isize) {
        if let Some(session) = &mut self.lock().session {
            session.terminal.scroll(lines);
        }
        (self.0.changed)(Change::Screen);
    }

    /// Reads what is in view into `screen`. False when nothing changed since it last did, or when
    /// no session is open.
    pub fn draw(&self, screen: &mut Screen) -> bool {
        match &mut self.lock().session {
            Some(session) => screen.update(&mut session.terminal).unwrap_or(false),
            None => false,
        }
    }

    // Inside

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.0.inner.lock().unwrap()
    }

    fn update(&self, change: impl FnOnce(&mut Inner)) {
        change(&mut self.lock());
        (self.0.changed)(Change::State);
    }

    fn identity(&self) -> Identity {
        // What this app has a use for. A computer sends nothing of a feature that is not here.
        let features = Features::new([TERMINAL, "agents"]);
        Identity {
            name: self.0.device.clone(),
            kind: self.0.kind,
            features,
        }
    }
}

impl Inner {
    fn send(&mut self, message: &ClientMessage) {
        match &mut self.connection {
            Some(connection) => connection.send(message),
            None => self.state.message = Some("The computer is not connected.".into()),
        }
    }

    fn take_control(&mut self) {
        if let Some(session) = self.state.open {
            let size = self.size;
            self.send(&ClientMessage::TakeControl { session, size });
        }
    }

    fn close(&mut self) {
        if let Some(session) = self.state.open.take()
            && self.connection.is_some()
        {
            self.send(&ClientMessage::Detach { session });
        }
        self.session = None;
        self.state.is_ours = false;
        self.state.used_by = None;
    }

    fn leave(&mut self) {
        self.attempt += 1;
        self.close();
        self.connection = None;
        let computers = std::mem::take(&mut self.state.computers);
        self.state = State {
            computers,
            ..State::default()
        };
    }

    fn received(&mut self, message: HostMessage) {
        let message = match message {
            HostMessage::Core(message) => message,
            HostMessage::Other { name, mut body } => {
                if name == "agents" {
                    self.state.agents = serde_json::from_value(body["agents"].take()).unwrap_or_default();
                }
                return;
            }
        };
        match message {
            ServerMessage::Welcome { .. } => {
                self.state.status = Status::Connected;
                self.state.message = None;
                // What was on screen when the connection was lost goes on where it stopped.
                if let Some(session) = &self.session {
                    let (session, have) = (session.id, Some(session.position));
                    let size = self.size;
                    self.send(&ClientMessage::Attach {
                        session,
                        size,
                        have,
                        history: None,
                    });
                }
            }
            ServerMessage::Sessions { sessions } => self.state.sessions = sessions,
            ServerMessage::Folders { folders } => self.state.folders = folders,
            ServerMessage::Directory { listing } => self.state.directory = Some(listing),
            ServerMessage::Attached { session, .. } => match &mut self.session {
                Some(open) if open.id == session.id => open.resize(session.size),
                _ => match OpenSession::new(&session) {
                    Ok(open) => {
                        self.close();
                        self.state.open = Some(session.id);
                        self.session = Some(open);
                    }
                    Err(error) => self.state.message = Some(error.to_string()),
                },
            },
            ServerMessage::Replaying { session, from, .. } => {
                if let Some(open) = self.session.as_mut().filter(|open| open.id == session) {
                    open.start_replay(from);
                }
            }
            ServerMessage::Replayed { session } => {
                if let Some(open) = self.session.as_mut().filter(|open| open.id == session) {
                    open.is_replaying = false;
                }
            }
            ServerMessage::Resized {
                session,
                size,
                driver,
                by,
            } if self.state.open == Some(session) => {
                self.state.is_ours = driver;
                self.state.used_by = by.map(|by| by.name);
                if let Some(open) = &mut self.session {
                    open.resize(size);
                }
                // The computer may not know yet that this device's connection of before is lost.
                let is_free = self.state.used_by.as_ref().is_none_or(|by| *by == self.device);
                if std::mem::take(&mut self.wants_size) && !driver && is_free {
                    self.take_control();
                }
            }
            ServerMessage::Exited { session, .. } if self.state.open == Some(session) => {
                self.state.open = None;
                self.close();
            }
            ServerMessage::Error { text, .. } => {
                // The session that was open is gone, as after a restart of the computer.
                if text == "no such session" {
                    self.state.open = None;
                    self.close();
                } else {
                    self.state.message = Some(text);
                }
            }
            ServerMessage::Refused { refusal } => self.state.message = Some(refusal.reason),
            _ => {}
        }
    }

    fn output(&mut self, session: SessionId, bytes: &[u8]) {
        let Some(open) = self.session.as_mut().filter(|open| open.id == session) else {
            return;
        };
        let answers = open.feed(bytes);
        if !answers.is_empty()
            && let Some(connection) = &self.connection
        {
            connection.input(session, &answers);
        }
    }
}
