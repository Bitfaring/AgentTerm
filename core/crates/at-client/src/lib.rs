//! A connection to a host and the sessions viewed through it (DESIGN sections 4 and 9). Used by
//! every app: the phones, a desktop's remote tabs, and a desktop's own tabs, which view the
//! service on the same machine through its local socket.
//!
//! One thread per connection waits in `poll` on its socket and a wake pipe; the app's calls queue
//! messages and wake it. The connection comes back by itself after a drop, with growing pauses.
//!
//! Each viewed session is mirrored as cells, and read with `View::snapshot` into the same `Frame`
//! a local session gives, so a renderer draws both alike. A frame is acknowledged when the app
//! takes it to draw: a view nobody draws stops being sent frames (principle 2).

use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::net::UnixStream;
use std::sync::atomic::AtomicU64;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use at_poll::{READABLE, WRITABLE, Waker, poll};
use at_proto::{ClientMessage, Device, DeviceKind, HostMessage, PROTOCOL, Remote, error};
use at_vt::{CELL_WIDE, CELL_WIDE_TAIL, Cell, Frame, GridSize};
use tungstenite::protocol::WebSocketConfig;
use tungstenite::{Message, WebSocket};

/// The host's port when an address names none.
pub const DEFAULT_PORT: u16 = 7720;
/// An address that starts so is the path of the service's local socket on this machine.
pub const LOCAL_PREFIX: &str = "unix:";
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const SIGN_IN_TIMEOUT: Duration = Duration::from_secs(10);
const FIRST_RETRY: Duration = Duration::from_millis(500);
const LAST_RETRY: Duration = Duration::from_secs(10);
/// The host pings a quiet connection every 30 s: one silent for longer than this is gone.
const SILENCE_LIMIT: Duration = Duration::from_secs(75);
/// A frame from the host holds a screen: large ones are a full screen of a big window.
const MAX_INCOMING_MESSAGE: usize = 16 << 20;
const CONNECTION_STACK: usize = 256 * 1024;
/// A mirrored cell's colour when it is the theme's: resolved when the app reads the frame.
const THEME_COLOR: u32 = 0xFF00_0000;
/// `Cell::extra` is a u16 index: the mirror's cluster store is rebuilt before it outgrows it.
const MAX_EXTRA: usize = u16::MAX as usize - 1;

#[derive(Clone, Debug)]
pub enum Auth {
    /// A device that paired before.
    Token(String),
    /// A pairing code the host shows; the token it gives is sent as `ClientEvent::Paired`.
    Code(String),
    /// The app on the service's own machine, through its local socket: no token.
    Local,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Status {
    Connecting,
    Connected,
    /// The connection dropped; another try comes by itself.
    Disconnected,
    /// The host refused for good (an unknown device, a wrong code, another protocol).
    Failed(String),
}

/// What the app hears about the connection.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ClientEvent {
    Status,
    /// Pairing worked: keep this token for next time (in the system's keychain).
    Paired(String),
    Tabs,
    /// The host opened the tab this client asked for with `open_tab`, which gave `request`.
    TabOpened {
        request: u64,
        session: u64,
    },
    /// Local app only: the service's state changed (`Client::service`).
    Service,
    /// Local app only: the paired devices changed (`Client::devices`).
    Devices,
}

/// The service's state, as the app on its machine hears it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ServiceState {
    pub remote: Remote,
    pub address: String,
    pub words: String,
    pub clients: u32,
    pub pairing_code: String,
    /// When the pairing code stops working.
    pub pairing_expires: Option<Instant>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PairedDevice {
    pub id: String,
    pub name: String,
    pub kind: DeviceKind,
    pub paired_at: u64,
    pub last_seen: u64,
    pub connected: bool,
    /// Tabs it shows now.
    pub viewing: u32,
    /// A tab it is using now (it sets its grid); 0 for none.
    pub driving: u64,
}

/// What a view hears about its session.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ViewEvent {
    Changed,
    TitleChanged,
    /// The session's grid, or who drives it, changed.
    Resized,
    Ended,
}

pub type ClientSink = Box<dyn Fn(ClientEvent) + Send + Sync>;
pub type ViewSink = Arc<dyn Fn(ViewEvent) + Send + Sync>;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Tab {
    pub session: u64,
    pub title: String,
    pub cols: u16,
    pub rows: u16,
}

/// The colours the app draws the theme's default colours with.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Theme {
    pub foreground: u32,
    pub background: u32,
    pub cursor: u32,
}

