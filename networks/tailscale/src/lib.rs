//! Lets devices of the same tailnet reach the host: it listens on the computer's Tailscale
//! address, which Tailscale encrypts and only the tailnet reaches. Never on the local network's.

use std::{
    net::{Ipv4Addr, SocketAddr, TcpListener},
    path::PathBuf,
    process::{Command, Stdio},
    thread::{self, JoinHandle},
    time::Duration,
};

use agentterm_host::{Door, Network, Reach, find_program};
use serde_json::Value;

/// How often the address is looked at, while there is one and while there is not. Asking Tailscale
/// starts a program, so that is done less.
const ADDRESS_CHECK: Duration = Duration::from_secs(15);
const ADDRESS_WAIT: Duration = Duration::from_secs(60);

pub struct Tailscale;

impl Network for Tailscale {
    fn name(&self) -> &str {
        "tailscale"
    }

    fn run(self: Box<Self>, door: Door) {
        // Kept when the address goes: it is the same one that comes back.
        let mut listening: Option<(Ipv4Addr, JoinHandle<()>)> = None;
        let mut is_ready = false;
        loop {
            // An address that can be bound is this computer's. Trying starts no program.
            let is_there = |address: Ipv4Addr| TcpListener::bind((address, 0)).is_ok();
            if !is_ready || !listening.as_ref().is_some_and(|(address, _)| is_there(*address)) {
                let reach = open(&door, &mut listening);
                is_ready = matches!(reach, Reach::Ready { .. });
                if door.report(reach).is_err() {
                    return;
                }
            }
            thread::sleep(if is_ready { ADDRESS_CHECK } else { ADDRESS_WAIT });
        }
    }
}

fn open(door: &Door, listening: &mut Option<(Ipv4Addr, JoinHandle<()>)>) -> Reach {
    let (address, name) = match status() {
        Ok(found) => found,
        Err(reason) => {
            return Reach::Unavailable {
                reason: reason.into(),
            };
        }
    };
    if !listening
        .as_ref()
        .is_some_and(|(known, thread)| *known == address && !thread.is_finished())
    {
        match door.listen(SocketAddr::from((address, door.port()))) {
            Ok(thread) => *listening = Some((address, thread)),
            Err(error) => {
                let reason = format!(
                    "Port {} of the Tailscale address cannot be used: {error}",
                    door.port()
                );
                return Reach::Unavailable { reason };
            }
        }
    }
    Reach::Ready {
        url: format!("ws://{name}:{}", door.port()),
    }
}

/// The computer's address in the tailnet, and its name there or the address again.
fn status() -> Result<(Ipv4Addr, String), &'static str> {
    let program = program().ok_or("Tailscale is not installed.")?;
    let mut command = Command::new(program);
    command
        .args(["status", "--json", "--peers=false"])
        .stdin(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    let answer = command
        .output()
        .ok()
        .and_then(|output| serde_json::from_slice(&output.stdout).ok());
    answer.map_or(Err(NOT_CONNECTED), |answer| read(&answer))
}

const NOT_CONNECTED: &str = "Tailscale is not connected.";

fn program() -> Option<PathBuf> {
    let usual = if cfg!(windows) {
        "C:\\Program Files\\Tailscale\\tailscale.exe"
    } else {
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    };
    find_program("tailscale").or_else(|| Some(PathBuf::from(usual)).filter(|file| file.exists()))
}

fn read(answer: &Value) -> Result<(Ipv4Addr, String), &'static str> {
    match answer["BackendState"].as_str() {
        Some("Running") => {}
        Some("NeedsLogin") => return Err("Tailscale is not signed in."),
        _ => return Err(NOT_CONNECTED),
    }
    let addresses = answer["TailscaleIPs"]
        .as_array()
        .map(Vec::as_slice)
        .unwrap_or_default();
    let ours = addresses
        .iter()
        .filter_map(|address| address.as_str()?.parse().ok())
        .find(is_tailscale);
    let address = ours.ok_or(NOT_CONNECTED)?;
    let name = answer["Self"]["DNSName"]
        .as_str()
        .map(|name| name.trim_end_matches('.'))
        .filter(|n| !n.is_empty());
    Ok((address, name.map_or_else(|| address.to_string(), str::to_owned)))
}

/// 100.64.0.0/10, where Tailscale gives every device its address.
fn is_tailscale(address: &Ipv4Addr) -> bool {
    let [first, second, ..] = address.octets();
    first == 100 && second & 0xC0 == 64
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn a_connected_computer_has_its_address_and_name() {
        let answer = json!({
            "BackendState": "Running",
            "TailscaleIPs": ["fd7a:115c:a1e0::1", "100.101.102.103"],
            "Self": { "DNSName": "pc.tail1234.ts.net." }
        });
        let address = "100.101.102.103".parse().unwrap();
        assert_eq!(read(&answer), Ok((address, "pc.tail1234.ts.net".into())));
    }

    #[test]
    fn an_address_that_is_not_tailscales_is_never_taken() {
        let answer = json!({ "BackendState": "Running", "TailscaleIPs": ["192.168.1.5", "100.128.0.1"] });
        assert_eq!(read(&answer), Err(NOT_CONNECTED));
        assert_eq!(
            read(&json!({ "BackendState": "NeedsLogin" })),
            Err("Tailscale is not signed in.")
        );
        assert_eq!(read(&json!({})), Err(NOT_CONNECTED));
    }
}
