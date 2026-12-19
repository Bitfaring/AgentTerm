//! libghostty-vt 1.1.0 through our own bindings (`at-ghostty-sys`).
//!
//! Every call into the library is made with `&mut self` or behind the session's lock: the library
//! says it is not thread-safe, and a `Ghostty` is `Send` only so that it can move to the thread
//! that owns it.

use crate::frame::*;
use crate::{Compression, Emulator, EmulatorOptions, GridSize, MemoryUsage};
use at_ghostty_sys as ffi;
use std::ffi::c_void;

#[path = "ghostty_pointer.rs"]
mod pointer;
pub use pointer::{Geometry, PointerAction, PointerButton, PointerInput, PointerOutcome};
#[path = "ghostty_search.rs"]
mod search;
pub use search::{SearchState, SearchStep};

pub const NAME: &str = "ghostty";

const STYLE_BOLD: u16 = 1 << 0;
const STYLE_ITALIC: u16 = 1 << 1;
const STYLE_FAINT: u16 = 1 << 2;
const STYLE_INVERSE: u16 = 1 << 4;
const STYLE_INVISIBLE: u16 = 1 << 5;
const STYLE_STRIKETHROUGH: u16 = 1 << 6;
const STYLE_UNDERLINE_SHIFT: u16 = 8;
const STYLE_UNDERLINE_MASK: u16 = 0b111 << STYLE_UNDERLINE_SHIFT;
// GhosttySgrUnderline values.
const UNDERLINE_DOUBLE: u16 = 2;
const UNDERLINE_CURLY: u16 = 3;

/// DEC private modes, as `ghostty_mode_new(n, false)` builds them.
const MODE_BRACKETED_PASTE: ffi::GhosttyMode = 2004;
/// Grapheme clusters (an emoji with a skin tone, a flag) take the cells of the whole cluster, as
/// Terminal.app and Ghostty draw them, instead of one per code point.
const MODE_GRAPHEME_CLUSTER: ffi::GhosttyMode = 2027;

/// Most code points one cell's cluster can bring; the rest of a longer cluster is dropped.
const MAX_CLUSTER: usize = 16;

/// Called with what the terminal answers the program (cursor position, device attributes...).
pub type PtyWriter = Box<dyn FnMut(&[u8]) + Send>;

pub struct Ghostty {
    raw: ffi::GhosttyTerminal,
    render: ffi::GhosttyRenderState,
    rows: ffi::GhosttyRenderStateRowIterator,
    cells: ffi::GhosttyRenderStateRowCells,
    encoder: ffi::GhosttyKeyEncoder,
    event: ffi::GhosttyKeyEvent,
    pointer: pointer::Pointer,
    search: Option<ffi::GhosttySearch>,
    /// Boxed twice so the pointer the library keeps stays put while `Ghostty` moves.
    pty_writer: Option<Box<PtyWriter>>,
}

// SAFETY: the handles are only used through `&mut self` (or `&self` for reads that the library
// does not mutate), and a `Ghostty` is used by one thread at a time: the session's lock.
unsafe impl Send for Ghostty {}

fn check(result: ffi::GhosttyResult::Type, what: &str) {
    assert_eq!(
        result,
        ffi::GhosttyResult::GHOSTTY_SUCCESS,
        "libghostty-vt: {what} failed ({result})"
    );
}

fn rgb_of(c: ffi::GhosttyColorRgb) -> u32 {
    rgb(c.r, c.g, c.b)
}

impl Ghostty {
    pub fn new(options: EmulatorOptions) -> Self {
        let null = std::ptr::null();
        let mut raw: ffi::GhosttyTerminal = std::ptr::null_mut();
        let mut render: ffi::GhosttyRenderState = std::ptr::null_mut();
        let mut rows: ffi::GhosttyRenderStateRowIterator = std::ptr::null_mut();
        let mut cells: ffi::GhosttyRenderStateRowCells = std::ptr::null_mut();
        let mut encoder: ffi::GhosttyKeyEncoder = std::ptr::null_mut();
        let mut event: ffi::GhosttyKeyEvent = std::ptr::null_mut();
        // SAFETY: a null allocator selects the library's default; each call fills one handle.
        unsafe {
            check(
                ffi::ghostty_terminal_new(null, &mut raw, options.size.cols, options.size.rows),
                "terminal_new",
            );
            check(
                ffi::ghostty_render_state_new(null, &mut render),
                "render_state_new",
            );
            check(
                ffi::ghostty_render_state_row_iterator_new(null, &mut rows),
                "row_iterator_new",
            );
            check(
                ffi::ghostty_render_state_row_cells_new(null, &mut cells),
                "row_cells_new",
            );
            check(
                ffi::ghostty_key_encoder_new(null, &mut encoder),
                "key_encoder_new",
            );
            check(
                ffi::ghostty_key_event_new(null, &mut event),
                "key_event_new",
            );
        }
        let terminal = Self {
            raw,
            render,
            rows,
            cells,
            encoder,
            event,
            pointer: pointer::Pointer::new(),
            search: None,
            pty_writer: None,
        };
        terminal.set_size_option(
            ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES,
            options.scrollback_lines,
        );
        terminal.set_size_option(
            ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES,
            options.scrollback_bytes,
        );
        let grapheme = ffi::GhosttyTerminalModeConfig {
            mode: MODE_GRAPHEME_CLUSTER,
            value: true,
        };
        // SAFETY: MODE_DEFAULT takes a `GhosttyTerminalModeConfig*` read during the call.
        let result = unsafe {
            ffi::ghostty_terminal_set(
                terminal.raw,
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_MODE_DEFAULT,
                (&raw const grapheme).cast::<c_void>(),
            )
        };
        check(result, "terminal_set grapheme cluster mode");
        terminal
    }

