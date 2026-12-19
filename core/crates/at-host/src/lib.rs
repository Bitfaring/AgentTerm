//! Remote access to a desktop's sessions (DESIGN section 9): the listener on the Tailscale address,
//! pairing, the devices, and the screen sync with each client.
//!
//! No async runtime: one thread accepts, and each connection has a thread that waits in `poll` on
//! its socket and a wake pipe. A session's watcher wakes the connections viewing it; a connection
//! that wakes builds a frame from the screen as it is then, and only when the client has drawn the
//! one before (principle 3: the latest state, never a backlog).

mod devices;
mod frames;
mod sha256;
pub mod tailscale;
mod wake;

use std::collections::HashMap;
use std::io;
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream};
use std::os::fd::AsRawFd;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use at_proto::{ClientMessage, HostMessage, PROTOCOL, error};
use at_session::{Event, SessionHandle};
use at_vt::{GridSize, KeyAction, KeyInput};
use tungstenite::protocol::WebSocketConfig;
use tungstenite::{Message, WebSocket};

pub use devices::Device;
use devices::{DeviceStore, constant_time_eq};
use wake::{Waker, poll};

/// Not v1's 7717, so the two never answer each other (DESIGN section 9).
pub const DEFAULT_PORT: u16 = 7720;
/// The driver number of the desktop's own window.
pub const LOCAL: u64 = 0;

const SIGN_IN_TIMEOUT: Duration = Duration::from_secs(10);
const PAIRING_LIFETIME: Duration = Duration::from_secs(5 * 60);
/// Wrong codes a pairing window takes before it closes: six digits are not guessed in five tries.
const PAIRING_ATTEMPTS: u32 = 5;
const PING_INTERVAL: Duration = Duration::from_secs(30);
/// A driver's size reports are applied this long after the last one (DESIGN section 9).
const RESIZE_DEBOUNCE: Duration = Duration::from_millis(120);
/// A client sends keys and short texts; a paste is the largest thing it sends.
const MAX_INCOMING_MESSAGE: usize = 4 << 20;
const CONNECTION_STACK: usize = 256 * 1024;
const DEVICES_FILE: &str = "devices.tsv";
const HOST_ID_FILE: &str = "host-id";
/// Held while a copy of the app hosts: one host per machine and build (DESIGN section 2).
const LOCK_FILE: &str = "host.lock";
const HOST_ID_BYTES: usize = 16;

#[derive(Clone, Debug)]
pub enum Listen {
    /// The machine's Tailscale address, and nothing else (DESIGN section 9).
    Tailscale,
    /// Any address: for tests on loopback.
    Address(IpAddr),
}

#[derive(Clone, Debug)]
pub struct Config {
    /// Where the devices file is kept.
    pub folder: PathBuf,
    /// The name clients show for this machine.
    pub host_name: String,
    pub port: u16,
    pub listen: Listen,
}

/// What the host asks of the desktop app. Called from connection threads: the app moves the work
/// to its own thread.
pub trait Desktop: Send + Sync + 'static {
    /// A client asked for a new tab; the app adds its session with `Host::add_session`.
    fn open_tab(&self, cols: u16, rows: u16);
    fn close_tab(&self, session: u64);
    /// A device paired, signed in or left: the devices or the connected clients changed.
    fn devices_changed(&self);
    /// A client took a session's grid, or gave it back.
    fn driver_changed(&self, _session: u64) {}
}

struct Pairing {
    code: String,
    expires: Instant,
    wrong: u32,
}

struct Tab {
    session: u64,
    handle: SessionHandle,
    watch: Option<u64>,
}

/// What the host and a connection's thread share about the connection.
struct Client {
    id: u64,
    waker: Waker,
    /// Set when woken, cleared by the thread: one pipe write however many events come.
    woken: AtomicBool,
    tabs_changed: AtomicBool,
    sizes_changed: AtomicBool,
    closing: AtomicBool,
    attached: Mutex<Vec<u64>>,
    /// The token hash of the device signed in on it.
    device: Mutex<String>,
}

impl Client {
    fn wake(&self) {
        if !self.woken.swap(true, Ordering::AcqRel) {
            self.waker.wake();
        }
    }

