//! The host of a desktop's sessions (DESIGN section 9): the listener on the Tailscale address,
//! pairing, the devices, and the screen sync with each client; and the local socket through which
//! the app on the same machine shows the same sessions (DESIGN section 2, "Processes").
//!
//! No async runtime: one thread accepts, and each connection has a thread that waits in `poll` on
//! its socket and a wake pipe. A session's watcher wakes the connections viewing it; a connection
//! that wakes builds a frame from the screen as it is then, and only when the client has drawn the
//! one before (principle 3: the latest state, never a backlog).

mod devices;
mod frames;
mod sha256;
pub mod tailscale;

use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::net::{IpAddr, SocketAddr, TcpListener, TcpStream};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use at_proto::{ClientMessage, HostMessage, PROTOCOL, Remote, error};
use at_session::{Event, SessionHandle};
use at_vt::{GridSize, KeyAction, KeyInput};
use tungstenite::protocol::WebSocketConfig;
use tungstenite::{Message, WebSocket};

use at_poll::{Waker, poll};
pub use devices::Device;
use devices::{DeviceStore, constant_time_eq};

/// Not v1's 7717, so the two never answer each other (DESIGN section 9).
pub const DEFAULT_PORT: u16 = 7720;
/// The driver number of the desktop's own window.
pub const LOCAL: u64 = 0;

const SIGN_IN_TIMEOUT: Duration = Duration::from_secs(10);
const PAIRING_LIFETIME: Duration = Duration::from_secs(5 * 60);
/// Wrong codes a pairing window takes before it closes: six digits are not guessed in five tries.
const PAIRING_ATTEMPTS: u32 = 5;
const PING_INTERVAL: Duration = Duration::from_secs(30);
/// What this machine is, for clients shown its app as a tab's driver.
const THIS_KIND: &str = if cfg!(target_os = "macos") {
    "mac"
} else if cfg!(target_os = "windows") {
    "windows"
} else {
    "linux"
};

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
/// Whether devices were let in, kept across restarts: "on" or "off".
const REMOTE_FILE: &str = "remote";
/// How often a host that should let devices in, and could not, tries again (Tailscale comes up
/// after login, or reconnects).
const REMOTE_RETRY: Duration = Duration::from_secs(10);

#[derive(Clone, Debug)]
pub enum Listen {
    /// The machine's Tailscale address, and nothing else (DESIGN section 9).
    Tailscale,
    /// Any address: for tests on loopback.
    Address(IpAddr),
}

#[derive(Clone, Debug)]
pub struct Config {
    /// Where the devices file, the machine's id and the lock are kept.
    pub folder: PathBuf,
    /// The name clients show for this machine.
    pub host_name: String,
    pub port: u16,
    pub listen: Listen,
    /// Whether devices are let in from the start; `None` for as it was last left (off at first).
    pub remote: Option<bool>,
    /// The socket the app on this machine connects to, readable by its user only. Whoever can
    /// open it is trusted as the user: no pairing.
    pub local_socket: Option<PathBuf>,
}

/// What the host asks of whoever owns the sessions. Called from connection threads.
pub trait Desktop: Send + Sync + 'static {
    /// A client asked for a new tab: its session's number and handle, or `None` when it could not
    /// start. The host adds it.
    fn open_tab(&self, cols: u16, rows: u16, cwd: &str) -> Option<(u64, SessionHandle)>;
    /// A client closed a tab, or its program ended: its session is to be dropped. Called on a
    /// thread of the host's, never a session's own.
    fn close_tab(&self, session: u64);
    /// A device paired, signed in or left: the devices or the connected clients changed.
    fn devices_changed(&self) {}
    /// A client took a session's grid, or gave it back.
    fn driver_changed(&self, _session: u64) {}
}

/// A connection's stream: TCP from a device, or the local socket from the app.
enum Stream {
    Tcp(TcpStream),
    Unix(UnixStream),
}

