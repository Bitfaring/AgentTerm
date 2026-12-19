//! The C ABI the native apps call (DESIGN section 4). `include/at_ffi.h` is generated from this
//! file by `build.rs`.
//!
//! Threading: every function but `at_session_new` is called on the thread that owns the handle
//! (the UI thread). The event callback is called on the session's own threads: it must only
//! schedule work, such as asking for a frame.

#![allow(clippy::missing_safety_doc)]

#[cfg(feature = "session")]
use at_session::{Event, Options, Session};
use at_vt::{Frame, NativeKeys};
#[cfg(feature = "session")]
use at_vt::{GridSize, KeyAction, KeyInput};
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
/// A remote view's session changed hands, or its grid: `at_remote_view_driver` says who uses it.
pub const AT_EVENT_DRIVER_CHANGED: u32 = 3;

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
#[cfg(feature = "session")]
pub struct AtSession {
    session: Session,
    frame: Frame,
    /// The screen generation `frame` is up to date with.
    seen: u64,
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

/// Starts the user's login shell in `cwd` (NUL-terminated, or null for the home folder), keeping
/// up to `scrollback_bytes` of scrollback (0 for the default, 10 MB).
/// Returns null when it cannot start; the reason is written to standard error.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_new(
    cols: u16,
    rows: u16,
    cwd: *const c_char,
    scrollback_bytes: usize,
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
    let options = match Options::login_shell(size, cwd, scrollback_bytes) {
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
            seen: 0,
        })),
        Err(error) => {
            eprintln!("agentterm: could not start the shell: {error}");
            std::ptr::null_mut()
        }
    }
}

/// Closes the session: the program is hung up, and the memory is given back.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_free(session: *mut AtSession) {
    if !session.is_null() {
        drop(unsafe { Box::from_raw(session) });
    }
}

#[cfg(feature = "session")]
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
#[cfg(feature = "session")]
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
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_text(session: *mut AtSession, text: *const c_char, len: usize) {
    let session = unsafe { &mut *session };
    session.session.text(unsafe { str_from(text, len) });
}

#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_paste(
    session: *mut AtSession,
    text: *const c_char,
    len: usize,
) {
    let session = unsafe { &mut *session };
    session.session.paste(unsafe { str_from(text, len) });
}

pub const AT_POINTER_PRESS: u8 = 0;
pub const AT_POINTER_RELEASE: u8 = 1;
pub const AT_POINTER_MOTION: u8 = 2;

pub const AT_BUTTON_NONE: u8 = 0;
pub const AT_BUTTON_LEFT: u8 = 1;
pub const AT_BUTTON_RIGHT: u8 = 2;
pub const AT_BUTTON_MIDDLE: u8 = 3;

/// `at_session_pointer` result bits.
pub const AT_POINTER_TO_PROGRAM: u32 = 1 << 0;
pub const AT_POINTER_SELECTION_CHANGED: u32 = 1 << 1;
pub const AT_POINTER_AUTOSCROLL_UP: u32 = 1 << 2;
pub const AT_POINTER_AUTOSCROLL_DOWN: u32 = 1 << 3;

/// Where the grid sits in the view, in drawable pixels.
#[repr(C)]
pub struct AtGeometry {
    pub cell_width: u32,
    pub cell_height: u32,
    pub padding_x: u32,
    pub padding_y: u32,
    pub width: u32,
    pub height: u32,
}

/// A mouse event, positions in drawable pixels from the top-left corner.
#[repr(C)]
pub struct AtPointer {
    /// `AT_POINTER_*`.
    pub action: u8,
    /// `AT_BUTTON_*`.
    pub button: u8,
    pub left_held: bool,
    /// Select a block instead of following the text.
    pub rectangle: bool,
    pub mods: u16,
    pub x: f64,
    pub y: f64,
    pub time_ns: u64,
    pub repeat_interval_ns: u64,
    pub repeat_distance: f64,
}

/// UTF-8 text the core allocated; give it back with `at_string_free`.
#[repr(C)]
pub struct AtString {
    pub ptr: *mut u8,
    pub len: usize,
}