    fn set_size_option(&self, option: ffi::GhosttyTerminalOption::Type, value: usize) {
        // SAFETY: both scrollback options take a `size_t*` that only has to live for the call.
        let result = unsafe {
            ffi::ghostty_terminal_set(self.raw, option, (&raw const value).cast::<c_void>())
        };
        check(result, "terminal_set");
    }

    fn get<T: Default>(&self, data: ffi::GhosttyTerminalData::Type) -> T {
        let mut value = T::default();
        // SAFETY: the caller picks `T` to match the output type the header gives for `data`.
        let result =
            unsafe { ffi::ghostty_terminal_get(self.raw, data, (&raw mut value).cast::<c_void>()) };
        check(result, "terminal_get");
        value
    }

    /// Where the terminal's answers to the program go: the PTY.
    pub fn set_pty_writer(&mut self, writer: PtyWriter) {
        unsafe extern "C" fn trampoline(
            _terminal: ffi::GhosttyTerminal,
            userdata: *mut c_void,
            data: *const u8,
            len: usize,
        ) {
            // SAFETY: `userdata` is the `Box<PtyWriter>` installed below, alive as long as the
            // terminal; `data` is valid for `len` bytes during the call.
            unsafe {
                let writer = &mut *userdata.cast::<PtyWriter>();
                writer(std::slice::from_raw_parts(data, len));
            }
        }
        let mut boxed = Box::new(writer);
        let userdata: *mut c_void = (&raw mut *boxed).cast();
        let callback: ffi::GhosttyTerminalWritePtyFn = Some(trampoline);
        // SAFETY: USERDATA takes the pointer itself; WRITE_PTY takes the function pointer itself.
        unsafe {
            check(
                ffi::ghostty_terminal_set(
                    self.raw,
                    ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_USERDATA,
                    userdata,
                ),
                "set userdata",
            );
            check(
                ffi::ghostty_terminal_set(
                    self.raw,
                    ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_WRITE_PTY,
                    std::mem::transmute::<ffi::GhosttyTerminalWritePtyFn, *const c_void>(callback),
                ),
                "set write_pty",
            );
        }
        self.pty_writer = Some(boxed);
    }

    /// The colours a program gets when it asks for none, 0x00RRGGBB.
    pub fn set_default_colors(&mut self, foreground: u32, background: u32, cursor: u32) {
        let to_rgb = |c: u32| ffi::GhosttyColorRgb {
            r: (c >> 16) as u8,
            g: (c >> 8) as u8,
            b: c as u8,
        };
        for (option, color) in [
            (
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND,
                foreground,
            ),
            (
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND,
                background,
            ),
            (
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_COLOR_CURSOR,
                cursor,
            ),
        ] {
            let rgb = to_rgb(color);
            // SAFETY: each colour option takes a `GhosttyColorRgb*` read during the call.
            let result = unsafe {
                ffi::ghostty_terminal_set(self.raw, option, (&raw const rgb).cast::<c_void>())
            };
            check(result, "terminal_set color");
        }
    }

