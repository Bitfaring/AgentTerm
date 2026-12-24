//! Everything the host decides, on one thread, one event after the other. No state has a lock.

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    io,
    sync::mpsc::{Receiver, Sender},
    thread,
    time::{Duration, Instant, SystemTime},
};

use agentterm_plugin::Prepared;
use agentterm_protocol::{
    ClientMessage, CreateRequest, DeviceKind, Features, Frame, FrameKind, Joiner, Malformed, Refusal,
    ServerMessage, SessionId, SessionInfo, SettingsChange, SizeDriver, TERMINAL, TermSize, encode_named,
    split_message, ui::PLUGINS,
};
use agentterm_pty::Launch;
use agentterm_websocket::Message;
use serde_json::{Map, Value, json};

use crate::{
    ClientId, Config, Reach, awake,
    connection::{Line, MOST_UNSENT},
    devices::{Devices, Identity, seconds},
    files,
    plugins::{Asked, Plugins, Start},
    session::{Session, cells},
    settings::{Settings, find as find_shell},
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
        /// The plugin that let it in; `None` on the computer's own port.
        network: Option<String>,
    },
    Received(ClientId, Message),
    CaughtUp(ClientId),
    Closed(ClientId),
    Output(SessionId, Vec<u8>),
    Exited(SessionId, i32),
    /// What work off this thread came to.
    Done(Box<dyn FnOnce(&mut Hub) + Send>),
    /// A plugin has said how the session starts, or takes too long to.
    Prepared(SessionId, Option<Prepared>),
    PluginAsks(Asked),
    PluginFailed {
        start: Start,
        plugin: String,
        reason: String,
    },
    /// Nothing: whoever sends it learns whether the host is still there.
    Tick,
    Stop,
}

struct Client {
    line: Line,
    network: Option<String>,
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

/// A session that waits for its plugin before it starts.
pub struct Launching {
    client: Option<ClientId>,
    request: Option<i64>,
    typed: Option<String>,
    startup: Option<String>,
    pub launch: Launch,
    pub info: SessionInfo,
    /// What its shell says with its folder.
    pub mark: String,
}

pub struct Hub {
    pub config: Config,
    /// The one it has, when the configuration left the choice.
    pub port: u16,
    pub events: Sender<Event>,
    devices: Devices,
    clients: HashMap<ClientId, Client>,
    pub sessions: BTreeMap<SessionId, Session>,
    pub launching: BTreeMap<SessionId, Launching>,
    next_session: SessionId,
    /// How devices reach this computer, by the plugin that lets them in.
    networks: BTreeMap<String, Reach>,
    pub plugins: Plugins,
    settings: Settings,
    is_kept_awake: bool,
}

impl Hub {
    pub fn new(mut config: Config, port: u16, events: Sender<Event>) -> io::Result<Self> {
        let devices = Devices::load(&config.folder)?;
        let settings = Settings::load(&config.folder);
        let included = std::mem::take(&mut config.plugins);
        let plugins = Plugins::load(&config.folder, config.market.take(), included, config.hook.take())?;
        Ok(Self {
            config,
            port,
            events,
            devices,
            clients: HashMap::new(),
            sessions: BTreeMap::new(),
            launching: BTreeMap::new(),
            next_session: 1,
            networks: BTreeMap::new(),
            plugins,
            settings,
            is_kept_awake: false,
        })
    }

    pub fn run(mut self, events: Receiver<Event>) {
        self.start_plugins();
        for event in events {
            match event {
                Event::Opened {
                    client,
                    line,
                    network,
                } => self.opened(client, line, network),
                Event::Received(client, message) => self.received(client, message),
                Event::CaughtUp(client) => self.catch_up(client),
                Event::Closed(client) => self.closed(client),
                Event::Output(session, bytes) => self.output(session, &bytes),
                Event::Exited(session, status) => self.exited(session, status),
                Event::Done(done) => done(&mut self),
                Event::Prepared(session, prepared) => self.prepared(session, prepared),
                Event::PluginAsks(asked) => self.plugin_asks(asked),
                Event::PluginFailed {
                    start,
                    plugin,
                    reason,
                } => self.plugin_failed(&plugin, start, reason),
                Event::Tick => {}
                Event::Stop => break,
            }
        }
        // This program ends after the host does, and would leave behind what still runs then.
        let hanging: Vec<_> = self.sessions.values().map(Session::hang_up).collect();
        // Lets go of what the threads that read the sessions may wait for.
        drop(self);
        let deadline = Instant::now() + LONGEST_STOP;
        while hanging.iter().any(|thread| !thread.is_finished()) && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
    }

