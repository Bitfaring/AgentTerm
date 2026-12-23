//! What the tests of whole hosts need to know of the system they run on.
#![allow(dead_code, reason = "each test takes what it needs")]

use agentterm_host::Shell;

/// A folder every such system has, one in it, and one in that.
#[cfg(windows)]
pub const HOME: &str = "C:/Windows";
#[cfg(windows)]
pub const INNER: &str = "System32";
#[cfg(windows)]
pub const INMOST: &str = "drivers";
#[cfg(unix)]
pub const HOME: &str = "/usr";
#[cfg(unix)]
pub const INNER: &str = "share";
#[cfg(unix)]
pub const INMOST: &str = "man";

/// The shell of [`shell`], by its name.
#[cfg(windows)]
pub const SHELL: &str = "cmd";
#[cfg(unix)]
pub const SHELL: &str = "bash";

/// Writes a file out.
#[cfg(windows)]
pub const PRINT: &str = "type";
#[cfg(unix)]
pub const PRINT: &str = "cat";

/// One that starts at once, shows `>` and says its folder.
#[cfg(windows)]
pub fn shell() -> Shell {
    Shell {
        name: SHELL.into(),
        program: "C:\\Windows\\System32\\cmd.exe".into(),
        // In its prompt, as PowerShell does in its own way.
        interactive: vec!["/k".into(), "prompt $E]7703;<mark>;$P$E\\$G".into()],
        env: Vec::new(),
        command: vec!["/c".into()],
    }
}

#[cfg(unix)]
pub fn shell() -> Shell {
    let says_folder = "printf '\\033]7703;%s;%s\\007' '<mark>' \"$PWD\"";
    Shell {
        name: SHELL.into(),
        program: "/bin/bash".into(),
        interactive: vec!["--noprofile".into(), "--norc".into(), "-i".into()],
        env: vec![
            ("PROMPT_COMMAND".into(), says_folder.into()),
            ("PS1".into(), ">".into()),
        ],
        command: vec!["-c".into()],
    }
}

pub fn inner() -> String {
    format!("{HOME}/{INNER}")
}

pub fn inmost() -> String {
    format!("{HOME}/{INNER}/{INMOST}")
}
