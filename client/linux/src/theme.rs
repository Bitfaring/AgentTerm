//! The window's colors, those of the app's icon. GTK's controls have them from `style.css`.

use agentterm_protocol::ui;
use gtk::gdk;

/// `0xAARRGGBB`
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Color(pub u32);

impl Color {
    pub const fn rgb(rgb: u32) -> Self {
        Self(0xFF00_0000 | rgb)
    }

    /// `part` of how opaque it is.
    pub fn faded(self, part: f32) -> Self {
        let alpha = (self.0 >> 24) as f32 * part;
        Self((alpha.round() as u32) << 24 | self.0 & 0x00FF_FFFF)
    }

    pub fn rgba(self) -> gdk::RGBA {
        let part = |shift: u32| (self.0 >> shift & 0xFF) as f32 / 255.0;
        gdk::RGBA::new(part(16), part(8), part(0), part(24))
    }
}

pub const TERMINAL: Color = Color::rgb(0x14161D);
pub const TERMINAL_TEXT: Color = Color::rgb(0xDFE2EA);
pub const SELECTION: Color = Color::rgb(0x34466B);
pub const CURSOR: Color = Color::rgb(0x85AFFA);
pub const WHITE: Color = Color::rgb(0xFFFFFF);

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
