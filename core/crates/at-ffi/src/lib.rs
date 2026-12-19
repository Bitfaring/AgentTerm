//! The C ABI the native apps call (DESIGN section 4). `include/at_ffi.h` is generated from this
//! file by `build.rs`.
//!
//! Threading: every function but `at_session_new` is called on the thread that owns the handle
//! (the UI thread). The event callback is called on the session's own threads: it must only
//! schedule work, such as asking for a frame.

#![allow(clippy::missing_safety_doc)]

use at_session::{Event, Options, Session};
use at_vt::{Frame, GridSize, KeyAction, KeyInput, NativeKeys};
use std::ffi::{CStr, c_char, c_void};

// Written out so cbindgen can put them in the header; checked against the core's own here.
const _: () = {
    assert!(AT_CELL_BOLD == at_vt::CELL_BOLD);
    assert!(AT_CELL_ITALIC == at_vt::CELL_ITALIC);
    assert!(AT_CELL_UNDERLINE == at_vt::CELL_UNDERLINE);
    assert!(AT_CELL_STRIKETHROUGH == at_vt::CELL_STRIKETHROUGH);
    assert!(AT_CELL_WIDE == at_vt::CELL_WIDE);
    assert!(AT_CELL_WIDE_TAIL == at_vt::CELL_WIDE_TAIL);
    assert!(AT_CELL_SELECTED == at_vt::CELL_SELECTED);
    assert!(AT_CELL_DOUBLE_UNDERLINE == at_vt::CELL_DOUBLE_UNDERLINE);
    assert!(AT_CELL_CURLY_UNDERLINE == at_vt::CELL_CURLY_UNDERLINE);
    assert!(AT_MODS_SHIFT == at_vt::MODS_SHIFT);
    assert!(AT_MODS_CTRL == at_vt::MODS_CTRL);
    assert!(AT_MODS_ALT == at_vt::MODS_ALT);
    assert!(AT_MODS_SUPER == at_vt::MODS_SUPER);
    assert!(AT_MODS_CAPS_LOCK == at_vt::MODS_CAPS_LOCK);
    assert!(std::mem::size_of::<at_vt::Cell>() == 16);
};

pub const AT_EVENT_CHANGED: u32 = 0;
pub const AT_EVENT_TITLE_CHANGED: u32 = 1;
pub const AT_EVENT_EXITED: u32 = 2;

pub const AT_CELL_BOLD: u16 = 1 << 0;
pub const AT_CELL_ITALIC: u16 = 1 << 1;
pub const AT_CELL_UNDERLINE: u16 = 1 << 2;
pub const AT_CELL_STRIKETHROUGH: u16 = 1 << 3;
pub const AT_CELL_WIDE: u16 = 1 << 4;
pub const AT_CELL_WIDE_TAIL: u16 = 1 << 5;
pub const AT_CELL_SELECTED: u16 = 1 << 6;
pub const AT_CELL_DOUBLE_UNDERLINE: u16 = 1 << 7;
pub const AT_CELL_CURLY_UNDERLINE: u16 = 1 << 8;

pub const AT_MODS_SHIFT: u16 = 1 << 0;
pub const AT_MODS_CTRL: u16 = 1 << 1;
pub const AT_MODS_ALT: u16 = 1 << 2;
pub const AT_MODS_SUPER: u16 = 1 << 3;
pub const AT_MODS_CAPS_LOCK: u16 = 1 << 4;

pub const AT_KEY_RELEASE: u8 = 0;
pub const AT_KEY_PRESS: u8 = 1;
pub const AT_KEY_REPEAT: u8 = 2;

pub type AtEventFn = Option<unsafe extern "C" fn(userdata: *mut c_void, event: u32)>;

/// A session and the frame its renderer reads.
pub struct AtSession {
    session: Session,
    frame: Frame,
}