    fn views(&self, session: u64) -> bool {
        lock(&self.attached).contains(&session)
    }
}

struct Inner {
    config: Config,
    host_id: String,
    desktop: Box<dyn Desktop>,
    devices: Mutex<DeviceStore>,
    pairing: Mutex<Option<Pairing>>,
    tabs: Mutex<Vec<Tab>>,
    clients: Mutex<Vec<Arc<Client>>>,
    /// Who sets each session's grid: a client's number, or `LOCAL`. Absent is `LOCAL`.
    drivers: Mutex<HashMap<u64, u64>>,
    next_client: AtomicU64,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    // A connection thread that panicked leaves the data as it was: go on with it.
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl Inner {
    fn clients(&self) -> Vec<Arc<Client>> {
        lock(&self.clients).clone()
    }

    fn session_event(&self, session: u64, event: Event) {
        for client in self.clients() {
            match event {
                Event::Changed => {
                    if client.views(session) {
                        client.wake();
                    }
                }
                Event::TitleChanged | Event::Exited => {
                    client.tabs_changed.store(true, Ordering::Release);
                    client.wake();
                }
            }
        }
    }

    fn tabs_changed(&self) {
        for client in self.clients() {
            client.tabs_changed.store(true, Ordering::Release);
            client.wake();
        }
    }

    fn handle(&self, session: u64) -> Option<SessionHandle> {
        lock(&self.tabs)
            .iter()
            .find(|tab| tab.session == session)
            .map(|tab| tab.handle.clone())
    }

    fn driver(&self, session: u64) -> u64 {
        lock(&self.drivers).get(&session).copied().unwrap_or(LOCAL)
    }

    fn set_driver(&self, session: u64, driver: u64) {
        let before = lock(&self.drivers).insert(session, driver).unwrap_or(LOCAL);
        if before == driver {
            return;
        }
        self.desktop.driver_changed(session);
        for client in self.clients() {
            if client.views(session) {
                client.sizes_changed.store(true, Ordering::Release);
                client.wake();
            }
        }
    }

    fn sizes_changed(&self, session: u64) {
        for client in self.clients() {
            if client.views(session) {
                client.sizes_changed.store(true, Ordering::Release);
                client.wake();
            }
        }
    }
}

pub struct Host {
    inner: Arc<Inner>,
    address: SocketAddr,
    stop: Arc<Waker>,
    accept: Option<JoinHandle<()>>,
    /// Held for as long as this copy hosts; the system lets go of it if the app dies.
    _lock: std::fs::File,
}

fn take_host_lock(folder: &std::path::Path) -> io::Result<std::fs::File> {
    let file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(folder.join(LOCK_FILE))?;
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        let error = io::Error::last_os_error();
        if error.kind() == io::ErrorKind::WouldBlock {
            return Err(io::Error::new(
                io::ErrorKind::ResourceBusy,
                "another copy of the app is the host",
            ));
        }
        return Err(error);
    }
    Ok(file)
}

/// The machine's id, made the first time and kept.
fn load_host_id(folder: &std::path::Path) -> io::Result<String> {
    let path = folder.join(HOST_ID_FILE);
    if let Ok(id) = std::fs::read_to_string(&path) {
        let id = id.trim();
        if id.len() == HOST_ID_BYTES * 2 && id.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Ok(id.to_owned());
        }
    }
    let mut bytes = [0u8; HOST_ID_BYTES];
    devices::random_bytes(&mut bytes)?;
    let id = sha256::hex(&bytes);
    std::fs::write(&path, format!("{id}\n"))?;
    Ok(id)
}

