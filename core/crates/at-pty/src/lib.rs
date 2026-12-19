//! Starts a program on a pseudo terminal.
//!
//! The terminal is made the child's controlling terminal (`setsid` + `TIOCSCTTY`): without it the
//! child gets no `SIGWINCH`, and a full-screen program never redraws after a resize. zsh does not
//! claim a terminal by itself, so everything started through it would run without one (AgentTerm 1
//! learned this the hard way). Between `fork` and `exec` the child calls only async-signal-safe
//! functions, which is what makes `fork` acceptable in a threaded process.

#![cfg(unix)]

use std::ffi::{CString, OsStr};
use std::fs::File;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;

/// A grid size in cells.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GridSize {
    pub cols: u16,
    pub rows: u16,
}

/// What to start.
#[derive(Clone, Debug)]
pub struct Command {
    pub program: CString,
    pub args: Vec<CString>,
    /// Extra environment entries, `NAME=value`, added to the inherited environment.
    pub env: Vec<CString>,
    pub cwd: Option<CString>,
}

impl Command {
    /// `program` with `args`; `args` does not include the program's own name.
    pub fn new(program: impl AsRef<OsStr>, args: &[&str]) -> io::Result<Self> {
        Ok(Self {
            program: to_cstring(program.as_ref().as_bytes())?,
            args: args
                .iter()
                .map(|a| to_cstring(a.as_bytes()))
                .collect::<io::Result<_>>()?,
            env: Vec::new(),
            cwd: None,
        })
    }

    pub fn env(mut self, name: &str, value: &str) -> io::Result<Self> {
        self.env
            .push(to_cstring(format!("{name}={value}").as_bytes())?);
        Ok(self)
    }

    pub fn cwd(mut self, dir: impl AsRef<OsStr>) -> io::Result<Self> {
        self.cwd = Some(to_cstring(dir.as_ref().as_bytes())?);
        Ok(self)
    }
}

fn to_cstring(bytes: &[u8]) -> io::Result<CString> {
    CString::new(bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "contains a NUL byte"))
}

/// A running child on a pseudo terminal. Dropping it hangs the child up.
#[derive(Debug)]
pub struct Pty {
    master: File,
    pid: libc::pid_t,
    exited: Option<ExitStatus>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ExitStatus {
    Code(i32),
    Signal(i32),
}

impl Pty {
    pub fn spawn(command: &Command, size: GridSize) -> io::Result<Self> {
        let (master, slave) = open_pty(size)?;

        // Everything the child needs is built before fork: allocating after it is not allowed.
        let mut argv: Vec<*const libc::c_char> = Vec::with_capacity(command.args.len() + 2);
        argv.push(command.program.as_ptr());
        argv.extend(command.args.iter().map(|a| a.as_ptr()));
        argv.push(std::ptr::null());
        let env = build_env(&command.env);
        let mut envp: Vec<*const libc::c_char> = env.iter().map(|e| e.as_ptr()).collect();
        envp.push(std::ptr::null());
        let cwd = command.cwd.as_ref().map(|c| c.as_ptr());
        let max_fd = max_open_fd();

        // A close-on-exec pipe carries errno back if exec fails; a successful exec closes it.
        let (err_read, err_write) = pipe_cloexec()?;

        // SAFETY: the child branch only calls async-signal-safe functions on memory prepared above.
        let pid = unsafe { libc::fork() };
        if pid < 0 {
            return Err(io::Error::last_os_error());
        }
        if pid == 0 {
            unsafe {
                child_after_fork(
                    slave.as_raw_fd(),
                    err_write.as_raw_fd(),
                    max_fd,
                    cwd,
                    &argv,
                    &envp,
                )
            }
        }

        drop(slave);
        drop(err_write);
        let mut errno_bytes = [0u8; 4];
        let read = loop {
            let n = unsafe {
                libc::read(
                    err_read.as_raw_fd(),
                    errno_bytes.as_mut_ptr().cast(),
                    errno_bytes.len(),
                )
            };
            if n < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            break n;
        };
        if read == 4 {
            let mut status = 0;
            unsafe { libc::waitpid(pid, &mut status, 0) };
            return Err(io::Error::from_raw_os_error(i32::from_ne_bytes(
                errno_bytes,
            )));
        }

        Ok(Self {
            master: File::from(master),
            pid,
            exited: None,
        })
    }