impl Stream {
    fn set_nonblocking(&self, on: bool) -> io::Result<()> {
        match self {
            Self::Tcp(stream) => stream.set_nonblocking(on),
            Self::Unix(stream) => stream.set_nonblocking(on),
        }
    }

    fn set_timeouts(&self, timeout: Option<Duration>) -> io::Result<()> {
        match self {
            Self::Tcp(stream) => {
                stream.set_read_timeout(timeout)?;
                stream.set_write_timeout(timeout)
            }
            Self::Unix(stream) => {
                stream.set_read_timeout(timeout)?;
                stream.set_write_timeout(timeout)
            }
        }
    }

    fn set_read_timeout(&self, timeout: Option<Duration>) -> io::Result<()> {
        match self {
            Self::Tcp(stream) => stream.set_read_timeout(timeout),
            Self::Unix(stream) => stream.set_read_timeout(timeout),
        }
    }

    fn is_local(&self) -> bool {
        matches!(self, Self::Unix(_))
    }
}

impl Read for Stream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        match self {
            Self::Tcp(stream) => stream.read(buf),
            Self::Unix(stream) => stream.read(buf),
        }
    }
}

impl Write for Stream {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        match self {
            Self::Tcp(stream) => stream.write(buf),
            Self::Unix(stream) => stream.write(buf),
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        match self {
            Self::Tcp(stream) => stream.flush(),
            Self::Unix(stream) => stream.flush(),
        }
    }
}

impl AsRawFd for Stream {
    fn as_raw_fd(&self) -> RawFd {
        match self {
            Self::Tcp(stream) => stream.as_raw_fd(),
            Self::Unix(stream) => stream.as_raw_fd(),
        }
    }
}

enum Listener {
    Tcp(TcpListener),
    Unix(UnixListener),
}

impl Listener {
    fn accept(&self) -> io::Result<(Stream, String)> {
        match self {
            Self::Tcp(listener) => listener
                .accept()
                .map(|(stream, peer)| (Stream::Tcp(stream), peer.to_string())),
            Self::Unix(listener) => listener
                .accept()
                .map(|(stream, _)| (Stream::Unix(stream), "this machine".to_owned())),
        }
    }

    fn fd(&self) -> RawFd {
        match self {
            Self::Tcp(listener) => listener.as_raw_fd(),
            Self::Unix(listener) => listener.as_raw_fd(),
        }
    }
}

/// A listener's thread, stopped when dropped.
struct Acceptor {
    stop: Arc<Waker>,
    thread: Option<JoinHandle<()>>,
}

impl Acceptor {
    fn start(inner: &Arc<Inner>, listener: Listener) -> io::Result<Self> {
        let stop = Arc::new(Waker::new()?);
        let thread = {
            let inner = inner.clone();
            let stop = stop.clone();
            std::thread::Builder::new()
                .name("at-host accept".into())
                .stack_size(CONNECTION_STACK)
                .spawn(move || accept_loop(&inner, &listener, &stop))?
        };
        Ok(Self {
            stop,
            thread: Some(thread),
        })
    }
}

