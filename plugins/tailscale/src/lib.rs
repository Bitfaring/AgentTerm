//! Lets devices of the same tailnet reach the host: it listens on the computer's Tailscale
//! address, which Tailscale encrypts and only the tailnet reaches. Never on the local network's.

use std::net::Ipv4Addr;

use agentterm_plugin::{Event, Host, Plugin, Run};
use serde_json::Value;

/// How often the address is looked at, in milliseconds, while there is one and while there is not.
/// Asking Tailscale starts a program, so that is done less.
const ADDRESS_CHECK: u64 = 15_000;
const ADDRESS_WAIT: u64 = 60_000;
const NOT_CONNECTED: &str = "Tailscale is not connected.";
/// Where it is when a shell does not find it.
const PLACES: [&str; 3] = [
    "tailscale",
    "C:\\Program Files\\Tailscale\\tailscale.exe",
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
];

pub struct Tailscale {
    host: Host,
    /// The address devices come in at.
    address: Option<Ipv4Addr>,
}

agentterm_plugin::export!(Tailscale);

impl Plugin for Tailscale {
    fn start(host: Host) -> Self {
        let mut tailscale = Self { host, address: None };
        tailscale.look();
        tailscale
    }

    fn on_event(&mut self, event: Event) {
        if let Event::Time { .. } = event {
            self.look();
        }
    }
}

impl Tailscale {
    fn look(&mut self) {
        // Listening again where it does already starts no program, and fails when the address went.
        let is_there = self
            .address
            .is_some_and(|address| self.host.listen(&address.to_string()).is_ok());
        if !is_there {
            let reach = self.open();
            self.host.set_reach(reach);
        }
        let wait = if self.address.is_some() {
            ADDRESS_CHECK
        } else {
            ADDRESS_WAIT
        };
        self.host.after("look", wait);
    }

    fn open(&mut self) -> Result<String, String> {
        self.address = None;
        let (address, name) = self.status()?;
        let port = self.host.listen(&address.to_string())?;
        self.address = Some(address);
        Ok(format!("ws://{name}:{port}"))
    }

    /// The computer's address in the tailnet, and its name there or the address again.
    fn status(&self) -> Result<(Ipv4Addr, String), String> {
        let program = PLACES
            .into_iter()
            .find(|program| self.host.find(program).is_some())
            .ok_or("Tailscale is not installed.")?;
        let run = Run {
            program: program.into(),
            args: ["status", "--json", "--peers=false"].map(Into::into).to_vec(),
            // The Mac app's program takes itself for the window when it is not run from a terminal,
            // as when AgentTerm was opened from the Dock.
            env: [("TAILSCALE_BE_CLI".into(), "1".into())].into(),
            ..Run::default()
        };
        let answer = serde_json::from_str(&self.host.run(run)?.stdout).unwrap_or_default();
        Ok(read(&answer)?)
    }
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
