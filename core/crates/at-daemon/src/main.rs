//! `agenttermd`: the background service that holds the desktop's sessions (DESIGN section 2,
//! "Processes"), as v1's host did. Every shell lives here, so quitting or crashing the app ends
//! none; the app is a client of the service through a socket only its user can open, and devices
//! reach the same sessions over Tailscale.
//!
//!     agenttermd --folder <dir> [--name <machine name>] [--port <port>]
//!
//! The app starts it through launchd (a launch agent, at login too), which starts it again should
//! it crash. One runs per folder: a second one started on the same folder exits at once.

use std::collections::HashMap;
use std::ffi::CStr;
use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};

use at_host::{Config, DEFAULT_PORT, Desktop, Host, Listen};
use at_session::{Options, Session, SessionHandle};
use at_vt::GridSize;

/// The socket the app connects to, in the service's folder.
const SOCKET_FILE: &str = "agenttermd.sock";
/// Exit code when another service already runs on the folder: launchd is not to restart it.
const EXIT_ALREADY_RUNNING: u8 = 0;
const EXIT_FAILED: u8 = 1;
const EXIT_USAGE: u8 = 2;

/// The sessions, owned here; the host holds their handles.
#[derive(Default)]
struct Sessions {
    next: AtomicU64,
    open: Mutex<HashMap<u64, Session>>,
}

impl Desktop for &'static Sessions {
    fn open_tab(&self, cols: u16, rows: u16, cwd: &str) -> Option<(u64, SessionHandle)> {
        let size = GridSize {
            cols: cols.max(1),
            rows: rows.max(1),
        };
        let cwd = (!cwd.is_empty()).then_some(cwd);
        let options = match Options::login_shell(size, cwd, 0) {
            Ok(options) => options,
            Err(error) => {
                eprintln!("agenttermd: the shell could not be prepared: {error}");
                return None;
            }
        };
        // The host watches each session through its handle; nothing more is asked here.
        let session = match Session::spawn(options, Box::new(|_| {})) {
            Ok(session) => session,
            Err(error) => {
                eprintln!("agenttermd: the shell did not start: {error}");
                return None;
            }
        };
        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        let handle = session.handle();
        self.open
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, session);
        Some((id, handle))
    }

    fn close_tab(&self, session: u64) {
        let closed = self
            .open
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&session);
        // Dropped outside the lock: it waits for the session's threads.
        drop(closed);
    }
}

struct Arguments {
    folder: PathBuf,
    name: String,
    port: u16,
}

fn parse(mut args: impl Iterator<Item = String>) -> Result<Arguments, String> {
    let mut folder = None;
    let mut name = None;
    let mut port = DEFAULT_PORT;
    while let Some(arg) = args.next() {
        let mut value = || args.next().ok_or(format!("{arg} needs a value"));
        match arg.as_str() {
            "--folder" => folder = Some(PathBuf::from(value()?)),
            "--name" => name = Some(value()?),
            "--port" => {
                port = value()?
                    .parse()
                    .map_err(|_| "--port needs a number".to_owned())?;
            }
            other => return Err(format!("unknown argument {other}")),
        }
    }
    Ok(Arguments {
        folder: folder.ok_or("--folder is needed")?,
        name: name.unwrap_or_else(machine_name),
        port,
    })
}

fn machine_name() -> String {
    let mut buffer = [0u8; 256];
    // SAFETY: the buffer is writable for its length.
    if unsafe { libc::gethostname(buffer.as_mut_ptr().cast(), buffer.len()) } == 0 {
        let end = buffer.iter().position(|&b| b == 0).unwrap_or(buffer.len());
        let name = String::from_utf8_lossy(&buffer[..end]);
        return name.trim_end_matches(".local").to_owned();
    }
    "AgentTerm".to_owned()
}

/// launchd may start the service without `SHELL`: the user's shell is then the account's.
fn ensure_shell() {
    if std::env::var_os("SHELL").is_some_and(|shell| !shell.is_empty()) {
        return;
    }
    // SAFETY: getpwuid returns the calling user's static entry or null; it is read at once.
    let shell = unsafe {
        let entry = libc::getpwuid(libc::getuid());
        if entry.is_null() || (*entry).pw_shell.is_null() {
            return;
        }
        CStr::from_ptr((*entry).pw_shell)
            .to_string_lossy()
            .into_owned()
    };
    // SAFETY: called before any other thread exists.
    unsafe { std::env::set_var("SHELL", shell) };
}

fn main() -> ExitCode {
    let arguments = match parse(std::env::args().skip(1)) {
        Ok(arguments) => arguments,
        Err(error) => {
            eprintln!("agenttermd: {error}");
            eprintln!("usage: agenttermd --folder <dir> [--name <machine name>] [--port <port>]");
            return ExitCode::from(EXIT_USAGE);
        }
    };
    ensure_shell();
    let sessions: &'static Sessions = Box::leak(Box::default());
    let config = Config {
        local_socket: Some(arguments.folder.join(SOCKET_FILE)),
        folder: arguments.folder,
        host_name: arguments.name,
        port: arguments.port,
        listen: Listen::Tailscale,
        remote: None,
    };
    let host = match Host::start(config, Box::new(sessions)) {
        Ok(host) => host,
        Err(error) if error.kind() == std::io::ErrorKind::ResourceBusy => {
            eprintln!("agenttermd: another service runs on this folder");
            return ExitCode::from(EXIT_ALREADY_RUNNING);
        }
        Err(error) => {
            eprintln!("agenttermd: the service did not start: {error}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    eprintln!(
        "agenttermd: serving, devices {}",
        match host.address() {
            Some(address) => format!("let in at {address}"),
            None if host.remote_failure().is_empty() => "turned away".to_owned(),
            None => format!("not reachable: {}", host.remote_failure()),
        }
    );
    // Everything happens on the host's threads; launchd stops the service with a signal.
    loop {
        std::thread::park();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(list: &[&str]) -> impl Iterator<Item = String> {
        list.iter()
            .map(|arg| (*arg).to_owned())
            .collect::<Vec<_>>()
            .into_iter()
    }

    #[test]
    fn arguments_are_read() {
        let parsed = parse(args(&[
            "--folder",
            "/tmp/x",
            "--name",
            "Mạnh's Mac",
            "--port",
            "7721",
        ]))
        .unwrap();
        assert_eq!(parsed.folder, PathBuf::from("/tmp/x"));
        assert_eq!(parsed.name, "Mạnh's Mac");
        assert_eq!(parsed.port, 7721);
        assert!(parse(args(&["--name", "x"])).is_err());
        assert!(parse(args(&["--folder"])).is_err());
        assert!(parse(args(&["--folder", "/tmp", "--port", "x"])).is_err());
    }
}
