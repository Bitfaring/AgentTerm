//! A session: a program on a pseudo terminal, its emulator, and the threads that move bytes
//! between them (DESIGN section 5).
//!
//! - One reader thread reads the PTY and feeds the emulator at once, under the session's lock. No
//!   buffer sits between them that could grow: when the emulator is busy the PTY fills and the
//!   program waits, as in any terminal.
//! - One writer thread writes input to the PTY, so a program that does not read its input never
//!   blocks the caller (the UI).
//! - When output stops for a while, the reader compresses idle scrollback, once, and then sleeps
//!   until the next byte: nothing runs on a timer at rest.
//! - Closing never waits on the program: a pipe wakes both threads, the emulator is freed at once,
//!   and a short-lived thread hangs up the program and reaps it.

#![cfg(unix)]

pub use at_pty::{Command, ExitStatus};
use at_pty::{GridSize as PtySize, Pty};
use at_vt::ghostty::Ghostty;
pub use at_vt::ghostty::{Geometry, PointerInput, PointerOutcome, SearchState, SearchStep};
use at_vt::{Compression, Emulator, EmulatorOptions, Frame, GridSize, KeyAction, KeyInput};
use std::fs::File;
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::thread::JoinHandle;
use std::time::Duration;

/// How long output must stop before idle scrollback is compressed.
const COMPRESS_AFTER: Duration = Duration::from_secs(3);
/// Scrollback is limited by memory, not by lines (DESIGN section 6): 10 MB a tab by default.
pub const DEFAULT_SCROLLBACK_BYTES: usize = 10_000_000;

const READ_CHUNK: usize = 64 * 1024;
/// How many milliseconds a closing session waits for a handle's holder to let go.
const DROP_WAIT_ATTEMPTS: u32 = 1000;
/// How often the reader checks whether a program that closed its terminal has exited.
const EXIT_POLL: Duration = Duration::from_millis(20);

/// What a session tells its owner, from its own threads.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Event {
    /// The screen changed: take a snapshot when the next frame is due.
    Changed,
    TitleChanged,
    Exited,
}

pub type EventSink = Box<dyn Fn(Event) + Send + Sync>;
/// Another party that wants a session's events (the remote host), beside its owner.
pub type Watcher = Arc<dyn Fn(Event) + Send + Sync>;

pub struct Options {
    pub size: GridSize,
    pub command: Command,
    pub scrollback_lines: usize,
    pub scrollback_bytes: usize,
}

impl Options {
    /// The user's login shell, as a terminal starts it.
    /// `scrollback_bytes` of 0 means the default.
    pub fn login_shell(
        size: GridSize,
        cwd: Option<&str>,
        scrollback_bytes: usize,
    ) -> io::Result<Self> {
        let shell = std::env::var("SHELL")
            .ok()
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "/bin/zsh".to_owned());
        let mut command = Command::new(&shell, &["-l"])?
            .env("TERM", "xterm-256color")?
            .env("COLORTERM", "truecolor")?
            .env("TERM_PROGRAM", "AgentTerm")?
            .env("TERM_PROGRAM_VERSION", env!("CARGO_PKG_VERSION"))?;
        if let Some(dir) = cwd.or(std::env::var("HOME").ok().as_deref()) {
            command = command.cwd(dir)?;
        }
        Ok(Self {
            size,
            command,
            scrollback_lines: usize::MAX,
            scrollback_bytes: if scrollback_bytes == 0 {
                DEFAULT_SCROLLBACK_BYTES
            } else {
                scrollback_bytes
            },
        })
    }
}

struct State {
    terminal: Ghostty,
    pty: Pty,
    title: String,
    exit: Option<ExitStatus>,
    /// Made when a view first asks for the screen (DESIGN section 7: a session nobody views has
    /// no screen copy).
    screen: Option<Screen>,
}

/// The screen every view reads, the local window and remote clients alike (DESIGN section 7).
/// The emulator says which rows changed only once, so its answer is kept here as numbers: each
/// row carries the generation it last changed in, and each view remembers the generation it has.
pub struct Screen {
    pub frame: Frame,
    /// The generation each row last changed in.
    pub row_generation: Vec<u64>,
    /// Counts up whenever something changed.
    pub generation: u64,
    /// Counts up whenever the grid's size changes: a view's rows from before mean nothing then.
    pub epoch: u32,
}