/// What `at_session_frame` gives: pointers into the session's frame, valid until the next call
/// on the same handle.
#[repr(C)]
pub struct AtFrame {
    pub cols: u16,
    pub rows: u16,
    /// `cols * rows` cells, row after row.
    pub cells: *const at_vt::Cell,
    /// `rows` bytes: 1 for a row that changed since the last `at_session_frame_taken`.
    pub row_dirty: *const u8,
    /// The rest of multi-code-point clusters; see `AtCell::extra`.
    pub extra: *const u32,
    pub extra_len: usize,
    pub cursor_col: u16,
    pub cursor_row: u16,
    pub cursor_visible: bool,
    pub cursor_blinking: bool,
    /// 0 block, 1 bar, 2 underline, 3 hollow block.
    pub cursor_shape: u8,
    pub cursor_wide: bool,
    pub cursor_color: u32,
    pub background: u32,
    pub foreground: u32,
    pub scrolled_back: u32,
    pub scrollback_rows: u32,
}

struct Callback {
    function: unsafe extern "C" fn(*mut c_void, u32),
    userdata: *mut c_void,
}

// SAFETY: the caller promises the callback may be called from any thread with its userdata.
unsafe impl Send for Callback {}
unsafe impl Sync for Callback {}

fn native_keys() -> NativeKeys {
    if cfg!(target_os = "macos") {
        NativeKeys::MacOs
    } else if cfg!(windows) {
        NativeKeys::Windows
    } else {
        NativeKeys::Xkb
    }
}

unsafe fn str_from<'a>(text: *const c_char, len: usize) -> &'a str {
    if text.is_null() || len == 0 {
        return "";
    }
    // SAFETY: the caller passes `len` readable bytes.
    let bytes = unsafe { std::slice::from_raw_parts(text.cast::<u8>(), len) };
    std::str::from_utf8(bytes).unwrap_or("")
}

/// Starts the user's login shell in `cwd` (NUL-terminated, or null for the home folder).
/// Returns null when it cannot start; the reason is written to standard error.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_new(
    cols: u16,
    rows: u16,
    cwd: *const c_char,
    on_event: AtEventFn,
    userdata: *mut c_void,
) -> *mut AtSession {
    let cwd = if cwd.is_null() {
        None
    } else {
        unsafe { CStr::from_ptr(cwd) }.to_str().ok()
    };
    let size = GridSize {
        cols: cols.max(1),
        rows: rows.max(1),
    };
    let options = match Options::login_shell(size, cwd) {
        Ok(options) => options,
        Err(error) => {
            eprintln!("agentterm: could not prepare the shell: {error}");
            return std::ptr::null_mut();
        }
    };
    let callback = on_event.map(|function| Callback { function, userdata });
    let sink = Box::new(move |event: Event| {
        if let Some(callback) = &callback {
            let code = match event {
                Event::Changed => AT_EVENT_CHANGED,
                Event::TitleChanged => AT_EVENT_TITLE_CHANGED,
                Event::Exited => AT_EVENT_EXITED,
            };
            // SAFETY: as promised by the caller of `at_session_new`.
            unsafe { (callback.function)(callback.userdata, code) };
        }
    });
    match Session::spawn(options, sink) {
        Ok(session) => Box::into_raw(Box::new(AtSession {
            session,
            frame: Frame::default(),
        })),
        Err(error) => {
            eprintln!("agentterm: could not start the shell: {error}");
            std::ptr::null_mut()
        }
    }
}

