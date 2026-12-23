//! What an AgentTerm window shows and does, without the window. Each platform's app draws
//! [`State`] and [`Screen`] with its own controls, and tells this what the user did.

mod acts;
mod computers;
mod link;
mod plugins;
mod session;

use std::{
    fmt,
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard},
    thread,
    time::Duration,
};

use agentterm_client::{Connection, Credential, Event, Identity, address_for_others};
use agentterm_protocol::{
    ClientMessage, CreateRequest, DeviceInfo, DeviceKind, Features, HostMessage, HostSettings, Listing,
    PairingLink, ServerMessage, SessionId, SessionInfo, SettingsChange, TERMINAL, TermSize,
    ui::{Launcher, Notice, PLUGINS, PluginInfo, View},
};
pub use agentterm_vt::{Action, Button, Cell, Cursor, Key, Modifiers, Place, Screen, Scroll, cursors, flags};
use serde::Serialize;
use serde_json::Map;

use computers::Computers;
pub use computers::{Computer, Here};
pub use plugins::Market;
use plugins::{Contents, Panes};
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

/// What another device scans to be paired with this computer. It is good once.
#[derive(Clone, PartialEq)]
pub struct Pairing {
    pub link: PairingLink,
    /// Seconds since 1970.
    pub expires_at: f64,
}

impl fmt::Debug for Pairing {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Without the code, which must reach no log.
        f.debug_struct("Pairing")
            .field("url", &self.link.url)
            .field("expires_at", &self.expires_at)
            .finish_non_exhaustive()
    }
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
    /// What plugins start, beside a shell.
    pub launchers: Vec<Launcher>,
    /// Those there are. [`App::show_views`] says which the window shows.
    pub views: Vec<View>,
    pub contents: Contents,
    /// The view a plugin wants seen, and which time that is.
    pub revealed: Option<(u32, String)>,
    /// What the user has not seen, or answered.
    pub notices: Vec<Notice>,
    pub plugins: Vec<PluginInfo>,
    /// `None` until it was asked for and heard of.
    pub market: Option<Market>,
    /// The plugin the user is asked about.
    pub offered: Option<PluginInfo>,
    /// The session on screen.
    pub open: Option<SessionId>,
    /// The one asked for, until it is there.
    pub opening: Option<SessionId>,
    /// Whether it has this window's size; else who it is used by.
    pub is_ours: bool,
    pub used_by: Option<String>,
    /// The devices paired with this computer. Only its owner is told.
    pub devices: Vec<DeviceInfo>,
    /// Why no other device can reach the computer in use.
    pub unreachable: Option<String>,
    /// Shown to another device, while that is asked for.
    #[serde(skip)]
    pub pairing: Option<Pairing>,
    /// The device that was paired with it.
    pub paired: Option<String>,
    /// Pairing with another computer, until that is in use. The one in use stays meanwhile.
    pub adding: Option<Adding>,
    /// How the computer in use starts sessions. Only its owner is told.
    pub settings: Option<HostSettings>,
    /// The folder of that computer that is looked into, to choose one.
    pub listing: Option<Listing>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Adding {
    /// Why it failed; it is under way without.
    pub problem: Option<String>,
}

/// Who a held mouse button belongs to, from the press to the release.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Held {
    Selection,
    Program(Button),
}

struct Inner {
    state: State,
    computers: Computers,
    connection: Option<Connection>,
    /// Counts the connections asked for: a thread that serves an earlier one stops.
    attempt: u64,
    /// The same for pairing with another computer, and the connection that does it.
    adding: u64,
    adding_with: Option<Connection>,
    session: Option<OpenSession>,
    /// What this window has room for.
    size: TermSize,
    next_request: i64,
    /// The session was opened here, and is used here unless somebody else uses it.
    wants_size: bool,
    /// This device's name.
    device: String,
    /// The computer's name, and where other devices reach it.
    host: String,
    address: Option<String>,
    held: Option<Held>,
    /// The cell a program was last told the mouse is in.
    pointed: Option<(i64, i64)>,
    panes: Panes,
    /// How the cursor looks where a program does not say.
    cursor: u8,
}

struct Shared {
    inner: Mutex<Inner>,
    device: String,
    kind: DeviceKind,
    here: Option<Here>,
    changed: Box<dyn Fn(Change) + Send + Sync>,
}

#[derive(Clone)]
pub struct App(Arc<Shared>);

impl App {
    /// The id of the computer the window is on, when it has a host.
    pub const HERE: &str = "here";

