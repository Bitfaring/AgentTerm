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

    pub fn ghostty_free(allocator: *const c_void, data: *mut u8, len: usize);
}
