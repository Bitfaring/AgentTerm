//! Everything the host decides, on one thread, one event after the other. No state has a lock.

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs, io,
    path::PathBuf,
    sync::mpsc::{Receiver, Sender},
    thread,
    time::{Duration, Instant, SystemTime},
};

use agentterm_protocol::{
    ClientMessage, CreateRequest, DeviceKind, Features, Frame, FrameKind, Joiner, Malformed, Refusal,
    ServerMessage, SessionId, SessionInfo, SizeDriver, TERMINAL, TermSize, encode_named, split_message,
};
use agentterm_pty::Launch;
use agentterm_websocket::Message;
use serde_json::{Map, Value, json};

use crate::{
    ClientId, Config, Plugin, Reach,
    connection::{Line, MOST_UNSENT},
    devices::{Devices, Identity, seconds},
    files,
    session::{Session, cells},
};

/// A little more than a session is given to end by itself.
const LONGEST_STOP: Duration = Duration::from_secs(5);
const LARGEST_JOINED: usize = 64 * 1024 * 1024;
/// A replay goes in pieces, so that what comes after it is not kept waiting.
const REPLAY_PIECE: usize = 256 * 1024;
/// A shell that has just started writing has its prompt out by then.
const PROMPT_DELAY: Duration = Duration::from_millis(300);

pub enum Event {
    Opened {
        client: ClientId,
        line: Line,
        is_local: bool,
    },
    Received(ClientId, Message),
    CaughtUp(ClientId),
    Closed(ClientId),
    Output(SessionId, Vec<u8>),
    Exited(SessionId, i32),
    /// What work off this thread came to.
    Done(Box<dyn FnOnce(&mut Core) + Send>),
    Network(String, Reach),
    /// Nothing: whoever sends it learns whether the host is still there.
    Tick,
    Stop,
}

struct Client {
    line: Line,
    is_local: bool,
    identity: Option<Identity>,
    name: String,
    kind: Option<DeviceKind>,
    features: Features,
    attached: HashSet<SessionId>,
    /// Sessions whose output it is not sent for now, and how far it has each.
    behind: HashMap<SessionId, i64>,
    joiner: Joiner,
    next_message: u32,
}

/// The host as plugins see it.
pub struct Core {
    config: Config,
    events: Sender<Event>,
    devices: Devices,
    clients: HashMap<ClientId, Client>,
    sessions: BTreeMap<SessionId, Session>,
    next_session: SessionId,
    folders: Vec<String>,
    features: Features,
    /// How devices reach this computer, by the network's name.
    networks: BTreeMap<String, Reach>,
}

pub struct Hub {
    core: Core,
    plugins: Vec<Box<dyn Plugin>>,
    /// Which plugin takes a message.
    takers: HashMap<String, usize>,
}

impl Hub {
    pub fn new(config: Config, plugins: Vec<Box<dyn Plugin>>, events: Sender<Event>) -> io::Result<Self> {
        let mut features = Features::new([TERMINAL]);
        let mut takers = HashMap::new();
        for (index, plugin) in plugins.iter().enumerate() {
            plugin.features().into_iter().for_each(|name| features.add(name));
            for message in plugin.messages() {
                if takers.insert(message.clone(), index).is_some() {
                    let problem = format!("two plugins take the message \"{message}\"");
                    return Err(io::Error::new(io::ErrorKind::InvalidInput, problem));
                }
            }
        }
        let devices = Devices::load(&config.folder)?;
        let folders = load_folders(&config.folder.join("folders.json"))?;
        let core = Core {
            config,
            events,
            devices,
            clients: HashMap::new(),
            sessions: BTreeMap::new(),
            next_session: 1,
            folders,
            features,
            networks: BTreeMap::new(),
        };
        Ok(Self {
            core,
            plugins,
            takers,
        })
    }