impl Host {
    /// Starts listening. Fails with `ResourceBusy` when another copy of the app hosts from the
    /// same folder, `NotFound` when Tailscale is not connected (for `Listen::Tailscale`), and
    /// `AddrInUse` when something else has the port.
    pub fn start(config: Config, desktop: Box<dyn Desktop>) -> io::Result<Self> {
        std::fs::create_dir_all(&config.folder)?;
        let lock = take_host_lock(&config.folder)?;
        let host_id = load_host_id(&config.folder)?;
        let ip = match config.listen {
            Listen::Tailscale => IpAddr::V4(tailscale::address().ok_or_else(|| {
                io::Error::new(io::ErrorKind::NotFound, "Tailscale is not connected")
            })?),
            Listen::Address(ip) => ip,
        };
        let listener = TcpListener::bind((ip, config.port))?;
        listener.set_nonblocking(true)?;
        let address = listener.local_addr()?;
        let devices = DeviceStore::open(config.folder.join(DEVICES_FILE))?;
        let inner = Arc::new(Inner {
            config,
            host_id,
            desktop,
            devices: Mutex::new(devices),
            pairing: Mutex::new(None),
            tabs: Mutex::new(Vec::new()),
            clients: Mutex::new(Vec::new()),
            drivers: Mutex::new(HashMap::new()),
            next_client: AtomicU64::new(1),
        });
        let stop = Arc::new(Waker::new()?);
        let accept = {
            let inner = inner.clone();
            let stop = stop.clone();
            std::thread::Builder::new()
                .name("at-host accept".into())
                .stack_size(CONNECTION_STACK)
                .spawn(move || accept_loop(&inner, &listener, &stop))?
        };
        Ok(Self {
            inner,
            address,
            stop,
            accept: Some(accept),
            _lock: lock,
        })
    }

    /// The machine's id, as clients are told it.
    pub fn host_id(&self) -> &str {
        &self.inner.host_id
    }

    pub fn address(&self) -> SocketAddr {
        self.address
    }

    /// Makes a session reachable by clients under the number `session`.
    pub fn add_session(&self, session: u64, handle: SessionHandle) {
        let weak: Weak<Inner> = Arc::downgrade(&self.inner);
        let watch = handle.watch(Arc::new(move |event| {
            if let Some(inner) = weak.upgrade() {
                inner.session_event(session, event);
            }
        }));
        lock(&self.inner.tabs).push(Tab {
            session,
            handle,
            watch,
        });
        self.inner.tabs_changed();
    }

    pub fn remove_session(&self, session: u64) {
        let removed: Vec<Tab> = {
            let mut tabs = lock(&self.inner.tabs);
            let (removed, kept) = tabs.drain(..).partition(|tab| tab.session == session);
            *tabs = kept;
            removed
        };
        for tab in removed {
            if let Some(watch) = tab.watch {
                tab.handle.unwatch(watch);
            }
        }
        lock(&self.inner.drivers).remove(&session);
        self.inner.tabs_changed();
    }

    /// The desktop's own window was typed in: it sets the grid again, and clients stop driving.
    pub fn local_took_control(&self, session: u64) {
        self.inner.set_driver(session, LOCAL);
    }

    /// Whether a client sets the session's grid now (the window then shows the client's grid).
    pub fn is_driven_remotely(&self, session: u64) -> bool {
        self.inner.driver(session) != LOCAL
    }

    /// Opens pairing: a new code, good once, for five minutes, while `stop_pairing` is not called.
    pub fn start_pairing(&self) -> io::Result<String> {
        let code = devices::new_pairing_code()?;
        *lock(&self.inner.pairing) = Some(Pairing {
            code: code.clone(),
            expires: Instant::now() + PAIRING_LIFETIME,
            wrong: 0,
        });
        Ok(code)
    }

    pub fn stop_pairing(&self) {
        *lock(&self.inner.pairing) = None;
    }

    pub fn devices(&self) -> Vec<Device> {
        lock(&self.inner.devices).devices().to_vec()
    }

    /// Forgets a device and closes its connections.
    pub fn remove_device(&self, token_hash: &str) -> io::Result<bool> {
        let removed = lock(&self.inner.devices).remove(token_hash)?;
        for client in self.inner.clients() {
            if *lock(&client.device) == token_hash {
                client.closing.store(true, Ordering::Release);
                client.wake();
            }
        }
        Ok(removed)
    }

    /// How many clients are connected and signed in.
    pub fn client_count(&self) -> usize {
        lock(&self.inner.clients).len()
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        self.stop.wake();
        if let Some(accept) = self.accept.take() {
            let _ = accept.join();
        }
        for client in self.inner.clients() {
            client.closing.store(true, Ordering::Release);
            client.wake();
        }
        for tab in lock(&self.inner.tabs).drain(..) {
            if let Some(watch) = tab.watch {
                tab.handle.unwatch(watch);
            }
        }
    }
}

