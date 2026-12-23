//! Whether the host starts when the user logs in, so that a phone reaches the computer after a
//! restart: a file among those that desktops start by themselves.

use std::{env, fs, io, path::PathBuf};

use agentterm_client::local;

use crate::host;

/// Starts the host, and shows no window.
pub const ONLY_HOST: &str = "--host";

fn file() -> io::Result<PathBuf> {
    let folder = match env::var_os("XDG_CONFIG_HOME").filter(|folder| !folder.is_empty()) {
        Some(folder) => folder.into(),
        None => local::home()?.join(".config"),
    };
    // Each build has its own.
    Ok(folder.join("autostart").join(format!("{}.desktop", host::ID)))
}

/// Not on for a file that starts another copy of the program.
pub fn is_on() -> bool {
    let kept = file().and_then(fs::read_to_string);
    matches!((kept, entry()), (Ok(kept), Ok(entry)) if kept == entry)
}

pub fn set(is_on: bool) -> io::Result<()> {
    let file = file()?;
    if is_on {
        if let Some(folder) = file.parent() {
            fs::create_dir_all(folder)?;
        }
        return fs::write(&file, entry()?);
    }
    match fs::remove_file(&file) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

fn entry() -> io::Result<String> {
    let program = env::current_exe()?;
    Ok(format!(
        "[Desktop Entry]\nType=Application\nName={}\nExec={} {ONLY_HOST}\nNoDisplay=true\n",
        host::CHANNEL.app_name(),
        quoted(&program.to_string_lossy())
    ))
}

/// As the desktop entry specification has it for one argument.
fn quoted(path: &str) -> String {
    let mut quoted = String::from("\"");
    for c in path.chars() {
        match c {
            // Read twice: as a text of the file, and then as a command.
            '"' | '`' | '$' => quoted.extend(["\\\\", &c.to_string()]),
            '\\' => quoted.push_str("\\\\\\\\"),
            '%' => quoted.push_str("%%"),
            _ => quoted.push(c),
        }
    }
    quoted + "\""
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_path_is_one_argument() {
        assert_eq!(quoted("/opt/Agent Term/a"), "\"/opt/Agent Term/a\"");
        assert_eq!(quoted("/50%/$a"), "\"/50%%/\\\\$a\"");
    }
}