    /// Read and write the child's terminal.
    pub fn master(&self) -> &File {
        &self.master
    }

    pub fn pid(&self) -> libc::pid_t {
        self.pid
    }

    /// Changes the terminal's size; the kernel sends the foreground process group `SIGWINCH`.
    pub fn resize(&self, size: GridSize) -> io::Result<()> {
        let winsize = to_winsize(size);
        if unsafe { libc::ioctl(self.master.as_raw_fd(), libc::TIOCSWINSZ, &winsize) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    /// Hangs the child up. It is killed if it is still there 3 seconds later.
    pub fn hang_up(&mut self) -> io::Result<ExitStatus> {
        if let Some(status) = self.exited {
            return Ok(status);
        }
        unsafe { libc::kill(self.pid, libc::SIGHUP) };
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(3);
        while std::time::Instant::now() < deadline {
            if let Some(status) = self.try_wait()? {
                return Ok(status);
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        unsafe { libc::kill(self.pid, libc::SIGKILL) };
        self.wait()
    }

    pub fn try_wait(&mut self) -> io::Result<Option<ExitStatus>> {
        self.wait_with(libc::WNOHANG)
    }

    pub fn wait(&mut self) -> io::Result<ExitStatus> {
        Ok(self
            .wait_with(0)?
            .expect("a blocking waitpid returns a status"))
    }

    fn wait_with(&mut self, flags: libc::c_int) -> io::Result<Option<ExitStatus>> {
        if let Some(status) = self.exited {
            return Ok(Some(status));
        }
        let mut status = 0;
        let result = loop {
            let r = unsafe { libc::waitpid(self.pid, &mut status, flags) };
            if r < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            break r;
        };
        if result < 0 {
            return Err(io::Error::last_os_error());
        }
        if result == 0 {
            return Ok(None);
        }
        let exit = if libc::WIFSIGNALED(status) {
            ExitStatus::Signal(libc::WTERMSIG(status))
        } else {
            ExitStatus::Code(libc::WEXITSTATUS(status))
        };
        self.exited = Some(exit);
        Ok(Some(exit))
    }
}

impl Drop for Pty {
    fn drop(&mut self) {
        if self.exited.is_none() {
            let _ = self.hang_up();
        }
    }
}

fn to_winsize(size: GridSize) -> libc::winsize {
    libc::winsize {
        ws_row: size.rows,
        ws_col: size.cols,
        ws_xpixel: 0,
        ws_ypixel: 0,
    }
}

fn open_pty(size: GridSize) -> io::Result<(OwnedFd, OwnedFd)> {
    let mut master = -1;
    let mut slave = -1;
    let mut winsize = to_winsize(size);
    let result = unsafe {
        libc::openpty(
            &mut master,
            &mut slave,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut winsize,
        )
    };
    if result != 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: openpty returned two new descriptors that nothing else owns.
    let (master, slave) = unsafe { (OwnedFd::from_raw_fd(master), OwnedFd::from_raw_fd(slave)) };
    set_cloexec(master.as_raw_fd())?;
    set_cloexec(slave.as_raw_fd())?;
    Ok((master, slave))
}

fn set_cloexec(fd: libc::c_int) -> io::Result<()> {
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFD) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFD, flags | libc::FD_CLOEXEC) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

fn pipe_cloexec() -> io::Result<(OwnedFd, OwnedFd)> {
    let mut fds = [0; 2];
    if unsafe { libc::pipe(fds.as_mut_ptr()) } != 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: pipe returned two new descriptors that nothing else owns.
    let pair = unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) };
    set_cloexec(fds[0])?;
    set_cloexec(fds[1])?;
    Ok(pair)
}

/// The parent's environment with `extra` set on top, and a UTF-8 locale when none is set:
/// without one, Vietnamese and every other non-ASCII text reaches programs as `?`.
fn build_env(extra: &[CString]) -> Vec<CString> {
    let name_of = |entry: &[u8]| entry.split(|&b| b == b'=').next().unwrap_or(&[]).to_vec();
    let overridden: Vec<Vec<u8>> = extra.iter().map(|e| name_of(e.as_bytes())).collect();
    let mut env: Vec<CString> = std::env::vars_os()
        .filter(|(name, _)| !overridden.iter().any(|o| o.as_slice() == name.as_bytes()))
        .filter_map(|(name, value)| {
            let mut entry = name.as_bytes().to_vec();
            entry.push(b'=');
            entry.extend_from_slice(value.as_bytes());
            CString::new(entry).ok()
        })
        .collect();
    env.extend(extra.iter().cloned());
    let has_locale = env.iter().any(|e| {
        let name = name_of(e.as_bytes());
        name == b"LANG" || name == b"LC_ALL" || name == b"LC_CTYPE"
    });
    if !has_locale {
        env.push(CString::new("LANG=en_US.UTF-8").expect("no NUL"));
    }
    env
}

fn max_open_fd() -> libc::c_int {
    let limit = unsafe { libc::sysconf(libc::_SC_OPEN_MAX) };
    if limit <= 0 {
        1024
    } else {
        limit.min(65_536) as libc::c_int
    }
}

/// Runs in the forked child. Never returns.
unsafe fn child_after_fork(
    slave: libc::c_int,
    err_write: libc::c_int,
    max_fd: libc::c_int,
    cwd: Option<*const libc::c_char>,
    argv: &[*const libc::c_char],
    envp: &[*const libc::c_char],
) -> ! {
    unsafe {
        let fail = |err_write: libc::c_int| -> ! {
            let errno = *errno_location();
            let bytes = errno.to_ne_bytes();
            libc::write(err_write, bytes.as_ptr().cast(), bytes.len());
            libc::_exit(127);
        };

        // The parent may have blocked or ignored signals; a shell expects the defaults.
        let mut set: libc::sigset_t = std::mem::zeroed();
        libc::sigemptyset(&mut set);
        libc::sigprocmask(libc::SIG_SETMASK, &set, std::ptr::null_mut());
        for signal in [
            libc::SIGCHLD,
            libc::SIGHUP,
            libc::SIGINT,
            libc::SIGQUIT,
            libc::SIGTERM,
            libc::SIGALRM,
            libc::SIGPIPE,
        ] {
            libc::signal(signal, libc::SIG_DFL);
        }

        if libc::setsid() < 0 {
            fail(err_write);
        }
        if libc::ioctl(slave, libc::TIOCSCTTY as _, 0) < 0 {
            fail(err_write);
        }
        for target in 0..3 {
            if libc::dup2(slave, target) < 0 {
                fail(err_write);
            }
        }
        // Every other descriptor stays with the parent: its sockets and other sessions' terminals.
        for fd in 3..max_fd {
            if fd != err_write {
                libc::close(fd);
            }
        }
        if let Some(dir) = cwd
            && libc::chdir(dir) < 0
        {
            fail(err_write);
        }
        execvpe(argv[0], argv.as_ptr(), envp.as_ptr());
        fail(err_write)
    }
}

#[cfg(target_vendor = "apple")]
unsafe fn errno_location() -> *mut libc::c_int {
    unsafe { libc::__error() }
}

#[cfg(not(target_vendor = "apple"))]
unsafe fn errno_location() -> *mut libc::c_int {
    unsafe { libc::__errno_location() }
}

/// `execvpe` is not in macOS's libc: set `environ`, then let `execvp` search `PATH`.
unsafe fn execvpe(
    program: *const libc::c_char,
    argv: *const *const libc::c_char,
    envp: *const *const libc::c_char,
) {
    unsafe extern "C" {
        static mut environ: *const *const libc::c_char;
    }
    unsafe {
        environ = envp;
        libc::execvp(program, argv);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;

    fn read_all(pty: &Pty) -> String {
        let mut out = Vec::new();
        let mut buf = [0u8; 4096];
        let mut master = pty.master();
        loop {
            match master.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => out.extend_from_slice(&buf[..n]),
                // Linux reports EIO once the child closed its side.
                Err(e) if e.raw_os_error() == Some(libc::EIO) => break,
                Err(e) => panic!("read failed: {e}"),
            }
        }
        String::from_utf8_lossy(&out).into_owned()
    }

    #[test]
    fn child_sees_its_size_and_a_controlling_terminal() {
        let command = Command::new("/bin/sh", &["-c", "stty size; tty; ps -o tty= -p $$"]).unwrap();
        let mut pty = Pty::spawn(&command, GridSize { cols: 97, rows: 31 }).unwrap();
        let out = read_all(&pty);
        assert!(out.contains("31 97"), "size not seen: {out:?}");
        assert!(!out.contains("not a tty"), "no terminal: {out:?}");
        assert!(!out.contains("??"), "no controlling terminal: {out:?}");
        assert_eq!(pty.wait().unwrap(), ExitStatus::Code(0));
    }

    #[test]
    fn resize_reaches_the_child_as_sigwinch() {
        let script = "trap 'stty size; exit 0' WINCH; echo ready; while :; do sleep 0.05; done";
        let command = Command::new("/bin/sh", &["-c", script]).unwrap();
        let mut pty = Pty::spawn(&command, GridSize { cols: 80, rows: 24 }).unwrap();
        let mut buf = [0u8; 64];
        let n = pty.master().read(&mut buf).unwrap();
        assert!(String::from_utf8_lossy(&buf[..n]).contains("ready"));
        pty.resize(GridSize {
            cols: 132,
            rows: 43,
        })
        .unwrap();
        let out = read_all(&pty);
        assert!(out.contains("43 132"), "resize not seen: {out:?}");
        assert_eq!(pty.wait().unwrap(), ExitStatus::Code(0));
    }

    #[test]
    fn a_utf8_locale_is_set_and_vietnamese_passes_unchanged() {
        let command = Command::new(
            "/bin/sh",
            &["-c", "locale | grep LC_CTYPE; printf 'Tiếng Việt\\n'"],
        )
        .unwrap()
        .env("LANG", "en_US.UTF-8")
        .unwrap();
        let mut pty = Pty::spawn(&command, GridSize { cols: 80, rows: 24 }).unwrap();
        let out = read_all(&pty);
        assert!(out.contains("UTF-8"), "{out:?}");
        assert!(out.contains("Tiếng Việt"), "{out:?}");
        pty.wait().unwrap();
    }

    #[test]
    fn a_missing_program_is_an_error_not_a_dead_child() {
        let command = Command::new("/nonexistent/program", &[]).unwrap();
        let err = Pty::spawn(&command, GridSize { cols: 80, rows: 24 }).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::NotFound);
    }

    #[test]
    fn hang_up_ends_a_shell_that_ignores_nothing() {
        let command = Command::new("/bin/sh", &["-c", "echo up; sleep 30"]).unwrap();
        let mut pty = Pty::spawn(&command, GridSize { cols: 80, rows: 24 }).unwrap();
        let mut buf = [0u8; 16];
        let n = pty.master().read(&mut buf).unwrap();
        assert!(n > 0, "the child wrote nothing before the hang-up");
        let start = std::time::Instant::now();
        let status = pty.hang_up().unwrap();
        assert!(start.elapsed() < std::time::Duration::from_secs(2));
        assert!(
            matches!(
                status,
                ExitStatus::Signal(libc::SIGHUP) | ExitStatus::Code(_)
            ),
            "{status:?}"
        );
    }
}
