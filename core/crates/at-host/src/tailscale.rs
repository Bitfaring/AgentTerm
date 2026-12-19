//! This machine's Tailscale address, chosen as v1 chooses it (DESIGN section 9): an address in
//! 100.64.0.0/10 that Tailscale says is its own, or, when Tailscale cannot be asked, one on a
//! tunnel interface of a machine that has Tailscale. Never another VPN's tunnel in the same range,
//! never the local network.

use std::net::Ipv4Addr;
use std::path::Path;
use std::process::Command;

/// Where the Tailscale command line tool is, on a Mac (inside the app) and from Homebrew.
const CLI_CANDIDATES: &[&str] = &[
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    "/opt/homebrew/bin/tailscale",
    "/usr/local/bin/tailscale",
    "/usr/bin/tailscale",
];

fn cli() -> Option<&'static str> {
    CLI_CANDIDATES
        .iter()
        .copied()
        .find(|path| Path::new(path).exists())
}

/// Whether Tailscale is on this machine.
pub fn is_installed() -> bool {
    cli().is_some()
}

/// The IPv4 addresses Tailscale says are this machine's (`tailscale ip -4`); None when it could
/// not be asked.
fn own_addresses() -> Option<Vec<Ipv4Addr>> {
    // The Mac app's program is the command line tool only when told so or run from a terminal;
    // under launchd, with neither, it tries to start a second copy of the app instead.
    let output = Command::new(cli()?)
        .args(["ip", "-4"])
        .env("TAILSCALE_BE_CLI", "1")
        .stdin(std::process::Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    Some(
        String::from_utf8_lossy(&output.stdout)
            .lines()
            .filter_map(|line| line.trim().parse().ok())
            .collect(),
    )
}

fn in_tailscale_range(address: Ipv4Addr) -> bool {
    u32::from(address) & 0xFFC0_0000 == 0x6440_0000
}

/// The interfaces that are up with an IPv4 address in 100.64.0.0/10.
fn addresses_in_range() -> Vec<(String, Ipv4Addr)> {
    let mut found = Vec::new();
    let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut list) } != 0 {
        return found;
    }
    let mut cursor = list;
    while !cursor.is_null() {
        let entry = unsafe { &*cursor };
        cursor = entry.ifa_next;
        if entry.ifa_addr.is_null() || entry.ifa_flags & libc::IFF_UP as u32 == 0 {
            continue;
        }
        if i32::from(unsafe { (*entry.ifa_addr).sa_family }) != libc::AF_INET {
            continue;
        }
        let raw = unsafe {
            (*entry.ifa_addr.cast::<libc::sockaddr_in>())
                .sin_addr
                .s_addr
        };
        let address = Ipv4Addr::from(u32::from_be(raw));
        if in_tailscale_range(address) {
            let name = unsafe { std::ffi::CStr::from_ptr(entry.ifa_name) }
                .to_string_lossy()
                .into_owned();
            found.push((name, address));
        }
    }
    unsafe { libc::freeifaddrs(list) };
    found
}

/// The decision, apart from the system calls.
fn choose(
    found: &[(String, Ipv4Addr)],
    own: Option<&[Ipv4Addr]>,
    installed: bool,
) -> Option<Ipv4Addr> {
    if let Some(own) = own {
        return found
            .iter()
            .find(|(_, address)| own.contains(address))
            .map(|(_, address)| *address);
    }
    if !installed {
        return None;
    }
    found
        .iter()
        .find(|(name, _)| name.starts_with("utun") || name.starts_with("tailscale"))
        .map(|(_, address)| *address)
}

/// This machine's Tailscale address, when it is connected. Runs Tailscale's command: not on a
/// thread that must answer quickly.
pub fn address() -> Option<Ipv4Addr> {
    let own = own_addresses();
    choose(&addresses_in_range(), own.as_deref(), is_installed())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn found(list: &[(&str, &str)]) -> Vec<(String, Ipv4Addr)> {
        list.iter()
            .map(|(name, address)| (name.to_string(), address.parse().unwrap()))
            .collect()
    }

    #[test]
    fn only_an_address_tailscale_owns_is_taken() {
        let interfaces = found(&[("utun3", "100.96.0.5"), ("utun4", "100.101.102.103")]);
        let own = ["100.101.102.103".parse().unwrap()];
        assert_eq!(
            choose(&interfaces, Some(&own), true),
            Some("100.101.102.103".parse().unwrap())
        );
        // Another VPN's tunnel in the same range is not taken when Tailscale says otherwise.
        assert_eq!(
            choose(&found(&[("utun3", "100.96.0.5")]), Some(&own), true),
            None
        );
    }

    #[test]
    fn without_tailscale_nothing_in_the_range_is_taken() {
        let interfaces = found(&[("utun3", "100.96.0.5")]);
        assert_eq!(choose(&interfaces, None, false), None);
        assert_eq!(
            choose(&interfaces, None, true),
            Some("100.96.0.5".parse().unwrap())
        );
        // A carrier's address on the cellular interface is never a tunnel.
        assert_eq!(
            choose(&found(&[("pdp_ip0", "100.70.1.2")]), None, true),
            None
        );
    }

    #[test]
    fn the_range_is_100_64_slash_10() {
        assert!(in_tailscale_range("100.64.0.1".parse().unwrap()));
        assert!(in_tailscale_range("100.127.255.254".parse().unwrap()));
        assert!(!in_tailscale_range("100.128.0.1".parse().unwrap()));
        assert!(!in_tailscale_range("192.168.1.2".parse().unwrap()));
    }
}