    pub fn run(mut self, events: Receiver<Event>) {
        for event in events {
            match event {
                Event::Opened {
                    client,
                    line,
                    is_local,
                } => self.core.opened(client, line, is_local),
                Event::Received(client, message) => self.received(client, message),
                Event::CaughtUp(client) => self.core.catch_up(client),
                Event::Closed(client) => self.core.closed(client),
                Event::Output(session, bytes) => self.core.output(session, &bytes),
                Event::Exited(session, status) => self.exited(session, status),
                Event::Done(done) => done(&mut self.core),
                Event::Network(name, reach) => self.core.network_changed(name, reach),
                Event::Tick => {}
                Event::Stop => break,
            }
        }
        // This program ends after the host does, and would leave behind what still runs then.
        let hanging: Vec<_> = self.core.sessions.values().map(Session::hang_up).collect();
        // Lets go of what the threads that read the sessions may wait for.
        drop(self);
        let deadline = Instant::now() + LONGEST_STOP;
        while hanging.iter().any(|thread| !thread.is_finished()) && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
    }

    fn received(&mut self, id: ClientId, message: Message) {
        let Some(client) = self.core.clients.get_mut(&id) else {
            return;
        };
        let json = match message {
            Message::Text(json) => json,
            Message::Binary(_) if client.identity.is_none() => {
                return self.core.refuse(id, "malformed message");
            }
            Message::Binary(bytes) => match Frame::decode(&bytes) {
                Some(Frame {
                    kind: FrameKind::Input,
                    session,
                    payload,
                }) => {
                    if self.core.input(id, session, payload) {
                        for plugin in &mut self.plugins {
                            plugin.on_input(&mut self.core, session, payload);
                        }
                    }
                    return;
                }
                Some(piece) => match client.joiner.add(&piece) {
                    Some(Ok(json)) => json,
                    Some(Err(())) => return self.core.error(id, "message too large", None),
                    None => return,
                },
                None => return,
            },
            _ => return self.core.refuse(id, "malformed message"),
        };
        let is_known = client.identity.is_some();
        match ClientMessage::decode(&json) {
            Ok(message) if is_known => self.handle(id, message),
            Ok(message) => {
                if self.core.sign_in(id, message) {
                    self.admitted(id);
                }
            }
            Err(_) if !is_known => self.core.refuse(id, "malformed message"),
            Err(Malformed { name }) => {
                let name =
                    name.filter(|name| name.len() <= 40 && name.chars().all(|c| c.is_ascii_alphanumeric()));
                eprintln!(
                    "agenttermd: a message could not be read: {}",
                    name.as_deref().map_or("no message", loggable)
                );
                self.core.error(id, "malformed message", None);
            }
        }
    }

    fn admitted(&mut self, id: ClientId) {
        self.core.welcome(id);
        if self.core.client_has(id, TERMINAL) {
            let views: Vec<_> = self.plugins.iter().flat_map(|plugin| plugin.views()).collect();
            self.core.send_named(id, "views", json!({ "views": views }));
            self.core
                .send_named(id, "networks", json!({ "networks": self.core.networks }));
        }
        for plugin in &mut self.plugins {
            plugin.on_client(&mut self.core, id);
        }
    }

    fn handle(&mut self, id: ClientId, message: ClientMessage) {
        match message {
            ClientMessage::Create(request) => self.create(id, &request),
            ClientMessage::Other { name, body } => match self.takers.get(&name) {
                Some(taker) => self.plugins[*taker].on_message(&mut self.core, id, &name, body),
                None => self.core.not_done_here(id, name),
            },
            message => self.core.handle(id, message),
        }
    }