    /// `changed` is called on any thread, and must not call back into this.
    pub fn new(
        folder: PathBuf,
        device: String,
        kind: DeviceKind,
        changed: impl Fn(Change) + Send + Sync + 'static,
    ) -> Self {
        Self::on_a_host(folder, device, kind, None, changed)
    }

    /// On a computer that has a host itself, reached with `here`.
    pub fn on_a_host(
        folder: PathBuf,
        device: String,
        kind: DeviceKind,
        here: Option<Here>,
        changed: impl Fn(Change) + Send + Sync + 'static,
    ) -> Self {
        let this_computer = here.is_some().then(|| Computer {
            id: Self::HERE.into(),
            name: device.clone(),
            url: String::new(),
            token: String::new(),
            is_here: true,
        });
        let (computers, problem) = Computers::load(folder.join("computers.json"), this_computer);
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
            adding: 0,
            adding_with: None,
            session: None,
            size: TermSize::DEFAULT,
            next_request: 1,
            wants_size: false,
            device: device.clone(),
            host: String::new(),
            address: None,
            held: None,
            pointed: None,
            panes: Panes::default(),
            cursor: cursors::BLOCK,
        };
        Self(Arc::new(Shared {
            inner: Mutex::new(inner),
            device,
            kind,
            here,
            changed: Box::new(changed),
        }))
    }

    pub fn state(&self) -> State {
        self.lock().state.clone()
    }

    /// Pairs with the computer a scanned or pasted link leads to, and goes over to it.
    pub fn pair(&self, link: &str) {
        match PairingLink::parse(link.trim()) {
            Some(link) => link::pair(self, link),
            None => self.update(|inner| {
                inner.stop_adding();
                let reason = "That is not a pairing link. On the other computer, open “Pair a device” and copy \
                              the link under the code.";
                inner.state.adding = Some(Adding {
                    problem: Some(reason.into()),
                });
            }),
        }
    }

    /// Gives up pairing, or leaves why it failed.
    pub fn cancel_pair(&self) {
        self.update(Inner::stop_adding);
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

    /// Shows a message of the window's own, where the computer's are.
    pub fn say(&self, message: &str) {
        self.update(|inner| inner.state.message = Some(message.into()));
    }

    pub fn dismiss_message(&self) {
        self.update(|inner| inner.state.message = None);
    }

    /// Asks for what pairs another device with this computer.
    pub fn start_pairing(&self) {
        self.update(|inner| {
            inner.state.paired = None;
            inner.send(&ClientMessage::CreatePairingCode);
        });
    }

    pub fn end_pairing(&self) {
        self.update(|inner| {
            inner.state.paired = None;
            if inner.state.pairing.take().is_some() {
                inner.send(&ClientMessage::CancelPairingCode);
            }
        });
    }

    /// Ends the pairing with a device, which is cut off at once.
    pub fn remove_device(&self, device: &str) {
        self.lock()
            .send(&ClientMessage::RevokeDevice { id: device.into() });
    }

    /// What it finds is in the state's `listing`. The user's own folder without a path.
    pub fn list_folders(&self, path: Option<&str>) {
        self.lock().send(&ClientMessage::ListFolders {
            path: path.map(Into::into),
        });
    }

    pub fn end_listing(&self) {
        self.update(|inner| inner.state.listing = None);
    }

    pub fn change_settings(&self, change: SettingsChange) {
        self.lock().send(&ClientMessage::ChangeSettings { change });
    }

    /// How the cursor looks where a program does not say: a [`Cursor::style`].
    pub fn set_cursor(&self, style: u8) {
        let mut inner = self.lock();
        inner.cursor = style;
        if let Some(session) = &mut inner.session {
            session.terminal.set_cursor(style);
        }
        drop(inner);
        (self.0.changed)(Change::Screen);
    }

    /// Starts a session, a shell without a command, and puts it on screen. Without a folder it
    /// starts in that of the one that is on screen, and in the user's own when there is none.
    pub fn create(&self, command: Option<&str>, title: Option<&str>, folder: Option<&str>) {
        self.update(|inner| {
            let state = &inner.state;
            let beside = || {
                let mut sessions = state.sessions.iter();
                let open = sessions.find(|session| state.open == Some(session.id));
                open.map(|session| session.cwd.clone())
            };
            let request = CreateRequest {
                command: command.map(Into::into),
                cwd: folder.map(Into::into).or_else(beside),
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
            inner.state.opening = Some(session);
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
        self.update(|inner| {
            inner.close();
            // What it asked while it was looked at is still to be answered.
            inner.look_at_notices();
        });
    }

    pub fn end(&self, session: SessionId) {
        self.lock().send(&ClientMessage::Kill { session });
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
        session.terminal.clear_selection();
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

    /// A mouse button went down or up, or the mouse moved with `button` held or none. It is for
    /// the program when that asks for the mouse, and selects text when not, or when Shift is held.
    /// `at` is the time of any clock that only goes forward.
    pub fn mouse(
        &self,
        action: Action,
        button: Option<Button>,
        place: Place,
        modifiers: Modifiers,
        at: Duration,
    ) {
        let mut inner = self.lock();
        let is_ours = inner.state.is_ours;
        let (held, pointed) = (inner.held, inner.pointed);
        let Some(session) = &mut inner.session else { return };
        let terminal = &mut session.terminal;
        let is_for_program = match held {
            Some(held) => matches!(held, Held::Program(_)),
            // A window that only looks on does not point.
            None => terminal.wants_mouse() && !modifiers.shift && (is_ours || action != Action::Move),
        };
        if is_for_program {
            let cell = (
                (place.x / place.cell_width).floor() as i64,
                (place.y / place.cell_height).floor() as i64,
            );
            if action == Action::Move && pointed == Some(cell) {
                return;
            }
            let button = match (action, held) {
                (Action::Move, Some(Held::Program(button))) => Some(button),
                _ => button,
            };
            inner.pointed = Some(cell);
            inner.held = match (action, button) {
                (Action::Press, Some(button)) => Some(Held::Program(button)),
                (Action::Release, _) => None,
                _ => held,
            };
            drop(inner);
            return self.tell(|terminal| terminal.encode_mouse(action, button, place, modifiers));
        }
        // It fails for a place that is gone, and then nothing is selected.
        match (action, button) {
            (Action::Press, Some(Button::Left)) => {
                _ = terminal.select_from(place, at);
                inner.held = Some(Held::Selection);
            }
            (Action::Move, _) if held.is_some() => _ = terminal.select_to(place, modifiers.alt),
            (Action::Release, _) if held.is_some() => {
                _ = terminal.end_select();
                inner.held = None;
            }
            _ => return,
        }
        drop(inner);
        (self.0.changed)(Change::Screen);
    }

    /// The wheel, up for a negative number of lines: for a program that asks for it, for one that
    /// fills the screen as arrow keys, and else through the lines above.
    pub fn wheel(&self, lines: isize, place: Place, modifiers: Modifiers) {
        let (wants_mouse, is_full_screen) = match &self.lock().session {
            Some(session) => (
                session.terminal.wants_mouse(),
                session.terminal.is_alternate_screen(),
            ),
            None => return,
        };
        let count = lines.unsigned_abs();
        if wants_mouse && !modifiers.shift {
            let button = Some(if lines < 0 {
                Button::WheelUp
            } else {
                Button::WheelDown
            });
            self.tell(|terminal| {
                let turn = terminal.encode_mouse(Action::Press, button, place, modifiers)?;
                Ok(turn.repeat(count))
            });
        } else if is_full_screen {
            let key = if lines < 0 { Key::Up } else { Key::Down };
            self.tell(|terminal| Ok(terminal.encode_key(key, Modifiers::default())?.repeat(count)));
        } else {
            self.scroll(lines);
        }
    }

    /// The web address at a place, to be opened on this device.
    pub fn link_at(&self, place: Place) -> Option<String> {
        self.lock().session.as_ref()?.terminal.link_at(place)
    }

    /// Whether clicks are the program's.
    pub fn wants_mouse(&self) -> bool {
        self.lock()
            .session
            .as_ref()
            .is_some_and(|session| session.terminal.wants_mouse())
    }

    pub fn selected_text(&self) -> Option<String> {
        self.lock().session.as_ref()?.terminal.selected_text()
    }

    pub fn select_all(&self) {
        if let Some(session) = &mut self.lock().session {
            _ = session.terminal.select_all();
        }
        (self.0.changed)(Change::Screen);
    }

    pub fn clear_selection(&self) {
        if let Some(session) = &mut self.lock().session {
            session.terminal.clear_selection();
        }
        (self.0.changed)(Change::Screen);
    }

    /// Up into the lines above for a negative number.
    pub fn scroll(&self, lines: isize) {
        if let Some(session) = &mut self.lock().session {
            session.terminal.scroll(lines);
        }
        (self.0.changed)(Change::Screen);
    }

    /// Reads what is in view into `screen`. False when nothing changed since it last did, or when
    /// no session is open. What a session wrote before is not shown running past.
    pub fn draw(&self, screen: &mut Screen) -> bool {
        match &mut self.lock().session {
            Some(session) if !session.is_replaying => screen.update(&mut session.terminal).unwrap_or(false),
            _ => false,
        }
    }

    // Inside

    /// Sends the program what is not typed: what is selected stays, and what is in view.
    fn tell(&self, encode: impl FnOnce(&agentterm_vt::Terminal) -> Result<Vec<u8>, agentterm_vt::Error>) {
        let mut inner = self.lock();
        let Some(session) = &inner.session else { return };
        let (id, Ok(bytes)) = (session.id, encode(&session.terminal)) else {
            return;
        };
        if bytes.is_empty() {
            return;
        }
        if !inner.state.is_ours {
            inner.take_control();
        }
        if let Some(connection) = &inner.connection {
            connection.input(id, &bytes);
        }
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.0.inner.lock().unwrap()
    }

    fn update(&self, change: impl FnOnce(&mut Inner)) {
        {
            let mut inner = self.lock();
            change(&mut inner);
            inner.follow_views();
        }
        (self.0.changed)(Change::State);
    }

    fn identity(&self) -> Identity {
        // What this app has a use for. A computer sends nothing of a feature that is not here.
        let features = Features::new([TERMINAL, PLUGINS]);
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
        self.held = None;
        self.pointed = None;
        self.state.opening = None;
        self.state.is_ours = false;
        self.state.used_by = None;
    }

    fn stop_adding(&mut self) {
        self.adding += 1;
        self.adding_with = None;
        self.state.adding = None;
    }

    fn leave(&mut self) {
        self.stop_adding();
        self.attempt += 1;
        self.close();
        self.connection = None;
        self.panes.forget();
        let computers = std::mem::take(&mut self.state.computers);
        self.state = State {
            computers,
            ..State::default()
        };
    }

    fn received(&mut self, message: HostMessage) {
        let message = match message {
            HostMessage::Core(message) => message,
            HostMessage::Other { name, body } => {
                if name == "networks" {
                    let said = address_for_others(&body);
                    self.address = said.clone().and_then(Result::ok);
                    self.state.unreachable = said.and_then(Result::err);
                } else {
                    self.heard(&name, body);
                }
                return;
            }
        };
        match message {
            ServerMessage::Welcome { host, .. } => {
                self.host = host;
                self.panes.forget();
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
            ServerMessage::Sessions { sessions } => {
                self.state.sessions = sessions;
                // They follow the welcome: whoever sees a connection sees what runs there too.
                self.state.status = Status::Connected;
            }
            ServerMessage::Devices { devices } => {
                let is_new = |device: &&DeviceInfo| !self.state.devices.iter().any(|old| old.id == device.id);
                if self.state.pairing.is_some()
                    && let Some(device) = devices.iter().find(is_new)
                {
                    self.state.paired = Some(device.name.clone());
                    self.state.pairing = None;
                }
                self.state.devices = devices;
            }
            ServerMessage::PairingCode { code, expires_at } => match &self.address {
                Some(url) => {
                    let (url, name) = (url.clone(), self.host.clone());
                    let link = PairingLink { url, code, name };
                    self.state.pairing = Some(Pairing { link, expires_at });
                }
                None => {
                    self.send(&ClientMessage::CancelPairingCode);
                    let reason = "No network that other devices can reach is ready yet.";
                    self.state.unreachable.get_or_insert_with(|| reason.into());
                }
            },
            ServerMessage::Attached { session, .. } => match &mut self.session {
                Some(open) if open.id == session.id => open.resize(session.size),
                _ => match OpenSession::new(&session) {
                    Ok(mut open) => {
                        open.terminal.set_cursor(self.cursor);
                        self.close();
                        self.state.open = Some(session.id);
                        self.session = Some(open);
                        // The window became another size while the session was on its way.
                        if self.size != session.size {
                            let (session, size) = (session.id, self.size);
                            self.send(&ClientMessage::Resize { session, size });
                        }
                        self.look_at_notices();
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
            ServerMessage::Settings { settings } => self.state.settings = Some(settings),
            ServerMessage::Folders { listing } => self.state.listing = Some(listing),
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
