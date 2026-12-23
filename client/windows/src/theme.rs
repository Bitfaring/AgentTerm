//! The window's colors, those of the app's icon.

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
}

pub const TERMINAL: Color = Color::rgb(0x14161D);
pub const TERMINAL_TEXT: Color = Color::rgb(0xDFE2EA);
pub const SELECTION: Color = Color::rgb(0x34466B);
pub const CURSOR: Color = Color::rgb(0x85AFFA);

/// The tool bar, the bar of places a shade under the panels, and the panels.
pub const BAR: Color = Color::rgb(0x262932);
pub const PLACES: Color = Color::rgb(0x13141A);
pub const CHROME: Color = Color::rgb(0x1A1C23);
/// Under what stands out a little: a button of the tool bar, the open tab.
pub const RAISED: Color = Color(0x1CFF_FFFF);
/// Under the main buttons of the tool bar.
pub const MAIN: Color = Color::rgb(0x4A74DA);
/// The same while the window is on another computer.
pub const AWAY: Color = Color::rgb(0xD0701A);
pub const PANEL: Color = Color::rgb(0x252834);
pub const EDGE: Color = Color::rgb(0x2E3240);
pub const HOVER: Color = Color(0x14FF_FFFF);
pub const CHOSEN: Color = Color(0x1F85_AFFA);

pub const TEXT: Color = Color::rgb(0xE6E8F0);
pub const DIM: Color = Color::rgb(0x969BAD);
pub const FAINT: Color = Color::rgb(0x6B7082);

pub const BLUE: Color = Color::rgb(0x85AFFA);
pub const ORANGE: Color = Color::rgb(0xE59A70);
pub const GREEN: Color = Color::rgb(0x78D1C4);
pub const RED: Color = Color::rgb(0xF07178);
pub const YELLOW: Color = Color::rgb(0xE8C547);
pub const PURPLE: Color = Color::rgb(0xC5A5F7);
/// Windows' own, under the pointer on the button that closes a window.
pub const CLOSE: Color = Color::rgb(0xC42B1C);
pub const WHITE: Color = Color::rgb(0xFFFFFF);
pub const SHADE: Color = Color(0x8C0A_0B10);