    fn create(&mut self, id: ClientId, request: &CreateRequest) {
        let core = &mut self.core;
        let cwd = request
            .cwd
            .as_deref()
            .map(files::from_wire)
            .filter(|folder| folder.is_dir());
        let command = request
            .command
            .as_deref()
            .filter(|command| !command.trim().is_empty());
        let size = request.size.clamped();
        let (cols, rows) = cells(size);
        let mut launch = Launch {
            program: core.config.shell.program.clone(),
            args: core.config.shell.arguments(command),
            env: core.environment(core.next_session),
            cwd: cwd.unwrap_or_else(|| core.config.home.clone()),
            cols,
            rows,
        };
        let mut extra = Map::new();
        for plugin in &mut self.plugins {
            extra.extend(plugin.prepare(request, &mut launch));
        }
        let title = request.title.clone().filter(|title| !title.trim().is_empty());
        let fallback = || {
            command
                .and_then(|line| line.split_whitespace().next())
                .map(str::to_owned)
        };
        let session = core.next_session;
        let info = SessionInfo {
            id: session,
            title: title
                .or_else(fallback)
                .unwrap_or_else(|| core.config.shell.title()),
            cwd: files::to_wire(&launch.cwd),
            size,
            created_at: seconds(SystemTime::now()),
            running: None,
            extra,
        };
        match Session::start(info, &launch, core.events.clone()) {
            Ok(mut started) => {
                started.pending_typed = request.typed.clone().filter(|typed| !typed.is_empty());
                core.next_session += 1;
                core.sessions.insert(session, started);
                core.attach(id, session, size, None, None, request.request_id);
                core.broadcast_sessions();
                for plugin in &mut self.plugins {
                    plugin.on_session_start(core, session);
                }
            }
            Err(error) => {
                let program = launch.program.display();
                core.error(
                    id,
                    &format!("{program} could not be started: {error}"),
                    request.request_id,
                );
            }
        }
    }

    fn exited(&mut self, id: SessionId, status: i32) {
        let Some(session) = self.core.sessions.remove(&id) else {
            return;
        };
        for client in session.arbiter.clients() {
            self.core
                .send(*client, &ServerMessage::Exited { session: id, status });
            if let Some(client) = self.core.clients.get_mut(client) {
                client.attached.remove(&id);
                client.behind.remove(&id);
            }
        }
        self.core.broadcast_sessions();
        for plugin in &mut self.plugins {
            plugin.on_session_end(&mut self.core, id, status);
        }
    }
}

/// What plugins may do.
impl Core {
    pub fn home(&self) -> &std::path::Path {
        &self.config.home
    }

    pub fn folders(&self) -> &[String] {
        &self.folders
    }

    pub fn sessions(&self) -> impl Iterator<Item = &SessionInfo> {
        self.sessions.values().map(|session| &session.info)
    }

    /// Everyone that has signed in.
    pub fn clients(&self) -> Vec<ClientId> {
        let signed_in = self
            .clients
            .iter()
            .filter(|(_, client)| client.identity.is_some());
        signed_in.map(|(id, _)| *id).collect()
    }

    /// Whether the client said it can do this. It is sent nothing of a feature it does not have.
    pub fn client_has(&self, client: ClientId, feature: &str) -> bool {
        self.clients
            .get(&client)
            .is_some_and(|client| client.features.has(feature))
    }

    /// Sends a plugin's message.
    pub fn send_named(&mut self, client: ClientId, name: &str, body: Value) {
        self.send_json(client, encode_named(name, body));
    }

    /// Whether the client is a program of this computer's own user, not a paired device.
    pub fn is_owner(&self, client: ClientId) -> bool {
        self.clients
            .get(&client)
            .is_some_and(|client| client.identity == Some(Identity::Local))
    }

    /// Puts a text into a session as pasting does, so that no line of it runs by itself.
    pub fn paste(&self, session: SessionId, text: &str) {
        if let Some(session) = self.sessions.get(&session) {
            session.paste(text);
        }
    }

    /// Types into a session, as a person does.
    pub fn write(&self, session: SessionId, bytes: &[u8]) {
        if let Some(session) = self.sessions.get(&session) {
            session.write(bytes);
        }
    }

    /// Says something of a session to every client; `None` takes it back.
    pub fn describe(&mut self, session: SessionId, field: &str, value: Option<Value>) {
        let Some(session) = self.sessions.get_mut(&session) else {
            return;
        };
        let changed = match value {
            Some(value) => session.info.extra.insert(field.to_owned(), value.clone()) != Some(value),
            None => session.info.extra.remove(field).is_some(),
        };
        if changed {
            self.broadcast_sessions();
        }
    }

    /// Does `work` on a thread of its own, then `done` with its result here.
    pub fn background<T: Send + 'static>(
        &self,
        work: impl FnOnce() -> T + Send + 'static,
        done: impl FnOnce(&mut Self, T) + Send + 'static,
    ) {
        let events = self.events.clone();
        thread::spawn(move || {
            let result = work();
            _ = events.send(Event::Done(Box::new(move |core| done(core, result))));
        });
    }

    pub fn error(&mut self, client: ClientId, text: &str, request: Option<i64>) {
        self.send(
            client,
            &ServerMessage::Error {
                text: text.to_owned(),
                request,
            },
        );
    }
}

