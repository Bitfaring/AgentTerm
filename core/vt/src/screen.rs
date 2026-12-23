//! What is on the screen, for a window to draw. The same for every platform.

use std::ptr;

use crate::{Error, Terminal, check, sys};

/// A cell to draw. Laid out as in C, so that a list of them can be handed to any language.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Cell {
    /// 0 for a blank. More than one code point is in [`Screen::clusters`].
    pub codepoint: u32,
    /// `0xFFRRGGBB`, or 0 for the window's own color.
    pub foreground: u32,
    pub background: u32,
    /// [`flags`].
    pub flags: u32,
}

/// The first eleven bits are libghostty-vt's: the last three are the kind of underline.
pub mod flags {
    pub const BOLD: u32 = 1;
    pub const ITALIC: u32 = 1 << 1;
    pub const FAINT: u32 = 1 << 2;
    pub const INVERSE: u32 = 1 << 4;
    pub const INVISIBLE: u32 = 1 << 5;
    pub const STRIKETHROUGH: u32 = 1 << 6;
    pub const UNDERLINE: u32 = 7 << 8;
    /// Two cells wide. The next one is empty.
    pub const WIDE: u32 = 1 << 16;
    pub const SELECTED: u32 = 1 << 17;
}

/// Where what is in view lies among all the lines there are.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Scroll {
    pub total: u64,
    pub above: u64,
    pub in_view: u64,
}

/// What [`Cursor::style`] can be: the header's numbers.
pub mod cursors {
    pub const BAR: u8 = 0;
    pub const BLOCK: u8 = 1;
    pub const UNDERLINE: u8 = 2;
    pub const HOLLOW: u8 = 3;
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Cursor {
    pub x: u16,
    pub y: u16,
    /// One of [`cursors`].
    pub style: u8,
}

/// The part of a terminal that is in view, as of the last [`Screen::update`].
pub struct Screen {
    state: sys::RenderState,
    rows: sys::RowIterator,
    row_cells: sys::RowCells,
    pub cols: u16,
    pub cells: Vec<Cell>,
    /// Characters of several code points, by the number of their cell.
    pub clusters: Vec<(u32, String)>,
    /// `None` when it is hidden or out of view.
    pub cursor: Option<Cursor>,
    pub scroll: Scroll,
}

// SAFETY: as for `Terminal`: from any one thread at a time.
unsafe impl Send for Screen {}

impl Screen {
    pub fn new() -> Result<Self, Error> {
        let mut screen = Self {
            state: ptr::null_mut(),
            rows: ptr::null_mut(),
            row_cells: ptr::null_mut(),
            cols: 0,
            cells: Vec::new(),
            clusters: Vec::new(),
            cursor: None,
            scroll: Scroll::default(),
        };
        // SAFETY: each is a valid place for its result; `drop` takes null as well.
        unsafe {
            check(sys::ghostty_render_state_new(ptr::null(), &mut screen.state))?;
            check(sys::ghostty_render_state_row_iterator_new(
                ptr::null(),
                &mut screen.rows,
            ))?;
            check(sys::ghostty_render_state_row_cells_new(
                ptr::null(),
                &mut screen.row_cells,
            ))?;
        }
        Ok(screen)
    }

    /// Takes the terminal as it is now. False when there is nothing new to draw.
    pub fn update(&mut self, terminal: &mut Terminal) -> Result<bool, Error> {
        // SAFETY: valid handles; what is read below is what the header names for each key.
        unsafe {
            check(sys::ghostty_render_state_update(self.state, terminal.handle))?;
            let (mut dirty, mut cols, mut rows) = (sys::DIRTY_FULL, 0u16, 0u16);
            self.get(sys::RENDER_DIRTY, &mut dirty)?;
            self.get(sys::RENDER_COLS, &mut cols)?;
            self.get(sys::RENDER_ROWS, &mut rows)?;
            let cursor = self.read_cursor()?;
            let bar = terminal.get(sys::DATA_SCROLLBAR, sys::Scrollbar::default());
            let scroll = Scroll {
                total: bar.total,
                above: bar.offset,
                in_view: bar.len,
            };
            let is_same = cursor == self.cursor && cols == self.cols && scroll == self.scroll;
            if dirty == sys::DIRTY_FALSE && is_same {
                return Ok(false);
            }
            self.scroll = scroll;
            self.cursor = cursor;
            self.cols = cols;
            self.cells.clear();
            self.cells
                .resize(usize::from(cols) * usize::from(rows), Cell::default());
            self.clusters.clear();
            self.get(sys::RENDER_ROW_ITERATOR, &mut { self.rows })?;
            let mut row = 0;
            while row < usize::from(rows) && sys::ghostty_render_state_row_iterator_next(self.rows) {
                self.read_row(row * usize::from(cols))?;
                row += 1;
            }
            check(sys::ghostty_render_state_clean(self.state))?;
        }
        Ok(true)
    }

