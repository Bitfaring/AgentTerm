//! Where this computer's own host is: what the host itself, its commands and the app beside it
//! have to agree on.

use std::{
    env, fs,
    io::{self, ErrorKind},
    path::PathBuf,
    process::Command,
};

use agentterm_protocol::Channel;

/// The folder of the host's state. `AGENTTERM_STATE_DIR` puts it elsewhere, as for a trial.
pub fn folder(channel: Channel) -> io::Result<PathBuf> {
    if let Some(folder) = env::var_os("AGENTTERM_STATE_DIR") {
        return Ok(folder.into());
    }
    let base = if cfg!(windows) {
        env::var_os("LOCALAPPDATA").map(PathBuf::from)
    } else {
        data_folder()
    };
    let base =
        base.ok_or_else(|| io::Error::new(ErrorKind::NotFound, "this account has no folder for data"))?;
    Ok(base.join(channel.app_name()))
}

fn data_folder() -> Option<PathBuf> {
    // On an iPhone too, in the app's own home.
    if cfg!(target_vendor = "apple") {
        return Some(home().ok()?.join("Library/Application Support"));
    }
    env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| Some(home().ok()?.join(".local/share")))
}

pub fn port(channel: Channel) -> io::Result<u16> {
    match env::var("AGENTTERM_PORT") {
        Ok(port) => port
            .parse()
            .map_err(|_| io::Error::new(ErrorKind::InvalidInput, "AGENTTERM_PORT is not a port")),
        Err(_) => Ok(channel.default_port()),
    }
}

/// The address and the secret of this computer's owner. The secret is no use from elsewhere.
pub fn access(channel: Channel) -> io::Result<(String, String)> {
    let token = fs::read_to_string(folder(channel)?.join("token"))?;
    Ok((
        format!("ws://127.0.0.1:{}", port(channel)?),
        token.trim().to_owned(),
    ))
}

pub fn home() -> io::Result<PathBuf> {
    let variable = if cfg!(windows) { "USERPROFILE" } else { "HOME" };
    env::var_os(variable)
        .map(PathBuf::from)
        .ok_or_else(|| io::Error::new(ErrorKind::NotFound, format!("{variable} is not set")))
}

/// As the user named it: in the system's settings on a Mac.
fn name_of_the_system() -> Option<String> {
    if !cfg!(target_os = "macos") {
        return fs::read_to_string("/proc/sys/kernel/hostname").ok();
    }
    let said = Command::new("/usr/sbin/scutil")
        .args(["--get", "ComputerName"])
        .output();
    String::from_utf8(said.ok()?.stdout).ok()
}

pub fn computer_name() -> String {
    let named = env::var(if cfg!(windows) { "COMPUTERNAME" } else { "HOSTNAME" }).ok();
    named
        .or_else(name_of_the_system)
        .map(|name| name.trim().to_owned())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "This computer".into())
}