impl Drop for Acceptor {
    fn drop(&mut self) {
        self.stop.wake();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// Whether devices are let in, and where.
#[derive(Clone, Debug, Default)]
struct RemoteState {
    wanted: bool,
    address: Option<SocketAddr>,
    /// Why it is not listening though wanted.
    failure: String,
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
    /// The grid that fits this client's view of each session it is attached to, for handing a
    /// session's grid to it from another connection's thread.
    wanted: Mutex<HashMap<u64, GridSize>>,
    /// When the client last used a session (attached, typed, took control): the most recent
    /// one is handed the grid when its driver leaves.
    last_used: AtomicU64,
    /// The token hash of the device signed in on it; empty for the local app.
    device: Mutex<String>,
    /// The app on this machine, through the local socket.
    is_local: bool,
    /// Asked for the service's state (`Watch`), and it changed since last sent.
    watching: AtomicBool,
    service_changed: AtomicBool,
    devices_changed: AtomicBool,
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
    /// Orders uses of sessions across clients (`Client::last_used`).
    use_clock: AtomicU64,
    remote: Mutex<RemoteState>,
    /// The listener on the Tailscale address, while devices are let in.
    remote_acceptor: Mutex<Option<Acceptor>>,
    /// How sessions that ended ended, kept after their handle is gone: a signal is its number,
    /// negated.
    exit_codes: Mutex<HashMap<u64, i32>>,
    /// Sessions whose program ended, for the reaper to drop.
    reaper: Mutex<mpsc::Sender<Reap>>,
}

enum Reap {
    Session(u64),
    Stop,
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
        if let Event::Exited = event {
            if let Some(handle) = self.handle(session) {
                let code = match handle.exit_status() {
                    Some(at_session::ExitStatus::Code(code)) => code,
                    Some(at_session::ExitStatus::Signal(signal)) => -signal,
                    None => -1,
                };
                lock(&self.exit_codes).insert(session, code);
            }
            // This runs on the session's own thread, which dropping the session would wait for.
            let _ = lock(&self.reaper).send(Reap::Session(session));
        }
    }

    fn local_clients(&self) -> Vec<Arc<Client>> {
        self.clients()
            .into_iter()
            .filter(|client| client.is_local && client.watching.load(Ordering::Acquire))
            .collect()
    }

    /// The service's state changed: the local app is told.
    fn service_changed(&self) {
        for client in self.local_clients() {
            client.service_changed.store(true, Ordering::Release);
            client.wake();
        }
    }

    /// A device paired, signed in, left or was removed.
    fn devices_changed(&self) {
        self.desktop.devices_changed();
        for client in self.local_clients() {
            client.devices_changed.store(true, Ordering::Release);
            client.service_changed.store(true, Ordering::Release);
            client.wake();
        }
    }

    fn add_session(self: &Arc<Self>, session: u64, handle: SessionHandle) {
        let weak: Weak<Inner> = Arc::downgrade(self);
        let watch = handle.watch(Arc::new(move |event| {
            if let Some(inner) = weak.upgrade() {
                inner.session_event(session, event);
            }
        }));
        lock(&self.tabs).push(Tab {
            session,
            handle,
            watch,
        });
        self.tabs_changed();
    }

    fn remove_session(&self, session: u64) {
        let removed: Vec<Tab> = {
            let mut tabs = lock(&self.tabs);
            let (removed, kept) = tabs.drain(..).partition(|tab| tab.session == session);
            *tabs = kept;
            removed
        };
        for tab in removed {
            if let Some(watch) = tab.watch {
                tab.handle.unwatch(watch);
            }
        }
        lock(&self.drivers).remove(&session);
        self.tabs_changed();
    }

    /// Ends a tab: off the list, then its session dropped by whoever owns it.
    fn close_tab(&self, session: u64) {
        self.remove_session(session);
        self.desktop.close_tab(session);
    }

    fn remote_clients(&self) -> usize {
        lock(&self.clients)
            .iter()
            .filter(|client| !client.is_local)
            .count()
    }

    /// Starts or stops letting devices in, as `remote.wanted` says.
    fn apply_remote(self: &Arc<Self>) {
        let wanted = lock(&self.remote).wanted;
        let listening = lock(&self.remote_acceptor).is_some();
        if wanted == listening {
            return;
        }
        if !wanted {
            lock(&self.remote_acceptor).take();
            for client in self.clients() {
                if !client.is_local {
                    client.closing.store(true, Ordering::Release);
                    client.wake();
                }
            }
            let mut remote = lock(&self.remote);
            remote.address = None;
            remote.failure.clear();
        } else {
            match self.listen_remote() {
                Ok((acceptor, address)) => {
                    *lock(&self.remote_acceptor) = Some(acceptor);
                    let mut remote = lock(&self.remote);
                    remote.address = Some(address);
                    remote.failure.clear();
                }
                Err(error) => {
                    let words = match error.kind() {
                        io::ErrorKind::AddrInUse => {
                            format!("port {} is used by another program", self.config.port)
                        }
                        _ => error.to_string(),
                    };
                    let mut remote = lock(&self.remote);
                    if remote.failure == words {
                        return;
                    }
                    remote.failure = words;
                }
            }
        }
        self.service_changed();
    }

    fn listen_remote(self: &Arc<Self>) -> io::Result<(Acceptor, SocketAddr)> {
        let ip = match self.config.listen {
            Listen::Tailscale => IpAddr::V4(tailscale::address().ok_or_else(|| {
                io::Error::new(io::ErrorKind::NotFound, "Tailscale is not connected")
            })?),
            Listen::Address(ip) => ip,
        };
        let listener = TcpListener::bind((ip, self.config.port))?;
        listener.set_nonblocking(true)?;
        let address = listener.local_addr()?;
        Ok((Acceptor::start(self, Listener::Tcp(listener))?, address))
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

    /// A number that grows with every use of a session by any client.
    fn tick(&self) -> u64 {
        self.use_clock.fetch_add(1, Ordering::Relaxed) + 1
    }

    /// `leaving` drove `session` and stops viewing it: the client that used the session most
    /// recently among those still viewing it drives from now, at its own size (v1's rule, DESIGN
    /// section 9: the phone leaving gives the Mac its size back). With nobody left the grid stays.
    fn hand_over(&self, session: u64, leaving: u64) {
        if self.driver(session) != leaving {
            return;
        }
        let next = self
            .clients()
            .into_iter()
            .filter(|client| client.id != leaving && client.views(session))
            .max_by_key(|client| client.last_used.load(Ordering::Relaxed));
        let Some(next) = next else {
            lock(&self.drivers).remove(&session);
            self.desktop.driver_changed(session);
            return;
        };
        let size = lock(&next.wanted).get(&session).copied();
        self.set_driver(session, next.id);
        if let (Some(size), Some(handle)) = (size, self.handle(session))
            && size.cols > 0
            && size.rows > 0
            && handle.size() != Some(size)
        {
            if let Err(error) = handle.resize(size) {
                eprintln!("at-host: resizing session {session} failed: {error}");
            }
            self.sizes_changed(session);
        }
    }

    /// The name and kind of the client numbered `driver`: the device it signed in as, or this
    /// machine for its own app; an empty name when it is gone.
    fn driver_device(&self, driver: u64) -> (String, at_proto::DeviceKind) {
        let this_machine = (
            self.config.host_name.clone(),
            at_proto::DeviceKind::from_name(THIS_KIND),
        );
        if driver == LOCAL {
            return this_machine;
        }
        let Some(client) = self
            .clients()
            .into_iter()
            .find(|client| client.id == driver)
        else {
            return (String::new(), at_proto::DeviceKind::Other);
        };
        if client.is_local {
            return this_machine;
        }
        let hash = lock(&client.device).clone();
        lock(&self.devices)
            .devices()
            .iter()
            .find(|device| device.token_hash == hash)
            .map(|device| {
                (
                    device.name.clone(),
                    at_proto::DeviceKind::from_name(&device.kind),
                )
            })
            .unwrap_or((String::new(), at_proto::DeviceKind::Other))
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
        self.devices_changed();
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
    local_acceptor: Option<Acceptor>,
    reaper: Option<JoinHandle<()>>,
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

fn load_remote(folder: &Path) -> bool {
    std::fs::read_to_string(folder.join(REMOTE_FILE)).is_ok_and(|text| text.trim() == "on")
}

fn save_remote(folder: &Path, on: bool) -> io::Result<()> {
    std::fs::write(folder.join(REMOTE_FILE), if on { "on\n" } else { "off\n" })
}

/// Listens on `path`, which only its user can open.
fn listen_local(path: &Path) -> io::Result<UnixListener> {
    // A socket left by a host that died is in the way; a live host holds the lock, taken first.
    match std::fs::remove_file(path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error),
    }
    let listener = UnixListener::bind(path)?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    listener.set_nonblocking(true)?;
    Ok(listener)
}

impl Host {
    /// Starts hosting. Fails with `ResourceBusy` when another copy hosts from the same folder.
    /// Letting devices in (`Config::remote`) does not fail the start: when it cannot listen,
    /// `remote_failure` says why and it tries again by itself.
    pub fn start(config: Config, desktop: Box<dyn Desktop>) -> io::Result<Self> {
        std::fs::create_dir_all(&config.folder)?;
        let lock = take_host_lock(&config.folder)?;
        let host_id = load_host_id(&config.folder)?;
        let devices = DeviceStore::open(config.folder.join(DEVICES_FILE))?;
        let wanted = config.remote.unwrap_or_else(|| load_remote(&config.folder));
        let local_listener = config
            .local_socket
            .as_deref()
            .map(listen_local)
            .transpose()?;
        let (reap_sender, reap_receiver) = mpsc::channel();
        let inner = Arc::new(Inner {
            config,
            host_id,
            desktop,
            devices: Mutex::new(devices),
            pairing: Mutex::new(None),
            tabs: Mutex::new(Vec::new()),
            clients: Mutex::new(Vec::new()),
            drivers: Mutex::new(HashMap::new()),
            use_clock: AtomicU64::new(0),
            next_client: AtomicU64::new(1),
            remote: Mutex::new(RemoteState {
                wanted,
                ..RemoteState::default()
            }),
            remote_acceptor: Mutex::new(None),
            exit_codes: Mutex::new(HashMap::new()),
            reaper: Mutex::new(reap_sender),
        });
        let local_acceptor = local_listener
            .map(|listener| Acceptor::start(&inner, Listener::Unix(listener)))
            .transpose()?;
        inner.apply_remote();
        let reaper = {
            let weak = Arc::downgrade(&inner);
            std::thread::Builder::new()
                .name("at-host reaper".into())
                .stack_size(CONNECTION_STACK)
                .spawn(move || reap_loop(&weak, &reap_receiver))?
        };
        Ok(Self {
            inner,
            local_acceptor,
            reaper: Some(reaper),
            _lock: lock,
        })
    }

    /// Where devices reach this host, while they are let in.
    pub fn address(&self) -> Option<SocketAddr> {
        lock(&self.inner.remote).address
    }

    /// Why devices cannot reach this host though they are to be let in; empty otherwise.
    pub fn remote_failure(&self) -> String {
        lock(&self.inner.remote).failure.clone()
    }

    /// Lets devices in, or stops them (and closes their connections). Kept for the next start.
    pub fn set_remote(&self, on: bool) -> io::Result<()> {
        set_remote(&self.inner, on)
    }

    /// The machine's id, as clients are told it.
    pub fn host_id(&self) -> &str {
        &self.inner.host_id
    }

    /// Makes a session reachable by clients under the number `session`.
    pub fn add_session(&self, session: u64, handle: SessionHandle) {
        self.inner.add_session(session, handle);
    }

    pub fn remove_session(&self, session: u64) {
        self.inner.remove_session(session);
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
        start_pairing(&self.inner)
    }

    pub fn stop_pairing(&self) {
        *lock(&self.inner.pairing) = None;
        self.inner.service_changed();
    }

    pub fn devices(&self) -> Vec<Device> {
        lock(&self.inner.devices).devices().to_vec()
    }

    /// Forgets a device and closes its connections.
    pub fn remove_device(&self, token_hash: &str) -> io::Result<bool> {
        remove_device(&self.inner, token_hash)
    }

    /// How many devices are connected and signed in (the local app is not counted).
    pub fn client_count(&self) -> usize {
        self.inner.remote_clients()
    }
}

fn set_remote(inner: &Arc<Inner>, on: bool) -> io::Result<()> {
    lock(&inner.remote).wanted = on;
    save_remote(&inner.config.folder, on)?;
    inner.apply_remote();
    Ok(())
}

fn start_pairing(inner: &Inner) -> io::Result<String> {
    let code = devices::new_pairing_code()?;
    *lock(&inner.pairing) = Some(Pairing {
        code: code.clone(),
        expires: Instant::now() + PAIRING_LIFETIME,
        wrong: 0,
    });
    inner.service_changed();
    Ok(code)
}

fn remove_device(inner: &Inner, token_hash: &str) -> io::Result<bool> {
    if token_hash.is_empty() {
        return Ok(false);
    }
    let removed = lock(&inner.devices).remove(token_hash)?;
    for client in inner.clients() {
        if *lock(&client.device) == token_hash {
            client.closing.store(true, Ordering::Release);
            client.wake();
        }
    }
    inner.devices_changed();
    Ok(removed)
}

/// Drops sessions whose program ended, and tries again to let devices in when it could not.
fn reap_loop(inner: &Weak<Inner>, requests: &mpsc::Receiver<Reap>) {
    loop {
        let request = match requests.recv_timeout(REMOTE_RETRY) {
            Ok(request) => Some(request),
            Err(mpsc::RecvTimeoutError::Timeout) => None,
            Err(mpsc::RecvTimeoutError::Disconnected) => return,
        };
        let Some(inner) = inner.upgrade() else {
            return;
        };
        match request {
            Some(Reap::Stop) => return,
            Some(Reap::Session(session)) => inner.close_tab(session),
            None => inner.apply_remote(),
        }
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        self.local_acceptor.take();
        lock(&self.inner.remote_acceptor).take();
        let _ = lock(&self.inner.reaper).send(Reap::Stop);
        if let Some(reaper) = self.reaper.take() {
            let _ = reaper.join();
        }
        if let Some(path) = &self.inner.config.local_socket {
            let _ = std::fs::remove_file(path);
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

fn accept_loop(inner: &Arc<Inner>, listener: &Listener, stop: &Waker) {
    loop {
        let ready = match poll(
            &[(listener.fd(), libc::POLLIN), (stop.fd(), libc::POLLIN)],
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

type Socket = WebSocket<Stream>;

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
fn sign_in(inner: &Inner, stream: Stream) -> io::Result<Option<(Socket, String)>> {
    let deadline = Instant::now() + SIGN_IN_TIMEOUT;
    let is_local = stream.is_local();
    // Accepted sockets take the listener's non-blocking mode on BSD and macOS.
    stream.set_nonblocking(false)?;
    stream.set_timeouts(Some(SIGN_IN_TIMEOUT))?;
    if let Stream::Tcp(tcp) = &stream {
        tcp.set_nodelay(true)?;
    }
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
            if is_local {
                // The socket only its user can open is the proof: the app needs no token.
                String::new()
            } else {
                let Some(device) = lock(&inner.devices).sign_in(token) else {
                    refuse(
                        &mut socket,
                        error::UNKNOWN_DEVICE,
                        "this device is not paired",
                    );
                    return Ok(None);
                };
                inner.devices_changed();
                device.token_hash
            }
        }
        Ok(ClientMessage::Pair { code, device }) if !is_local => {
            if !take_pairing_code(inner, code) {
                refuse(
                    &mut socket,
                    error::WRONG_CODE,
                    "wrong or expired pairing code",
                );
                return Ok(None);
            }
            let token = lock(&inner.devices).pair(device.name, device.kind.name())?;
            inner.service_changed();
            inner.devices_changed();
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
        drop(pairing);
        inner.service_changed();
        return true;
    }
    open.wrong += 1;
    if open.wrong >= PAIRING_ATTEMPTS {
        *pairing = None;
        drop(pairing);
        inner.service_changed();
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
    /// The grid and the driver the client was last told of.
    told: Option<(GridSize, u64)>,
    ended: bool,
}

struct Connection<'a> {
    inner: &'a Arc<Inner>,
    client: Arc<Client>,
    socket: Socket,
    attachments: Vec<Attachment>,
    needs_flush: bool,
    last_sent: Instant,
    scratch: frames::Scratch,
}

fn serve(inner: &Arc<Inner>, stream: Stream) -> io::Result<()> {
    let is_local = stream.is_local();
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
        wanted: Mutex::new(HashMap::new()),
        last_used: AtomicU64::new(0),
        device: Mutex::new(device),
        is_local,
        watching: AtomicBool::new(false),
        service_changed: AtomicBool::new(false),
        devices_changed: AtomicBool::new(false),
    });
    lock(&inner.clients).push(client.clone());
    if !is_local {
        inner.devices_changed();
    }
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
    // Sessions this client drove go to the client that used each most recently.
    let driven: Vec<u64> = lock(&inner.drivers)
        .iter()
        .filter(|(_, driver)| **driver == client.id)
        .map(|(session, _)| *session)
        .collect();
    for session in driven {
        inner.hand_over(session, client.id);
    }
    if !is_local {
        inner.devices_changed();
    }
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
            ClientMessage::Open {
                cols,
                rows,
                request,
                cwd,
            } => {
                let Some((session, handle)) = self.inner.desktop.open_tab(cols, rows, cwd) else {
                    return self.error(error::FAILED, "the shell could not start");
                };
                self.inner.add_session(session, handle);
                let mut bytes = Vec::new();
                HostMessage::Opened { request, session }.encode(&mut bytes);
                self.write_bytes(bytes)?;
            }
            ClientMessage::Close { session } => self.inner.close_tab(session),
            ClientMessage::Watch
            | ClientMessage::SetRemote { .. }
            | ClientMessage::StartPairing
            | ClientMessage::StopPairing
            | ClientMessage::RemoveDevice { .. } => return self.handle_local(message),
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
                {
                    let mut attached = lock(&self.client.attached);
                    if !attached.contains(&session) {
                        attached.push(session);
                    }
                }
                lock(&self.client.wanted).insert(session, GridSize { cols, rows });
                if !self.client.is_local {
                    self.inner.devices_changed();
                }
                self.client
                    .last_used
                    .store(self.inner.tick(), Ordering::Relaxed);
                // Attaching takes the grid only from nobody: a session opened on a phone must not
                // jump to the size of a Mac that shows every tab (DESIGN section 9).
                let id = self.client.id;
                let driver = self.inner.driver(session);
                let driver_views = driver != LOCAL
                    && self
                        .inner
                        .clients()
                        .iter()
                        .any(|client| client.id == driver && client.views(session));
                if driver != id && !driver_views {
                    self.take_control(session, Some(GridSize { cols, rows }));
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
                lock(&self.client.wanted).insert(session, GridSize { cols, rows });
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

    /// What only the app on this machine may ask.
    fn handle_local(&mut self, message: ClientMessage<'_>) -> io::Result<()> {
        if !self.client.is_local {
            return self.error(
                error::NOT_LOCAL,
                "only the app on the host's machine may ask that",
            );
        }
        let result = match message {
            ClientMessage::Watch => {
                self.client.watching.store(true, Ordering::Release);
                self.client.service_changed.store(true, Ordering::Release);
                self.client.devices_changed.store(true, Ordering::Release);
                Ok(())
            }
            ClientMessage::SetRemote { on } => set_remote(self.inner, on),
            ClientMessage::StartPairing => start_pairing(self.inner).map(|_| ()),
            ClientMessage::StopPairing => {
                *lock(&self.inner.pairing) = None;
                self.inner.service_changed();
                Ok(())
            }
            ClientMessage::RemoveDevice { id } => remove_device(self.inner, id).map(|_| ()),
            _ => Ok(()),
        };
        match result {
            Ok(()) => Ok(()),
            Err(failure) => self.error(error::FAILED, &failure.to_string()),
        }
    }

    fn send_service(&mut self) -> io::Result<()> {
        let remote = lock(&self.inner.remote).clone();
        let (code, left) = match lock(&self.inner.pairing).as_ref() {
            Some(pairing) if pairing.expires > Instant::now() => (
                pairing.code.clone(),
                pairing
                    .expires
                    .saturating_duration_since(Instant::now())
                    .as_secs() as u32,
            ),
            _ => (String::new(), 0),
        };
        let address = remote.address.map(|a| a.to_string()).unwrap_or_default();
        let mut bytes = Vec::new();
        HostMessage::Service(at_proto::Service {
            remote: match (&remote.address, remote.wanted) {
                (Some(_), _) => Remote::On,
                (None, true) => Remote::Failed,
                (None, false) => Remote::Off,
            },
            address: &address,
            words: &remote.failure,
            clients: self.inner.remote_clients() as u32,
            pairing_code: &code,
            pairing_left: left,
        })
        .encode(&mut bytes);
        self.write_bytes(bytes)
    }

    fn send_devices(&mut self) -> io::Result<()> {
        let devices = lock(&self.inner.devices).devices().to_vec();
        let clients = self.inner.clients();
        let drivers = lock(&self.inner.drivers).clone();
        // What each device does now, over all its connections.
        let using = |hash: &str| {
            let mut connected = false;
            let mut viewing = 0u32;
            let mut driving = 0u64;
            for client in clients
                .iter()
                .filter(|client| *lock(&client.device) == hash)
            {
                connected = true;
                let attached = lock(&client.attached);
                viewing += attached.len() as u32;
                if driving == 0
                    && let Some(session) = attached
                        .iter()
                        .find(|session| drivers.get(session) == Some(&client.id))
                {
                    driving = *session;
                }
            }
            (connected, viewing, driving)
        };
        let mut bytes = Vec::new();
        at_proto::encode_devices(
            &mut bytes,
            devices.iter().map(|device| {
                let (connected, viewing, driving) = using(&device.token_hash);
                at_proto::PairedDevice {
                    id: &device.token_hash,
                    name: &device.name,
                    kind: at_proto::DeviceKind::from_name(&device.kind),
                    paired_at: device.paired_at,
                    last_seen: device.last_seen,
                    connected,
                    viewing,
                    driving,
                }
            }),
        );
        self.write_bytes(bytes)
    }

    /// The client is being used: it drives the session's grid from now.
    fn take_control(&mut self, session: u64, size: Option<GridSize>) -> Option<SessionHandle> {
        let id = self.client.id;
        self.client
            .last_used
            .store(self.inner.tick(), Ordering::Relaxed);
        if let Some(size) = size {
            lock(&self.client.wanted).insert(session, size);
        }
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
        lock(&self.client.wanted).remove(&session);
        self.inner.hand_over(session, self.client.id);
        if !self.client.is_local {
            self.inner.devices_changed();
        }
    }

    fn error(&mut self, code: u16, words: &str) -> io::Result<()> {
        let mut bytes = Vec::new();
        HostMessage::Error { code, words }.encode(&mut bytes);
        self.write_bytes(bytes)
    }

    fn send_updates(&mut self) -> io::Result<()> {
        if self.client.service_changed.swap(false, Ordering::AcqRel) {
            self.send_service()?;
        }
        if self.client.devices_changed.swap(false, Ordering::AcqRel) {
            self.send_devices()?;
        }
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
                None => lock(&self.inner.exit_codes)
                    .get(&attachment.session)
                    .copied()
                    .unwrap_or(-1),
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
            let driver = self.inner.driver(attachment.session);
            if attachment.told != Some((size, driver)) {
                attachment.told = Some((size, driver));
                let (name, kind) = self.inner.driver_device(driver);
                HostMessage::Resized {
                    session: attachment.session,
                    cols: size.cols,
                    rows: size.rows,
                    driving: driver == client,
                    driver: at_proto::Device { name: &name, kind },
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