impl Core {
    fn send(&mut self, client: ClientId, message: &ServerMessage) {
        self.send_json(client, message.encode());
    }

    fn send_json(&mut self, id: ClientId, json: Vec<u8>) {
        let Some(client) = self.clients.get_mut(&id) else {
            return;
        };
        match split_message(&json, client.next_message) {
            Some(frames) => {
                client.next_message = client.next_message.wrapping_add(1);
                frames
                    .into_iter()
                    .for_each(|frame| client.line.send(Message::Binary(frame)));
            }
            None => client.line.send(Message::Text(json)),
        }
    }

    fn opened(&mut self, id: ClientId, line: Line, is_local: bool) {
        let client = Client {
            line,
            is_local,
            identity: None,
            name: String::new(),
            kind: None,
            features: Features::default(),
            attached: HashSet::new(),
            behind: HashMap::new(),
            joiner: Joiner::new(LARGEST_JOINED),
            next_message: 0,
        };
        self.clients.insert(id, client);
    }

    /// Tells the client why, then lets it go.
    fn refuse(&mut self, id: ClientId, reason: &str) {
        self.error(id, reason, None);
        if let Some(client) = self.clients.get_mut(&id) {
            client.line.close();
        }
    }

    fn sign_in(&mut self, id: ClientId, message: ClientMessage) -> bool {
        let Some(is_local) = self.clients.get(&id).map(|client| client.is_local) else {
            return false;
        };
        let (identity, name, kind, features) = match message {
            ClientMessage::Hello {
                token,
                client,
                kind,
                features,
            } => (
                self.devices
                    .identify(&token, is_local, kind)
                    .ok_or("invalid token"),
                client,
                kind,
                features,
            ),
            ClientMessage::Pair {
                code,
                device,
                kind,
                features,
            } => {
                let paired = match self.devices.pair(&code, &device, kind) {
                    Ok(Some((id, token))) => Ok((id, token)),
                    Ok(None) => Err("invalid pairing code"),
                    Err(error) => {
                        eprintln!("agenttermd: the paired devices could not be saved: {error}");
                        Err("The pairing could not be saved on the computer.")
                    }
                };
                let identity = paired.map(|(device, token)| {
                    // The token is said once, here.
                    self.send(
                        id,
                        &ServerMessage::Paired {
                            device: device.clone(),
                            token,
                        },
                    );
                    Identity::Device(device)
                });
                (identity, device, kind, features)
            }
            _ => (Err("malformed message"), String::new(), None, Features::default()),
        };
        match identity {
            Ok(identity) => {
                let Some(client) = self.clients.get_mut(&id) else {
                    return false;
                };
                client.identity = Some(identity);
                (client.name, client.kind, client.features) = (name, kind, features);
                client.line.admit();
                true
            }
            Err(reason) => {
                self.refuse(id, reason);
                false
            }
        }
    }

    fn welcome(&mut self, id: ClientId) {
        let welcome = ServerMessage::Welcome {
            host: self.config.name.clone(),
            release: self.config.release.clone(),
            features: self.features.clone(),
        };
        self.send(id, &welcome);
        self.send(id, &self.session_list());
        self.send(
            id,
            &ServerMessage::Folders {
                folders: self.folders.clone(),
            },
        );
        self.broadcast_devices();
    }

    fn closed(&mut self, id: ClientId) {
        let Some(client) = self.clients.remove(&id) else {
            return;
        };
        for session in client.attached {
            self.leave(id, session);
        }
        if matches!(client.identity, Some(Identity::Device(_))) {
            self.broadcast_devices();
        }
    }