impl Screen {
    fn new() -> Self {
        Self {
            frame: Frame::default(),
            row_generation: Vec::new(),
            generation: 0,
            epoch: 0,
        }
    }

    /// Takes what changed in the emulator.
    fn refresh(&mut self, terminal: &mut Ghostty) {
        let shape = (self.frame.cols, self.frame.rows);
        if !terminal.snapshot(&mut self.frame) {
            return;
        }
        self.generation += 1;
        let generation = self.generation;
        if shape != (self.frame.cols, self.frame.rows) {
            self.epoch += 1;
            self.row_generation = vec![generation; self.frame.rows as usize];
        } else {
            for (row, dirty) in self.frame.row_dirty.iter().enumerate() {
                if *dirty != 0 {
                    self.row_generation[row] = generation;
                }
            }
        }
        self.frame.row_dirty.iter_mut().for_each(|dirty| *dirty = 0);
    }
}

struct Shared {
    state: Mutex<State>,
    events: EventSink,
    watchers: Mutex<Vec<(u64, Watcher)>>,
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, State> {
        // A panic on the reader thread poisons the lock; the state is still a terminal, so go on.
        self.state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn notify(&self, event: Event) {
        (self.events)(event);
        let watchers: Vec<Watcher> = self
            .watchers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .iter()
            .map(|(_, watcher)| watcher.clone())
            .collect();
        for watcher in watchers {
            watcher(event);
        }
    }

    /// Encodes a key and moves the viewport back to the bottom, as typing does.
    fn encode_key(&self, key: &KeyInput<'_>, bytes: &mut Vec<u8>) {
        let mut state = self.state();
        state.terminal.encode_key(key, bytes);
        if !bytes.is_empty() && key.action != KeyAction::Release {
            state.terminal.scroll_to_bottom();
            state.terminal.clear_selection();
        }
    }

    fn prepare_text(&self) {
        let mut state = self.state();
        state.terminal.scroll_to_bottom();
        state.terminal.clear_selection();
    }

    fn encode_paste(&self, text: &str) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(text.len() + 12);
        let mut state = self.state();
        state.terminal.encode_paste(text, &mut bytes);
        state.terminal.scroll_to_bottom();
        bytes
    }

    fn resize(&self, size: GridSize) -> io::Result<()> {
        let mut state = self.state();
        if state.terminal.size() == size {
            return Ok(());
        }
        state.terminal.resize(size);
        let result = state.pty.resize(PtySize {
            cols: size.cols,
            rows: size.rows,
        });
        drop(state);
        self.notify(Event::Changed);
        result
    }
}

/// A pipe whose read end becomes readable, for good, when the session closes.
struct StopPipe {
    read: OwnedFd,
    write: OwnedFd,
}

impl StopPipe {
    fn new() -> io::Result<Self> {
        let mut fds = [0; 2];
        if unsafe { libc::pipe(fds.as_mut_ptr()) } < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: `pipe` returned two new descriptors that nothing else owns.
        let (read, write) = unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) };
        for fd in [read.as_raw_fd(), write.as_raw_fd()] {
            // Another session's program must not inherit them.
            if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(Self { read, write })
    }

    fn signal(&self) {
        let byte = 1u8;
        unsafe { libc::write(self.write.as_raw_fd(), (&raw const byte).cast(), 1) };
    }
}

pub struct Session {
    shared: Option<Arc<Shared>>,
    stop: Arc<StopPipe>,
    input: Option<Sender<Vec<u8>>>,
    reader: Option<JoinHandle<()>>,
    writer: Option<JoinHandle<()>>,
    scratch: Vec<u8>,
}

