//! The part of libghostty-vt 1.1's C interface that is used, as its headers declare it.

use std::ffi::{c_int, c_void};

#[repr(C)]
pub struct TerminalImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct FormatterImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct DecoderImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct RenderStateImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct RowIteratorImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct RowCellsImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct KeyEncoderImpl {
    _private: [u8; 0],
}
#[repr(C)]
pub struct KeyEventImpl {
    _private: [u8; 0],
}
pub type RenderState = *mut RenderStateImpl;
pub type RowIterator = *mut RowIteratorImpl;
pub type RowCells = *mut RowCellsImpl;
pub type KeyEncoder = *mut KeyEncoderImpl;
pub type KeyEvent = *mut KeyEventImpl;
pub type Terminal = *mut TerminalImpl;
pub type Formatter = *mut FormatterImpl;
pub type Decoder = *mut DecoderImpl;

pub const SUCCESS: c_int = 0;

pub const OPT_USERDATA: c_int = 1;
pub const OPT_WRITE_PTY: c_int = 2;
pub const OPT_SCROLLBACK_MAX_LINES: c_int = 29;

pub const DATA_COLS: c_int = 1;
pub const DATA_ACTIVE_SCREEN: c_int = 6;
pub const DATA_TITLE: c_int = 12;
pub const DATA_TOTAL_ROWS: c_int = 14;
pub const DATA_SCROLLBACK_ROWS: c_int = 15;
pub const DATA_MODE: c_int = 37;

pub const DIRTY_FALSE: c_int = 0;
pub const DIRTY_FULL: c_int = 2;
pub const RENDER_COLS: c_int = 1;
pub const RENDER_ROWS: c_int = 2;
pub const RENDER_DIRTY: c_int = 3;
pub const RENDER_ROW_ITERATOR: c_int = 4;
pub const RENDER_CURSOR_STYLE: c_int = 10;
pub const RENDER_CURSOR_VISIBLE: c_int = 11;
pub const RENDER_CURSOR_IN_VIEW: c_int = 14;
pub const RENDER_CURSOR_X: c_int = 15;
pub const RENDER_CURSOR_Y: c_int = 16;
pub const ROW_CELLS: c_int = 3;
pub const CELL_RAW: c_int = 1;
pub const CELL_STYLE: c_int = 2;
pub const CELL_TEXT: c_int = 4;
pub const CELL_BACKGROUND: c_int = 5;
pub const CELL_FOREGROUND: c_int = 6;
pub const CELL_DATA_WIDE: c_int = 3;
pub const CELL_WIDE: c_int = 1;

pub const SCROLL_BOTTOM: c_int = 1;
pub const SCROLL_DELTA: c_int = 2;
pub const KEY_PRESS: c_int = 1;

pub const SCREEN_ALTERNATE: c_int = 1;
pub const POINT_SCREEN: c_int = 2;

pub const FORMATTER_EMIT: c_int = 1;
pub const FORMATTER_TRIM: c_int = 3;
pub const FORMATTER_SELECTION: c_int = 4;
pub const FORMATTER_EXTRAS: c_int = 5;
pub const FORMAT_PLAIN: c_int = 0;
pub const FORMAT_VT: c_int = 1;

pub const EXTRA_MODES: u32 = 1 << 1;
pub const EXTRA_SCROLLING_REGION: u32 = 1 << 2;
pub const EXTRA_TABSTOPS: u32 = 1 << 3;
pub const EXTRA_KEYBOARD: u32 = 1 << 5;
pub const EXTRA_CURSOR: u32 = 1 << 6;
pub const EXTRA_STYLE: u32 = 1 << 7;
pub const EXTRA_HYPERLINK: u32 = 1 << 8;
pub const EXTRA_KITTY_KEYBOARD: u32 = 1 << 10;
pub const EXTRA_CHARSETS: u32 = 1 << 11;