fn accept_loop(inner: &Arc<Inner>, listener: &TcpListener, stop: &Waker) {
    loop {
        let ready = match poll(
            &[
                (listener.as_raw_fd(), libc::POLLIN),
                (stop.fd(), libc::POLLIN),
            ],
            -1,
        ) {
            Ok(ready) => ready,
            Err(error) => {
                eprintln!("at-host: waiting for connections failed: {error}");
                return;
            }
        };
        if ready[1] != 0 {
            return;
        }
        loop {
            match listener.accept() {
                Ok((stream, peer)) => {
                    let inner = inner.clone();
                    let spawned = std::thread::Builder::new()
                        .name("at-host connection".into())
                        .stack_size(CONNECTION_STACK)
                        .spawn(move || {
                            if let Err(error) = serve(&inner, stream) {
                                eprintln!("at-host: connection from {peer} ended: {error}");
                            }
                        });
                    if let Err(error) = spawned {
                        eprintln!("at-host: no thread for a connection: {error}");
                    }
                }
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                Err(error) => {
                    eprintln!("at-host: accepting a connection failed: {error}");
                    break;
                }
            }
        }
    }
}

type Socket = WebSocket<TcpStream>;

fn websocket_config() -> WebSocketConfig {
    WebSocketConfig::default()
        .max_message_size(Some(MAX_INCOMING_MESSAGE))
        .max_frame_size(Some(MAX_INCOMING_MESSAGE))
}

fn io_error(error: tungstenite::Error) -> io::Error {
    match error {
        tungstenite::Error::Io(error) => error,
        other => io::Error::other(other.to_string()),
    }
}

fn is_would_block(error: &tungstenite::Error) -> bool {
    matches!(error, tungstenite::Error::Io(error) if error.kind() == io::ErrorKind::WouldBlock)
}

/// The first part of a connection, blocking with a deadline: the handshake and the sign-in.
fn sign_in(inner: &Inner, stream: TcpStream) -> io::Result<Option<(Socket, String)>> {
    let deadline = Instant::now() + SIGN_IN_TIMEOUT;
    // Accepted sockets take the listener's non-blocking mode on BSD and macOS.
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(SIGN_IN_TIMEOUT))?;
    stream.set_write_timeout(Some(SIGN_IN_TIMEOUT))?;
    stream.set_nodelay(true)?;
    let reject_browsers =
        |request: &tungstenite::handshake::server::Request,
         response: tungstenite::handshake::server::Response| {
            // Browsers send an Origin; their client and the checks it needs come in M3.
            if request.headers().contains_key("origin") {
                let mut refusal = tungstenite::handshake::server::ErrorResponse::new(Some(
                    "browsers are not served yet".into(),
                ));
                *refusal.status_mut() = tungstenite::http::StatusCode::FORBIDDEN;
                return Err(refusal);
            }
            Ok(response)
        };
    let mut socket =
        tungstenite::accept_hdr_with_config(stream, reject_browsers, Some(websocket_config()))
            .map_err(|error| io::Error::other(error.to_string()))?;

    let first = loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Ok(None);
        }
        socket.get_mut().set_read_timeout(Some(left))?;
        match socket.read() {
            Ok(Message::Binary(bytes)) => break bytes,
            Ok(Message::Close(_)) => return Ok(None),
            Ok(_) => continue,
            Err(error) if is_would_block(&error) => return Ok(None),
            Err(error) => return Err(io_error(error)),
        }
    };
    let mut reply = Vec::new();
    let device_hash = match ClientMessage::decode(&first) {
        Ok(ClientMessage::Hello {
            protocol, token, ..
        }) => {
            if protocol != PROTOCOL {
                refuse(
                    &mut socket,
                    error::PROTOCOL,
                    "this host speaks another protocol",
                );
                return Ok(None);
            }
            let Some(device) = lock(&inner.devices).sign_in(token) else {
                refuse(
                    &mut socket,
                    error::UNKNOWN_DEVICE,
                    "this device is not paired",
                );
                return Ok(None);
            };
            inner.desktop.devices_changed();
            device.token_hash
        }
        Ok(ClientMessage::Pair { code, device }) => {
            if !take_pairing_code(inner, code) {
                refuse(
                    &mut socket,
                    error::WRONG_CODE,
                    "wrong or expired pairing code",
                );
                return Ok(None);
            }
            let token = lock(&inner.devices).pair(device.name, device.kind.name())?;
            inner.desktop.devices_changed();
            HostMessage::Paired { token: &token }.encode(&mut reply);
            send(&mut socket, std::mem::take(&mut reply)).map_err(io_error)?;
            devices::hash_token(&token)
        }
        _ => {
            refuse(&mut socket, error::PROTOCOL, "expected pair or hello");
            return Ok(None);
        }
    };
    HostMessage::Welcome {
        protocol: PROTOCOL,
        host: &inner.config.host_name,
        host_id: &inner.host_id,
    }
    .encode(&mut reply);
    send(&mut socket, reply).map_err(io_error)?;
    Ok(Some((socket, device_hash)))
}