impl Session {
    pub fn spawn(options: Options, events: EventSink) -> io::Result<Self> {
        let pty = Pty::spawn(
            &options.command,
            PtySize {
                cols: options.size.cols,
                rows: options.size.rows,
            },
        )?;
        let reader_file = pty.master().try_clone()?;
        let writer_file = pty.master().try_clone()?;
        // Shared by both threads (one open file): neither may block where the stop pipe cannot
        // wake it.
        set_nonblocking(reader_file.as_raw_fd())?;
        let stop = Arc::new(StopPipe::new()?);

        let (input, input_rx) = mpsc::channel::<Vec<u8>>();
        let mut terminal = Ghostty::new(EmulatorOptions {
            size: options.size,
            scrollback_lines: options.scrollback_lines,
            scrollback_bytes: options.scrollback_bytes,
        });
        // The terminal's answers to the program's questions go out the same way typing does.
        let answers = input.clone();
        terminal.set_pty_writer(Box::new(move |bytes| {
            if !bytes.is_empty() {
                let _ = answers.send(bytes.to_vec());
            }
        }));

        let shared = Arc::new(Shared {
            state: Mutex::new(State {
                terminal,
                pty,
                title: String::new(),
                exit: None,
                screen: None,
            }),
            events,
            watchers: Mutex::new(Vec::new()),
        });

        let writer = std::thread::Builder::new()
            .name("at-session-writer".into())
            .stack_size(64 * 1024)
            .spawn({
                let stop = stop.clone();
                move || write_loop(writer_file, input_rx, &stop)
            })?;
        let reader = std::thread::Builder::new()
            .name("at-session-reader".into())
            .stack_size(256 * 1024)
            .spawn({
                let shared = shared.clone();
                let stop = stop.clone();
                move || read_loop(reader_file, shared, &stop)
            })?;

        Ok(Self {
            shared: Some(shared),
            stop,
            input: Some(input),
            reader: Some(reader),
            writer: Some(writer),
            scratch: Vec::new(),
        })
    }

    fn shared(&self) -> &Shared {
        self.shared.as_ref().expect("present until drop")
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.shared().state()
    }

    /// A handle another thread (the remote host) can keep: it does not keep the session alive.
    pub fn handle(&self) -> SessionHandle {
        SessionHandle {
            shared: Arc::downgrade(self.shared.as_ref().expect("present until drop")),
            input: self.input.clone().expect("present until drop"),
        }
    }

    fn send(&self, bytes: Vec<u8>) {
        if bytes.is_empty() {
            return;
        }
        if let Some(input) = &self.input {
            let _ = input.send(bytes);
        }
    }

    /// A key from the keyboard. Typing brings the viewport back to the bottom and ends a
    /// selection, as in other terminals.
    pub fn key(&mut self, key: &KeyInput<'_>) {
        let mut bytes = std::mem::take(&mut self.scratch);
        bytes.clear();
        self.shared().encode_key(key, &mut bytes);
        if !bytes.is_empty() {
            self.shared().notify(Event::Changed);
        }
        self.send(bytes.clone());
        self.scratch = bytes;
    }

    /// Text an input method committed: sent as it is.
    pub fn text(&mut self, text: &str) {
        self.shared().prepare_text();
        self.shared().notify(Event::Changed);
        self.send(text.as_bytes().to_vec());
    }

    pub fn paste(&mut self, text: &str) {
        let bytes = self.shared().encode_paste(text);
        self.send(bytes);
    }

    /// Bytes for the program as they are, for tests and tools.
    pub fn write_raw(&self, bytes: &[u8]) {
        self.send(bytes.to_vec());
    }

    pub fn scroll(&self, rows: isize) {
        self.state().terminal.scroll(rows);
        self.shared().notify(Event::Changed);
    }

    /// Where the grid sits in the view, in the pixels pointer positions are given in.
    pub fn set_geometry(&self, geometry: Geometry) {
        self.state().terminal.set_geometry(geometry);
    }

    /// A mouse button or move: to the program when it asked for the mouse, else selection.
    pub fn pointer(&self, input: &PointerInput) -> PointerOutcome {
        let mut bytes = Vec::new();
        let outcome = self.state().terminal.pointer(input, &mut bytes);
        self.send(bytes);
        if outcome.selection_changed {
            self.shared().notify(Event::Changed);
        }
        outcome
    }

    pub fn autoscroll(&self, x: f64, y: f64, rectangle: bool) -> PointerOutcome {
        let outcome = self.state().terminal.autoscroll(x, y, rectangle);
        self.shared().notify(Event::Changed);
        outcome
    }

    /// The wheel, in rows (negative is up).
    pub fn wheel(&self, rows: i32, x: f64, y: f64, mods: u16) {
        let mut bytes = Vec::new();
        let scrolled = self.state().terminal.wheel(rows, x, y, mods, &mut bytes);
        self.send(bytes);
        if scrolled {
            self.shared().notify(Event::Changed);
        }
    }

    pub fn selection_text(&self) -> Option<String> {
        self.state().terminal.selection_text()
    }

    pub fn select_all(&self) {
        self.state().terminal.select_all();
        self.shared().notify(Event::Changed);
    }

    pub fn link_at(&self, x: f64, y: f64) -> Option<String> {
        self.state().terminal.link_at(x, y)
    }