    fn received(&mut self, id: ClientId, message: Message) {
        let Some(client) = self.clients.get_mut(&id) else {
            return;
        };
        let json = match message {
            Message::Text(json) => json,
            Message::Binary(_) if client.identity.is_none() => {
                return self.refuse(id, "malformed message");
            }
            Message::Binary(bytes) => match Frame::decode(&bytes) {
                Some(Frame {
                    kind: FrameKind::Input,
                    session,
                    payload,
                }) => {
                    if self.input(id, session, payload) {
                        self.plugins_hear_typed(session, payload);
                    }
                    return;
                }
                Some(piece) => match client.joiner.add(&piece) {
                    Some(Ok(json)) => json,
                    Some(Err(())) => return self.error(id, "message too large", None),
                    None => return,
                },
                None => return,
            },
            _ => return self.refuse(id, "malformed message"),
        };
        let is_known = client.identity.is_some();
        match ClientMessage::decode(&json) {
            Ok(ClientMessage::Create(request)) if is_known => self.create(Some(id), &request),
            Ok(ClientMessage::Other { name, body }) if is_known => {
                if !self.plugin_message(id, &name, body) {
                    self.not_done_here(id, name);
                }
            }
            Ok(message) if is_known => self.handle(id, message),
            Ok(message) => {
                if self.sign_in(id, message) {
                    self.admitted(id);
                }
            }
            Err(_) if !is_known => self.refuse(id, "malformed message"),
            Err(Malformed { name }) => {
                let name =
                    name.filter(|name| name.len() <= 40 && name.chars().all(|c| c.is_ascii_alphanumeric()));
                eprintln!(
                    "agenttermd: a message could not be read: {}",
                    name.as_deref().map_or("no message", loggable)
                );
                self.error(id, "malformed message", None);
            }
        }
    }

    fn admitted(&mut self, id: ClientId) {
        self.welcome(id);
        if self.client_has(id, TERMINAL) {
            self.send_named(id, "networks", json!({ "networks": self.networks }));
        }
        // Before the plugins, which are the last of what is said by itself.
        if self.is_owner(id) {
            let settings = self.settings.told(&self.config.shells);
            self.send(id, &ServerMessage::Settings { settings });
        }
        self.plugins_welcome(id);
    }

    /// Without a client nobody opens it yet.
    pub fn create(&mut self, client: Option<ClientId>, request: &CreateRequest) {
        let cwd = request.cwd.as_deref().filter(|folder| !folder.is_empty());
        let cwd = cwd.map(files::from_wire);
        if let Some(folder) = cwd.as_ref().filter(|folder| !folder.is_dir()) {
            let reason = format!("There is no folder {}.", folder.display());
            match client {
                Some(client) => self.error(client, &reason, request.request_id),
                None => eprintln!("agenttermd: a session was not started: {reason}"),
            }
            return;
        }
        let command = request
            .command
            .as_deref()
            .filter(|command| !command.trim().is_empty());
        let shells = &self.config.shells;
        let shell = match (command, &request.shell) {
            (Some(_), _) => &shells[0],
            (None, None) => self.settings.shell(shells),
            (None, Some(name)) => match find_shell(shells, name) {
                Ok(shell) => shell,
                Err(error) => {
                    match client {
                        Some(client) => self.error(client, &error.to_string(), request.request_id),
                        None => eprintln!("agenttermd: a session was not started: {error}"),
                    }
                    return;
                }
            },
        }
        .clone();
        let size = request.size.clamped();
        let (cols, rows) = cells(size);
        let session = self.next_session;
        self.next_session += 1;
        let mark = match crate::devices::random_token() {
            Ok(mark) => mark,
            Err(error) => {
                eprintln!("agenttermd: a session's folder will not be followed: {error}");
                String::new()
            }
        };
        let mut env = self.environment(session);
        if command.is_none() {
            env.extend(shell.env_to_type_in(&mark));
        }
        let launch = Launch {
            program: shell.program.clone(),
            args: match command {
                Some(command) => shell.to_run(command),
                None => shell.to_type_in(&mark),
            },
            env,
            cwd: cwd.unwrap_or_else(|| self.config.home.clone()),
            cols,
            rows,
        };
        let title = request.title.clone().filter(|title| !title.trim().is_empty());
        let fallback = || {
            command
                .and_then(|line| line.split_whitespace().next())
                .map(str::to_owned)
        };
        let info = SessionInfo {
            id: session,
            title: title.or_else(fallback).unwrap_or_else(|| shell.title()),
            cwd: files::to_wire(&launch.cwd),
            size,
            created_at: seconds(SystemTime::now()),
            running: None,
            extra: Map::new(),
        };
        let folder = info.cwd.clone();
        // Never with Return: the user reads it, then runs it or not.
        let asked = request.typed.iter().flat_map(|typed| typed.chars());
        let mut typed: String = asked.filter(|c| !matches!(c, '\r' | '\n')).collect();
        let mut startup = None;
        if command.is_none() && typed.is_empty() {
            startup = self.settings.startup();
            // One that does not say when it is ready is given a moment.
            if !shell.says_its_folder() {
                typed = startup.take().unwrap_or_default();
            }
        }
        let launching = Launching {
            client,
            request: request.request_id,
            typed: Some(typed).filter(|typed| !typed.is_empty()),
            startup,
            launch,
            info,
            mark,
        };
        match command {
            Some(command) if self.prepare(session, command, &folder) => {
                self.launching.insert(session, launching);
            }
            _ => self.start_session(launching),
        }
    }