fn take_pairing_code(inner: &Inner, code: &str) -> bool {
    let mut pairing = lock(&inner.pairing);
    let Some(open) = pairing.as_mut() else {
        return false;
    };
    if Instant::now() >= open.expires {
        *pairing = None;
        return false;
    }
    if constant_time_eq(open.code.as_bytes(), code.as_bytes()) {
        *pairing = None;
        return true;
    }
    open.wrong += 1;
    if open.wrong >= PAIRING_ATTEMPTS {
        *pairing = None;
    }
    false
}

fn refuse(socket: &mut Socket, code: u16, words: &str) {
    let mut bytes = Vec::new();
    HostMessage::Error { code, words }.encode(&mut bytes);
    let _ = send(socket, bytes);
    let _ = socket.close(None);
    let _ = socket.flush();
}

fn send(socket: &mut Socket, bytes: Vec<u8>) -> Result<(), tungstenite::Error> {
    socket.send(Message::Binary(bytes.into()))
}

/// A session a client views.
struct Attachment {
    session: u64,
    handle: SessionHandle,
    /// What the client has drawn: the screen's epoch and generation.
    epoch: u32,
    generation: u64,
    /// The frame sent and not acknowledged yet, as (epoch, generation).
    in_flight: Option<(u32, u64)>,
    /// The grid that fits the client.
    wanted: GridSize,
    /// When the client's size report is to be applied, if it drives.
    resize_due: Option<Instant>,
    /// The last `resized` sent: size and whether it drove.
    told: Option<(GridSize, bool)>,
    ended: bool,
}

struct Connection<'a> {
    inner: &'a Inner,
    client: Arc<Client>,
    socket: Socket,
    attachments: Vec<Attachment>,
    needs_flush: bool,
    last_sent: Instant,
    scratch: frames::Scratch,
}

fn serve(inner: &Arc<Inner>, stream: TcpStream) -> io::Result<()> {
    let Some((socket, device)) = sign_in(inner, stream)? else {
        return Ok(());
    };
    socket.get_ref().set_nonblocking(true)?;
    let client = Arc::new(Client {
        id: inner.next_client.fetch_add(1, Ordering::Relaxed),
        waker: Waker::new()?,
        woken: AtomicBool::new(false),
        tabs_changed: AtomicBool::new(false),
        sizes_changed: AtomicBool::new(false),
        closing: AtomicBool::new(false),
        attached: Mutex::new(Vec::new()),
        device: Mutex::new(device),
    });
    lock(&inner.clients).push(client.clone());
    inner.desktop.devices_changed();
    let mut connection = Connection {
        inner,
        client: client.clone(),
        socket,
        attachments: Vec::new(),
        needs_flush: false,
        last_sent: Instant::now(),
        scratch: frames::Scratch::default(),
    };
    let result = connection.run();
    lock(&inner.clients).retain(|other| other.id != client.id);
    // Clients that drove a session give the grid back to the window.
    let mut given_back = Vec::new();
    lock(&inner.drivers).retain(|session, driver| {
        let keep = *driver != client.id;
        if !keep {
            given_back.push(*session);
        }
        keep
    });
    for session in given_back {
        inner.desktop.driver_changed(session);
    }
    inner.desktop.devices_changed();
    result
}