#[repr(C)]
pub struct Text {
    pub ptr: *const u8,
    pub len: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Coordinate {
    pub x: u16,
    pub y: u32,
}

#[repr(C)]
pub union PointValue {
    pub coordinate: Coordinate,
    pub _padding: [u64; 2],
}

#[repr(C)]
pub struct Point {
    pub tag: c_int,
    pub value: PointValue,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct GridRef {
    pub node: *mut c_void,
    pub x: u16,
    pub y: u16,
}

#[repr(C)]
pub struct Selection {
    pub start: GridRef,
    pub end: GridRef,
    pub rectangle: bool,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Rgb {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

/// Its colors are read resolved, by keys of their own.
#[repr(C, align(4))]
#[derive(Default)]
pub struct Style {
    _colors: [u8; 12],
    pub flags: u16,
    _reserved: u16,
}

#[repr(C)]
pub struct Codepoints {
    pub ptr: *mut u32,
    pub cap: usize,
    pub len: usize,
}

#[repr(C)]
pub struct ModeValue {
    pub mode: u16,
    pub value: bool,
}

#[repr(C)]
pub union ScrollValue {
    pub delta: isize,
    pub _padding: [u64; 2],
}

#[repr(C)]
pub struct Scroll {
    pub tag: c_int,
    pub value: ScrollValue,
}

pub type WritePty = extern "C" fn(Terminal, *mut c_void, *const u8, usize);

#[rustfmt::skip]
unsafe extern "C" {
    pub fn ghostty_terminal_new(allocator: *const c_void, out: *mut Terminal, cols: u16, rows: u16) -> c_int;
    pub fn ghostty_terminal_free(terminal: Terminal);
    pub fn ghostty_terminal_resize(terminal: Terminal, cols: u16, rows: u16, cell_width: u32, cell_height: u32) -> c_int;
    pub fn ghostty_terminal_set(terminal: Terminal, option: c_int, value: *const c_void) -> c_int;
    pub fn ghostty_terminal_get(terminal: Terminal, data: c_int, out: *mut c_void) -> c_int;
    pub fn ghostty_terminal_vt_write(terminal: Terminal, data: *const u8, len: usize);
    pub fn ghostty_terminal_grid_ref(terminal: Terminal, point: Point, out: *mut GridRef) -> c_int;

    pub fn ghostty_formatter_terminal_new(allocator: *const c_void, out: *mut Formatter, terminal: Terminal) -> c_int;
    pub fn ghostty_formatter_set(formatter: Formatter, option: c_int, value: *const c_void) -> c_int;
    pub fn ghostty_formatter_format_alloc(formatter: Formatter, allocator: *const c_void, out: *mut *mut u8, len: *mut usize) -> c_int;
    pub fn ghostty_formatter_free(formatter: Formatter);

    pub fn ghostty_snapshot_encode_alloc(terminal: Terminal, allocator: *const c_void, out: *mut *mut u8, len: *mut usize) -> c_int;
    pub fn ghostty_snapshot_decoder_new_buf(allocator: *const c_void, out: *mut Decoder, data: *const u8, len: usize) -> c_int;
    pub fn ghostty_snapshot_decoder_decode(decoder: Decoder, out: *mut Terminal) -> c_int;
    pub fn ghostty_snapshot_decoder_free(decoder: Decoder);

    pub fn ghostty_terminal_scroll_viewport(terminal: Terminal, behavior: Scroll) -> c_int;

    pub fn ghostty_render_state_new(allocator: *const c_void, out: *mut RenderState) -> c_int;
    pub fn ghostty_render_state_free(state: RenderState);
    pub fn ghostty_render_state_update(state: RenderState, terminal: Terminal) -> c_int;
    pub fn ghostty_render_state_clean(state: RenderState) -> c_int;
    pub fn ghostty_render_state_get(state: RenderState, data: c_int, out: *mut c_void) -> c_int;
    pub fn ghostty_render_state_row_iterator_new(allocator: *const c_void, out: *mut RowIterator) -> c_int;
    pub fn ghostty_render_state_row_iterator_free(rows: RowIterator);
    pub fn ghostty_render_state_row_iterator_next(rows: RowIterator) -> bool;
    pub fn ghostty_render_state_row_get(rows: RowIterator, data: c_int, out: *mut c_void) -> c_int;
    pub fn ghostty_render_state_row_cells_new(allocator: *const c_void, out: *mut RowCells) -> c_int;
    pub fn ghostty_render_state_row_cells_free(cells: RowCells);
    pub fn ghostty_render_state_row_cells_next(cells: RowCells) -> bool;
    pub fn ghostty_render_state_row_cells_get(cells: RowCells, data: c_int, out: *mut c_void) -> c_int;
    pub fn ghostty_cell_get(cell: u64, data: c_int, out: *mut c_void) -> c_int;

    pub fn ghostty_key_encoder_new(allocator: *const c_void, out: *mut KeyEncoder) -> c_int;
    pub fn ghostty_key_encoder_free(encoder: KeyEncoder);
    pub fn ghostty_key_encoder_set_from_terminal(encoder: KeyEncoder, terminal: Terminal) -> c_int;
    pub fn ghostty_key_encoder_encode(encoder: KeyEncoder, event: KeyEvent, out: *mut u8, cap: usize, len: *mut usize) -> c_int;
    pub fn ghostty_key_event_new(allocator: *const c_void, out: *mut KeyEvent) -> c_int;
    pub fn ghostty_key_event_free(event: KeyEvent);
    pub fn ghostty_key_event_set_action(event: KeyEvent, action: c_int) -> c_int;
    pub fn ghostty_key_event_set_key(event: KeyEvent, key: c_int) -> c_int;
    pub fn ghostty_key_event_set_mods(event: KeyEvent, mods: u16) -> c_int;
    pub fn ghostty_key_event_set_utf8(event: KeyEvent, text: Text) -> c_int;
    pub fn ghostty_key_event_set_unshifted_codepoint(event: KeyEvent, codepoint: u32) -> c_int;
    pub fn ghostty_paste_encode(data: *mut u8, len: usize, bracketed: bool, out: *mut u8, cap: usize, written: *mut usize) -> c_int;

    pub fn ghostty_free(allocator: *const c_void, data: *mut u8, len: usize);
}