    fn handle(&mut self, id: ClientId, message: ClientMessage) {
        use ClientMessage as Say;
        match message {
            Say::CreatePairingCode | Say::CancelPairingCode | Say::ListDevices | Say::RevokeDevice { .. }
                if !self.is_owner(id) =>
            {
                self.error(id, "not allowed", None);
            }
            Say::CreatePairingCode => match self.devices.new_code() {
                Ok((code, expires_at)) => self.send(id, &ServerMessage::PairingCode { code, expires_at }),
                Err(error) => self.error(id, &format!("No pairing code could be made: {error}"), None),
            },
            Say::CancelPairingCode => self.devices.cancel_code(),
            Say::ListDevices => self.send(id, &self.device_list()),
            Say::RevokeDevice { id: device } => match self.devices.remove(&device) {
                Ok(true) => {
                    // At once: nothing more is read from it, and nothing waiting is sent.
                    let identity = Some(Identity::Device(device));
                    let removed = self
                        .clients
                        .iter()
                        .filter(|(_, client)| client.identity == identity);
                    for id in removed.map(|(id, _)| *id).collect::<Vec<_>>() {
                        self.closed(id);
                    }
                    self.broadcast_devices();
                }
                Ok(false) => {}
                Err(error) => self.error(id, &format!("The device could not be removed: {error}"), None),
            },
            Say::List => self.send(id, &self.session_list()),
            Say::Attach {
                session,
                size,
                have,
                history,
            } => {
                if self.sessions.contains_key(&session) {
                    self.attach(id, session, size, have, history, None);
                } else {
                    self.error(id, "no such session", None);
                }
            }
            Say::Detach { session } => {
                if let Some(client) = self.clients.get_mut(&id) {
                    client.attached.remove(&session);
                    client.behind.remove(&session);
                }
                self.leave(id, session);
            }
            Say::Resize { session, size } => {
                self.with_attached(id, session, |session| session.arbiter.update(id, size));
            }
            Say::TakeControl { session, size } => {
                self.with_attached(id, session, |session| session.arbiter.take_control(id, size));
            }
            Say::Kill { session } => {
                if let Some(session) = self.sessions.get(&session) {
                    session.hang_up();
                }
            }
            Say::AddFolder { path } => {
                let folder = files::from_wire(&path);
                if !folder.is_dir() {
                    return self.error(id, "That folder is not on this computer.", None);
                }
                let path = files::to_wire(&folder);
                if !self.folders.contains(&path) {
                    self.folders.push(path);
                    self.folders_changed(id);
                }
            }
            Say::RemoveFolder { path } => {
                self.folders.retain(|folder| *folder != path);
                self.folders_changed(id);
            }
            Say::MoveFolder { path, before } => {
                let Some(from) = self.folders.iter().position(|folder| *folder == path) else {
                    return;
                };
                let folder = self.folders.remove(from);
                let to = before.and_then(|before| self.folders.iter().position(|folder| *folder == before));
                self.folders.insert(to.unwrap_or(self.folders.len()), folder);
                self.folders_changed(id);
            }
            Say::ListDirectory { path } => {
                let home = self.config.home.clone();
                self.background(
                    move || files::list_folder(path.as_deref(), &home),
                    move |core, listing| match listing {
                        Ok(listing) => core.send(id, &ServerMessage::Directory { listing }),
                        Err(error) => core.error(id, &format!("That folder cannot be opened: {error}"), None),
                    },
                );
            }
            Say::Hello { .. } | Say::Pair { .. } | Say::Create(_) | Say::Other { .. } => {}
        }
    }

    fn not_done_here(&mut self, id: ClientId, message: String) {
        eprintln!(
            "agenttermd: nothing here does what a client asked: {}",
            loggable(&message)
        );
        let reason = format!("AgentTerm on {} cannot do this.", self.config.name);
        self.send(
            id,
            &ServerMessage::Refused {
                refusal: Refusal { message, reason },
            },
        );
    }

    // Sessions

    fn environment(&self, session: SessionId) -> Vec<(std::ffi::OsString, Option<std::ffi::OsString>)> {
        let set = |name: &str, value: &str| (name.into(), Some(value.into()));
        vec![
            set("TERM", "xterm-256color"),
            set("COLORTERM", "truecolor"),
            set("TERM_PROGRAM", "AgentTerm"),
            // By which a program in the session can say whose it is.
            set("AGENTTERM_SESSION", &session.to_string()),
            set("TERM_PROGRAM_VERSION", &self.config.release),
            // Another terminal's, when the host was started from it.
            ("WT_SESSION".into(), None),
            ("WT_PROFILE_ID".into(), None),
        ]
    }