    fn mode(&self, mode: ffi::GhosttyMode) -> bool {
        let mut config = ffi::GhosttyTerminalModeConfig { mode, value: false };
        let result = unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_MODE,
                (&raw mut config).cast::<c_void>(),
            )
        };
        result == ffi::GhosttyResult::GHOSTTY_SUCCESS && config.value
    }

    /// Encodes a key as the program asked for (cursor keys, keypad, Kitty keyboard protocol).
    /// Appends nothing for a key the program does not get (a bare modifier, a release it did not
    /// ask for).
    pub fn encode_key(&mut self, key: &KeyInput<'_>, out: &mut Vec<u8>) {
        let mut buf = [0u8; 128];
        let mut written = 0usize;
        // SAFETY: the event and encoder are ours; `text` lives for the duration of the calls.
        unsafe {
            check(
                ffi::ghostty_key_encoder_set_from_terminal(self.encoder, self.raw),
                "encoder_set_from_terminal",
            );
            ffi::ghostty_key_event_set_action(
                self.event,
                key.action as ffi::GhosttyKeyAction::Type,
            );
            ffi::ghostty_key_event_set_key(self.event, key.key as ffi::GhosttyKey::Type);
            ffi::ghostty_key_event_set_mods(self.event, key.mods);
            ffi::ghostty_key_event_set_consumed_mods(self.event, key.consumed_mods);
            ffi::ghostty_key_event_set_composing(self.event, key.composing);
            ffi::ghostty_key_event_set_utf8(
                self.event,
                ffi::GhosttyString {
                    ptr: key.text.as_ptr(),
                    len: key.text.len(),
                },
            );
            ffi::ghostty_key_event_set_unshifted_codepoint(self.event, key.unshifted);
            let result = ffi::ghostty_key_encoder_encode(
                self.encoder,
                self.event,
                buf.as_mut_ptr(),
                buf.len(),
                &mut written,
            );
            // Clear the borrowed text so the event never points at freed memory.
            ffi::ghostty_key_event_set_utf8(
                self.event,
                ffi::GhosttyString {
                    ptr: std::ptr::null(),
                    len: 0,
                },
            );
            if result != ffi::GhosttyResult::GHOSTTY_SUCCESS {
                return;
            }
        }
        out.extend_from_slice(&buf[..written]);
    }

    /// Encodes pasted text: unsafe control bytes replaced, and bracketed when the program asked.
    pub fn encode_paste(&self, text: &str, out: &mut Vec<u8>) {
        let bracketed = self.mode(MODE_BRACKETED_PASTE);
        let mut data = text.as_bytes().to_vec();
        let mut needed = 0usize;
        unsafe {
            ffi::ghostty_paste_encode(
                data.as_mut_ptr().cast(),
                data.len(),
                bracketed,
                std::ptr::null_mut(),
                0,
                &mut needed,
            );
            let start = out.len();
            out.resize(start + needed, 0);
            let mut written = 0usize;
            let result = ffi::ghostty_paste_encode(
                data.as_mut_ptr().cast(),
                data.len(),
                bracketed,
                out[start..].as_mut_ptr(),
                needed,
                &mut written,
            );
            check(result, "paste_encode");
            out.truncate(start + written);
        }
    }

    /// Scrolls the viewport by `rows` (negative is up, into the scrollback).
    pub fn scroll(&mut self, rows: isize) {
        let behavior = ffi::GhosttyTerminalScrollViewport {
            tag: ffi::GhosttyTerminalScrollViewportTag::GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA,
            value: ffi::GhosttyTerminalScrollViewportValue { delta: rows },
        };
        unsafe {
            check(
                ffi::ghostty_terminal_scroll_viewport(self.raw, behavior),
                "scroll_viewport",
            )
        };
    }

    pub fn scroll_to_bottom(&mut self) {
        let behavior = ffi::GhosttyTerminalScrollViewport {
            tag: ffi::GhosttyTerminalScrollViewportTag::GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM,
            value: ffi::GhosttyTerminalScrollViewportValue { delta: 0 },
        };
        unsafe {
            check(
                ffi::ghostty_terminal_scroll_viewport(self.raw, behavior),
                "scroll_viewport",
            )
        };
    }

    pub fn title(&self) -> String {
        let mut value = ffi::GhosttyString {
            ptr: std::ptr::null(),
            len: 0,
        };
        let result = unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_TITLE,
                (&raw mut value).cast::<c_void>(),
            )
        };
        if result != ffi::GhosttyResult::GHOSTTY_SUCCESS || value.ptr.is_null() {
            return String::new();
        }
        // SAFETY: the library returns a borrowed string valid until the terminal changes.
        String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(value.ptr, value.len) })
            .into_owned()
    }

    /// Brings `frame` up to date. Returns false when nothing changed since the last call.
    pub fn snapshot(&mut self, frame: &mut Frame) -> bool {
        unsafe {
            check(
                ffi::ghostty_render_state_update(self.render, self.raw),
                "render_state_update",
            );
            let mut dirty = ffi::GhosttyRenderStateDirty::GHOSTTY_RENDER_STATE_DIRTY_FALSE;
            self.render_get(
                ffi::GhosttyRenderStateData::GHOSTTY_RENDER_STATE_DATA_DIRTY,
                &mut dirty,
            );
            let mut cols = 0u16;
            let mut rows = 0u16;
            self.render_get(
                ffi::GhosttyRenderStateData::GHOSTTY_RENDER_STATE_DATA_COLS,
                &mut cols,
            );
            self.render_get(
                ffi::GhosttyRenderStateData::GHOSTTY_RENDER_STATE_DATA_ROWS,
                &mut rows,
            );
            let reshaped = frame.reshape(cols, rows);
            if dirty == ffi::GhosttyRenderStateDirty::GHOSTTY_RENDER_STATE_DIRTY_FALSE && !reshaped
            {
                return false;
            }
            // Clusters are appended; a full redraw, or a table near its index limit, starts it over.
            let full = reshaped
                || dirty == ffi::GhosttyRenderStateDirty::GHOSTTY_RENDER_STATE_DIRTY_FULL
                || frame.extra.len() > (u16::MAX as usize - 64);
            if full {
                frame.extra.clear();
                frame.row_dirty.iter_mut().for_each(|d| *d = 1);
            }

            let mut colors: ffi::GhosttyRenderStateColors = std::mem::zeroed();
            colors.size = std::mem::size_of::<ffi::GhosttyRenderStateColors>();
            self.render_get(
                ffi::GhosttyRenderStateData::GHOSTTY_RENDER_STATE_DATA_COLORS,
                &mut colors,
            );
            frame.background = rgb_of(colors.background);
            frame.foreground = rgb_of(colors.foreground);

            let mut cursor: ffi::GhosttyRenderStateCursor = std::mem::zeroed();
            cursor.size = std::mem::size_of::<ffi::GhosttyRenderStateCursor>();
            self.render_get(
                ffi::GhosttyRenderStateData::GHOSTTY_RENDER_STATE_DATA_CURSOR,
                &mut cursor,
            );
            frame.cursor = Cursor {
                col: cursor.viewport_x,
                row: cursor.viewport_y,
                visible: cursor.visible && cursor.viewport_has_value,
                blinking: cursor.blinking,
                shape: match cursor.visual_style {
                    ffi::GhosttyCursorStyle::GHOSTTY_CURSOR_STYLE_BAR => CursorShape::Bar,
                    ffi::GhosttyCursorStyle::GHOSTTY_CURSOR_STYLE_UNDERLINE => {
                        CursorShape::Underline
                    }
                    ffi::GhosttyCursorStyle::GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW => {
                        CursorShape::BlockHollow
                    }
                    _ => CursorShape::Block,
                },
                wide: false,
                color: if colors.cursor_has_value {
                    rgb_of(colors.cursor)
                } else {
                    frame.foreground
                },
            };

            let mut iterator = self.rows;
            self.render_get(
                ffi::GhosttyRenderStateData::GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
                &mut iterator,
            );
            let mut y = 0u16;
            loop {
                let more = if full {
                    ffi::ghostty_render_state_row_iterator_next(self.rows)
                } else {
                    ffi::ghostty_render_state_row_iterator_next_dirty(self.rows, &mut y)
                };
                if !more {
                    break;
                }
                if y < rows {
                    self.copy_row(frame, y, &colors);
                    frame.row_dirty[y as usize] = 1;
                }
                let clean = false;
                ffi::ghostty_render_state_row_set(
                    self.rows,
                    ffi::GhosttyRenderStateRowOption::GHOSTTY_RENDER_STATE_ROW_OPT_DIRTY,
                    (&raw const clean).cast(),
                );
                if full {
                    y += 1;
                }
            }
            let clean = ffi::GhosttyRenderStateDirty::GHOSTTY_RENDER_STATE_DIRTY_FALSE;
            ffi::ghostty_render_state_set(
                self.render,
                ffi::GhosttyRenderStateOption::GHOSTTY_RENDER_STATE_OPT_DIRTY,
                (&raw const clean).cast(),
            );

            let (cursor_col, cursor_row) = (frame.cursor.col as usize, frame.cursor.row as usize);
            if frame.cursor.visible && cursor_row < rows as usize && cursor_col < cols as usize {
                frame.cursor.wide =
                    frame.cells[cursor_row * cols as usize + cursor_col].flags & CELL_WIDE != 0;
            }
            // offset is the viewport's first row among `total`; at the bottom it is total - len.
            let scrollbar = self.get::<ffi::GhosttyTerminalScrollbar>(
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_SCROLLBAR,
            );
            frame.scrollback_rows = self.scrollback_len() as u32;
            frame.scrolled_back = scrollbar
                .total
                .saturating_sub(scrollbar.offset + scrollbar.len)
                as u32;
            true
        }
    }

    unsafe fn render_get<T>(&self, data: ffi::GhosttyRenderStateData::Type, out: &mut T) {
        let result =
            unsafe { ffi::ghostty_render_state_get(self.render, data, (out as *mut T).cast()) };
        check(result, "render_state_get");
    }

    unsafe fn copy_row(
        &mut self,
        frame: &mut Frame,
        y: u16,
        colors: &ffi::GhosttyRenderStateColors,
    ) {
        unsafe {
            let mut cells = self.cells;
            check(
                ffi::ghostty_render_state_row_get(
                    self.rows,
                    ffi::GhosttyRenderStateRowData::GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
                    (&raw mut cells).cast(),
                ),
                "row_get cells",
            );
            let cols = frame.cols as usize;
            let start = y as usize * cols;
            let default_fg = rgb_of(colors.foreground);
            let default_bg = rgb_of(colors.background);
            let mut x = 0usize;
            let mut cluster = [0u32; MAX_CLUSTER];
            while x < cols && ffi::ghostty_render_state_row_cells_next(self.cells) {
                let mut cell = Cell {
                    fg: default_fg,
                    bg: default_bg,
                    ..Cell::default()
                };

                let mut raw: ffi::GhosttyCell = 0;
                self.cell_get(
                    ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW,
                    &mut raw,
                );
                let mut wide = ffi::GhosttyCellWide::GHOSTTY_CELL_WIDE_NARROW;
                ffi::ghostty_cell_get(
                    raw,
                    ffi::GhosttyCellData::GHOSTTY_CELL_DATA_WIDE,
                    (&raw mut wide).cast(),
                );
                match wide {
                    ffi::GhosttyCellWide::GHOSTTY_CELL_WIDE_WIDE => cell.flags |= CELL_WIDE,
                    ffi::GhosttyCellWide::GHOSTTY_CELL_WIDE_SPACER_TAIL => {
                        cell.flags |= CELL_WIDE_TAIL
                    }
                    _ => {}
                }

                let mut len = 0u32;
                self.cell_get(
                    ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN,
                    &mut len,
                );
                if len > 0 && cell.flags & CELL_WIDE_TAIL == 0 {
                    let mut buffer = ffi::GhosttyCodepointBuffer {
                        ptr: cluster.as_mut_ptr(),
                        cap: MAX_CLUSTER,
                        len: 0,
                    };
                    self.cell_get(
                        ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF,
                        &mut buffer,
                    );
                    let count = buffer.len.min(MAX_CLUSTER);
                    cell.codepoint = cluster[0];
                    if count > 1 {
                        cell.extra = (frame.extra.len() + 1) as u16;
                        frame.extra.push((count - 1) as u32);
                        frame.extra.extend_from_slice(&cluster[1..count]);
                    }
                }

                let mut has_style = false;
                self.cell_get(
                    ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING,
                    &mut has_style,
                );
                if has_style {
                    let mut style: ffi::GhosttyStyle = std::mem::zeroed();
                    self.cell_get(ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &mut style);
                    let mut fg = ffi::GhosttyColorRgb { r: 0, g: 0, b: 0 };
                    if ffi::ghostty_render_state_row_cells_get(
                        self.cells,
                        ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR,
                        (&raw mut fg).cast(),
                    ) == ffi::GhosttyResult::GHOSTTY_SUCCESS
                    {
                        cell.fg = rgb_of(fg);
                    }
                    let mut bg = ffi::GhosttyColorRgb { r: 0, g: 0, b: 0 };
                    if ffi::ghostty_render_state_row_cells_get(
                        self.cells,
                        ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
                        (&raw mut bg).cast(),
                    ) == ffi::GhosttyResult::GHOSTTY_SUCCESS
                    {
                        cell.bg = rgb_of(bg);
                    }
                    let flags = style.flags;
                    if flags & STYLE_INVERSE != 0 {
                        std::mem::swap(&mut cell.fg, &mut cell.bg);
                    }
                    if flags & STYLE_FAINT != 0 {
                        cell.fg = faint(cell.fg, cell.bg);
                    }
                    if flags & STYLE_INVISIBLE != 0 {
                        cell.codepoint = 0;
                        cell.extra = 0;
                    }
                    if flags & STYLE_BOLD != 0 {
                        cell.flags |= CELL_BOLD;
                    }
                    if flags & STYLE_ITALIC != 0 {
                        cell.flags |= CELL_ITALIC;
                    }
                    if flags & STYLE_STRIKETHROUGH != 0 {
                        cell.flags |= CELL_STRIKETHROUGH;
                    }
                    match (flags & STYLE_UNDERLINE_MASK) >> STYLE_UNDERLINE_SHIFT {
                        0 => {}
                        UNDERLINE_DOUBLE => cell.flags |= CELL_UNDERLINE | CELL_DOUBLE_UNDERLINE,
                        UNDERLINE_CURLY => cell.flags |= CELL_UNDERLINE | CELL_CURLY_UNDERLINE,
                        _ => cell.flags |= CELL_UNDERLINE,
                    }
                }

                let mut selected = false;
                self.cell_get(
                    ffi::GhosttyRenderStateRowCellsData::GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED,
                    &mut selected,
                );
                if selected {
                    cell.flags |= CELL_SELECTED;
                    std::mem::swap(&mut cell.fg, &mut cell.bg);
                }

                frame.cells[start + x] = cell;
                x += 1;
            }
            for rest in &mut frame.cells[start + x..start + cols] {
                *rest = Cell {
                    fg: default_fg,
                    bg: default_bg,
                    ..Cell::default()
                };
            }
        }
    }

    unsafe fn cell_get<T>(&self, data: ffi::GhosttyRenderStateRowCellsData::Type, out: &mut T) {
        unsafe {
            ffi::ghostty_render_state_row_cells_get(self.cells, data, (out as *mut T).cast())
        };
    }
}