    pub fn start_session(&mut self, launching: Launching) {
        let Launching {
            client,
            request,
            typed,
            startup,
            launch,
            info,
            mark,
        } = launching;
        let (session, size) = (info.id, info.size);
        match Session::start(info, mark, &launch, self.events.clone()) {
            Ok(mut started) => {
                started.pending_typed = typed;
                started.pending_startup = startup;
                self.sessions.insert(session, started);
                // First, so that nobody has a session open that is not in their list.
                self.broadcast_sessions();
                if let Some(client) = client {
                    self.attach(client, session, size, None, None, request);
                }
                self.plugins_hear_start(session);
            }
            Err(error) => {
                let program = launch.program.display();
                let reason = format!("{program} could not be started: {error}");
                match client {
                    Some(client) => self.error(client, &reason, request),
                    None => eprintln!("agenttermd: {reason}"),
                }
            }
        }
    }

    /// The size a client has room for, as its other sessions say it.
    pub fn size_of(&self, client: Option<ClientId>) -> TermSize {
        let mut sizes = self.sessions.values().filter_map(|session| {
            let is_its = client.is_some() && session.arbiter.driver() == client;
            is_its.then_some(session.info.size)
        });
        sizes.next_back().unwrap_or(TermSize::DEFAULT)
    }

    fn exited(&mut self, id: SessionId, status: i32) {
        let Some(session) = self.sessions.remove(&id) else {
            return;
        };
        for client in session.arbiter.clients() {
            self.send(*client, &ServerMessage::Exited { session: id, status });
            if let Some(client) = self.clients.get_mut(client) {
                client.attached.remove(&id);
                client.behind.remove(&id);
            }
        }
        self.broadcast_sessions();
        self.plugins_hear_end(id, status);
    }
}

impl Hub {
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
            _ = events.send(Event::Done(Box::new(move |hub| done(hub, result))));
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

impl Hub {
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