impl Connection<'_> {
    fn run(&mut self) -> io::Result<()> {
        loop {
            if self.client.closing.load(Ordering::Acquire) {
                let _ = self.socket.close(None);
                let _ = self.socket.flush();
                return Ok(());
            }
            let now = Instant::now();
            let mut timeout = PING_INTERVAL.saturating_sub(now - self.last_sent);
            for attachment in &self.attachments {
                if let Some(due) = attachment.resize_due {
                    timeout = timeout.min(due.saturating_duration_since(now));
                }
            }
            let socket_events = libc::POLLIN | if self.needs_flush { libc::POLLOUT } else { 0 };
            let ready = poll(
                &[
                    (self.socket.get_ref().as_raw_fd(), socket_events),
                    (self.client.waker.fd(), libc::POLLIN),
                ],
                timeout.as_millis().min(i32::MAX as u128) as i32,
            )?;
            if ready[1] != 0 {
                self.client.waker.drain();
                self.client.woken.store(false, Ordering::Release);
            }
            if ready[0] & (libc::POLLIN | libc::POLLHUP | libc::POLLERR) != 0
                && !self.read_messages()?
            {
                return Ok(());
            }
            self.apply_due_resizes();
            self.send_updates()?;
            if self.last_sent.elapsed() >= PING_INTERVAL {
                self.write(Message::Ping(Default::default()))?;
            }
            self.flush()?;
        }
    }

    /// Reads what has arrived; false when the client closed.
    fn read_messages(&mut self) -> io::Result<bool> {
        loop {
            match self.socket.read() {
                Ok(Message::Binary(bytes)) => match ClientMessage::decode(&bytes) {
                    Ok(message) => self.handle(message)?,
                    Err(error) => {
                        let mut reply = Vec::new();
                        HostMessage::Error {
                            code: error::PROTOCOL,
                            words: &error.to_string(),
                        }
                        .encode(&mut reply);
                        self.write_bytes(reply)?;
                    }
                },
                Ok(Message::Close(_)) => return Ok(false),
                Ok(_) => {}
                Err(error) if is_would_block(&error) => return Ok(true),
                Err(tungstenite::Error::ConnectionClosed | tungstenite::Error::AlreadyClosed) => {
                    return Ok(false);
                }
                // A phone that sleeps or changes network drops the connection without a goodbye:
                // an ordinary end, not an error.
                Err(tungstenite::Error::Protocol(
                    tungstenite::error::ProtocolError::ResetWithoutClosingHandshake,
                )) => return Ok(false),
                Err(error) => return Err(io_error(error)),
            }
        }
    }

    fn attachment(&mut self, session: u64) -> Option<&mut Attachment> {
        self.attachments
            .iter_mut()
            .find(|attachment| attachment.session == session)
    }

    fn handle(&mut self, message: ClientMessage<'_>) -> io::Result<()> {
        match message {
            ClientMessage::Pair { .. } | ClientMessage::Hello { .. } => {}
            ClientMessage::List => self.client.tabs_changed.store(true, Ordering::Release),
            ClientMessage::Open { cols, rows } => self.inner.desktop.open_tab(cols, rows),
            ClientMessage::Close { session } => self.inner.desktop.close_tab(session),
            ClientMessage::Attach {
                session,
                cols,
                rows,
            } => {
                let Some(handle) = self.inner.handle(session) else {
                    return self.error(error::NO_SUCH_SESSION, "no such session");
                };
                self.attachments
                    .retain(|attachment| attachment.session != session);
                self.attachments.push(Attachment {
                    session,
                    handle,
                    epoch: u32::MAX,
                    generation: 0,
                    in_flight: None,
                    wanted: GridSize { cols, rows },
                    resize_due: None,
                    told: None,
                    ended: false,
                });
                let mut attached = lock(&self.client.attached);
                if !attached.contains(&session) {
                    attached.push(session);
                }
            }
            ClientMessage::Detach { session } => self.detach(session),
            ClientMessage::Ack {
                session,
                generation,
            } => {
                if let Some(attachment) = self.attachment(session)
                    && let Some((epoch, sent)) = attachment.in_flight
                    && sent == generation
                {
                    attachment.epoch = epoch;
                    attachment.generation = generation;
                    attachment.in_flight = None;
                }
            }
            ClientMessage::Key {
                session,
                key,
                mods,
                action,
                text,
            } => {
                let Some(handle) = self.take_control(session, None) else {
                    return Ok(());
                };
                let mut unshifted = text.chars();
                let unshifted = match (unshifted.next(), unshifted.next()) {
                    (Some(c), None) => c.to_lowercase().next().map_or(0, u32::from),
                    _ => 0,
                };
                handle.key(&KeyInput {
                    key: at_vt::key_from_w3c(key),
                    mods,
                    consumed_mods: 0,
                    action: match action {
                        at_proto::KeyAction::Release => KeyAction::Release,
                        at_proto::KeyAction::Press => KeyAction::Press,
                        at_proto::KeyAction::Repeat => KeyAction::Repeat,
                    },
                    text,
                    unshifted,
                    composing: false,
                });
            }
            ClientMessage::Text {
                session,
                text,
                paste,
            } => {
                if let Some(handle) = self.take_control(session, None) {
                    if paste {
                        handle.paste(text);
                    } else {
                        handle.text(text);
                    }
                }
            }
            ClientMessage::Submit { session, text } => {
                if let Some(handle) = self.take_control(session, None) {
                    handle.text(text);
                    press_return(&handle);
                }
            }
            ClientMessage::Resize {
                session,
                cols,
                rows,
            } => {
                let drives = self.inner.driver(session) == self.client.id;
                if let Some(attachment) = self.attachment(session) {
                    attachment.wanted = GridSize { cols, rows };
                    if drives {
                        attachment.resize_due = Some(Instant::now() + RESIZE_DEBOUNCE);
                    }
                }
            }
            ClientMessage::TakeControl {
                session,
                cols,
                rows,
            } => {
                self.take_control(session, Some(GridSize { cols, rows }));
            }
            // Earlier lines come with `rows` (DESIGN section 9), which the iPhone app brings;
            // the emulator's one viewport is never moved for a client.
            ClientMessage::Scroll { .. } => {}
        }
        Ok(())
    }

    /// The client is being used: it drives the session's grid from now.
    fn take_control(&mut self, session: u64, size: Option<GridSize>) -> Option<SessionHandle> {
        let id = self.client.id;
        let attachment = self.attachment(session)?;
        if let Some(size) = size {
            attachment.wanted = size;
        }
        let handle = attachment.handle.clone();
        let wanted = attachment.wanted;
        if self.inner.driver(session) != id || size.is_some() {
            self.inner.set_driver(session, id);
            self.resize(&handle, session, wanted);
        }
        Some(handle)
    }

    fn resize(&self, handle: &SessionHandle, session: u64, size: GridSize) {
        if size.cols == 0 || size.rows == 0 || handle.size() == Some(size) {
            return;
        }
        if let Err(error) = handle.resize(size) {
            eprintln!("at-host: resizing session {session} failed: {error}");
        }
        self.inner.sizes_changed(session);
    }

    fn apply_due_resizes(&mut self) {
        let now = Instant::now();
        let mut due = Vec::new();
        for attachment in &mut self.attachments {
            if attachment.resize_due.is_some_and(|at| at <= now) {
                attachment.resize_due = None;
                due.push((
                    attachment.handle.clone(),
                    attachment.session,
                    attachment.wanted,
                ));
            }
        }
        for (handle, session, size) in due {
            if self.inner.driver(session) == self.client.id {
                self.resize(&handle, session, size);
            }
        }
    }

    fn detach(&mut self, session: u64) {
        self.attachments
            .retain(|attachment| attachment.session != session);
        lock(&self.client.attached).retain(|attached| *attached != session);
    }

    fn error(&mut self, code: u16, words: &str) -> io::Result<()> {
        let mut bytes = Vec::new();
        HostMessage::Error { code, words }.encode(&mut bytes);
        self.write_bytes(bytes)
    }

    fn send_updates(&mut self) -> io::Result<()> {
        if self.client.tabs_changed.swap(false, Ordering::AcqRel) {
            let mut bytes = Vec::new();
            let tabs: Vec<(u64, String, GridSize)> = lock(&self.inner.tabs)
                .iter()
                .filter(|tab| tab.handle.is_open())
                .map(|tab| {
                    (
                        tab.session,
                        tab.handle.title().unwrap_or_default(),
                        tab.handle.size().unwrap_or_default(),
                    )
                })
                .collect();
            at_proto::encode_tabs(
                &mut bytes,
                tabs.iter().map(|(session, title, size)| at_proto::Tab {
                    session: *session,
                    title,
                    cols: size.cols,
                    rows: size.rows,
                }),
            );
            self.write_bytes(bytes)?;
        }
        let sizes_changed = self.client.sizes_changed.swap(false, Ordering::AcqRel);
        for index in 0..self.attachments.len() {
            self.update_attachment(index, sizes_changed)?;
        }
        let ended: Vec<u64> = self
            .attachments
            .iter()
            .filter(|attachment| attachment.ended)
            .map(|attachment| attachment.session)
            .collect();
        for session in ended {
            self.detach(session);
        }
        Ok(())
    }

    fn update_attachment(&mut self, index: usize, sizes_changed: bool) -> io::Result<()> {
        let client = self.client.id;
        let attachment = &mut self.attachments[index];
        if !attachment.handle.is_open() || attachment.handle.exit_status().is_some() {
            // A signal is sent as its number, negated, as shells report it.
            let code = match attachment.handle.exit_status() {
                Some(at_session::ExitStatus::Code(code)) => code,
                Some(at_session::ExitStatus::Signal(signal)) => -signal,
                None => -1,
            };
            attachment.ended = true;
            let mut bytes = Vec::new();
            HostMessage::Ended {
                session: attachment.session,
                code,
            }
            .encode(&mut bytes);
            return self.write_bytes(bytes);
        }
        let mut out = Vec::new();
        if sizes_changed || attachment.told.is_none() {
            let size = attachment.handle.size().unwrap_or_default();
            let driving = self.inner.driver(attachment.session) == client;
            if attachment.told != Some((size, driving)) {
                attachment.told = Some((size, driving));
                HostMessage::Resized {
                    session: attachment.session,
                    cols: size.cols,
                    rows: size.rows,
                    driving,
                }
                .encode(&mut out);
                self.write_bytes(std::mem::take(&mut out))?;
            }
        }
        let attachment = &mut self.attachments[index];
        if attachment.in_flight.is_some() {
            return Ok(());
        }
        let (session, epoch, generation) =
            (attachment.session, attachment.epoch, attachment.generation);
        let scratch = &mut self.scratch;
        let sent = attachment
            .handle
            .with_screen(|screen| {
                frames::encode(&mut out, scratch, session, epoch, generation, screen)
            })
            .flatten();
        if let Some(sent) = sent {
            self.attachments[index].in_flight = Some(sent);
            self.write_bytes(out)?;
        }
        Ok(())
    }

    fn write_bytes(&mut self, bytes: Vec<u8>) -> io::Result<()> {
        self.write(Message::Binary(bytes.into()))
    }

    fn write(&mut self, message: Message) -> io::Result<()> {
        self.last_sent = Instant::now();
        match self.socket.write(message) {
            Ok(()) => {
                self.needs_flush = true;
                Ok(())
            }
            Err(error) if is_would_block(&error) => {
                self.needs_flush = true;
                Ok(())
            }
            Err(error) => Err(io_error(error)),
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        if !self.needs_flush {
            return Ok(());
        }
        match self.socket.flush() {
            Ok(()) => {
                self.needs_flush = false;
                Ok(())
            }
            Err(error) if is_would_block(&error) => Ok(()),
            Err(error) => Err(io_error(error)),
        }
    }
}

/// Return, as the compose field sends it after the text (DESIGN section 11).
fn press_return(handle: &SessionHandle) {
    let enter = at_vt::key_from_w3c("Enter");
    for action in [KeyAction::Press, KeyAction::Release] {
        handle.key(&KeyInput {
            key: enter,
            mods: 0,
            consumed_mods: 0,
            action,
            text: if action == KeyAction::Press { "\r" } else { "" },
            unshifted: 0,
            composing: false,
        });
    }
}
