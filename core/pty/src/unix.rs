//! The pseudo terminals of macOS and Linux.

use std::{
    fs::File,
    io::{self, ErrorKind, Read, Write},
    mem,
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd, RawFd},
        unix::process::CommandExt,
    },
    process::Command,
    ptr,
    sync::{Arc, Mutex},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use libc::{c_int, pid_t, winsize};

use crate::{Launch, Started};

/// How long a program may take to end once its terminal is gone, before it is ended for it.
const HANG_UP_GRACE: Duration = Duration::from_secs(3);
/// How long what the program left behind may go on writing after its end.
const LAST_WORDS: Duration = Duration::from_millis(500);
/// Those a program that starts this one may have turned off, which would last through `exec`.
const SIGNALS: [c_int; 6] = [
    libc::SIGHUP,
    libc::SIGINT,
    libc::SIGQUIT,
    libc::SIGTERM,
    libc::SIGCHLD,
    libc::SIGALRM,
];

struct Shared {
    terminal: OwnedFd,
    pid: pid_t,
    /// Whether the system may have given its number to another program. Behind a lock, so that a
    /// signal never goes to that one.
    is_gone: Mutex<bool>,
    /// Closed when the program ended, which `Output` waits for.
    running: Mutex<Option<OwnedFd>>,
}

#[derive(Clone)]
pub struct Process(Arc<Shared>);

impl Process {
    pub fn resize(&self, cols: u16, rows: u16) -> io::Result<()> {
        let size = size(cols, rows);
        // SAFETY: the terminal is open for as long as `self`, and the request takes a `winsize`.
        succeeded(unsafe { libc::ioctl(self.0.terminal.as_raw_fd(), libc::TIOCSWINSZ, &size) })
    }

    /// Waits for the program to end and gives its exit code. Its output ends after this.
    pub fn wait(&self) -> io::Result<i32> {
        // Without the lock, and leaving it there: its number stays its own until it is taken below.
        self.0.has_ended(0)?;
        let mut is_gone = self.0.is_gone.lock().unwrap();
        let mut status = 0;
        // SAFETY: a plain call. It has ended, so this does not block.
        let taken = succeeded(unsafe { libc::waitpid(self.0.pid, &mut status, 0) });
        *is_gone = true;
        drop(is_gone);
        self.0.running.lock().unwrap().take();
        taken?;
        Ok(if libc::WIFSIGNALED(status) {
            // As shells say it.
            128 + libc::WTERMSIG(status)
        } else {
            libc::WEXITSTATUS(status)
        })
    }

    /// Tells every program on the terminal that it is gone, as closing a window does.
    /// The thread it returns ends when the program has.
    pub fn hang_up(&self) -> JoinHandle<()> {
        let shared = Arc::clone(&self.0);
        thread::spawn(move || {
            shared.signal(libc::SIGHUP);
            // One that is stopped would not hear of it.
            shared.signal(libc::SIGCONT);
            let deadline = Instant::now() + HANG_UP_GRACE;
            while Instant::now() < deadline {
                // An error says that somebody else took it, and so that it has.
                if shared.has_ended(libc::WNOHANG).unwrap_or(true) {
                    return;
                }
                thread::sleep(Duration::from_millis(5));
            }
            shared.signal(libc::SIGKILL);
        })
    }
}

impl Shared {
    /// Whether it ended. It is left for `wait` to take.
    fn has_ended(&self, how: c_int) -> io::Result<bool> {
        loop {
            // SAFETY: zeros are a valid `siginfo_t`, which the call fills in.
            let (result, about) = unsafe {
                let mut about: libc::siginfo_t = mem::zeroed();
                let how = how | libc::WEXITED | libc::WNOWAIT;
                let result = libc::waitid(libc::P_PID, self.pid as libc::id_t, &mut about, how);
                (result, about)
            };
            match succeeded(result) {
                Err(error) if error.kind() == ErrorKind::Interrupted => {}
                // Without the signal's number it says that there is nothing yet.
                result => return result.map(|()| about.si_signo != 0),
            }
        }
    }

    /// To the program and those beside it, and to what is in front on its terminal.
    fn signal(&self, signal: c_int) {
        let is_gone = self.is_gone.lock().unwrap();
        if *is_gone {
            return;
        }
        // SAFETY: plain calls. The program leads a group with its own number, which nothing else
        // has while it was not taken. Whoever is in front is on this terminal.
        unsafe {
            let front = libc::tcgetpgrp(self.terminal.as_raw_fd());
            if front > 0 && front != self.pid {
                libc::kill(-front, signal);
            }
            libc::kill(-self.pid, signal);
        }
    }
}

pub struct Input(File);

pub struct Output {
    terminal: File,
    /// Its other end is closed when the program ended.
    running: OwnedFd,
    ended: Option<Instant>,
}

