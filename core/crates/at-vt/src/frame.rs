//! The screen as a renderer reads it (DESIGN section 7): one fixed-size record per cell, colours
//! already resolved, rows flagged when they changed.

/// One cell, 16 bytes, laid out for a C or Swift reader.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Cell {
    /// The first code point of the cell's text; 0 for an empty cell or the tail of a wide one.
    pub codepoint: u32,
    /// Foreground, 0x00RRGGBB, after inverse and faint are applied.
    pub fg: u32,
    /// Background, 0x00RRGGBB, after inverse and selection are applied.
    pub bg: u32,
    /// `CELL_*` bits.
    pub flags: u16,
    /// For a cluster of several code points: 1 + the index of the rest in `Frame::extra`, where
    /// they are stored as a count followed by the code points. 0 when the cell has one or none.
    pub extra: u16,
}

pub const CELL_BOLD: u16 = 1 << 0;
pub const CELL_ITALIC: u16 = 1 << 1;
pub const CELL_UNDERLINE: u16 = 1 << 2;
pub const CELL_STRIKETHROUGH: u16 = 1 << 3;
/// The cell holds a wide character: its glyph covers this cell and the next.
pub const CELL_WIDE: u16 = 1 << 4;
/// The second half of a wide character: draw its background only.
pub const CELL_WIDE_TAIL: u16 = 1 << 5;
pub const CELL_SELECTED: u16 = 1 << 6;
pub const CELL_DOUBLE_UNDERLINE: u16 = 1 << 7;
pub const CELL_CURLY_UNDERLINE: u16 = 1 << 8;

#[repr(u8)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum CursorShape {
    #[default]
    Block = 0,
    Bar = 1,
    Underline = 2,
    BlockHollow = 3,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Cursor {
    pub col: u16,
    pub row: u16,
    pub visible: bool,
    pub blinking: bool,
    pub shape: CursorShape,
    /// The cursor sits on the first half of a wide character.
    pub wide: bool,
    /// 0x00RRGGBB.
    pub color: u32,
}

/// What a renderer needs for one frame. Kept between frames: only changed rows are rewritten.
#[derive(Debug, Default)]
pub struct Frame {
    pub cols: u16,
    pub rows: u16,
    /// `cols * rows` cells, row after row.
    pub cells: Vec<Cell>,
    /// One byte per row: 1 when the row changed since the renderer last took the frame.
    pub row_dirty: Vec<u8>,
    pub extra: Vec<u32>,
    pub cursor: Cursor,
    pub background: u32,
    pub foreground: u32,
    /// How far the viewport is scrolled up into the scrollback, in rows; 0 at the bottom.
    pub scrolled_back: u32,
    pub scrollback_rows: u32,
}

impl Frame {
    pub fn reshape(&mut self, cols: u16, rows: u16) -> bool {
        if self.cols == cols && self.rows == rows {
            return false;
        }
        self.cols = cols;
        self.rows = rows;
        self.cells = vec![Cell::default(); cols as usize * rows as usize];
        self.row_dirty = vec![1; rows as usize];
        true
    }

    /// The text of one row, for tests and accessibility.
    pub fn row_text(&self, row: u16) -> String {
        let start = row as usize * self.cols as usize;
        let mut text = String::new();
        for cell in &self.cells[start..start + self.cols as usize] {
            if cell.flags & CELL_WIDE_TAIL != 0 {
                continue;
            }
            text.push(
                char::from_u32(cell.codepoint)
                    .filter(|c| *c != '\0')
                    .unwrap_or(' '),
            );
            if cell.extra != 0 {
                let at = cell.extra as usize - 1;
                let count = self.extra[at] as usize;
                text.extend(
                    self.extra[at + 1..at + 1 + count]
                        .iter()
                        .filter_map(|c| char::from_u32(*c)),
                );
            }
        }
        text.trim_end().to_owned()
    }
}

#[cfg(feature = "ghostty")]
pub(crate) fn rgb(r: u8, g: u8, b: u8) -> u32 {
    (r as u32) << 16 | (g as u32) << 8 | b as u32
}

/// Halfway to the background: how faint text is drawn.
#[cfg(feature = "ghostty")]
pub(crate) fn faint(fg: u32, bg: u32) -> u32 {
    let mix = |shift: u32| (((fg >> shift) & 0xff) + ((bg >> shift) & 0xff)) / 2;
    mix(16) << 16 | mix(8) << 8 | mix(0)
}

/// A key as the platform reports it, already mapped to the W3C key code libghostty-vt uses.
#[derive(Clone, Copy, Debug)]
pub struct KeyInput<'a> {
    /// A `GhosttyKey` value.
    pub key: u32,
    /// `MODS_*` bits.
    pub mods: u16,
    /// Modifiers the platform used up to produce `text` (Option on a Mac for "å").
    pub consumed_mods: u16,
    pub action: KeyAction,
    /// What the key types, as the platform's keyboard layout says; empty for none.
    pub text: &'a str,
    /// The key's character without Shift, as the layout says; 0 when none.
    pub unshifted: u32,
    /// The key is part of an input method's composition.
    pub composing: bool,
}

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyAction {
    Release = 0,
    Press = 1,
    Repeat = 2,
}

pub const MODS_SHIFT: u16 = 1 << 0;
pub const MODS_CTRL: u16 = 1 << 1;
pub const MODS_ALT: u16 = 1 << 2;
pub const MODS_SUPER: u16 = 1 << 3;
pub const MODS_CAPS_LOCK: u16 = 1 << 4;
