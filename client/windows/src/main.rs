//! AgentTerm for Windows: a window on the terminals of this computer and of those it is paired
//! with. All it does but drawing and input is in `agentterm-model`, shared with the other apps.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
mod autostart;
#[cfg(windows)]
mod boxes;
#[cfg(windows)]
mod chrome;
#[cfg(windows)]
mod clipboard;
#[cfg(windows)]
mod draw;
#[cfg(windows)]
mod fields;
#[cfg(windows)]
mod folders;
#[cfg(windows)]
mod grid;
#[cfg(windows)]
mod host;
#[cfg(windows)]
mod keys;
#[cfg(windows)]
mod manager;
#[cfg(windows)]
mod options;
#[cfg(windows)]
mod settings;
#[cfg(windows)]
mod theme;
#[cfg(windows)]
mod views;
#[cfg(windows)]
mod window;
#[cfg(windows)]
mod words;

#[cfg(windows)]
fn main() {
    use windows::{
        Win32::UI::WindowsAndMessaging::{MB_ICONERROR, MessageBoxW},
        core::HSTRING,
    };

    if std::env::args().any(|arg| arg == autostart::ONLY_HOST) {
        // Nobody looks yet; what the host itself says is in its log.
        if let Err(error) = host::reach() {
            eprintln!("AgentTerm: {error}");
        }
        return;
    }
    if let Err(error) = window::run() {
        let text = HSTRING::from(error.message());
        // SAFETY: a plain call.
        unsafe { MessageBoxW(None, &text, &HSTRING::from(words::APP), MB_ICONERROR) };
        std::process::exit(1);
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("AgentTerm: this program is for Windows");
}