    pub fn search(&self, needle: &str) -> SearchState {
        let state = self.state().terminal.search(needle);
        self.shared().notify(Event::Changed);
        state
    }

    pub fn search_step(&self, step: SearchStep) -> SearchState {
        let state = self.state().terminal.search_step(step);
        self.shared().notify(Event::Changed);
        state
    }

    pub fn end_search(&self) {
        let mut state = self.state();
        state.terminal.end_search();
        state.terminal.clear_selection();
        drop(state);
        self.shared().notify(Event::Changed);
    }

    pub fn resize(&self, size: GridSize) -> io::Result<()> {
        self.shared().resize(size)
    }

    pub fn set_default_colors(&self, foreground: u32, background: u32, cursor: u32) {
        self.state()
            .terminal
            .set_default_colors(foreground, background, cursor);
        self.shared().notify(Event::Changed);
    }

    pub fn size(&self) -> GridSize {
        self.state().terminal.size()
    }

    /// Brings `frame` up to date from the screen, marking in `frame.row_dirty` the rows that
    /// changed after generation `seen`, which it then advances; false when nothing changed.
    pub fn snapshot(&self, frame: &mut Frame, seen: &mut u64) -> bool {
        let mut state = self.state();
        let State {
            terminal, screen, ..
        } = &mut *state;
        let screen = screen.get_or_insert_with(Screen::new);
        screen.refresh(terminal);
        if screen.generation == *seen {
            return false;
        }
        let source = &screen.frame;
        let reshaped = frame.reshape(source.cols, source.rows);
        let cols = source.cols as usize;
        for (row, generation) in screen.row_generation.iter().enumerate() {
            if reshaped || *generation > *seen {
                let span = row * cols..(row + 1) * cols;
                frame.cells[span.clone()].copy_from_slice(&source.cells[span]);
                frame.row_dirty[row] = 1;
            }
        }
        // Rows refer into `extra`, which only grows between full redraws (and a full redraw
        // changes every row): the whole of it is valid for every row copied.
        frame.extra.clone_from(&source.extra);
        frame.cursor = source.cursor;
        frame.background = source.background;
        frame.foreground = source.foreground;
        frame.scrolled_back = source.scrolled_back;
        frame.scrollback_rows = source.scrollback_rows;
        *seen = screen.generation;
        true
    }

    pub fn title(&self) -> String {
        self.state().title.clone()
    }

    pub fn exit_status(&self) -> Option<ExitStatus> {
        self.state().exit
    }

    pub fn memory_usage(&self) -> Option<at_vt::MemoryUsage> {
        self.state().terminal.memory_usage()
    }
}

/// What the remote host keeps of a session. It does not keep the session alive: once its tab
/// closes, every call does nothing and `is_open` is false.
#[derive(Clone)]
pub struct SessionHandle {
    shared: Weak<Shared>,
    input: Sender<Vec<u8>>,
}

impl SessionHandle {
    pub fn is_open(&self) -> bool {
        self.shared.strong_count() > 0
    }

    fn send(&self, bytes: Vec<u8>) {
        if !bytes.is_empty() {
            let _ = self.input.send(bytes);
        }
    }

    /// A key a remote client pressed.
    pub fn key(&self, key: &KeyInput<'_>) {
        let Some(shared) = self.shared.upgrade() else {
            return;
        };
        let mut bytes = Vec::new();
        shared.encode_key(key, &mut bytes);
        if !bytes.is_empty() {
            shared.notify(Event::Changed);
        }
        drop(shared);
        self.send(bytes);
    }

    pub fn text(&self, text: &str) {
        let Some(shared) = self.shared.upgrade() else {
            return;
        };
        shared.prepare_text();
        shared.notify(Event::Changed);
        drop(shared);
        self.send(text.as_bytes().to_vec());
    }

    pub fn paste(&self, text: &str) {
        let Some(shared) = self.shared.upgrade() else {
            return;
        };
        let bytes = shared.encode_paste(text);
        drop(shared);
        self.send(bytes);
    }

    pub fn resize(&self, size: GridSize) -> io::Result<()> {
        match self.shared.upgrade() {
            Some(shared) => shared.resize(size),
            None => Ok(()),
        }
    }

    pub fn size(&self) -> Option<GridSize> {
        Some(self.shared.upgrade()?.state().terminal.size())
    }