impl Drop for Ghostty {
    fn drop(&mut self) {
        // SAFETY: every handle came from its `_new` and is freed once; the terminal last, after
        // the render state that reads it.
        unsafe {
            self.end_search();
            self.pointer.free(self.raw);
            ffi::ghostty_key_event_free(self.event);
            ffi::ghostty_key_encoder_free(self.encoder);
            ffi::ghostty_render_state_row_cells_free(self.cells);
            ffi::ghostty_render_state_row_iterator_free(self.rows);
            ffi::ghostty_render_state_free(self.render);
            ffi::ghostty_terminal_free(self.raw);
        }
    }
}

impl Emulator for Ghostty {
    fn name(&self) -> &'static str {
        NAME
    }

    fn feed(&mut self, bytes: &[u8]) {
        // SAFETY: the library reads `len` bytes and keeps no pointer to them.
        unsafe { ffi::ghostty_terminal_vt_write(self.raw, bytes.as_ptr(), bytes.len()) };
    }

    fn resize(&mut self, size: GridSize) {
        let result = unsafe { ffi::ghostty_terminal_resize(self.raw, size.cols, size.rows, 0, 0) };
        check(result, "terminal_resize");
    }

    fn size(&self) -> GridSize {
        GridSize {
            cols: self.get::<u16>(ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_COLS),
            rows: self.get::<u16>(ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_ROWS),
        }
    }

    fn scrollback_len(&self) -> usize {
        self.get::<usize>(ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS)
    }

    fn screen_row_text(&self, row: u16) -> String {
        let mut formatter: ffi::GhosttyFormatter = std::ptr::null_mut();
        let result = unsafe {
            ffi::ghostty_formatter_terminal_new(std::ptr::null(), &mut formatter, self.raw)
        };
        check(result, "formatter_terminal_new");
        let mut ptr: *mut u8 = std::ptr::null_mut();
        let mut len = 0usize;
        let result = unsafe {
            ffi::ghostty_formatter_format_alloc(formatter, std::ptr::null(), &mut ptr, &mut len)
        };
        check(result, "formatter_format_alloc");
        // SAFETY: the library allocated `len` bytes at `ptr` with the default allocator.
        let text =
            String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(ptr, len) }).into_owned();
        unsafe {
            ffi::ghostty_free(std::ptr::null(), ptr, len);
            ffi::ghostty_formatter_free(formatter);
        }
        // The plain formatter writes every scrollback row, then the screen, but leaves out blank
        // rows at the very end even untrimmed: count from the top, not from the end.
        let index = self.scrollback_len() + row as usize;
        text.split('\n')
            .nth(index)
            .map(|l| l.trim_end().to_owned())
            .unwrap_or_default()
    }

    fn compress_idle(&mut self) -> Compression {
        let mut outcome =
            ffi::GhosttyTerminalCompressionResult::GHOSTTY_TERMINAL_COMPRESSION_RESULT_UNSUPPORTED;
        let result = unsafe {
            ffi::ghostty_terminal_compress(
                self.raw,
                ffi::GhosttyTerminalCompressionMode::GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL,
                &mut outcome,
            )
        };
        check(result, "terminal_compress");
        match outcome {
            ffi::GhosttyTerminalCompressionResult::GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE => {
                Compression::Complete
            }
            ffi::GhosttyTerminalCompressionResult::GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING => {
                Compression::Pending
            }
            _ => Compression::Unsupported,
        }
    }

    fn memory_usage(&self) -> Option<MemoryUsage> {
        // SAFETY: a sized struct: zeroed, then `size` set, as GHOSTTY_INIT_SIZED does.
        let mut usage: ffi::GhosttyTerminalMemoryUsage = unsafe { std::mem::zeroed() };
        usage.size = std::mem::size_of::<ffi::GhosttyTerminalMemoryUsage>();
        let result = unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_MEMORY_USAGE,
                (&raw mut usage).cast::<c_void>(),
            )
        };
        check(result, "terminal_get memory usage");
        Some(MemoryUsage {
            resident_bytes: usage.primary_resident_bytes + usage.alternate_resident_bytes,
            compressed_bytes: usage.primary_compressed_bytes + usage.alternate_compressed_bytes,
            compression_supported: usage.compression_supported,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn terminal(cols: u16, rows: u16) -> Ghostty {
        Ghostty::new(EmulatorOptions {
            size: GridSize { cols, rows },
            scrollback_lines: 1000,
            scrollback_bytes: usize::MAX,
        })
    }

    #[test]
    fn snapshot_reads_text_colours_and_wide_cells() {
        let mut t = terminal(20, 3);
        t.feed("ab\x1b[31mc\x1b[0m 日\r\nTiếng Việt".as_bytes());
        let mut frame = Frame::default();
        assert!(t.snapshot(&mut frame));
        assert_eq!(frame.row_text(0), "abc 日");
        assert_eq!(frame.row_text(1), "Tiếng Việt");
        let c = frame.cells[2];
        assert_ne!(c.fg, frame.foreground, "red text keeps its own colour");
        assert!(frame.cells[4].flags & CELL_WIDE != 0);
        assert!(frame.cells[5].flags & CELL_WIDE_TAIL != 0);
        assert_eq!((frame.cursor.col, frame.cursor.row), (10, 1));
    }

    #[test]
    fn a_second_snapshot_with_no_change_reports_nothing_and_only_changed_rows_are_marked() {
        let mut t = terminal(10, 4);
        t.feed(b"one\r\ntwo\r\nthree");
        let mut frame = Frame::default();
        assert!(t.snapshot(&mut frame));
        frame.row_dirty.iter_mut().for_each(|d| *d = 0);
        assert!(!t.snapshot(&mut frame), "nothing changed");
        t.feed(b"\x1b[2;1Hxyz");
        assert!(t.snapshot(&mut frame));
        assert_eq!(frame.row_text(1), "xyz");
        assert_eq!(frame.row_dirty[1], 1);
        assert_eq!(frame.row_dirty[3], 0, "an untouched row is not redrawn");
    }

    #[test]
    fn default_colors_reach_the_frame() {
        let mut t = terminal(4, 2);
        t.set_default_colors(0x00ddeeff, 0x00102030, 0x00ff0000);
        t.feed(b"a");
        let mut frame = Frame::default();
        t.snapshot(&mut frame);
        assert_eq!(
            (frame.foreground, frame.background),
            (0x00ddeeff, 0x00102030)
        );
        assert_eq!(
            (frame.cells[0].fg, frame.cells[0].bg),
            (0x00ddeeff, 0x00102030)
        );
        assert_eq!(frame.cursor.color, 0x00ff0000);
    }

    #[test]
    fn clusters_of_several_code_points_are_kept_whole() {
        let mut t = terminal(10, 2);
        t.feed("e\u{301} 👍🏽x".as_bytes());
        let mut frame = Frame::default();
        t.snapshot(&mut frame);
        assert_eq!(frame.row_text(0), "e\u{301} 👍🏽x");
        // The skin tone joins the thumb in one wide cell, so "x" comes right after its tail.
        assert!(frame.cells[2].flags & CELL_WIDE != 0);
        assert_eq!(frame.cells[4].codepoint, 'x' as u32);
    }

    #[test]
    fn device_status_queries_are_answered_through_the_pty_writer() {
        let answers = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let sink = answers.clone();
        let mut t = terminal(10, 5);
        t.set_pty_writer(Box::new(move |bytes| {
            sink.lock().unwrap().extend_from_slice(bytes)
        }));
        t.feed(b"\x1b[3;4H\x1b[6n");
        assert_eq!(answers.lock().unwrap().as_slice(), b"\x1b[3;4R");
    }

    #[test]
    fn keys_follow_the_programs_modes() {
        let mut t = terminal(10, 5);
        let up = KeyInput {
            key: ffi::GhosttyKey::GHOSTTY_KEY_ARROW_UP,
            mods: 0,
            consumed_mods: 0,
            action: KeyAction::Press,
            text: "",
            unshifted: 0,
            composing: false,
        };
        let mut out = Vec::new();
        t.encode_key(&up, &mut out);
        assert_eq!(out, b"\x1b[A");
        t.feed(b"\x1b[?1h"); // application cursor keys, as vim and less set them
        out.clear();
        t.encode_key(&up, &mut out);
        assert_eq!(out, b"\x1bOA");
    }

    #[test]
    fn paste_is_bracketed_only_when_asked() {
        let mut t = terminal(10, 5);
        let mut out = Vec::new();
        t.encode_paste("a\nb", &mut out);
        assert_eq!(out, b"a\rb");
        t.feed(b"\x1b[?2004h");
        out.clear();
        t.encode_paste("a\nb", &mut out);
        assert_eq!(out, b"\x1b[200~a\nb\x1b[201~");
    }

    const CELL: u32 = 10;

    fn pointed(cols: u16, rows: u16) -> Ghostty {
        let mut t = terminal(cols, rows);
        t.set_geometry(Geometry {
            cell_width: CELL,
            cell_height: 2 * CELL,
            padding_x: 0,
            padding_y: 0,
            width: cols as u32 * CELL,
            height: rows as u32 * 2 * CELL,
        });
        t
    }

    fn at(
        action: PointerAction,
        button: PointerButton,
        col: u16,
        row: u16,
        time_ms: u64,
    ) -> PointerInput {
        PointerInput {
            action,
            button,
            left_held: action == PointerAction::Motion,
            mods: 0,
            x: col as f64 * CELL as f64 + 2.0,
            y: row as f64 * 2.0 * CELL as f64 + 2.0,
            time_ns: time_ms * 1_000_000,
            repeat_interval_ns: 500_000_000,
            repeat_distance: 6.0,
            rectangle: false,
        }
    }

    #[test]
    fn dragging_selects_text_and_a_click_clears_it() {
        let mut t = pointed(20, 3);
        t.feed(b"hello world\r\nsecond line");
        let mut out = Vec::new();
        t.pointer(
            &at(PointerAction::Press, PointerButton::Left, 6, 0, 0),
            &mut out,
        );
        let moved = t.pointer(
            &at(PointerAction::Motion, PointerButton::None, 6, 1, 50),
            &mut out,
        );
        assert!(moved.selection_changed);
        t.pointer(
            &at(PointerAction::Release, PointerButton::Left, 6, 1, 60),
            &mut out,
        );
        assert_eq!(t.selection_text().as_deref(), Some("world\nsecond"));
        let mut frame = Frame::default();
        t.snapshot(&mut frame);
        assert!(frame.cells[6].flags & CELL_SELECTED != 0);
        assert!(
            out.is_empty(),
            "nothing goes to a program that did not ask for the mouse"
        );

        t.pointer(
            &at(PointerAction::Press, PointerButton::Left, 1, 2, 2000),
            &mut out,
        );
        t.pointer(
            &at(PointerAction::Release, PointerButton::Left, 1, 2, 2010),
            &mut out,
        );
        assert_eq!(t.selection_text(), None);
    }

    #[test]
    fn a_double_click_selects_a_word() {
        let mut t = pointed(30, 2);
        t.feed("xin chào Việt Nam".as_bytes());
        let mut out = Vec::new();
        for time in [0, 100] {
            t.pointer(
                &at(PointerAction::Press, PointerButton::Left, 10, 0, time),
                &mut out,
            );
            t.pointer(
                &at(
                    PointerAction::Release,
                    PointerButton::Left,
                    10,
                    0,
                    time + 10,
                ),
                &mut out,
            );
        }
        assert_eq!(t.selection_text().as_deref(), Some("Việt"));
        t.select_all();
        assert!(t.selection_text().unwrap().contains("xin chào"));
    }

    #[test]
    fn a_program_that_asks_for_the_mouse_gets_it() {
        let mut t = pointed(20, 5);
        t.feed(b"\x1b[?1000h\x1b[?1006h");
        let mut out = Vec::new();
        let outcome = t.pointer(
            &at(PointerAction::Press, PointerButton::Left, 3, 2, 0),
            &mut out,
        );
        assert!(outcome.to_program);
        assert_eq!(out, b"\x1b[<0;4;3M");
        out.clear();
        assert!(!t.wheel(-1, 15.0, 5.0, 0, &mut out));
        assert_eq!(out, b"\x1b[<64;2;1M");
    }

    #[test]
    fn the_wheel_sends_arrows_to_full_screen_programs_and_scrolls_otherwise() {
        let mut t = pointed(10, 3);
        for i in 0..10 {
            t.feed(format!("r{i}\r\n").as_bytes());
        }
        let mut out = Vec::new();
        assert!(t.wheel(-2, 0.0, 0.0, 0, &mut out));
        assert!(out.is_empty());
        let mut frame = Frame::default();
        t.snapshot(&mut frame);
        assert_eq!(frame.scrolled_back, 2);

        t.feed(b"\x1b[?1049h\x1b[?1007h");
        assert!(!t.wheel(1, 0.0, 0.0, 0, &mut out));
        assert_eq!(out, b"\x1b[B");
    }

    #[test]
    fn find_goes_from_the_newest_match_back_and_wraps() {
        let mut t = terminal(30, 3);
        for i in 0..20 {
            t.feed(format!("line {i} {}\r\n", if i % 5 == 0 { "lỗi" } else { "ok" }).as_bytes());
        }
        let state = t.search("lỗi");
        assert_eq!(
            state,
            SearchState {
                total: 4,
                index: Some(0)
            }
        );
        assert_eq!(t.selection_text().as_deref(), Some("lỗi"));
        let mut frame = Frame::default();
        t.snapshot(&mut frame);
        assert!(
            frame.scrolled_back > 0,
            "the match in the scrollback was scrolled into view"
        );
        assert_eq!(t.search_step(SearchStep::Older).index, Some(1));
        assert_eq!(t.search_step(SearchStep::Newer).index, Some(0));
        assert_eq!(
            t.search_step(SearchStep::Newer).index,
            Some(3),
            "wraps to the oldest"
        );
        assert_eq!(t.search("nothing here").total, 0);
        t.end_search();
    }

    #[test]
    fn links_are_found_in_text_and_in_osc_8() {
        let mut t = pointed(60, 3);
        t.feed(b"see https://example.com/a?b=1, then\r\n\x1b]8;;https://ghostty.org\x1b\\docs\x1b]8;;\x1b\\ here");
        let x = |col: u16| col as f64 * CELL as f64 + 2.0;
        let row = |r: u16| r as f64 * 2.0 * CELL as f64 + 2.0;
        assert_eq!(
            t.link_at(x(10), row(0)).as_deref(),
            Some("https://example.com/a?b=1")
        );
        assert_eq!(t.link_at(x(1), row(0)), None);
        assert_eq!(
            t.link_at(x(1), row(1)).as_deref(),
            Some("https://ghostty.org")
        );
        assert_eq!(t.link_at(x(6), row(1)), None);
    }

    #[test]
    fn scrolling_back_shows_earlier_rows() {
        let mut t = terminal(10, 3);
        for i in 0..10 {
            t.feed(format!("r{i}\r\n").as_bytes());
        }
        let mut frame = Frame::default();
        t.scroll(-2);
        t.snapshot(&mut frame);
        assert_eq!(frame.row_text(0), "r6");
        assert_eq!(frame.scrolled_back, 2);
        t.scroll_to_bottom();
        t.snapshot(&mut frame);
        assert_eq!(frame.row_text(0), "r8");
    }
}
