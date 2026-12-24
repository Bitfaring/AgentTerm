//! The model, and the Mac's window over it, for the apps in Swift. `include/agentterm.h` declares and
//! explains what is here.

mod boxes;
mod desk;

use std::{
    ffi::{CStr, CString, c_char, c_void},
    path::PathBuf,
    ptr,
    time::Duration,
};

use agentterm_client::{local, start};
use agentterm_model::{Action, App, Button, Cell, Change, Here, Key, Modifiers, Place, Screen, Side};
use agentterm_protocol::{Channel, DeviceKind};

const CHANNEL: Channel = if cfg!(feature = "release-channel") {
    Channel::Release
} else {
    Channel::Dev
};

/// In the header's order.
const KEYS: [Key; 26] = [
    Key::Escape,
    Key::Tab,
    Key::Enter,
    Key::Backspace,
    Key::Delete,
    Key::Up,
    Key::Down,
    Key::Left,
    Key::Right,
    Key::Home,
    Key::End,
    Key::PageUp,
    Key::PageDown,
    Key::Insert,
    Key::F1,
    Key::F2,
    Key::F3,
    Key::F4,
    Key::F5,
    Key::F6,
    Key::F7,
    Key::F8,
    Key::F9,
    Key::F10,
    Key::F11,
    Key::F12,
];

type Changed = extern "C" fn(*mut c_void, i32);

/// What the app gave to be told with.
struct Context(*mut c_void);

// SAFETY: the header asks for one that any thread may use.
unsafe impl Send for Context {}
// SAFETY: as above.
unsafe impl Sync for Context {}