    /// # Safety
    /// `value` is of the type the header names for `data`.
    unsafe fn get<T>(&self, data: i32, value: &mut T) -> Result<(), Error> {
        // SAFETY: as the caller promises.
        check(unsafe { sys::ghostty_render_state_get(self.state, data, ptr::from_mut(value).cast()) })
    }

    fn read_cursor(&self) -> Result<Option<Cursor>, Error> {
        let (mut in_view, mut visible) = (false, false);
        let (mut x, mut y, mut style) = (0u16, 0u16, 0i32);
        // SAFETY: the types are the header's. The place exists only for a cursor in view.
        unsafe {
            self.get(sys::RENDER_CURSOR_IN_VIEW, &mut in_view)?;
            self.get(sys::RENDER_CURSOR_VISIBLE, &mut visible)?;
            if !in_view || !visible {
                return Ok(None);
            }
            self.get(sys::RENDER_CURSOR_X, &mut x)?;
            self.get(sys::RENDER_CURSOR_Y, &mut y)?;
            self.get(sys::RENDER_CURSOR_STYLE, &mut style)?;
        }
        Ok(Some(Cursor {
            x,
            y,
            style: style as u8,
        }))
    }

    /// Reads the row the iterator is at into the cells from `start` on.
    fn read_row(&mut self, start: usize) -> Result<(), Error> {
        // SAFETY: the iterator is at a row, and `row_cells` a place for its cells.
        check(unsafe {
            sys::ghostty_render_state_row_get(self.rows, sys::ROW_CELLS, (&raw mut self.row_cells).cast())
        })?;
        for x in 0..usize::from(self.cols) {
            // SAFETY: walks the cells just read.
            if !unsafe { sys::ghostty_render_state_row_cells_next(self.row_cells) } {
                break;
            }
            self.cells[start + x] = self.read_cell((start + x) as u32);
        }
        let mut selected = sys::RowSelection {
            size: size_of::<sys::RowSelection>(),
            start: 0,
            end: 0,
        };
        // SAFETY: the type is the header's. A row without any of the selection has no value.
        let result = unsafe {
            sys::ghostty_render_state_row_get(self.rows, sys::ROW_SELECTION, (&raw mut selected).cast())
        };
        if result == sys::SUCCESS && selected.end < self.cols {
            for cell in
                &mut self.cells[start + usize::from(selected.start)..=start + usize::from(selected.end)]
            {
                cell.flags |= flags::SELECTED;
            }
        }
        Ok(())
    }

    fn read_cell(&mut self, index: u32) -> Cell {
        let mut cell = Cell::default();
        let mut codepoints = [0u32; 16];
        let mut text = sys::Codepoints {
            ptr: codepoints.as_mut_ptr(),
            cap: codepoints.len(),
            len: 0,
        };
        let color = |found: Option<sys::Rgb>| {
            found.map_or(0, |c| {
                0xFF00_0000 | u32::from(c.r) << 16 | u32::from(c.g) << 8 | u32::from(c.b)
            })
        };
        // SAFETY: the types are the header's for each key.
        unsafe {
            if self.cell_data(sys::CELL_TEXT, &mut text) {
                cell.codepoint = if text.len == 0 { 0 } else { codepoints[0] };
                if text.len > 1 {
                    let cluster = codepoints[..text.len.min(codepoints.len())].iter();
                    self.clusters
                        .push((index, cluster.filter_map(|c| char::from_u32(*c)).collect()));
                }
            }
            let mut rgb = sys::Rgb::default();
            cell.foreground = color(self.cell_data(sys::CELL_FOREGROUND, &mut rgb).then_some(rgb));
            cell.background = color(self.cell_data(sys::CELL_BACKGROUND, &mut rgb).then_some(rgb));
            let mut style = sys::Style::default();
            if self.cell_data(sys::CELL_STYLE, &mut style) {
                cell.flags = u32::from(style.flags);
            }
            let (mut raw, mut wide) = (0u64, 0i32);
            if self.cell_data(sys::CELL_RAW, &mut raw)
                && sys::ghostty_cell_get(raw, sys::CELL_DATA_WIDE, (&raw mut wide).cast()) == sys::SUCCESS
                && wide == sys::CELL_WIDE
            {
                cell.flags |= flags::WIDE;
            }
        }
        cell
    }

    /// # Safety
    /// `value` is of the type the header names for `data`.
    unsafe fn cell_data<T>(&self, data: i32, value: &mut T) -> bool {
        // SAFETY: as the caller promises. Without a value it says so and writes nothing.
        unsafe {
            sys::ghostty_render_state_row_cells_get(self.row_cells, data, ptr::from_mut(value).cast())
                == sys::SUCCESS
        }
    }
}

impl Drop for Screen {
    fn drop(&mut self) {
        // SAFETY: each is freed once; null is taken too.
        unsafe {
            sys::ghostty_render_state_row_cells_free(self.row_cells);
            sys::ghostty_render_state_row_iterator_free(self.rows);
            sys::ghostty_render_state_free(self.state);
        }
    }
}
