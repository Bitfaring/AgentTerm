//! The window's colors, those of the app's icon. GTK's controls have them from `style.css`.

pub use agentterm_desktop::theme::*;
use agentterm_protocol::ui;
use gtk::gdk;

/// As GTK takes it.
pub fn rgba(color: Color) -> gdk::RGBA {
    let part = |shift: u32| (color.0 >> shift & 0xFF) as f32 / 255.0;
    gdk::RGBA::new(part(16), part(8), part(0), part(24))
}

pub const STYLE: &str = include_str!("style.css");

/// The class that gives something a plugin's color.
pub fn tint(color: ui::Color) -> &'static str {
    match color {
        ui::Color::Red => "red",
        ui::Color::Orange => "orange",
        ui::Color::Yellow => "yellow",
        ui::Color::Green => "green",
        ui::Color::Blue => "blue",
        ui::Color::Purple => "purple",
        ui::Color::Dim => "dim",
    }
}