    fn opened(&mut self, id: ClientId, line: Line, network: Option<String>) {
        if network.as_ref().is_some_and(|network| !self.has_plugin(network)) {
            return;
        }
        let client = Client {
            line,
            network,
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
        let Some(is_local) = self.clients.get(&id).map(|client| client.network.is_none()) else {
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
            features: Features::new([TERMINAL, PLUGINS]),
        };
        self.send(id, &welcome);
        self.send(id, &self.session_list());
        self.broadcast_devices();
    }

    fn closed(&mut self, id: ClientId) {
        let Some(client) = self.clients.remove(&id) else {
            return;
        };
        for session in client.attached {
            self.leave(id, session);
        }
        self.plugins_client_left(id);
        if matches!(client.identity, Some(Identity::Device(_))) {
            self.broadcast_devices();
        }
    }

    fn handle(&mut self, id: ClientId, message: ClientMessage) {
        use ClientMessage as Say;
        match message {
            Say::CreatePairingCode
            | Say::CancelPairingCode
            | Say::ListDevices
            | Say::RevokeDevice { .. }
            | Say::ChangeSettings { .. }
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
            Say::ChangeSettings { change } => self.change_settings(id, change),
            Say::ListFolders { path } => {
                let path = path.unwrap_or_else(|| files::to_wire(&self.config.home));
                // A drive of the network may take its time.
                self.background(
                    move || files::list_folders(&path),
                    move |hub, found| match found {
                        Ok(listing) => hub.send(id, &ServerMessage::Folders { listing }),
                        Err(error) => hub.error(id, &format!("The folder cannot be opened: {error}"), None),
                    },
                );
            }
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
        let mut environment = vec![
            set("TERM", "xterm-256color"),
            set("COLORTERM", "truecolor"),
            set("TERM_PROGRAM", "AgentTerm"),
            // By which a program in the session can say whose it is.
            set("AGENTTERM_SESSION", &session.to_string()),
            set("TERM_PROGRAM_VERSION", &self.config.release),
            // Another terminal's, when the host was started from it.
            ("WT_SESSION".into(), None),
            ("WT_PROFILE_ID".into(), None),
        ];
        // A host that macOS starts has none, and programs then write `?` for all but plain letters.
        let is_set = |name| std::env::var_os(name).is_some_and(|value| !value.is_empty());
        if cfg!(unix) && !["LC_ALL", "LC_CTYPE", "LANG"].into_iter().any(is_set) {
            let is_mac = cfg!(target_os = "macos");
            environment.push(set("LANG", if is_mac { "en_US.UTF-8" } else { "C.UTF-8" }));
        }
        environment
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
        self.stay_awake();
    }

    fn stay_awake(&mut self) {
        let is_wanted = self.settings.keeps_awake() && !self.sessions.is_empty();
        if is_wanted == self.is_kept_awake {
            return;
        }
        if awake::set(is_wanted) {
            self.is_kept_awake = is_wanted;
        } else {
            self.tell_owners(&ServerMessage::Error {
                text: "The system does not let the computer be kept awake.".into(),
                request: None,
            });
        }
    }

    fn tell_owners(&mut self, message: &ServerMessage) {
        for client in self.clients() {
            if self.is_owner(client) {
                self.send(client, message);
            }
        }
    }

    fn change_settings(&mut self, id: ClientId, change: SettingsChange) {
        match self.settings.change(change, &self.config.shells) {
            Ok(()) => {
                let settings = self.settings.told(&self.config.shells);
                self.tell_owners(&ServerMessage::Settings { settings });
                self.stay_awake();
            }
            Err(error) => self.error(id, &format!("The settings were not changed: {error}"), None),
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
        let (rang, is_elsewhere) = session.record(bytes);
        self.plugins_hear_rang(id, rang);
        if is_elsewhere {
            self.broadcast_sessions();
            self.plugins_hear_move(id);
        }
        let Some(session) = self.sessions.get_mut(&id) else {
            return;
        };
        if let Some(typed) = session.pending_typed.take() {
            let typist = session.typist();
            thread::spawn(move || {
                thread::sleep(PROMPT_DELAY);
                _ = typist.send(typed.into_bytes());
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

    // Devices and networks

    pub fn network_changed(&mut self, name: String, reach: Reach) {
        if self.networks.get(&name) == Some(&reach) {
            return;
        }
        match &reach {
            Reach::Ready { url } => eprintln!("agenttermd: {name}: devices reach this computer at {url}"),
            Reach::Unavailable { reason } => eprintln!("agenttermd: {name}: {reason}"),
        }
        self.networks.insert(name, reach);
        self.tell_networks();
    }

    /// Nobody comes in through it any more, and who did is let go.
    pub fn network_gone(&mut self, name: &str) {
        let is_its = |client: &Client| client.network.as_deref() == Some(name);
        let through = self.clients.iter().filter(|(_, client)| is_its(client));
        for client in through.map(|(id, _)| *id).collect::<Vec<_>>() {
            self.closed(client);
        }
        if self.networks.remove(name).is_some() {
            self.tell_networks();
        }
    }

    fn tell_networks(&mut self) {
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
}

/// The name of a message, never what it held. A client chose it, so it may be anything.
fn loggable(name: &str) -> &str {
    let is_name = name.len() <= 40 && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '.');
    if is_name { name } else { "(not a name)" }
}