/// A find bar's "index + 1 of total"; `index` is -1 when nothing is selected.
#[repr(C)]
pub struct AtSearch {
    pub total: usize,
    pub index: i64,
}

#[cfg(feature = "session")]
fn outcome_bits(outcome: at_session::PointerOutcome) -> u32 {
    let mut bits = 0;
    if outcome.to_program {
        bits |= AT_POINTER_TO_PROGRAM;
    }
    if outcome.selection_changed {
        bits |= AT_POINTER_SELECTION_CHANGED;
    }
    match outcome.autoscroll {
        -1 => bits |= AT_POINTER_AUTOSCROLL_UP,
        1 => bits |= AT_POINTER_AUTOSCROLL_DOWN,
        _ => {}
    }
    bits
}

#[cfg(feature = "session")]
fn string_out(text: Option<String>, out: *mut AtString) -> bool {
    let Some(text) = text else { return false };
    let mut bytes = text.into_bytes().into_boxed_slice();
    let string = AtString {
        ptr: bytes.as_mut_ptr(),
        len: bytes.len(),
    };
    std::mem::forget(bytes);
    unsafe { *out = string };
    true
}

#[cfg(feature = "session")]
fn search_out(state: at_session::SearchState) -> AtSearch {
    AtSearch {
        total: state.total,
        index: state.index.map_or(-1, |i| i as i64),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_string_free(string: AtString) {
    if !string.ptr.is_null() {
        // SAFETY: made by `string_out` from a boxed slice of exactly `len` bytes.
        drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(string.ptr, string.len)) });
    }
}

#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_set_geometry(session: *mut AtSession, geometry: AtGeometry) {
    let session = unsafe { &*session };
    session.session.set_geometry(at_session::Geometry {
        cell_width: geometry.cell_width,
        cell_height: geometry.cell_height,
        padding_x: geometry.padding_x,
        padding_y: geometry.padding_y,
        width: geometry.width,
        height: geometry.height,
    });
}

/// A mouse button or move. Returns `AT_POINTER_*` bits.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_pointer(
    session: *mut AtSession,
    pointer: *const AtPointer,
) -> u32 {
    use at_vt::ghostty::{PointerAction, PointerButton};
    let session = unsafe { &*session };
    let p = unsafe { &*pointer };
    let input = at_session::PointerInput {
        action: match p.action {
            AT_POINTER_PRESS => PointerAction::Press,
            AT_POINTER_RELEASE => PointerAction::Release,
            _ => PointerAction::Motion,
        },
        button: match p.button {
            AT_BUTTON_LEFT => PointerButton::Left,
            AT_BUTTON_RIGHT => PointerButton::Right,
            AT_BUTTON_MIDDLE => PointerButton::Middle,
            _ => PointerButton::None,
        },
        left_held: p.left_held,
        mods: p.mods,
        x: p.x,
        y: p.y,
        time_ns: p.time_ns,
        repeat_interval_ns: p.repeat_interval_ns,
        repeat_distance: p.repeat_distance,
        rectangle: p.rectangle,
    };
    outcome_bits(session.session.pointer(&input))
}

/// One step of a selection drag held past the top or bottom edge. Returns `AT_POINTER_*` bits.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_autoscroll(
    session: *mut AtSession,
    x: f64,
    y: f64,
    rectangle: bool,
) -> u32 {
    let session = unsafe { &*session };
    outcome_bits(session.session.autoscroll(x, y, rectangle))
}

/// The wheel, in rows (negative is up), at a position.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_wheel(
    session: *mut AtSession,
    rows: i32,
    x: f64,
    y: f64,
    mods: u16,
) {
    let session = unsafe { &*session };
    session.session.wheel(rows, x, y, mods);
}

/// The selected text, as copied. Returns false when nothing is selected.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_selection_text(
    session: *mut AtSession,
    out: *mut AtString,
) -> bool {
    let session = unsafe { &*session };
    string_out(session.session.selection_text(), out)
}