    fn session_list(&self) -> ServerMessage {
        ServerMessage::Sessions {
            sessions: self
                .sessions
                .values()
                .map(|session| session.info.clone())
                .collect(),
        }
    }

    fn broadcast_sessions(&mut self) {
        let list = self.session_list();
        for client in self.clients() {
            self.send(client, &list);
        }
    }

    fn attach(
        &mut self,
        id: ClientId,
        session: SessionId,
        size: TermSize,
        have: Option<i64>,
        history: Option<i64>,
        request: Option<i64>,
    ) {
        let (Some(found), Some(client)) = (self.sessions.get_mut(&session), self.clients.get_mut(&id)) else {
            return;
        };
        client.attached.insert(session);
        client.behind.remove(&session);
        // Watching is not using: this sets the size only when nobody else is there.
        if found.arbiter.update(id, size)
            && let Some(size) = found.arbiter.size()
        {
            found.resize(size);
        }
        let info = found.info.clone();
        self.send(
            id,
            &ServerMessage::Attached {
                session: info,
                request,
            },
        );
        self.replay(id, session, have, history);
    }

    /// What the client missed since `have`, when that is still kept, or the screen as it is now.
    fn replay(&mut self, id: ClientId, session: SessionId, have: Option<i64>, history: Option<i64>) {
        let Some(found) = self.sessions.get(&session) else {
            return;
        };
        let missed = have
            .filter(|have| *have >= 0)
            .and_then(|have| Some((have, found.output_since(have)?)));
        let (from, above, bytes) = match missed {
            Some((from, bytes)) => (from, None, bytes),
            None => {
                let lines = history.map(|lines| usize::try_from(lines).unwrap_or(0));
                let (screen, above) = found.screen(lines);
                (found.written() - screen.len() as i64, Some(above), screen)
            }
        };
        self.send(id, &ServerMessage::Replaying { session, from, above });
        if let Some(client) = self.clients.get_mut(&id) {
            for payload in bytes.chunks(REPLAY_PIECE) {
                let frame = Frame {
                    kind: FrameKind::Output,
                    session,
                    payload,
                };
                client.line.send(Message::Binary(frame.encode()));
            }
        }
        self.send(id, &ServerMessage::Replayed { session });
        self.announce_size(session);
    }

    fn output(&mut self, id: SessionId, bytes: &[u8]) {
        let Some(session) = self.sessions.get_mut(&id) else {
            return;
        };
        let before = session.written();
        session.record(bytes);
        if let Some(typed) = session.pending_typed.take() {
            let typist = session.typist();
            // Never with Return: the user reads it, then runs it or not.
            let text: String = typed.chars().filter(|c| !matches!(c, '\r' | '\n')).collect();
            thread::spawn(move || {
                thread::sleep(PROMPT_DELAY);
                _ = typist.send(text.into_bytes());
            });
        }
        let frame = Frame {
            kind: FrameKind::Output,
            session: id,
            payload: bytes,
        }
        .encode();
        for client in session.arbiter.clients() {
            let Some(client) = self.clients.get_mut(client) else {
                continue;
            };
            if client.behind.contains_key(&id) {
                continue;
            }
            if client.line.unsent() > MOST_UNSENT {
                client.behind.insert(id, before);
            } else {
                client.line.send(Message::Binary(frame.clone()));
            }
        }
    }

    /// The client took what waited for it: it is sent what it missed meanwhile.
    fn catch_up(&mut self, id: ClientId) {
        let Some(client) = self.clients.get_mut(&id) else {
            return;
        };
        for (session, have) in std::mem::take(&mut client.behind) {
            self.replay(id, session, Some(have), None);
        }
    }

    /// Whether it was typed, by someone who may.
    fn input(&mut self, id: ClientId, session: SessionId, bytes: &[u8]) -> bool {
        if crate::reply::is_reply(bytes) {
            // The client in use answers for all, and answering is not using.
            if let Some(found) = self.sessions.get(&session)
                && found.arbiter.answerer() == Some(id)
            {
                found.write(bytes);
            }
            return false;
        }
        if self.with_attached(id, session, |session| session.arbiter.activity(id))
            && let Some(session) = self.sessions.get(&session)
        {
            session.write(bytes);
            return true;
        }
        false
    }

