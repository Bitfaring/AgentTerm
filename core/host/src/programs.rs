//! Where the user's programs are. A host that the system started, as when an app is opened from the
//! Dock, has only the system's own folders on its `PATH`; the user's are what their shell says.

use std::{
    ffi::OsString,
    path::{Path, PathBuf},
};

use crate::shell::{find_program, find_program_in};

pub struct Found {
    pub file: PathBuf,
    /// For the program to run with, when it is another than the host's own: a script finds what it
    /// is written for there.
    pub path: Option<OsString>,
}

/// A program by its name, or by its whole path. The first that the host itself does not find waits
/// for the user's shell to start.
pub fn find(program: &str) -> Option<Found> {
    let path = Path::new(program);
    if path.is_absolute() {
        let file = Some(path.to_owned()).filter(|file| file.is_file());
        return file.map(|file| Found { file, path: None });
    }
    if let Some(file) = find_program(program) {
        return Some(Found { file, path: None });
    }
    let users = users_path()?;
    let file = find_program_in(&users, program)?;
    let path = Some(users);
    Some(Found { file, path })
}

/// Programs on Windows are given the user's `PATH` by the system.
#[cfg(windows)]
fn users_path() -> Option<OsString> {
    None
}

/// Asked once: a shell with much in its files takes a second to start.
#[cfg(unix)]
fn users_path() -> Option<OsString> {
    use std::{process::Command, sync::OnceLock, time::Duration};
    const PATIENCE: Duration = Duration::from_secs(10);
    static PATH: OnceLock<Option<OsString>> = OnceLock::new();
    PATH.get_or_init(|| {
        let mut shell = Command::new(crate::shell::usual_shell());
        shell.args(["-l", "-i", "-c"]);
        let path = said_path(shell, PATIENCE);
        if path.is_none() {
            eprintln!("agenttermd: the user's shell did not say where programs are");
        }
        path
    })
    .clone()
}

/// What `shell` has as its `PATH`, once it has read the user's files.
#[cfg(unix)]
fn said_path(mut shell: std::process::Command, patience: std::time::Duration) -> Option<OsString> {
    use std::{
        io::Read,
        os::unix::{ffi::OsStringExt, process::CommandExt},
        process::Stdio,
        sync::mpsc,
        thread,
        time::Instant,
    };
    // The user's files may print something too.
    const MARK: &[u8] = b"<agentterm-path>";
    shell
        .arg("printf '<agentterm-path>%s<agentterm-path>' \"$PATH\"")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    // SAFETY: `setsid` may be called between fork and exec. Without it an interactive shell would
    // take the terminal the host was started in.
    unsafe {
        shell.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
    let mut child = shell.spawn().ok()?;
    let mut stdout = child.stdout.take()?;
    let (said, heard) = mpsc::channel();
    // Not until its end: what the user's files leave running may hold it open.
    thread::spawn(move || {
        let mut piece = [0; 4096];
        while let Ok(count @ 1..) = stdout.read(&mut piece) {
            if said.send(piece[..count].to_vec()).is_err() {
                break;
            }
        }
    });
    let deadline = Instant::now() + patience;
    let mut text = Vec::new();
    let path = loop {
        let places: Vec<usize> = (0..text.len())
            .filter(|at| text[*at..].starts_with(MARK))
            .take(2)
            .collect();
        if let [start, end] = places[..] {
            break Some(OsString::from_vec(text[start + MARK.len()..end].to_vec()));
        }
        match heard.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
            Ok(piece) => text.extend(piece),
            Err(_) => break None,
        }
    };
    _ = child.kill();
    _ = child.wait();
    path.filter(|path| !path.is_empty())
}

#[cfg(all(test, unix))]
mod tests {
    use std::{process::Command, time::Duration};

    use super::said_path;

    /// A shell whose files do `first`.
    fn shell(first: &str) -> Command {
        let mut shell = Command::new("/bin/sh");
        shell.args(["-c", &format!("{first}\neval \"$1\""), "sh"]);
        shell
    }

    #[test]
    fn the_users_path_is_heard_whatever_else_is_said() {
        let much = shell("echo Welcome; PATH=\"/a b:/c\"; /bin/sleep 5 &");
        let path = said_path(much, Duration::from_secs(4));
        assert_eq!(path.as_deref(), Some("/a b:/c".as_ref()));
    }

    #[test]
    fn a_shell_that_never_answers_is_not_waited_for() {
        let path = said_path(shell("exec /bin/sleep 5"), Duration::from_millis(200));
        assert_eq!(path, None);
        assert_eq!(
            said_path(Command::new("/no/such/shell"), Duration::from_secs(1)),
            None
        );
    }
}