    pub fn title(&self) -> Option<String> {
        Some(self.shared.upgrade()?.state().title.clone())
    }

    pub fn exit_status(&self) -> Option<ExitStatus> {
        self.shared.upgrade()?.state().exit
    }

    /// Calls `read` with the screen brought up to date, under the session's lock: keep it short.
    pub fn with_screen<T>(&self, read: impl FnOnce(&Screen) -> T) -> Option<T> {
        let shared = self.shared.upgrade()?;
        let mut state = shared.state();
        let State {
            terminal, screen, ..
        } = &mut *state;
        let screen = screen.get_or_insert_with(Screen::new);
        screen.refresh(terminal);
        Some(read(screen))
    }

    /// Calls `watcher` with every event from now on, until `unwatch` with the returned number.
    pub fn watch(&self, watcher: Watcher) -> Option<u64> {
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
        let shared = self.shared.upgrade()?;
        let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        shared
            .watchers
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push((id, watcher));
        Some(id)
    }

    pub fn unwatch(&self, id: u64) {
        if let Some(shared) = self.shared.upgrade() {
            shared
                .watchers
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .retain(|(watcher, _)| *watcher != id);
        }
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.stop.signal();
        // An empty message is the writer's stop: `send` never sends one, and the terminal's
        // answers hold another sender, so the channel itself does not close here.
        if let Some(input) = self.input.take() {
            let _ = input.send(Vec::new());
        }
        if let Some(writer) = self.writer.take() {
            let _ = writer.join();
        }
        if let Some(reader) = self.reader.take() {
            let _ = reader.join();
        }
        let Some(shared) = self.shared.take() else {
            return;
        };
        // A handle's holder (the remote host) may hold the session for a moment; it lets go
        // within one message. Waiting for that keeps the program's hang-up and the memory's
        // return here, where they belong.
        let mut shared = shared;
        let mut attempts = 0;
        let shared = loop {
            match Arc::try_unwrap(shared) {
                Ok(shared) => break shared,
                Err(still_shared) if attempts < DROP_WAIT_ATTEMPTS => {
                    shared = still_shared;
                    attempts += 1;
                    std::thread::sleep(Duration::from_millis(1));
                }
                Err(_) => {
                    eprintln!("at-session: a handle still held the session when it closed");
                    return;
                }
            }
        };
        let state = shared
            .state
            .into_inner()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let State {
            terminal, mut pty, ..
        } = state;
        // The grid's memory goes back now; the program may take up to a few seconds to end.
        drop(terminal);
        release_free_memory();
        if pty.try_wait().ok().flatten().is_none() {
            let reaper = std::thread::Builder::new()
                .name("at-session-reaper".into())
                .stack_size(64 * 1024);
            if let Err(error) = reaper.spawn(move || {
                let _ = pty.hang_up();
            }) {
                eprintln!("at-session: could not start the reaper thread: {error}");
            }
        }
    }
}

/// Gives pages the allocator holds free back to the system. Freed memory otherwise stays in the
/// process's footprint until the system runs short, which would break "memory comes back on close"
/// (DESIGN section 12). Called only after idle compression and after a session closes.
pub fn release_free_memory() {
    #[cfg(target_os = "macos")]
    {
        unsafe extern "C" {
            fn malloc_zone_pressure_relief(
                zone: *mut libc::c_void,
                goal: libc::size_t,
            ) -> libc::size_t;
        }
        // SAFETY: a null zone means every zone; a goal of 0 means as much as possible.
        unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
    }
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    unsafe {
        libc::malloc_trim(0);
    }
}

fn set_nonblocking(fd: RawFd) -> io::Result<()> {
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

enum Ready {
    Terminal,
    Stopped,
    TimedOut,
}

/// Waits for `fd` to be ready for `events`, or for the stop pipe, or for `timeout` (`None`: no end).
fn wait_for(
    fd: RawFd,
    events: libc::c_short,
    stop: &StopPipe,
    timeout: Option<Duration>,
) -> io::Result<Ready> {
    let mut fds = [
        libc::pollfd {
            fd,
            events,
            revents: 0,
        },
        libc::pollfd {
            fd: stop.read.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        },
    ];
    let millis = timeout
        .map(|t| t.as_millis().min(i32::MAX as u128) as i32)
        .unwrap_or(-1);
    loop {
        let n = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, millis) };
        if n < 0 {
            let error = io::Error::last_os_error();
            if error.kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Err(error);
        }
        if fds[1].revents != 0 {
            return Ok(Ready::Stopped);
        }
        // POLLHUP and POLLERR count as ready: the read or write that follows reports them.
        return Ok(if n > 0 {
            Ready::Terminal
        } else {
            Ready::TimedOut
        });
    }
}