/// Closes the session: the program is hung up, and the memory is given back.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_free(session: *mut AtSession) {
    if !session.is_null() {
        drop(unsafe { Box::from_raw(session) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_resize(session: *mut AtSession, cols: u16, rows: u16) {
    let session = unsafe { &mut *session };
    if let Err(error) = session.session.resize(GridSize {
        cols: cols.max(1),
        rows: rows.max(1),
    }) {
        eprintln!("agentterm: resizing the terminal failed: {error}");
    }
}

/// A key from the keyboard. `native_key` is the platform's key code (`NSEvent.keyCode` on a Mac);
/// `text` is what the key types in the current layout, UTF-8, `text_len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_key(
    session: *mut AtSession,
    native_key: u16,
    mods: u16,
    consumed_mods: u16,
    action: u8,
    text: *const c_char,
    text_len: usize,
    unshifted: u32,
) {
    let session = unsafe { &mut *session };
    let key = KeyInput {
        key: at_vt::key_from_native(native_keys(), native_key),
        mods,
        consumed_mods,
        action: match action {
            AT_KEY_RELEASE => KeyAction::Release,
            AT_KEY_REPEAT => KeyAction::Repeat,
            _ => KeyAction::Press,
        },
        text: unsafe { str_from(text, text_len) },
        unshifted,
        composing: false,
    };
    session.session.key(&key);
}

/// Text an input method committed (Telex, VNI, dictation...), UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_text(session: *mut AtSession, text: *const c_char, len: usize) {
    let session = unsafe { &mut *session };
    session.session.text(unsafe { str_from(text, len) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_paste(
    session: *mut AtSession,
    text: *const c_char,
    len: usize,
) {
    let session = unsafe { &mut *session };
    session.session.paste(unsafe { str_from(text, len) });
}

/// The colours used when a program asks for none, 0x00RRGGBB.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_set_colors(
    session: *mut AtSession,
    foreground: u32,
    background: u32,
    cursor: u32,
) {
    let session = unsafe { &mut *session };
    session
        .session
        .set_default_colors(foreground, background, cursor);
}

/// Scrolls the view by `rows`; negative goes back into the scrollback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_scroll(session: *mut AtSession, rows: i32) {
    let session = unsafe { &mut *session };
    session.session.scroll(rows as isize);
}

/// Brings the frame up to date and describes it in `out`. Returns false, and leaves `out` as it
/// was, when nothing changed since the last call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_frame(session: *mut AtSession, out: *mut AtFrame) -> bool {
    let session = unsafe { &mut *session };
    if !session.session.snapshot(&mut session.frame) {
        return false;
    }
    let frame = &session.frame;
    let cursor = frame.cursor;
    unsafe {
        *out = AtFrame {
            cols: frame.cols,
            rows: frame.rows,
            cells: frame.cells.as_ptr(),
            row_dirty: frame.row_dirty.as_ptr(),
            extra: frame.extra.as_ptr(),
            extra_len: frame.extra.len(),
            cursor_col: cursor.col,
            cursor_row: cursor.row,
            cursor_visible: cursor.visible,
            cursor_blinking: cursor.blinking,
            cursor_shape: cursor.shape as u8,
            cursor_wide: cursor.wide,
            cursor_color: cursor.color,
            background: frame.background,
            foreground: frame.foreground,
            scrolled_back: frame.scrolled_back,
            scrollback_rows: frame.scrollback_rows,
        };
    }
    true
}

/// The renderer drew the frame: its rows are no longer dirty.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_frame_taken(session: *mut AtSession) {
    let session = unsafe { &mut *session };
    session
        .frame
        .row_dirty
        .iter_mut()
        .for_each(|dirty| *dirty = 0);
}

/// Copies the title the program set into `buf` (UTF-8, not terminated) and returns its full
/// length, which may be more than `cap`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_title(
    session: *mut AtSession,
    buf: *mut u8,
    cap: usize,
) -> usize {
    let session = unsafe { &mut *session };
    let title = session.session.title();
    let n = title.len().min(cap);
    if n > 0 {
        unsafe { std::ptr::copy_nonoverlapping(title.as_ptr(), buf, n) };
    }
    title.len()
}

/// The exit code once the program ended: 0–255, 128 + the signal number for a signal, or -1 while
/// it runs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_exit_code(session: *mut AtSession) -> i32 {
    let session = unsafe { &*session };
    match session.session.exit_status() {
        Some(at_session::ExitStatus::Code(code)) => code,
        Some(at_session::ExitStatus::Signal(signal)) => 128 + signal,
        None => -1,
    }
}