impl Context {
    fn tell(&self, changed: Changed, change: Change) {
        changed(self.0, if change == Change::State { 0 } else { 1 });
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct AtPlace {
    x: f64,
    y: f64,
    cell_width: f64,
    cell_height: f64,
}

impl From<AtPlace> for Place {
    fn from(place: AtPlace) -> Self {
        Self {
            x: place.x,
            y: place.y,
            cell_width: place.cell_width,
            cell_height: place.cell_height,
        }
    }
}

#[repr(C)]
pub struct AtScreenInfo {
    cells: *const Cell,
    count: usize,
    cols: u16,
    has_cursor: bool,
    cursor_x: u16,
    cursor_y: u16,
    cursor_style: u8,
    lines: u64,
    lines_above: u64,
    lines_in_view: u64,
}

/// # Safety
/// Null, or a text that ends with a zero and lives for as long as what is returned is used.
unsafe fn read<'a>(text: *const c_char) -> Option<&'a str> {
    if text.is_null() {
        return None;
    }
    // SAFETY: as the caller promises.
    unsafe { CStr::from_ptr(text) }.to_str().ok()
}

/// Null for nothing. It is given back to `at_text_free`.
fn given(text: Option<String>) -> *mut c_char {
    // A zero would end it early, and is in no text that is shown.
    let made = text.and_then(|text| CString::new(text.replace('\0', "")).ok());
    made.map_or(ptr::null_mut(), CString::into_raw)
}

fn modifiers(bits: i32) -> Modifiers {
    Modifiers {
        shift: bits & 1 != 0,
        control: bits & 2 != 0,
        alt: bits & 4 != 0,
    }
}

/// # Safety
/// The texts are as for [`read`]. `context` is good on any thread until the program ends.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_start(
    folder: *const c_char,
    device: *const c_char,
    kind: i32,
    has_host: bool,
    context: *mut c_void,
    changed: Changed,
) -> *const App {
    // SAFETY: as the caller promises.
    let (folder, device) = unsafe { (read(folder), read(device)) };
    let (Some(folder), Some(device)) = (folder, device) else {
        return ptr::null();
    };
    let kind = match kind {
        0 => DeviceKind::Mac,
        1 => DeviceKind::Iphone,
        _ => DeviceKind::Ipad,
    };
    let here = has_host.then(|| Box::new(|| start::reach(CHANNEL)) as Here);
    let context = Context(context);
    let app = App::on_a_host(PathBuf::from(folder), device.into(), kind, here, move |change| {
        context.tell(changed, change)
    });
    // Never freed: a thread of it may tell of a change at any time.
    Box::into_raw(Box::new(app))
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_half(app: &App, side: i32) -> *const App {
    let side = if side == 0 { Side::First } else { Side::Second };
    // Never freed, as the app itself: there are two for each at most.
    Box::into_raw(Box::new(app.on(side)))
}

/// Where this build keeps what it has to, or null when the account has no folder for it.
#[unsafe(no_mangle)]
pub extern "C" fn at_folder() -> *mut c_char {
    let folder = local::folder(CHANNEL).ok();
    given(folder.map(|folder| folder.to_string_lossy().into_owned()))
}

/// Null when the host runs, else why it does not.
#[unsafe(no_mangle)]
pub extern "C" fn at_start_host() -> *mut c_char {
    given(start::reach(CHANNEL).err().map(|error| error.to_string()))
}

/// Null when another one runs in its place, else why not.
#[unsafe(no_mangle)]
pub extern "C" fn at_restart_host() -> *mut c_char {
    given(start::restart(CHANNEL).err().map(|error| error.to_string()))
}

// Each function below takes the app that `at_start` gave, which lives for ever, and texts as for
// `read`: that is what "as the header says" stands for.

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_state(app: &App) -> *mut c_char {
    given(serde_json::to_string(&app.state()).ok())
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_pairing_link(app: &App) -> *mut c_char {
    given(app.state().pairing.map(|pairing| pairing.link.to_url(CHANNEL)))
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_pairing_ends(app: &App) -> f64 {
    app.state().pairing.map_or(0.0, |pairing| pairing.expires_at)
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_act(app: &App, name: *const c_char, value: *const c_char) -> bool {
    // SAFETY: as the caller promises.
    let (name, value) = unsafe { (read(name), read(value)) };
    name.is_some_and(|name| app.act_by_name(name, value))
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_create(
    app: &App,
    command: *const c_char,
    title: *const c_char,
    folder: *const c_char,
) {
    // SAFETY: as the caller promises.
    unsafe { app.create(read(command), read(title), read(folder)) }
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_open(app: &App, session: u32) {
    app.open(session);
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_end(app: &App, session: u32) {
    app.end(session);
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_resize(app: &App, cols: u32, rows: u32) {
    app.resize(cols.into(), rows.into());
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_type(app: &App, text: *const c_char, held: i32) {
    // SAFETY: as the caller promises.
    if let Some(text) = unsafe { read(text) } {
        app.text(text, modifiers(held));
    }
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_key(app: &App, key: i32, held: i32) {
    if let Some(key) = usize::try_from(key).ok().and_then(|key| KEYS.get(key)) {
        app.key(*key, modifiers(held));
    }
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_mouse(app: &App, action: i32, button: i32, place: AtPlace, held: i32, at: u64) {
    let action = match action {
        0 => Action::Press,
        1 => Action::Release,
        _ => Action::Move,
    };
    let button = match button {
        1 => Some(Button::Left),
        2 => Some(Button::Right),
        3 => Some(Button::Middle),
        _ => None,
    };
    app.mouse(
        action,
        button,
        place.into(),
        modifiers(held),
        Duration::from_millis(at),
    );
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_wheel(app: &App, lines: i32, place: AtPlace, held: i32) {
    app.wheel(lines as isize, place.into(), modifiers(held));
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_wants_mouse(app: &App) -> bool {
    app.wants_mouse()
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_link_at(app: &App, place: AtPlace) -> *mut c_char {
    given(app.link_at(place.into()))
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_selected_text(app: &App) -> *mut c_char {
    given(app.selected_text())
}

#[unsafe(no_mangle)]
pub extern "C" fn at_screen_new() -> *mut Screen {
    Screen::new().map_or(ptr::null_mut(), |screen| Box::into_raw(Box::new(screen)))
}

/// # Safety
/// Null, or a screen of `at_screen_new` that is not used after this.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_screen_free(screen: *mut Screen) {
    if !screen.is_null() {
        // SAFETY: as the caller promises.
        drop(unsafe { Box::from_raw(screen) });
    }
}

/// # Safety
/// As the header says, with a screen that nothing else uses meanwhile.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_draw(app: &App, screen: &mut Screen) -> bool {
    app.draw(screen)
}

/// # Safety
/// A screen of `at_screen_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_screen_info(screen: &Screen) -> AtScreenInfo {
    let cursor = screen.cursor;
    AtScreenInfo {
        cells: screen.cells.as_ptr(),
        count: screen.cells.len(),
        cols: screen.cols,
        has_cursor: cursor.is_some(),
        cursor_x: cursor.map_or(0, |cursor| cursor.x),
        cursor_y: cursor.map_or(0, |cursor| cursor.y),
        cursor_style: cursor.map_or(0, |cursor| cursor.style),
        lines: screen.scroll.total,
        lines_above: screen.scroll.above,
        lines_in_view: screen.scroll.in_view,
    }
}

/// # Safety
/// A screen of `at_screen_new`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_screen_cluster(screen: &Screen, cell: u32) -> *mut c_char {
    // They are in the order of their cells.
    let found = screen.clusters.binary_search_by_key(&cell, |(at, _)| *at);
    given(found.ok().map(|index| screen.clusters[index].1.clone()))
}

/// # Safety
/// Null, or a text that one of these functions returned and that is not used after this.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_text_free(text: *mut c_char) {
    if !text.is_null() {
        // SAFETY: as the caller promises.
        drop(unsafe { CString::from_raw(text) });
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::sync::atomic::{AtomicU32, Ordering};

    use super::*;

    extern "C" fn count(context: *mut c_void, change: i32) {
        assert_eq!(change, 0);
        // SAFETY: the test gives a counter that is never freed.
        unsafe { &*context.cast::<AtomicU32>() }.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn taken(text: *mut c_char) -> Option<String> {
        // SAFETY: it was just returned, and is freed once.
        unsafe {
            let read = read(text).map(str::to_owned);
            at_text_free(text);
            read
        }
    }

    #[test]
    fn an_app_is_told_of_what_it_does() {
        let folder = std::env::temp_dir().join(format!("agentterm-swift-{}", std::process::id()));
        let folder = CString::new(folder.to_str().unwrap()).unwrap();
        let changes: &'static AtomicU32 = Box::leak(Box::default());
        let context = ptr::from_ref(changes).cast_mut().cast();
        // SAFETY: valid texts, and what `at_start` and `at_screen_new` gave.
        unsafe {
            let app = at_start(folder.as_ptr(), c"Mac".as_ptr(), 0, false, context, count);
            let app = app.as_ref().unwrap();
            assert!(at_act(app, c"pair".as_ptr(), c"https://example.com".as_ptr()));
            assert_eq!(changes.load(Ordering::Relaxed), 1);
            let state = taken(at_state(app)).unwrap();
            assert!(state.contains("not a pairing link"), "{state}");
            assert!(!at_act(app, c"no such".as_ptr(), ptr::null()));
            assert!(!at_act(app, c"showViews".as_ptr(), c"not JSON".as_ptr()));
            assert_eq!(taken(at_pairing_link(app)), None);
            assert_eq!(taken(at_selected_text(app)), None);
            let half = at_half(app, 1).as_ref().unwrap();
            assert_eq!(taken(at_state(half)).unwrap(), state);
            let screen = at_screen_new();
            assert!(!at_draw(app, screen.as_mut().unwrap()));
            let info = at_screen_info(screen.as_ref().unwrap());
            assert!(info.count == 0 && !info.has_cursor);
            at_screen_free(screen);
        }
    }

    /// Nothing else says so before an app is linked.
    #[test]
    fn the_header_declares_what_is_here() {
        let header = include_str!("../include/agentterm.h");
        let source = [
            include_str!("lib.rs"),
            include_str!("desk.rs"),
            include_str!("boxes.rs"),
        ]
        .concat();
        let functions = source.split("extern \"C\" fn at_").skip(1);
        let names: Vec<_> = functions.filter_map(|rest| rest.split('(').next()).collect();
        assert!(names.len() > 15);
        for name in &names {
            assert!(
                header.contains(&format!("at_{name}(")),
                "at_{name} is not declared"
            );
        }
        let declared = header.matches(" at_").count() + header.matches(" *at_").count();
        assert!(declared >= names.len());
    }
}