fn write_loop(mut pty: File, input: mpsc::Receiver<Vec<u8>>, stop: &StopPipe) {
    for bytes in input {
        if bytes.is_empty() {
            return;
        }
        let mut rest = &bytes[..];
        while !rest.is_empty() {
            match pty.write(rest) {
                Ok(n) => rest = &rest[n..],
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                    // The program is not reading its input: wait for room, or for the close.
                    match wait_for(pty.as_raw_fd(), libc::POLLOUT, stop, None) {
                        Ok(Ready::Terminal | Ready::TimedOut) => {}
                        Ok(Ready::Stopped) => return,
                        Err(error) => {
                            eprintln!("at-session: waiting to write failed: {error}");
                            return;
                        }
                    }
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) => {
                    // The program is gone (EIO): input has nowhere to go.
                    if error.raw_os_error() != Some(libc::EIO) {
                        eprintln!("at-session: writing to the terminal failed: {error}");
                    }
                    return;
                }
            }
        }
    }
}

fn read_loop(mut pty: File, shared: Arc<Shared>, stop: &StopPipe) {
    let mut buf = vec![0u8; READ_CHUNK];
    let mut needs_compress = false;
    loop {
        let timeout = needs_compress.then_some(COMPRESS_AFTER);
        match wait_for(pty.as_raw_fd(), libc::POLLIN, stop, timeout) {
            Ok(Ready::Stopped) => return,
            Ok(Ready::TimedOut) => {
                // Output stopped: compress what scrolled off, then sleep until the next byte.
                let mut state = shared.state.lock().unwrap_or_else(|p| p.into_inner());
                while state.terminal.compress_idle() == Compression::Pending {}
                drop(state);
                release_free_memory();
                needs_compress = false;
                continue;
            }
            Ok(Ready::Terminal) => {}
            Err(error) => {
                eprintln!("at-session: waiting for output failed: {error}");
                break;
            }
        }
        let n = match pty.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::Interrupted | io::ErrorKind::WouldBlock
                ) =>
            {
                continue;
            }
            // macOS and Linux report EIO once the program closed its side.
            Err(error) if error.raw_os_error() == Some(libc::EIO) => break,
            Err(error) => {
                eprintln!("at-session: reading the terminal failed: {error}");
                break;
            }
        };
        let title_changed = {
            let mut state = shared.state.lock().unwrap_or_else(|p| p.into_inner());
            state.terminal.feed(&buf[..n]);
            let title = state.terminal.title();
            if title != state.title {
                state.title = title;
                true
            } else {
                false
            }
        };
        needs_compress = true;
        shared.notify(Event::Changed);
        if title_changed {
            shared.notify(Event::TitleChanged);
        }
    }
    // The terminal closed; the program has usually exited too. Never block on it holding the lock.
    loop {
        let exited = {
            let mut state = shared.state.lock().unwrap_or_else(|p| p.into_inner());
            match state.pty.try_wait() {
                Ok(Some(status)) => {
                    state.exit = Some(status);
                    true
                }
                Ok(None) => false,
                Err(_) => true,
            }
        };
        if exited {
            break;
        }
        let mut wake = libc::pollfd {
            fd: stop.read.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        if unsafe { libc::poll(&mut wake, 1, EXIT_POLL.as_millis() as i32) } > 0 {
            return;
        }
    }
    shared.notify(Event::Exited);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Condvar;
    use std::time::Instant;

    struct Waiter {
        events: Mutex<Vec<Event>>,
        signal: Condvar,
    }

    fn session_running(script: &str) -> (Session, Arc<Waiter>) {
        let waiter = Arc::new(Waiter {
            events: Mutex::new(Vec::new()),
            signal: Condvar::new(),
        });
        let sink = waiter.clone();
        let command = Command::new("/bin/sh", &["-c", script])
            .unwrap()
            .env("LANG", "en_US.UTF-8")
            .unwrap();
        let options = Options {
            size: GridSize { cols: 40, rows: 6 },
            command,
            scrollback_lines: 1000,
            scrollback_bytes: usize::MAX,
        };
        let session = Session::spawn(
            options,
            Box::new(move |event| {
                sink.events.lock().unwrap().push(event);
                sink.signal.notify_all();
            }),
        )
        .unwrap();
        (session, waiter)
    }

    fn wait_for(waiter: &Waiter, event: Event) {
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut events = waiter.events.lock().unwrap();
        while !events.contains(&event) {
            let left = deadline.saturating_duration_since(Instant::now());
            assert!(!left.is_zero(), "no {event:?} within 5 s; got {events:?}");
            events = waiter.signal.wait_timeout(events, left).unwrap().0;
        }
    }

    fn screen_contains(session: &Session, text: &str) -> bool {
        let mut frame = Frame::default();
        session.snapshot(&mut frame, &mut 0);
        (0..frame.rows).any(|r| frame.row_text(r).contains(text))
    }

    #[test]
    fn output_reaches_the_screen_and_the_end_is_reported() {
        let (session, waiter) = session_running("printf 'Xin chào\\n'; exit 3");
        wait_for(&waiter, Event::Exited);
        assert!(screen_contains(&session, "Xin chào"));
        assert_eq!(session.exit_status(), Some(ExitStatus::Code(3)));
    }

    #[test]
    fn typed_text_reaches_the_program() {
        let (mut session, waiter) = session_running("read line; echo \"got:$line\"");
        session.text("Việt");
        let enter = KeyInput {
            key: at_ghostty_key_enter(),
            mods: 0,
            consumed_mods: 0,
            action: KeyAction::Press,
            text: "\r",
            unshifted: 0,
            composing: false,
        };
        session.key(&enter);
        wait_for(&waiter, Event::Exited);
        assert!(screen_contains(&session, "got:Việt"));
    }

    #[test]
    fn the_title_a_program_sets_is_reported() {
        let (session, waiter) = session_running("printf '\\033]2;build log\\007'; sleep 0.2");
        wait_for(&waiter, Event::TitleChanged);
        assert_eq!(session.title(), "build log");
    }

    #[test]
    fn resize_reaches_the_program() {
        let (session, waiter) = session_running(
            "trap 'stty size; exit 0' WINCH; echo ready; while :; do sleep 0.05; done",
        );
        let deadline = Instant::now() + Duration::from_secs(5);
        while !screen_contains(&session, "ready") {
            assert!(Instant::now() < deadline, "the program never started");
            std::thread::sleep(Duration::from_millis(10));
        }
        session.resize(GridSize { cols: 50, rows: 9 }).unwrap();
        wait_for(&waiter, Event::Exited);
        assert!(screen_contains(&session, "9 50"));
    }

    #[test]
    fn a_program_that_never_reads_does_not_block_typing() {
        let (mut session, _waiter) = session_running("sleep 5");
        let start = Instant::now();
        // Far more than a PTY's input buffer holds.
        for _ in 0..2000 {
            session.text("0123456789012345678901234567890123456789012345678901234567890123456789");
        }
        assert!(
            start.elapsed() < Duration::from_millis(500),
            "typing blocked for {:?}",
            start.elapsed()
        );
    }

    #[test]
    fn the_window_sees_rows_another_viewer_read_first() {
        let (session, _waiter) = session_running("read a; echo \"got $a\"; sleep 5");
        let mut frame = Frame::default();
        let mut seen = 0;
        session.snapshot(&mut frame, &mut seen);
        let handle = session.handle();
        handle.text("one\r");
        let deadline = Instant::now() + Duration::from_secs(5);
        // The other viewer (the remote host) reads the screen until the output is there...
        while !handle
            .with_screen(|screen| {
                (0..screen.frame.rows).any(|r| screen.frame.row_text(r).contains("got one"))
            })
            .unwrap()
        {
            assert!(Instant::now() < deadline, "the output never came");
            std::thread::sleep(Duration::from_millis(10));
        }
        // ...and the window, reading after it, still gets those rows.
        assert!(session.snapshot(&mut frame, &mut seen));
        assert!((0..frame.rows).any(|r| frame.row_text(r).contains("got one")));
        assert!(frame.row_dirty.iter().any(|dirty| *dirty != 0));
        assert!(
            !session.snapshot(&mut frame, &mut seen),
            "nothing new the second time"
        );
    }

    fn at_ghostty_key_enter() -> u32 {
        const MACOS_RETURN: u16 = 0x24;
        at_vt::key_from_native(at_vt::NativeKeys::MacOs, MACOS_RETURN)
    }
}