#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_select_all(session: *mut AtSession) {
    let session = unsafe { &*session };
    session.session.select_all();
}

/// The link under a position, if any.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_link_at(
    session: *mut AtSession,
    x: f64,
    y: f64,
    out: *mut AtString,
) -> bool {
    let session = unsafe { &*session };
    string_out(session.session.link_at(x, y), out)
}

/// Searches the screen and scrollback for `needle` (UTF-8) and selects the newest match.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_search(
    session: *mut AtSession,
    needle: *const c_char,
    len: usize,
) -> AtSearch {
    let session = unsafe { &*session };
    search_out(session.session.search(unsafe { str_from(needle, len) }))
}

/// Moves to the next match toward older output, or toward newer output when `older` is false.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_search_step(session: *mut AtSession, older: bool) -> AtSearch {
    let session = unsafe { &*session };
    let step = if older {
        at_session::SearchStep::Older
    } else {
        at_session::SearchStep::Newer
    };
    search_out(session.session.search_step(step))
}

#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_search_end(session: *mut AtSession) {
    let session = unsafe { &*session };
    session.session.end_search();
}

/// The colours used when a program asks for none, 0x00RRGGBB.
#[cfg(feature = "session")]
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

/// Scrolls the view by `rows`; negative goes back into the scrollback. For the wheel, use
/// `at_session_wheel`, which also serves programs that take the mouse.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_scroll(session: *mut AtSession, rows: i32) {
    let session = unsafe { &mut *session };
    session.session.scroll(rows as isize);
}

/// Brings the frame up to date and describes it in `out`. Returns false, and leaves `out` as it
/// was, when nothing changed since the last call.
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_frame(session: *mut AtSession, out: *mut AtFrame) -> bool {
    let session = unsafe { &mut *session };
    if !session
        .session
        .snapshot(&mut session.frame, &mut session.seen)
    {
        return false;
    }
    unsafe { *out = frame_out(&session.frame) };
    true
}

fn frame_out(frame: &Frame) -> AtFrame {
    let cursor = frame.cursor;
    {
        AtFrame {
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
        }
    }
}

/// The renderer drew the frame: its rows are no longer dirty.
#[cfg(feature = "session")]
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
#[cfg(feature = "session")]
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
#[cfg(feature = "session")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_session_exit_code(session: *mut AtSession) -> i32 {
    let session = unsafe { &*session };
    match session.session.exit_status() {
        Some(at_session::ExitStatus::Code(code)) => code,
        Some(at_session::ExitStatus::Signal(signal)) => 128 + signal,
        None => -1,
    }
}

// ---------------------------------------------------------------------------------------------
// Strings handed to the app.

/// A paired device, as `at_client_device` gives it.
#[repr(C)]
pub struct AtDevice {
    /// Its name and kind (iphone, android, mac, ...); give back with `at_string_free`.
    pub name: AtString,
    pub kind: AtString,
    /// What `at_client_remove_device` takes.
    pub id: AtString,
    /// Unix seconds.
    pub paired_at: u64,
    pub last_seen: u64,
    /// Connected now.
    pub connected: bool,
    /// Tabs it shows now.
    pub viewing: u32,
    /// The session of a tab it is using now (it sets its grid); 0 for none.
    pub driving: u64,
}

unsafe fn str_arg<'a>(text: *const c_char) -> Option<&'a str> {
    if text.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(text) }.to_str().ok()
}

fn owned_string(text: String) -> AtString {
    let mut bytes = text.into_bytes().into_boxed_slice();
    let string = AtString {
        ptr: bytes.as_mut_ptr(),
        len: bytes.len(),
    };
    std::mem::forget(bytes);
    string
}

// ---------------------------------------------------------------------------------------------
// Sessions through a client (DESIGN sections 2 and 9): this machine's own, from the service
// through its local socket, and another machine's over Tailscale.
// Called on the UI thread; callbacks come from the connection's thread and must only schedule.

