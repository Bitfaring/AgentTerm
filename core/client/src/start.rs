//! Starts this computer's own host when none runs, for the app beside it. A window is one of its
//! clients, as a phone is: closing it ends no session.

use std::{
    env, fs,
    io::{self, ErrorKind},
    net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream},
    process::{Command, Stdio},
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};

use agentterm_protocol::Channel;

use crate::{local, running};

pub(crate) const PROGRAM: &str = if cfg!(windows) {
    "agenttermd.exe"
} else {
    "agenttermd"
};
/// Windows does not refuse a connection to a port nobody has at once, but tries again for seconds.
/// One that somebody has is there right away.
const ANSWER: Duration = Duration::from_millis(20);
const PATIENCE: Duration = Duration::from_secs(8);

/// Two tries at once would start two.
static STARTING: Mutex<()> = Mutex::new(());

/// Its address and the owner's secret, once it answers.
pub fn reach(channel: Channel) -> io::Result<(String, String)> {
    let _one = STARTING.lock().unwrap();
    let port = local::port(channel)?;
    if is_free(port) {
        start_and_wait(channel, port)?;
    }
    local::access(channel)
}

/// Ends the host with all its sessions, and starts the one beside this app: after an update the one
/// from before still runs. It is not asked to end, for that one may not know the question.
pub fn restart(channel: Channel) -> io::Result<()> {
    let _one = STARTING.lock().unwrap();
    let port = local::port(channel)?;
    if !is_free(port) {
        running::stop(port)?;
        let deadline = Instant::now() + PATIENCE;
        while !is_free(port) {
            if Instant::now() > deadline {
                let said = format!("{PROGRAM} did not stop.");
                return Err(io::Error::new(ErrorKind::TimedOut, said));
            }
            thread::sleep(Duration::from_millis(20));
        }
    }
    start_and_wait(channel, port)
}

fn start_and_wait(channel: Channel, port: u16) -> io::Result<()> {
    start(channel)?;
    let deadline = Instant::now() + PATIENCE;
    while !answers(port) {
        if Instant::now() > deadline {
            let log = local::folder(channel)?.join("host.log");
            let said = format!("{PROGRAM} did not start. What it said is in {}", log.display());
            return Err(io::Error::new(ErrorKind::TimedOut, said));
        }
        thread::sleep(Duration::from_millis(5));
    }
    Ok(())
}

/// Known at once, which [`answers`] is not. Only before the host is started: it needs the port.
fn is_free(port: u16) -> bool {
    TcpListener::bind((Ipv4Addr::LOCALHOST, port)).is_ok()
}

fn answers(port: u16) -> bool {
    TcpStream::connect_timeout(&SocketAddr::from((Ipv4Addr::LOCALHOST, port)), ANSWER).is_ok()
}

fn start(channel: Channel) -> io::Result<()> {
    let program = env::current_exe()?.with_file_name(PROGRAM);
    let folder = local::folder(channel)?;
    fs::create_dir_all(&folder)?;
    let log = fs::File::create(folder.join("host.log"))?;
    let mut command = Command::new(&program);
    stand_alone(&mut command);
    command
        .arg("run")
        // Not where the window was started from, which could then not be removed.
        .current_dir(local::home()?)
        .stdin(Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log)
        .spawn()
        .map(|_| ())
        .map_err(|error| io::Error::new(error.kind(), format!("{} ({error})", program.display())))
}

/// It goes on without the app, and is not stopped with it.
fn stand_alone(command: &mut Command) {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        // A group of its own: Ctrl+C where the app was started from is not for it.
        command.process_group(0);
    }
}