    /// Lets the client change who uses the session, and applies what comes of it. False when the
    /// client does not have the session open.
    fn with_attached(
        &mut self,
        id: ClientId,
        session: SessionId,
        change: impl FnOnce(&mut Session) -> bool,
    ) -> bool {
        let is_attached = self
            .clients
            .get(&id)
            .is_some_and(|client| client.attached.contains(&session));
        if is_attached {
            self.change_use(session, change);
        }
        is_attached
    }

    /// `change` says whether the size changed. Who drives can change without it.
    fn change_use(&mut self, id: SessionId, change: impl FnOnce(&mut Session) -> bool) {
        let Some(session) = self.sessions.get_mut(&id) else {
            return;
        };
        let before = session.arbiter.driver();
        if change(session)
            && let Some(size) = session.arbiter.size()
        {
            session.resize(size);
        } else if session.arbiter.driver() == before {
            return;
        }
        self.announce_size(id);
    }

    fn leave(&mut self, id: ClientId, session: SessionId) {
        self.change_use(session, |session| session.arbiter.remove(id));
    }

    fn announce_size(&mut self, id: SessionId) {
        let Some(session) = self.sessions.get(&id) else {
            return;
        };
        let (size, driver) = (session.info.size, session.arbiter.driver());
        let used_by = driver
            .and_then(|driver| self.clients.get(&driver))
            .map(|client| SizeDriver {
                name: if client.name.is_empty() {
                    "another device".into()
                } else {
                    client.name.clone()
                },
                kind: client.kind,
            });
        for client in session.arbiter.clients().to_vec() {
            let drives = driver == Some(client);
            let by = used_by.clone().filter(|_| !drives);
            self.send(
                client,
                &ServerMessage::Resized {
                    session: id,
                    size,
                    driver: drives,
                    by,
                },
            );
        }
    }

    // Devices, networks and folders

    fn network_changed(&mut self, name: String, reach: Reach) {
        match &reach {
            Reach::Ready { url } => eprintln!("agenttermd: {name}: devices reach this computer at {url}"),
            Reach::Unavailable { reason } => eprintln!("agenttermd: {name}: {reason}"),
        }
        self.networks.insert(name, reach);
        for client in self.clients() {
            if self.client_has(client, TERMINAL) {
                self.send_named(client, "networks", json!({ "networks": self.networks }));
            }
        }
    }

    fn device_list(&self) -> ServerMessage {
        let connected: HashSet<&str> = self
            .clients
            .values()
            .filter_map(|client| match &client.identity {
                Some(Identity::Device(id)) => Some(id.as_str()),
                _ => None,
            })
            .collect();
        let devices = self.devices.list(|id| connected.contains(id));
        ServerMessage::Devices { devices }
    }

    /// Paired devices are this computer's business only.
    fn broadcast_devices(&mut self) {
        for client in self.clients() {
            if self.is_owner(client) {
                self.send(client, &self.device_list());
            }
        }
    }

    fn folders_changed(&mut self, by: ClientId) {
        let file: PathBuf = self.config.folder.join("folders.json");
        let saved = serde_json::to_vec(&self.folders)
            .map_err(io::Error::from)
            .and_then(|json| files::write(&file, &json));
        if let Err(error) = saved {
            self.error(
                by,
                &format!("The list of folders could not be saved: {error}"),
                None,
            );
        }
        for client in self.clients() {
            self.send(
                client,
                &ServerMessage::Folders {
                    folders: self.folders.clone(),
                },
            );
        }
    }
}

fn load_folders(file: &std::path::Path) -> io::Result<Vec<String>> {
    match fs::read(file) {
        Ok(json) => serde_json::from_slice(&json).map_err(|error| {
            io::Error::new(io::ErrorKind::InvalidData, format!("{}: {error}", file.display()))
        }),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
        Err(error) => Err(error),
    }
}

/// The name of a message, never what it held. A client chose it, so it may be anything.
fn loggable(name: &str) -> &str {
    let is_name = name.len() <= 40 && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '.');
    if is_name { name } else { "(not a name)" }
}