pub const AT_CLIENT_CONNECTING: i32 = 0;
pub const AT_CLIENT_CONNECTED: i32 = 1;
/// Dropped; it tries again by itself.
pub const AT_CLIENT_DISCONNECTED: i32 = 2;
/// Refused for good: `at_client_status` gives the host's reason.
pub const AT_CLIENT_FAILED: i32 = 3;

pub const AT_CLIENT_EVENT_STATUS: u32 = 0;
pub const AT_CLIENT_EVENT_TABS: u32 = 1;
/// `session` is the tab this client asked for with `at_client_open_tab`.
pub const AT_CLIENT_EVENT_TAB_OPENED: u32 = 2;
/// Local only: the service's state changed (`at_client_service`).
pub const AT_CLIENT_EVENT_SERVICE: u32 = 3;
/// Local only: the paired devices changed (`at_client_device`).
pub const AT_CLIENT_EVENT_DEVICES: u32 = 4;

/// Whether the service lets devices in, as `AtService::remote` says.
pub const AT_REMOTE_OFF: u8 = 0;
pub const AT_REMOTE_ON: u8 = 1;
pub const AT_REMOTE_FAILED: u8 = 2;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct AtClientCallbacks {
    pub userdata: *mut c_void,
    /// `session` and `request` are those of `AT_CLIENT_EVENT_TAB_OPENED`, 0 otherwise.
    pub on_event:
        Option<unsafe extern "C" fn(userdata: *mut c_void, event: u32, session: u64, request: u64)>,
    /// Pairing worked: the token to keep (in the keychain) for next time, UTF-8, `len` bytes.
    pub on_paired:
        Option<unsafe extern "C" fn(userdata: *mut c_void, token: *const u8, len: usize)>,
}

// SAFETY: the app promises its callbacks may be called from any thread.
unsafe impl Send for AtClientCallbacks {}
unsafe impl Sync for AtClientCallbacks {}

pub struct AtClient {
    client: at_client::Client,
}

/// A tab of the host, as `at_client_tab` gives it.
#[repr(C)]
pub struct AtRemoteTab {
    pub session: u64,
    /// Give back with `at_string_free`.
    pub title: AtString,
    pub cols: u16,
    pub rows: u16,
}

/// Connects to `address` (a Tailscale name or address, with or without a port), signing in with
/// `token`, or pairing with `code` when `token` is null. Never null unless an argument is.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_connect(
    address: *const c_char,
    token: *const c_char,
    code: *const c_char,
    device_name: *const c_char,
    callbacks: AtClientCallbacks,
) -> *mut AtClient {
    let Some(address) = (unsafe { str_arg(address) }) else {
        return std::ptr::null_mut();
    };
    let auth = match (unsafe { str_arg(token) }, unsafe { str_arg(code) }) {
        (Some(token), _) => at_client::Auth::Token(token.to_owned()),
        (None, Some(code)) => at_client::Auth::Code(code.to_owned()),
        (None, None) => return std::ptr::null_mut(),
    };
    unsafe { connect(address, auth, device_name, callbacks) }
}

/// Connects to the service on this machine through its socket at `socket_path`: the app's own
/// sessions. No token: the socket only the user can open is the proof.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_connect_local(
    socket_path: *const c_char,
    device_name: *const c_char,
    callbacks: AtClientCallbacks,
) -> *mut AtClient {
    let Some(path) = (unsafe { str_arg(socket_path) }) else {
        return std::ptr::null_mut();
    };
    let address = format!("{}{path}", at_client::LOCAL_PREFIX);
    unsafe { connect(&address, at_client::Auth::Local, device_name, callbacks) }
}