impl Write for Input {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.write(bytes)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Read for Output {
    /// 0 once the program ended. What it left running may hold the terminal open for as long as it
    /// likes, so the terminal's own end is not waited for.
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        loop {
            let watched = |fd: RawFd| libc::pollfd {
                fd,
                events: libc::POLLIN,
                revents: 0,
            };
            let mut both = [
                watched(self.terminal.as_raw_fd()),
                watched(self.running.as_raw_fd()),
            ];
            // Once it ended only what is there already is read.
            let (count, patience) = if self.ended.is_some() { (1, 0) } else { (2, -1) };
            // SAFETY: `both` holds at least `count`, open for as long as `self`.
            match succeeded(unsafe { libc::poll(both.as_mut_ptr(), count, patience) }) {
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                result => result?,
            }
            let is_late = self.ended.is_some_and(|ended| ended.elapsed() > LAST_WORDS);
            if both[0].revents != 0 && !is_late {
                match self.terminal.read(buffer) {
                    Err(error) if error.kind() == ErrorKind::Interrupted => {}
                    // How Linux says that nobody has the terminal any more.
                    Err(error) if error.raw_os_error() == Some(libc::EIO) => return Ok(0),
                    result => return result,
                }
            } else if self.ended.is_some() {
                return Ok(0);
            } else if both[1].revents != 0 {
                self.ended = Some(Instant::now());
            }
        }
    }
}

pub fn start(launch: &Launch) -> io::Result<Started> {
    let (terminal, programs) = open(launch.cols, launch.rows)?;
    let (watched, running) = pipe()?;
    let mut command = Command::new(&launch.program);
    command
        .args(&launch.args)
        .current_dir(&launch.cwd)
        .stdin(programs.try_clone()?)
        .stdout(programs.try_clone()?)
        .stderr(programs);
    for (name, value) in &launch.env {
        match value {
            Some(value) => command.env(name, value),
            None => command.env_remove(name),
        };
    }
    // SAFETY: only calls that are allowed between `fork` and `exec`.
    unsafe { command.pre_exec(own_the_terminal) };
    let input = terminal.try_clone()?;
    let output = terminal.try_clone()?;
    // `Child` does not end its program when it goes, and `Process` waits for it.
    let pid = command.spawn()?.id() as pid_t;
    let shared = Shared {
        terminal,
        pid,
        is_gone: Mutex::new(false),
        running: Mutex::new(Some(running)),
    };
    Ok(Started {
        process: Process(Arc::new(shared)),
        input: Input(input.into()),
        output: Output {
            terminal: output.into(),
            running: watched,
            ended: None,
        },
    })
}

/// Makes the terminal the program's own. Without that it hears of no new size and no Ctrl+C.
fn own_the_terminal() -> io::Result<()> {
    // SAFETY: plain calls. The terminal is the standard input by now.
    unsafe {
        for signal in SIGNALS {
            libc::signal(signal, libc::SIG_DFL);
        }
        succeeded(libc::setsid())?;
        // The request is of another type on each system.
        succeeded(libc::ioctl(0, libc::TIOCSCTTY as _, 0))
    }
}

/// Our side of a new terminal, and the programs'.
fn open(cols: u16, rows: u16) -> io::Result<(OwnedFd, OwnedFd)> {
    let (mut ours, mut programs) = (-1, -1);
    let mut size = size(cols, rows);
    // SAFETY: the places are valid, and null takes what is usual. Both are open once it succeeded,
    // and owned from here on.
    unsafe {
        succeeded(libc::openpty(
            &mut ours,
            &mut programs,
            ptr::null_mut(),
            ptr::null_mut(),
            &raw mut size,
        ))?;
        kept_from_programs(OwnedFd::from_raw_fd(ours), OwnedFd::from_raw_fd(programs))
    }
}

fn pipe() -> io::Result<(OwnedFd, OwnedFd)> {
    let mut ends = [-1; 2];
    // SAFETY: there is room for both, which are open once it succeeded and owned from here on.
    unsafe {
        succeeded(libc::pipe(ends.as_mut_ptr()))?;
        kept_from_programs(OwnedFd::from_raw_fd(ends[0]), OwnedFd::from_raw_fd(ends[1]))
    }
}

/// Programs that are started get none of what is open here but what they are given.
fn kept_from_programs(one: OwnedFd, other: OwnedFd) -> io::Result<(OwnedFd, OwnedFd)> {
    for fd in [&one, &other] {
        // SAFETY: open, as it is owned.
        succeeded(unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) })?;
    }
    Ok((one, other))
}

fn size(cols: u16, rows: u16) -> winsize {
    winsize {
        ws_row: rows.max(1),
        ws_col: cols.max(1),
        ws_xpixel: 0,
        ws_ypixel: 0,
    }
}

fn succeeded(result: c_int) -> io::Result<()> {
    if result < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}
