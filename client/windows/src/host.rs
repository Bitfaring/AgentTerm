//! This computer's own host. The window is one of its clients, as a phone is: closing it ends no
//! session. The host is started when none runs.

use std::{
    env, fs,
    io::{self, ErrorKind},
    net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream},
    os::windows::process::CommandExt,
    process::{Command, Stdio},
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};

use agentterm_client::local;
use agentterm_protocol::Channel;

pub const CHANNEL: Channel = if cfg!(feature = "release-channel") {
    Channel::Release
} else {
    Channel::Dev
};

const PROGRAM: &str = "agenttermd.exe";
const CREATE_NO_WINDOW: u32 = 0x0800_0000;
/// Windows does not refuse a connection to a port nobody has at once, but tries again for seconds.
/// One that somebody has is there right away.
const ANSWER: Duration = Duration::from_millis(20);
const PATIENCE: Duration = Duration::from_secs(8);

/// Its address and the owner's secret, once it answers.
pub fn reach() -> io::Result<(String, String)> {
    // Two tries at once would start two.
    static STARTING: Mutex<()> = Mutex::new(());
    let _one = STARTING.lock().unwrap();
    let port = local::port(CHANNEL)?;
    if is_free(port) {
        start()?;
        let deadline = Instant::now() + PATIENCE;
        while !answers(port) {
            if Instant::now() > deadline {
                let log = local::folder(CHANNEL)?.join("host.log");
                let said = format!("{PROGRAM} did not start. What it said is in {}", log.display());
                return Err(io::Error::new(ErrorKind::TimedOut, said));
            }
            thread::sleep(Duration::from_millis(5));
        }
    }
    local::access(CHANNEL)
}

/// Known at once, which [`answers`] is not. Only before the host is started: it needs the port.
fn is_free(port: u16) -> bool {
    TcpListener::bind((Ipv4Addr::LOCALHOST, port)).is_ok()
}

fn answers(port: u16) -> bool {
    TcpStream::connect_timeout(&SocketAddr::from((Ipv4Addr::LOCALHOST, port)), ANSWER).is_ok()
}

fn start() -> io::Result<()> {
    let program = env::current_exe()?.with_file_name(PROGRAM);
    let folder = local::folder(CHANNEL)?;
    fs::create_dir_all(&folder)?;
    let log = fs::File::create(folder.join("host.log"))?;
    Command::new(&program)
        .arg("run")
        // Not where the window was started from, which could then not be removed.
        .current_dir(local::home()?)
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log)
        .spawn()
        .map(|_| ())
        .map_err(|error| io::Error::new(error.kind(), format!("{} ({error})", program.display())))
}