unsafe fn connect(
    address: &str,
    auth: at_client::Auth,
    device_name: *const c_char,
    callbacks: AtClientCallbacks,
) -> *mut AtClient {
    let device = at_proto::Device {
        name: unsafe { str_arg(device_name) }.unwrap_or("AgentTerm"),
        kind: if cfg!(target_os = "macos") {
            at_proto::DeviceKind::Mac
        } else if cfg!(target_os = "ios") {
            at_proto::DeviceKind::IPhone
        } else if cfg!(windows) {
            at_proto::DeviceKind::Windows
        } else if cfg!(target_os = "android") {
            at_proto::DeviceKind::Android
        } else {
            at_proto::DeviceKind::Linux
        },
    };
    let sink: at_client::ClientSink = Box::new(move |event| {
        let callbacks = callbacks;
        match event {
            at_client::ClientEvent::Paired(token) => {
                if let Some(on_paired) = callbacks.on_paired {
                    unsafe { on_paired(callbacks.userdata, token.as_ptr(), token.len()) };
                }
            }
            other => {
                let (code, session, request) = match other {
                    at_client::ClientEvent::Status => (AT_CLIENT_EVENT_STATUS, 0, 0),
                    at_client::ClientEvent::Tabs => (AT_CLIENT_EVENT_TABS, 0, 0),
                    at_client::ClientEvent::TabOpened { request, session } => {
                        (AT_CLIENT_EVENT_TAB_OPENED, session, request)
                    }
                    at_client::ClientEvent::Service => (AT_CLIENT_EVENT_SERVICE, 0, 0),
                    at_client::ClientEvent::Devices => (AT_CLIENT_EVENT_DEVICES, 0, 0),
                    at_client::ClientEvent::Paired(_) => return,
                };
                if let Some(on_event) = callbacks.on_event {
                    unsafe { on_event(callbacks.userdata, code, session, request) };
                }
            }
        }
    });
    match at_client::Client::connect(address, auth, device, sink) {
        Ok(client) => Box::into_raw(Box::new(AtClient { client })),
        Err(error) => {
            eprintln!("at-ffi: the client did not start: {error}");
            std::ptr::null_mut()
        }
    }
}

/// Disconnects. Views made from the client stay valid and show their last screen.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_free(client: *mut AtClient) {
    if !client.is_null() {
        drop(unsafe { Box::from_raw(client) });
    }
}