/// A session's screen as this client has it.
struct Mirror {
    cols: u16,
    rows: u16,
    cells: Vec<Cell>,
    extra: Vec<u32>,
    row_generation: Vec<u64>,
    generation: u64,
    /// Counts up when the grid changes: a reader's rows from before mean nothing then.
    epoch: u32,
    cursor: at_proto::Cursor,
    /// The host's generation of the last frame applied and not acknowledged yet.
    unacknowledged: Option<u64>,
    /// The grid that fits this client's view.
    wanted: GridSize,
    driving: bool,
    /// The name and kind of whoever drives the session; an empty name for nobody.
    driver: (String, DeviceKind),
    ended: Option<i32>,
    sink: ViewSink,
}

impl Mirror {
    fn new(wanted: GridSize, sink: ViewSink) -> Self {
        Self {
            cols: 0,
            rows: 0,
            cells: Vec::new(),
            extra: Vec::new(),
            row_generation: Vec::new(),
            generation: 0,
            epoch: 0,
            cursor: at_proto::Cursor::default(),
            unacknowledged: None,
            wanted,
            driving: false,
            driver: (String::new(), DeviceKind::Other),
            ended: None,
            sink,
        }
    }

    fn blank() -> Cell {
        Cell {
            codepoint: 0,
            fg: THEME_COLOR,
            bg: THEME_COLOR,
            flags: 0,
            extra: 0,
        }
    }

    fn apply(
        &mut self,
        header: &at_proto::FrameHeader,
        lines: at_proto::FrameLines<'_>,
    ) -> Result<(), at_proto::DecodeError> {
        self.generation += 1;
        let generation = self.generation;
        if (header.cols, header.rows) != (self.cols, self.rows) {
            self.cols = header.cols;
            self.rows = header.rows;
            self.cells = vec![Self::blank(); header.cols as usize * header.rows as usize];
            self.extra.clear();
            self.row_generation = vec![generation; header.rows as usize];
            self.epoch += 1;
        }
        if self.extra.len() > MAX_EXTRA / 2 {
            self.compact_extra(generation);
        }
        // The cursor's old and new rows are drawn again.
        for row in [self.cursor.row, header.cursor.row] {
            if let Some(stamp) = self.row_generation.get_mut(row as usize) {
                *stamp = generation;
            }
        }
        self.cursor = header.cursor;
        let cols = self.cols as usize;
        for line in lines {
            let (row, runs) = line?;
            if row >= self.rows {
                continue;
            }
            let start = row as usize * cols;
            let cells = &mut self.cells[start..start + cols];
            let mut col = 0;
            for run in runs {
                let run = run?;
                let fg = match run.foreground {
                    at_proto::Color::Default => THEME_COLOR,
                    at_proto::Color::Rgb(rgb) => rgb & 0xFF_FFFF,
                };
                let bg = match run.background {
                    at_proto::Color::Default => THEME_COLOR,
                    at_proto::Color::Rgb(rgb) => rgb & 0xFF_FFFF,
                };
                let flags = run.flags & !(CELL_WIDE | CELL_WIDE_TAIL)
                    | if run.wide { CELL_WIDE } else { 0 };
                let mut put = |codepoint: u32, extra: u16, col: &mut usize| {
                    if *col >= cols {
                        return;
                    }
                    cells[*col] = Cell {
                        codepoint,
                        fg,
                        bg,
                        flags,
                        extra,
                    };
                    *col += 1;
                    if run.wide && *col < cols {
                        cells[*col] = Cell {
                            codepoint: 0,
                            fg,
                            bg,
                            flags: flags & !CELL_WIDE | CELL_WIDE_TAIL,
                            extra: 0,
                        };
                        *col += 1;
                    }
                };
                if run.cluster {
                    let mut chars = run.text.chars();
                    let first = chars.next().map_or(0, u32::from);
                    let rest: Vec<u32> = chars.map(u32::from).collect();
                    let extra = if rest.is_empty() || self.extra.len() + rest.len() + 1 > MAX_EXTRA
                    {
                        0
                    } else {
                        let index = self.extra.len();
                        self.extra.push(rest.len() as u32);
                        self.extra.extend_from_slice(&rest);
                        (index + 1) as u16
                    };
                    put(first, extra, &mut col);
                } else {
                    for c in run.text.chars() {
                        put(u32::from(c), 0, &mut col);
                    }
                }
            }
            for cell in &mut cells[col..] {
                *cell = Self::blank();
            }
            self.row_generation[row as usize] = generation;
        }
        self.unacknowledged = Some(header.generation);
        Ok(())
    }

