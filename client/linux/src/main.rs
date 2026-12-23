//! AgentTerm for Linux: a window on the terminals of this computer and of those it is paired with.
//! All it does but drawing and input is in `agentterm-model`, shared with the other apps.

#[cfg(target_os = "linux")]
mod app;
#[cfg(target_os = "linux")]
mod autostart;
#[cfg(target_os = "linux")]
mod boxes;
#[cfg(target_os = "linux")]
mod controls;
#[cfg(target_os = "linux")]
mod dialogs;
#[cfg(target_os = "linux")]
mod draw;
#[cfg(target_os = "linux")]
mod folders;
#[cfg(target_os = "linux")]
mod grid;
#[cfg(target_os = "linux")]
mod host;
#[cfg(target_os = "linux")]
mod icons;
#[cfg(target_os = "linux")]
mod keys;
#[cfg(target_os = "linux")]
mod layout;
#[cfg(target_os = "linux")]
mod menu;
#[cfg(target_os = "linux")]
mod settings;
#[cfg(target_os = "linux")]
mod terminal;
#[cfg(all(test, target_os = "linux"))]
mod tests;
#[cfg(target_os = "linux")]
mod theme;
#[cfg(target_os = "linux")]
mod views;
#[cfg(target_os = "linux")]
mod window;
#[cfg(target_os = "linux")]
mod words;

#[cfg(target_os = "linux")]
fn main() -> gtk::glib::ExitCode {
    app::run()
}

#[cfg(not(target_os = "linux"))]
fn main() {
    eprintln!("AgentTerm: this program is for Linux");
}