/// One of `AT_CLIENT_*`; for `AT_CLIENT_FAILED`, `reason` (if not null) gets the host's words.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_status(client: *mut AtClient, reason: *mut AtString) -> i32 {
    match unsafe { &*client }.client.status() {
        at_client::Status::Connecting => AT_CLIENT_CONNECTING,
        at_client::Status::Connected => AT_CLIENT_CONNECTED,
        at_client::Status::Disconnected => AT_CLIENT_DISCONNECTED,
        at_client::Status::Failed(words) => {
            if !reason.is_null() {
                unsafe { *reason = owned_string(words) };
            }
            AT_CLIENT_FAILED
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_host_name(client: *mut AtClient) -> AtString {
    owned_string(unsafe { &*client }.client.host_name())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_host_id(client: *mut AtClient) -> AtString {
    owned_string(unsafe { &*client }.client.host_id())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_tab_count(client: *mut AtClient) -> usize {
    unsafe { &*client }.client.tabs().len()
}

/// The host's tab at `index`; false past the end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_tab(
    client: *mut AtClient,
    index: usize,
    out: *mut AtRemoteTab,
) -> bool {
    let Some(tab) = unsafe { &*client }.client.tabs().into_iter().nth(index) else {
        return false;
    };
    unsafe {
        *out = AtRemoteTab {
            session: tab.session,
            title: owned_string(tab.title),
            cols: tab.cols,
            rows: tab.rows,
        }
    };
    true
}

/// Asks for a new tab whose shell starts in `cwd` (NUL-terminated, or null for the home folder).
/// Returns the request number `AT_CLIENT_EVENT_TAB_OPENED` comes back with.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_open_tab(
    client: *mut AtClient,
    cols: u16,
    rows: u16,
    cwd: *const c_char,
) -> u64 {
    let cwd = unsafe { str_arg(cwd) }.unwrap_or("");
    unsafe { &*client }.client.open_tab(cols, rows, cwd)
}

/// The service's state, for the app on its machine.
#[repr(C)]
pub struct AtService {
    /// One of `AT_REMOTE_*`.
    pub remote: u8,
    /// Where devices reach it while on; give back with `at_string_free`, as the other strings.
    pub address: AtString,
    /// Why it is off or failed, when it says.
    pub words: AtString,
    /// Devices connected now.
    pub clients: u32,
    /// The pairing code while pairing is open, otherwise empty.
    pub pairing_code: AtString,
    /// Seconds the code has left.
    pub pairing_left: u32,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_service(client: *mut AtClient, out: *mut AtService) {
    let service = unsafe { &*client }.client.service();
    let left = service.pairing_expires.map_or(0, |at| {
        at.saturating_duration_since(std::time::Instant::now())
            .as_secs() as u32
    });
    unsafe {
        *out = AtService {
            remote: service.remote as u8,
            address: owned_string(service.address),
            words: owned_string(service.words),
            clients: service.clients,
            pairing_code: owned_string(service.pairing_code),
            pairing_left: left,
        }
    };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_device_count(client: *mut AtClient) -> usize {
    unsafe { &*client }.client.devices().len()
}

/// The paired device at `index`; false past the end.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_device(
    client: *mut AtClient,
    index: usize,
    out: *mut AtDevice,
) -> bool {
    let Some(device) = unsafe { &*client }.client.devices().into_iter().nth(index) else {
        return false;
    };
    unsafe {
        *out = AtDevice {
            name: owned_string(device.name),
            kind: owned_string(device.kind.name().to_owned()),
            id: owned_string(device.id),
            paired_at: device.paired_at,
            last_seen: device.last_seen,
            connected: device.connected,
            viewing: device.viewing,
            driving: device.driving,
        }
    };
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_set_remote(client: *mut AtClient, on: bool) {
    unsafe { &*client }.client.set_remote(on);
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_start_pairing(client: *mut AtClient) {
    unsafe { &*client }.client.start_pairing();
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_stop_pairing(client: *mut AtClient) {
    unsafe { &*client }.client.stop_pairing();
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_remove_device(client: *mut AtClient, id: *const c_char) {
    if let Some(id) = unsafe { str_arg(id) } {
        unsafe { &*client }.client.remove_device(id);
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_client_close_tab(client: *mut AtClient, session: u64) {
    unsafe { &*client }.client.close_tab(session);
}

/// A session seen through a client, with the frame its renderer reads.
pub struct AtRemoteView {
    view: at_client::View,
    frame: Frame,
    seen: u64,
    theme: at_client::Theme,
}

/// Starts viewing `session` in a view of `cols` x `rows`. `on_event` gets `AT_EVENT_*`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_new(
    client: *mut AtClient,
    session: u64,
    cols: u16,
    rows: u16,
    on_event: AtEventFn,
    userdata: *mut c_void,
) -> *mut AtRemoteView {
    let callback = on_event.map(|function| Callback { function, userdata });
    let sink: at_client::ViewSink = std::sync::Arc::new(move |event| {
        let Some(callback) = &callback else { return };
        let code = match event {
            at_client::ViewEvent::Changed => AT_EVENT_CHANGED,
            at_client::ViewEvent::Resized => AT_EVENT_DRIVER_CHANGED,
            at_client::ViewEvent::TitleChanged => AT_EVENT_TITLE_CHANGED,
            at_client::ViewEvent::Ended => AT_EVENT_EXITED,
        };
        unsafe { (callback.function)(callback.userdata, code) };
    });
    let view = unsafe { &*client }.client.view(session, cols, rows, sink);
    Box::into_raw(Box::new(AtRemoteView {
        view,
        frame: Frame::default(),
        seen: 0,
        theme: at_client::Theme {
            foreground: 0xFFFFFF,
            background: 0,
            cursor: 0xFFFFFF,
        },
    }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_free(view: *mut AtRemoteView) {
    if !view.is_null() {
        drop(unsafe { Box::from_raw(view) });
    }
}

/// The theme's colours, as `at_session_set_colors`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_set_colors(
    view: *mut AtRemoteView,
    foreground: u32,
    background: u32,
    cursor: u32,
) {
    unsafe { &mut *view }.theme = at_client::Theme {
        foreground,
        background,
        cursor,
    };
}

/// As `at_session_frame`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_frame(view: *mut AtRemoteView, out: *mut AtFrame) -> bool {
    let view = unsafe { &mut *view };
    if !view
        .view
        .snapshot(&mut view.frame, &mut view.seen, view.theme)
    {
        return false;
    }
    unsafe { *out = frame_out(&view.frame) };
    true
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_frame_taken(view: *mut AtRemoteView) {
    unsafe { &mut *view }
        .frame
        .row_dirty
        .iter_mut()
        .for_each(|dirty| *dirty = 0);
}

/// As `at_session_key`; the host encodes it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_key(
    view: *mut AtRemoteView,
    native_key: u16,
    mods: u16,
    action: u8,
    text: *const c_char,
    text_len: usize,
) {
    let action = match action {
        AT_KEY_RELEASE => at_proto::KeyAction::Release,
        AT_KEY_REPEAT => at_proto::KeyAction::Repeat,
        _ => at_proto::KeyAction::Press,
    };
    let key = at_vt::key_from_native(native_keys(), native_key);
    unsafe { &*view }
        .view
        .key(key, mods, action, unsafe { str_from(text, text_len) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_text(
    view: *mut AtRemoteView,
    text: *const c_char,
    len: usize,
    paste: bool,
) {
    unsafe { &*view }
        .view
        .text(unsafe { str_from(text, len) }, paste);
}

/// A key by its W3C code name ("Escape", "Tab", "ArrowUp", "KeyC"), pressed with `mods`
/// (`AT_MODS_*`): for keys a touch keyboard lacks, and a hardware keyboard on a phone.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_named_key(
    view: *mut AtRemoteView,
    name: *const c_char,
    mods: u16,
) {
    let Some(name) = (unsafe { str_arg(name) }) else {
        return;
    };
    let key = at_vt::key_from_w3c(name);
    if key != 0 {
        unsafe { &*view }
            .view
            .key(key, mods, at_proto::KeyAction::Press, "");
    }
}

/// Text written in a compose field, sent whole and followed by Return (DESIGN section 11): the
/// host puts it in a bracketed paste when it is long, as agents need.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_submit(
    view: *mut AtRemoteView,
    text: *const c_char,
    len: usize,
) {
    unsafe { &*view }
        .view
        .submit(unsafe { str_from(text, len) });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_resize(view: *mut AtRemoteView, cols: u16, rows: u16) {
    unsafe { &*view }.view.resize(cols, rows);
}

/// The view is being used: its grid becomes the session's, for every viewer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_take_control(view: *mut AtRemoteView) {
    unsafe { &*view }.view.take_control();
}

/// As `at_session_title`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_title(
    view: *mut AtRemoteView,
    buf: *mut u8,
    cap: usize,
) -> usize {
    let title = unsafe { &*view }.view.title();
    let n = title.len().min(cap);
    if n > 0 {
        unsafe { std::ptr::copy_nonoverlapping(title.as_ptr(), buf, n) };
    }
    title.len()
}

/// The program's exit code once the session ended, -1 while it runs (and when the host did not
/// say).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_exit_code(view: *mut AtRemoteView) -> i32 {
    unsafe { &*view }.view.ended().unwrap_or(-1)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_has_ended(view: *mut AtRemoteView) -> bool {
    unsafe { &*view }.view.ended().is_some()
}

/// Who is using the session now (sets its grid): writes its name and kind (iphone, mac, ...),
/// to give back with `at_string_free`; the name is empty for nobody.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_driver(
    view: *mut AtRemoteView,
    name: *mut AtString,
    kind: *mut AtString,
) {
    let (driver, driver_kind) = unsafe { &*view }.view.driver();
    unsafe {
        *name = owned_string(driver);
        *kind = owned_string(driver_kind.name().to_owned());
    }
}

/// Whether this view's typing sets the session's grid now.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_remote_view_is_driving(view: *mut AtRemoteView) -> bool {
    unsafe { &*view }.view.is_driving()
}