    /// Rebuilds the cluster store from the cells that still use it.
    fn compact_extra(&mut self, generation: u64) {
        let old = std::mem::take(&mut self.extra);
        for cell in &mut self.cells {
            if cell.extra == 0 {
                continue;
            }
            let start = cell.extra as usize - 1;
            let count = old.get(start).copied().unwrap_or(0) as usize;
            let index = self.extra.len();
            self.extra
                .extend_from_slice(&old[start..(start + 1 + count).min(old.len())]);
            cell.extra = (index + 1) as u16;
        }
        self.row_generation
            .iter_mut()
            .for_each(|stamp| *stamp = generation);
    }
}

struct State {
    status: Status,
    auth: Auth,
    host_name: String,
    host_id: String,
    tabs: Vec<Tab>,
    mirrors: HashMap<u64, Mirror>,
    service: ServiceState,
    devices: Vec<PairedDevice>,
}

struct Shared {
    address: String,
    device_name: String,
    device_kind: DeviceKind,
    state: Mutex<State>,
    outbox: Mutex<Vec<Vec<u8>>>,
    waker: Waker,
    stop: AtomicBool,
    next_request: AtomicU64,
    sink: ClientSink,
}

/// A connection's stream: TCP to a device's host, or the local socket of this machine's service.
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

    fn set_timeouts(&self, timeout: Duration) {
        let _ = match self {
            Self::Tcp(stream) => stream
                .set_read_timeout(Some(timeout))
                .and_then(|()| stream.set_write_timeout(Some(timeout)))
                .and_then(|()| stream.set_nodelay(true)),
            Self::Unix(stream) => stream
                .set_read_timeout(Some(timeout))
                .and_then(|()| stream.set_write_timeout(Some(timeout))),
        };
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

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

impl Shared {
    fn send(&self, message: ClientMessage<'_>) {
        let mut bytes = Vec::new();
        message.encode(&mut bytes);
        lock(&self.outbox).push(bytes);
        self.waker.wake();
    }

    fn set_status(&self, status: Status) {
        lock(&self.state).status = status;
        (self.sink)(ClientEvent::Status);
    }
}

pub struct Client {
    shared: Arc<Shared>,
    thread: Option<JoinHandle<()>>,
}

/// `name` or `name:port`, with the default port when none is given; a local socket as it is.
fn with_port(address: &str) -> String {
    if address.starts_with(LOCAL_PREFIX) {
        return address.to_owned();
    }
    let has_port = address.rsplit_once(':').is_some_and(|(host, port)| {
        !host.is_empty() && !host.ends_with(':') && port.parse::<u16>().is_ok()
    });
    if has_port || address.starts_with('[') && address.contains("]:") {
        address.to_owned()
    } else {
        format!("{address}:{DEFAULT_PORT}")
    }
}

impl Client {
    /// Starts connecting to `address`: a Tailscale name or address, with or without a port, or
    /// `unix:<path>` for the service on this machine (with `Auth::Local`).
    pub fn connect(
        address: &str,
        auth: Auth,
        device: Device<'_>,
        sink: ClientSink,
    ) -> io::Result<Self> {
        let shared = Arc::new(Shared {
            address: with_port(address),
            device_name: device.name.to_owned(),
            device_kind: device.kind,
            state: Mutex::new(State {
                status: Status::Connecting,
                auth,
                host_name: String::new(),
                host_id: String::new(),
                tabs: Vec::new(),
                mirrors: HashMap::new(),
                service: ServiceState::default(),
                devices: Vec::new(),
            }),
            outbox: Mutex::new(Vec::new()),
            waker: Waker::new()?,
            stop: AtomicBool::new(false),
            next_request: AtomicU64::new(1),
            sink,
        });
        let thread = {
            let shared = shared.clone();
            std::thread::Builder::new()
                .name("at-client".into())
                .stack_size(CONNECTION_STACK)
                .spawn(move || run(&shared))?
        };
        Ok(Self {
            shared,
            thread: Some(thread),
        })
    }

    pub fn status(&self) -> Status {
        lock(&self.shared.state).status.clone()
    }

    pub fn host_name(&self) -> String {
        lock(&self.shared.state).host_name.clone()
    }

    pub fn host_id(&self) -> String {
        lock(&self.shared.state).host_id.clone()
    }

    pub fn tabs(&self) -> Vec<Tab> {
        lock(&self.shared.state).tabs.clone()
    }

    /// Asks the host for a new tab whose shell starts in `cwd` (empty for the home folder).
    /// `ClientEvent::TabOpened` names it, with the request number returned here.
    pub fn open_tab(&self, cols: u16, rows: u16, cwd: &str) -> u64 {
        let request = self.shared.next_request.fetch_add(1, Ordering::Relaxed);
        self.shared.send(ClientMessage::Open {
            cols,
            rows,
            request,
            cwd,
        });
        request
    }

    /// Local app only: the service's state.
    pub fn service(&self) -> ServiceState {
        lock(&self.shared.state).service.clone()
    }

    /// Local app only: the paired devices.
    pub fn devices(&self) -> Vec<PairedDevice> {
        lock(&self.shared.state).devices.clone()
    }

    /// Local app only: lets devices in, or stops them.
    pub fn set_remote(&self, on: bool) {
        self.shared.send(ClientMessage::SetRemote { on });
    }

    /// Local app only: opens pairing; the code comes in `service`.
    pub fn start_pairing(&self) {
        self.shared.send(ClientMessage::StartPairing);
    }

    pub fn stop_pairing(&self) {
        self.shared.send(ClientMessage::StopPairing);
    }

    /// Local app only: forgets a device, by `PairedDevice::id`.
    pub fn remove_device(&self, id: &str) {
        self.shared.send(ClientMessage::RemoveDevice { id });
    }

    pub fn close_tab(&self, session: u64) {
        self.shared.send(ClientMessage::Close { session });
    }

    /// Starts viewing a session in a view of `cols` x `rows` cells.
    pub fn view(&self, session: u64, cols: u16, rows: u16, sink: ViewSink) -> View {
        let wanted = GridSize { cols, rows };
        lock(&self.shared.state)
            .mirrors
            .insert(session, Mirror::new(wanted, sink));
        self.shared.send(ClientMessage::Attach {
            session,
            cols,
            rows,
        });
        View {
            shared: self.shared.clone(),
            session,
            seen_epoch: u32::MAX,
            theme: None,
        }
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        self.shared.stop.store(true, Ordering::Release);
        self.shared.waker.wake();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// One session seen through a client.
pub struct View {
    shared: Arc<Shared>,
    session: u64,
    /// The mirror's epoch the reader's frame is from.
    seen_epoch: u32,
    theme: Option<Theme>,
}

impl View {
    pub fn session(&self) -> u64 {
        self.session
    }

    /// Brings `frame` up to date, marking in `frame.row_dirty` the rows that changed after
    /// generation `seen`, which it advances; false when nothing changed. Taking a frame is what
    /// lets the host send the next one.
    pub fn snapshot(&mut self, frame: &mut Frame, seen: &mut u64, theme: Theme) -> bool {
        let mut state = lock(&self.shared.state);
        let Some(mirror) = state.mirrors.get_mut(&self.session) else {
            return false;
        };
        let recolored = self.theme != Some(theme);
        let whole = recolored || self.seen_epoch != mirror.epoch;
        if !whole && mirror.generation == *seen {
            return false;
        }
        let reshaped = frame.reshape(mirror.cols, mirror.rows);
        let cols = mirror.cols as usize;
        let resolve = |color: u32, theme_color: u32| {
            if color == THEME_COLOR {
                theme_color
            } else {
                color
            }
        };
        for (row, generation) in mirror.row_generation.iter().enumerate() {
            if whole || reshaped || *generation > *seen {
                for col in 0..cols {
                    let mut cell = mirror.cells[row * cols + col];
                    cell.fg = resolve(cell.fg, theme.foreground);
                    cell.bg = resolve(cell.bg, theme.background);
                    frame.cells[row * cols + col] = cell;
                }
                frame.row_dirty[row] = 1;
            }
        }
        frame.extra.clone_from(&mirror.extra);
        let cursor = mirror.cursor;
        frame.cursor = at_vt::Cursor {
            col: cursor.col,
            row: cursor.row,
            visible: cursor.visible && mirror.ended.is_none(),
            blinking: false,
            shape: match cursor.shape {
                1 => at_vt::CursorShape::Bar,
                2 => at_vt::CursorShape::Underline,
                3 => at_vt::CursorShape::BlockHollow,
                _ => at_vt::CursorShape::Block,
            },
            wide: mirror
                .cells
                .get(cursor.row as usize * cols + cursor.col as usize)
                .is_some_and(|cell| cell.flags & CELL_WIDE != 0),
            color: theme.cursor,
        };
        frame.foreground = theme.foreground;
        frame.background = theme.background;
        frame.scrolled_back = 0;
        frame.scrollback_rows = 0;
        *seen = mirror.generation;
        self.seen_epoch = mirror.epoch;
        self.theme = Some(theme);
        let ack = mirror.unacknowledged.take();
        drop(state);
        if let Some(generation) = ack {
            self.shared.send(ClientMessage::Ack {
                session: self.session,
                generation,
            });
        }
        true
    }

    /// A key, as libghostty-vt numbers it (`at_vt::key_from_native`).
    pub fn key(&self, key: u32, mods: u16, action: at_proto::KeyAction, text: &str) {
        let Some(name) = at_vt::w3c_name(key) else {
            return;
        };
        self.shared.send(ClientMessage::Key {
            session: self.session,
            key: name,
            mods,
            action,
            text,
        });
    }

    pub fn text(&self, text: &str, paste: bool) {
        self.shared.send(ClientMessage::Text {
            session: self.session,
            text,
            paste,
        });
    }

    pub fn submit(&self, text: &str) {
        self.shared.send(ClientMessage::Submit {
            session: self.session,
            text,
        });
    }

    /// The grid that fits the view now. The host applies it while this client drives.
    pub fn resize(&self, cols: u16, rows: u16) {
        if let Some(mirror) = lock(&self.shared.state).mirrors.get_mut(&self.session) {
            if mirror.wanted == (GridSize { cols, rows }) {
                return;
            }
            mirror.wanted = GridSize { cols, rows };
        }
        self.shared.send(ClientMessage::Resize {
            session: self.session,
            cols,
            rows,
        });
    }

    /// The view is being used (clicked, or opened on a phone): its grid becomes the session's,
    /// and every other viewer shows that grid (DESIGN section 9). Typing does the same by itself.
    pub fn take_control(&self) {
        let wanted = lock(&self.shared.state)
            .mirrors
            .get(&self.session)
            .map(|mirror| mirror.wanted);
        let Some(wanted) = wanted else { return };
        self.shared.send(ClientMessage::TakeControl {
            session: self.session,
            cols: wanted.cols,
            rows: wanted.rows,
        });
    }

    pub fn title(&self) -> String {
        lock(&self.shared.state)
            .tabs
            .iter()
            .find(|tab| tab.session == self.session)
            .map(|tab| tab.title.clone())
            .unwrap_or_default()
    }

    /// The program's exit code once the session ended (-1 when the host did not say).
    pub fn ended(&self) -> Option<i32> {
        lock(&self.shared.state).mirrors.get(&self.session)?.ended
    }

    /// Who sets the session's grid now: a device's name and kind, or the host machine's own name
    /// for its app; an empty name for nobody.
    pub fn driver(&self) -> (String, DeviceKind) {
        lock(&self.shared.state)
            .mirrors
            .get(&self.session)
            .map(|mirror| mirror.driver.clone())
            .unwrap_or((String::new(), DeviceKind::Other))
    }

    /// Whether this client sets the session's grid now.
    pub fn is_driving(&self) -> bool {
        lock(&self.shared.state)
            .mirrors
            .get(&self.session)
            .is_some_and(|mirror| mirror.driving)
    }
}

impl Drop for View {
    fn drop(&mut self) {
        lock(&self.shared.state).mirrors.remove(&self.session);
        self.shared.send(ClientMessage::Detach {
            session: self.session,
        });
    }
}

// ---------------------------------------------------------------------------------------------
// The connection's thread

enum Ended {
    /// Try again after a pause; `connected` says whether it had got as far as signing in.
    Dropped { connected: bool },
    /// The host refused: trying again would be refused too.
    Refused(String),
}

fn run(shared: &Arc<Shared>) {
    let mut pause = FIRST_RETRY;
    while !shared.stop.load(Ordering::Acquire) {
        shared.set_status(Status::Connecting);
        match connection(shared) {
            Ended::Refused(reason) => {
                shared.set_status(Status::Failed(reason));
                return;
            }
            Ended::Dropped { connected } => {
                if connected {
                    pause = FIRST_RETRY;
                }
            }
        }
        if shared.stop.load(Ordering::Acquire) {
            return;
        }
        shared.set_status(Status::Disconnected);
        // A pause the app can cut short by dropping the client.
        let _ = poll(&[(shared.waker.fd(), READABLE)], pause.as_millis() as i32);
        shared.waker.drain();
        pause = (pause * 2).min(LAST_RETRY);
    }
}

type Socket = WebSocket<Stream>;

fn resolve(address: &str) -> io::Result<SocketAddr> {
    address
        .to_socket_addrs()?
        .next()
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "the address names no machine"))
}

fn is_would_block(error: &tungstenite::Error) -> bool {
    matches!(error, tungstenite::Error::Io(error) if error.kind() == io::ErrorKind::WouldBlock)
}

fn read_blocking(socket: &mut Socket) -> Option<Vec<u8>> {
    loop {
        match socket.read() {
            Ok(Message::Binary(bytes)) => return Some(bytes.to_vec()),
            Ok(Message::Close(_)) | Err(_) => return None,
            Ok(_) => {}
        }
    }
}

/// Signs in; the socket and whether it is ready, or how it ended.
fn sign_in(shared: &Shared) -> Result<Socket, Ended> {
    let dropped = Ended::Dropped { connected: false };
    let (stream, host) = if let Some(path) = shared.address.strip_prefix(LOCAL_PREFIX) {
        let stream = UnixStream::connect(path).map_err(|_| Ended::Dropped { connected: false })?;
        (Stream::Unix(stream), "localhost")
    } else {
        let address = resolve(&shared.address).map_err(|_| Ended::Dropped { connected: false })?;
        let stream = TcpStream::connect_timeout(&address, CONNECT_TIMEOUT)
            .map_err(|_| Ended::Dropped { connected: false })?;
        (Stream::Tcp(stream), shared.address.as_str())
    };
    stream.set_timeouts(SIGN_IN_TIMEOUT);
    let config = WebSocketConfig::default()
        .max_message_size(Some(MAX_INCOMING_MESSAGE))
        .max_frame_size(Some(MAX_INCOMING_MESSAGE));
    let url = format!("ws://{host}/");
    let (mut socket, _) =
        tungstenite::client::client_with_config(url.as_str(), stream, Some(config))
            .map_err(|_| Ended::Dropped { connected: false })?;

    let auth = lock(&shared.state).auth.clone();
    let device = Device {
        name: &shared.device_name,
        kind: shared.device_kind,
    };
    let mut bytes = Vec::new();
    match &auth {
        Auth::Token(token) => ClientMessage::Hello {
            protocol: PROTOCOL,
            token,
            device,
        }
        .encode(&mut bytes),
        Auth::Code(code) => ClientMessage::Pair { code, device }.encode(&mut bytes),
        Auth::Local => ClientMessage::Hello {
            protocol: PROTOCOL,
            token: "",
            device,
        }
        .encode(&mut bytes),
    }
    socket
        .send(Message::Binary(bytes.into()))
        .map_err(|_| Ended::Dropped { connected: false })?;

    loop {
        let reply = read_blocking(&mut socket).ok_or(Ended::Dropped { connected: false })?;
        match HostMessage::decode(&reply) {
            Ok(HostMessage::Paired { token }) => {
                lock(&shared.state).auth = Auth::Token(token.to_owned());
                (shared.sink)(ClientEvent::Paired(token.to_owned()));
            }
            Ok(HostMessage::Welcome {
                protocol,
                host,
                host_id,
            }) => {
                if protocol != PROTOCOL {
                    return Err(Ended::Refused(format!(
                        "the host speaks protocol {protocol}"
                    )));
                }
                let mut state = lock(&shared.state);
                state.host_name = host.to_owned();
                state.host_id = host_id.to_owned();
                return Ok(socket);
            }
            Ok(HostMessage::Error { code, words }) => {
                return Err(match code {
                    error::UNKNOWN_DEVICE | error::WRONG_CODE | error::PROTOCOL => {
                        Ended::Refused(words.to_owned())
                    }
                    _ => dropped,
                });
            }
            _ => {}
        }
    }
}

fn connection(shared: &Arc<Shared>) -> Ended {
    let mut socket = match sign_in(shared) {
        Ok(socket) => socket,
        Err(ended) => return ended,
    };
    if socket.get_ref().set_nonblocking(true).is_err() {
        return Ended::Dropped { connected: true };
    }
    // What was typed while away is not sent late into another state of the screen.
    lock(&shared.outbox).clear();
    {
        let mut state = lock(&shared.state);
        let mut bytes = Vec::new();
        ClientMessage::List.encode(&mut bytes);
        let mut outbox = lock(&shared.outbox);
        outbox.push(bytes);
        if matches!(state.auth, Auth::Local) {
            let mut bytes = Vec::new();
            ClientMessage::Watch.encode(&mut bytes);
            outbox.push(bytes);
        }
        for (session, mirror) in &mut state.mirrors {
            mirror.unacknowledged = None;
            let mut bytes = Vec::new();
            ClientMessage::Attach {
                session: *session,
                cols: mirror.wanted.cols,
                rows: mirror.wanted.rows,
            }
            .encode(&mut bytes);
            outbox.push(bytes);
        }
    }
    // The loop sends what is queued once it wakes.
    shared.waker.wake();
    shared.set_status(Status::Connected);
    let mut last_heard = Instant::now();
    let mut needs_flush = false;
    loop {
        if shared.stop.load(Ordering::Acquire) {
            let _ = socket.close(None);
            let _ = socket.flush();
            return Ended::Dropped { connected: true };
        }
        let silence_left = SILENCE_LIMIT.saturating_sub(last_heard.elapsed());
        if silence_left.is_zero() {
            return Ended::Dropped { connected: true };
        }
        let socket_events = READABLE | if needs_flush { WRITABLE } else { 0 };
        let ready = match poll(
            &[
                (socket.get_ref().as_raw_fd(), socket_events),
                (shared.waker.fd(), READABLE),
            ],
            silence_left.as_millis().min(i32::MAX as u128) as i32,
        ) {
            Ok(ready) => ready,
            Err(_) => return Ended::Dropped { connected: true },
        };
        if ready[1] != 0 {
            shared.waker.drain();
        }
        if ready[0] != 0 {
            loop {
                match socket.read() {
                    Ok(Message::Binary(bytes)) => {
                        last_heard = Instant::now();
                        receive(shared, &bytes);
                    }
                    Ok(Message::Close(_)) => return Ended::Dropped { connected: true },
                    Ok(_) => last_heard = Instant::now(),
                    Err(error) if is_would_block(&error) => break,
                    Err(_) => return Ended::Dropped { connected: true },
                }
            }
        }
        let outgoing = std::mem::take(&mut *lock(&shared.outbox));
        for bytes in outgoing {
            match socket.write(Message::Binary(bytes.into())) {
                Ok(()) => needs_flush = true,
                Err(error) if is_would_block(&error) => needs_flush = true,
                Err(_) => return Ended::Dropped { connected: true },
            }
        }
        if needs_flush {
            match socket.flush() {
                Ok(()) => needs_flush = false,
                Err(error) if is_would_block(&error) => {}
                Err(_) => return Ended::Dropped { connected: true },
            }
        }
    }
}

/// Applies a message from the host; tells the app after the lock is let go.
fn receive(shared: &Shared, bytes: &[u8]) {
    let mut client_events = Vec::new();
    let mut view_events: Vec<(ViewSink, ViewEvent)> = Vec::new();
    {
        let mut state = lock(&shared.state);
        match HostMessage::decode(bytes) {
            Ok(HostMessage::Tabs(tabs)) => {
                let tabs: Vec<Tab> = tabs
                    .filter_map(Result::ok)
                    .map(|tab| Tab {
                        session: tab.session,
                        title: tab.title.to_owned(),
                        cols: tab.cols,
                        rows: tab.rows,
                    })
                    .collect();
                for tab in &tabs {
                    let before = state.tabs.iter().find(|old| old.session == tab.session);
                    if before.is_some_and(|old| old.title != tab.title)
                        && let Some(mirror) = state.mirrors.get(&tab.session)
                    {
                        view_events.push((mirror.sink.clone(), ViewEvent::TitleChanged));
                    }
                }
                state.tabs = tabs;
                client_events.push(ClientEvent::Tabs);
            }
            Ok(HostMessage::Opened { request, session }) => {
                client_events.push(ClientEvent::TabOpened { request, session });
            }
            Ok(HostMessage::Service(service)) => {
                state.service = ServiceState {
                    remote: service.remote,
                    address: service.address.to_owned(),
                    words: service.words.to_owned(),
                    clients: service.clients,
                    pairing_code: service.pairing_code.to_owned(),
                    pairing_expires: (!service.pairing_code.is_empty())
                        .then(|| Instant::now() + Duration::from_secs(service.pairing_left.into())),
                };
                client_events.push(ClientEvent::Service);
            }
            Ok(HostMessage::Devices(devices)) => {
                state.devices = devices
                    .filter_map(Result::ok)
                    .map(|device| PairedDevice {
                        id: device.id.to_owned(),
                        name: device.name.to_owned(),
                        kind: device.kind,
                        paired_at: device.paired_at,
                        last_seen: device.last_seen,
                        connected: device.connected,
                        viewing: device.viewing,
                        driving: device.driving,
                    })
                    .collect();
                client_events.push(ClientEvent::Devices);
            }
            Ok(HostMessage::Frame(header, lines)) => {
                if let Some(mirror) = state.mirrors.get_mut(&header.session) {
                    match mirror.apply(&header, lines) {
                        Ok(()) => view_events.push((mirror.sink.clone(), ViewEvent::Changed)),
                        Err(error) => eprintln!("at-client: a frame could not be read: {error}"),
                    }
                }
            }
            Ok(HostMessage::Resized {
                session,
                driving,
                driver,
                ..
            }) => {
                if let Some(mirror) = state.mirrors.get_mut(&session) {
                    mirror.driving = driving;
                    mirror.driver = (driver.name.to_owned(), driver.kind);
                    view_events.push((mirror.sink.clone(), ViewEvent::Resized));
                }
            }
            Ok(HostMessage::Ended { session, code }) => {
                if let Some(mirror) = state.mirrors.get_mut(&session) {
                    mirror.ended = Some(code);
                    view_events.push((mirror.sink.clone(), ViewEvent::Ended));
                }
            }
            Ok(HostMessage::Error { code, words }) => {
                eprintln!("at-client: the host said error {code}: {words}");
            }
            Ok(_) => {}
            Err(error) => eprintln!("at-client: a message could not be read: {error}"),
        }
    }
    for event in client_events {
        (shared.sink)(event);
    }
    for (sink, event) in view_events {
        sink(event);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_address_gets_the_default_port_when_it_has_none() {
        assert_eq!(with_port("macbook"), "macbook:7720");
        assert_eq!(with_port("100.64.0.1"), "100.64.0.1:7720");
        assert_eq!(with_port("100.64.0.1:7721"), "100.64.0.1:7721");
        assert_eq!(
            with_port("macbook.tail1234.ts.net:7720"),
            "macbook.tail1234.ts.net:7720"
        );
        assert_eq!(with_port("[fd7a::1]:7720"), "[fd7a::1]:7720");
    }

    fn header(cols: u16, rows: u16, generation: u64) -> at_proto::FrameHeader {
        at_proto::FrameHeader {
            session: 1,
            epoch: 1,
            generation,
            cols,
            rows,
            cursor: at_proto::Cursor {
                col: 0,
                row: 0,
                visible: true,
                shape: 0,
            },
        }
    }

    #[test]
    fn runs_become_cells_wide_and_clustered_alike() {
        let mut bytes = Vec::new();
        let mut writer = at_proto::FrameWriter::new(&mut bytes, &header(8, 2, 5));
        writer.line(
            1,
            [
                at_proto::Run {
                    foreground: at_proto::Color::Rgb(0xFF0000),
                    background: at_proto::Color::Default,
                    flags: 0,
                    wide: false,
                    cluster: false,
                    text: "ab",
                },
                at_proto::Run {
                    foreground: at_proto::Color::Default,
                    background: at_proto::Color::Default,
                    flags: 0,
                    wide: true,
                    cluster: false,
                    text: "日",
                },
                at_proto::Run {
                    foreground: at_proto::Color::Default,
                    background: at_proto::Color::Default,
                    flags: 0,
                    wide: true,
                    cluster: true,
                    text: "👍🏽",
                },
            ]
            .into_iter(),
        );
        writer.finish();
        let Ok(HostMessage::Frame(header, lines)) = HostMessage::decode(&bytes) else {
            panic!("not a frame");
        };
        let sink: ViewSink = Arc::new(|_| {});
        let mut mirror = Mirror::new(GridSize { cols: 8, rows: 2 }, sink);
        mirror.apply(&header, lines).unwrap();
        assert_eq!(mirror.unacknowledged, Some(5));
        let row = &mirror.cells[8..16];
        assert_eq!(row[0].codepoint, u32::from('a'));
        assert_eq!(row[0].fg, 0xFF0000);
        assert_eq!(row[0].bg, THEME_COLOR);
        assert_eq!(row[2].codepoint, u32::from('日'));
        assert_ne!(row[2].flags & CELL_WIDE, 0);
        assert_ne!(row[3].flags & CELL_WIDE_TAIL, 0);
        assert_eq!(row[4].codepoint, u32::from('👍'));
        assert_eq!(mirror.extra[row[4].extra as usize - 1], 1);
        assert_eq!(mirror.extra[row[4].extra as usize], u32::from('\u{1F3FD}'));
        assert_eq!(row[6].codepoint, 0);
        assert_eq!(row[6].fg, THEME_COLOR);
    }
}
