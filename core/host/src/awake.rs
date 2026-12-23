//! Keeps the computer from going to sleep by itself. Its display may, and a lid that is shut still
//! puts it to sleep.

#[cfg(windows)]
mod system {
    use windows_sys::Win32::System::Power::{ES_CONTINUOUS, ES_SYSTEM_REQUIRED, SetThreadExecutionState};

    pub fn is_known() -> bool {
        true
    }

    /// Holds for as long as the thread that asks for it runs.
    pub fn set(is_kept: bool) -> bool {
        let wanted = if is_kept { ES_SYSTEM_REQUIRED } else { 0 };
        // SAFETY: a plain call; 0 when it fails.
        unsafe { SetThreadExecutionState(ES_CONTINUOUS | wanted) != 0 }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn the_computer_is_kept_awake_until_it_need_not_be() {
            // SAFETY: a plain call, which says what was asked for before.
            let was_kept = || unsafe { SetThreadExecutionState(ES_CONTINUOUS) } & ES_SYSTEM_REQUIRED != 0;
            assert!(set(true) && was_kept());
            assert!(set(true) && set(false) && !was_kept());
        }
    }
}

#[cfg(unix)]
mod system {
    use std::{
        process::{Child, Command, Stdio, id},
        sync::Mutex,
    };

    use crate::shell::find_program;

    /// The system's own program for it, which keeps the computer awake for as long as it runs.
    static KEEPER: Mutex<Option<Child>> = Mutex::new(None);

    /// It ends by itself when this program does, however that ends.
    fn keeper() -> Option<Command> {
        let ours = id().to_string();
        let (name, args) = if cfg!(target_os = "macos") {
            ("caffeinate", vec!["-i", "-w", &ours])
        } else {
            let inhibit = [
                "--what=idle",
                "--who=AgentTerm",
                "--why=Terminal sessions are running",
            ];
            let until_we_end = ["tail", "--pid", &ours, "-f", "/dev/null"];
            ("systemd-inhibit", [&inhibit[..], &until_we_end].concat())
        };
        let mut command = Command::new(find_program(name)?);
        command
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        Some(command)
    }

    pub fn is_known() -> bool {
        keeper().is_some()
    }

    pub fn set(is_kept: bool) -> bool {
        let mut kept = KEEPER.lock().unwrap();
        if let Some(mut before) = kept.take() {
            _ = before.kill();
            _ = before.wait();
        }
        if is_kept {
            *kept = keeper().and_then(|mut command| command.spawn().ok());
        }
        kept.is_some() == is_kept
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn the_computer_is_kept_awake_until_it_need_not_be() {
            if !is_known() {
                return;
            }
            let runs = || KEEPER.lock().unwrap().is_some();
            assert!(set(true) && runs());
            assert!(set(true) && set(false) && !runs());
        }
    }
}

pub use system::{is_known, set};
