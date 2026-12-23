//! A program on a pseudo terminal, with its screen as a terminal would show it.

use std::{
    collections::VecDeque,
    io::{self, Read, Write},
    sync::{
        Arc, Condvar, Mutex,
        mpsc::{self, Sender},
    },
    thread::{self, JoinHandle},
};

use agentterm_protocol::{SessionId, SessionInfo, TermSize};
use agentterm_pty::{Launch, Process, Started};
use agentterm_vt::Terminal;

use crate::{
    arbiter::SizeArbiter,
    files,
    hub::Event,
    rang::{Heard, Ringing},
};

/// Raw output kept for a client that was away for a moment.
const OUTPUT_KEPT: usize = 1024 * 1024;
const LINES_KEPT: usize = 10_000;
const READ_SIZE: usize = 64 * 1024;
/// A program that prints faster than the host takes it waits, as on any terminal.
const MOST_UNREAD: usize = 4 * 1024 * 1024;

/// How much output is on its way from the program's thread to the host's.
#[derive(Default)]
pub struct Flow {
    waiting: Mutex<usize>,
    taken: Condvar,
}

impl Flow {
    fn add(&self, bytes: usize) {
        let mut waiting = self.waiting.lock().unwrap();
        while *waiting > MOST_UNREAD {
            waiting = self.taken.wait(waiting).unwrap();
        }
        *waiting += bytes;
    }

    fn take(&self, bytes: usize) {
        *self.waiting.lock().unwrap() -= bytes;
        self.taken.notify_one();
    }
}

pub struct Session {
    pub info: SessionInfo,
    pub arbiter: SizeArbiter,
    /// Typed as it is, once the program has written something.
    pub pending_typed: Option<String>,
    /// Typed, with Return, once its shell takes commands.
    pub pending_startup: Option<String>,
    process: Process,
    input: Sender<Vec<u8>>,
    terminal: Terminal,
    flow: Arc<Flow>,
    ringing: Ringing,
    output: VecDeque<u8>,
    /// How much it has written in all.
    written: i64,
}

impl Session {
    /// `mark` is what the shell says with its folder: see [`crate::shell`].
    pub fn start(
        info: SessionInfo,
        mark: String,
        launch: &Launch,
        events: Sender<Event>,
    ) -> io::Result<Self> {
        let terminal = Terminal::new(launch.cols, launch.rows, LINES_KEPT).map_err(io::Error::other)?;
        let Started {
            process,
            input,
            output,
        } = agentterm_pty::start(launch)?;
        let (sender, typed) = mpsc::channel::<Vec<u8>>();
        let flow = Arc::new(Flow::default());
        thread::Builder::new()
            .name("session input".into())
            .spawn(move || write_input(input, &typed))?;
        let (status, ended) = mpsc::channel();
        let waited = process.clone();
        thread::Builder::new()
            .name("session wait".into())
            .spawn(move || _ = status.send(waited.wait().unwrap_or(-1)))?;
        let (id, reader_flow) = (info.id, flow.clone());
        thread::Builder::new()
            .name("session output".into())
            .spawn(move || {
                read_output(output, id, &reader_flow, &events);
                _ = events.send(Event::Exited(id, ended.recv().unwrap_or(-1)));
            })?;
        Ok(Self {
            info,
            arbiter: SizeArbiter::default(),
            pending_typed: None,
            pending_startup: None,
            process,
            input: sender,
            terminal,
            flow,
            ringing: Ringing::new(mark),
            output: VecDeque::new(),
            written: 0,
        })
    }

    pub fn write(&self, bytes: &[u8]) {
        _ = self.input.send(bytes.to_vec());
    }

    /// For a thread that types later.
    pub fn typist(&self) -> Sender<Vec<u8>> {
        self.input.clone()
    }

    pub fn hang_up(&self) -> JoinHandle<()> {
        self.process.hang_up()
    }

    pub fn resize(&mut self, size: TermSize) {
        self.info.size = size;
        let (cols, rows) = cells(size);
        if let Err(error) = self.process.resize(cols, rows) {
            eprintln!("agenttermd: a session could not be resized: {error}");
        }
        if let Err(error) = self.terminal.resize(cols, rows) {
            eprintln!("agenttermd: a session's screen could not be resized: {error}");
        }
    }

    pub fn paste(&self, text: &str) {
        match self.terminal.encode_paste(text) {
            Ok(bytes) => self.write(&bytes),
            Err(error) => eprintln!("agenttermd: a text could not be pasted into a session: {error}"),
        }
    }

    /// Takes what the program wrote, and says what it has the user told, and whether its shell is
    /// in another folder than before.
    pub fn record(&mut self, bytes: &[u8]) -> (Vec<String>, bool) {
        self.flow.take(bytes.len());
        self.terminal.feed(bytes);
        let replies = self.terminal.take_replies();
        // The client in use answers the program's questions. With nobody there, the host does.
        if self.arbiter.answerer().is_none() && !replies.is_empty() {
            self.write(&replies);
        }
        self.written += bytes.len() as i64;
        self.output.extend(bytes);
        let excess = self.output.len().saturating_sub(OUTPUT_KEPT);
        self.output.drain(..excess);
        let mut rang = Vec::new();
        let before = self.info.cwd.clone();
        for heard in self.ringing.hear(bytes) {
            match heard {
                Heard::Text(text) => rang.push(text),
                Heard::Folder(folder) => {
                    self.info.cwd = files::to_wire(&folder);
                    // It says it before its prompt: what is typed now is there when it reads.
                    if let Some(startup) = self.pending_startup.take() {
                        self.write(startup.as_bytes());
                    }
                }
            }
        }
        (rang, self.info.cwd != before)
    }

    pub fn written(&self) -> i64 {
        self.written
    }

    /// Everything written after `position`, when that is still kept.
    pub fn output_since(&self, position: i64) -> Option<Vec<u8>> {
        let missed = usize::try_from(self.written.checked_sub(position)?).ok()?;
        let start = self.output.len().checked_sub(missed)?;
        Some(self.output.range(start..).copied().collect())
    }

    /// The screen and the lines above it as output, and how many lines are kept.
    pub fn screen(&self, lines_above: Option<usize>) -> (Vec<u8>, i64) {
        let screen = self.terminal.write_out(lines_above).unwrap_or_else(|error| {
            eprintln!("agenttermd: a session's screen could not be written out: {error}");
            Vec::new()
        });
        (screen, self.terminal.lines_above() as i64)
    }
}

pub fn cells(size: TermSize) -> (u16, u16) {
    let size = size.clamped();
    (size.cols as u16, size.rows as u16)
}

fn read_output(mut output: agentterm_pty::Output, id: SessionId, flow: &Flow, events: &Sender<Event>) {
    let mut buffer = vec![0; READ_SIZE];
    while let Ok(count @ 1..) = output.read(&mut buffer) {
        flow.add(count);
        if events.send(Event::Output(id, buffer[..count].to_vec())).is_err() {
            return;
        }
    }
}

fn write_input(mut input: agentterm_pty::Input, typed: &mpsc::Receiver<Vec<u8>>) {
    while let Ok(bytes) = typed.recv() {
        if input.write_all(&bytes).is_err() {
            return;
        }
    }
}
