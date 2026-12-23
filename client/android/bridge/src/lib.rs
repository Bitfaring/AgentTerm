//! The model, for the Android app: what `Core.kt` declares.
#![cfg(target_os = "android")]

use std::{
    sync::{Mutex, OnceLock},
    time::Duration,
};

use agentterm_model::{Action, App, Button, Change, Key, Modifiers, Place, Screen, flags};
use agentterm_protocol::DeviceKind;
use jni::{
    JNIEnv, JavaVM,
    objects::{GlobalRef, JClass, JObject, JString, JValue},
    sys::{jboolean, jfloat, jint, jintArray, jlong, jstring},
};
use serde::Deserialize;
use serde_json::{Map, Value};

/// Cells follow this many numbers: columns, rows, and the cursor's column, row and style, or -1.
const HEADER: usize = 5;
const NUMBERS_PER_CELL: usize = 4;

static APP: OnceLock<App> = OnceLock::new();
static SCREEN: Mutex<Option<Screen>> = Mutex::new(None);

/// What the user answers from a notification.
#[derive(Deserialize)]
struct Answer {
    notice: String,
    action: Option<String>,
    text: Option<String>,
}

/// What the user did in a view.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Act {
    view: String,
    action: String,
    is_on: Option<bool>,
    inputs: Map<String, Value>,
}

fn app() -> Option<&'static App> {
    APP.get()
}

fn text(env: &mut JNIEnv, value: &JString) -> Option<String> {
    if value.is_null() {
        None
    } else {
        env.get_string(value).ok().map(Into::into)
    }
}

/// Null for nothing.
fn given_back(env: &JNIEnv, text: Option<String>) -> jstring {
    let made = text.and_then(|text| env.new_string(text).ok());
    made.map_or(std::ptr::null_mut(), |text| text.into_raw())
}

fn place(x: jfloat, y: jfloat, cell_width: jfloat, cell_height: jfloat) -> Place {
    Place {
        x: x.into(),
        y: y.into(),
        cell_width: cell_width.into(),
        cell_height: cell_height.into(),
    }
}

fn modifiers(bits: jint) -> Modifiers {
    Modifiers {
        shift: bits & 1 != 0,
        control: bits & 2 != 0,
        alt: bits & 4 != 0,
    }
}

/// Tells `Core.onChange`, from whichever thread it happened on.
fn tell(vm: &JavaVM, class: &GlobalRef, change: Change) {
    let Ok(mut env) = vm.attach_current_thread_permanently() else {
        return;
    };
    let class: &JClass = class.as_obj().into();
    let kind = JValue::Int(if change == Change::State { 0 } else { 1 });
    if env
        .call_static_method(class, "onChange", "(I)V", &[kind])
        .is_err()
    {
        _ = env.exception_clear();
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_start(
    mut env: JNIEnv,
    class: JClass,
    folder: JString,
    device: JString,
) {
    let (Some(folder), Some(device)) = (text(&mut env, &folder), text(&mut env, &device)) else {
        return;
    };
    let (Ok(vm), Ok(class)) = (env.get_java_vm(), env.new_global_ref(class)) else {
        return;
    };
    APP.get_or_init(|| {
        App::new(folder.into(), device, DeviceKind::Android, move |change| {
            tell(&vm, &class, change)
        })
    });
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_state(env: JNIEnv, _: JClass) -> jstring {
    let state = app()
        .and_then(|app| serde_json::to_string(&app.state()).ok())
        .unwrap_or_else(|| "{}".into());
    env.new_string(state)
        .map_or(std::ptr::null_mut(), |text| text.into_raw())
}

/// One function for what takes a name and a text, or nothing.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_act(
    mut env: JNIEnv,
    _: JClass,
    action: JString,
    value: JString,
) {
    let (Some(app), Some(action)) = (app(), text(&mut env, &action)) else {
        return;
    };
    let value = text(&mut env, &value);
    let given = value.as_deref().unwrap_or_default();
    match action.as_str() {
        "pair" => app.pair(given),
        "connect" => app.connect(given),
        "disconnect" => app.disconnect(),
        "forget" => app.forget(given),
        "dismiss" => app.dismiss_message(),
        "cancelPair" => app.cancel_pair(),
        "close" => app.close(),
        "paste" => app.paste(given),
        "takeControl" => app.take_control(),
        "listFolders" => app.list_folders(value.as_deref()),
        "lookInto" => {
            if let Some(listing) = app.state().listing {
                app.list_folders(Some(&listing.path_of(given)));
            }
        }
        "endListing" => app.end_listing(),
        "selectAll" => app.select_all(),
        "clearSelection" => app.clear_selection(),
        "setCursor" => {
            if let Ok(style) = given.parse() {
                app.set_cursor(style);
            }
        }
        "inFront" => app.set_in_front(given == "true"),
        "showViews" => {
            if let Ok(views) = serde_json::from_str::<Vec<String>>(given) {
                app.show_views(&views);
            }
        }
        "inView" => {
            if let Ok(act) = serde_json::from_str::<Act>(given) {
                app.act(&act.view, &act.action, act.is_on, act.inputs);
            }
        }
        "answer" => {
            if let Ok(answer) = serde_json::from_str::<Answer>(given) {
                app.answer(&answer.notice, answer.action.as_deref(), answer.text.as_deref());
            }
        }
        _ => debug_assert!(false, "no such action: {action}"),
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_create(
    mut env: JNIEnv,
    _: JClass,
    command: JString,
    title: JString,
    folder: JString,
) {
    let Some(app) = app() else { return };
    let (command, title) = (text(&mut env, &command), text(&mut env, &title));
    let folder = text(&mut env, &folder);
    app.create(command.as_deref(), title.as_deref(), folder.as_deref());
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_open(_: JNIEnv, _: JClass, session: jint) {
    if let Some(app) = app() {
        app.open(session as u32);
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_end(_: JNIEnv, _: JClass, session: jint) {
    if let Some(app) = app() {
        app.end(session as u32);
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_resize(_: JNIEnv, _: JClass, cols: jint, rows: jint) {
    if let Some(app) = app() {
        app.resize(cols.into(), rows.into());
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_wheel(
    _: JNIEnv,
    _: JClass,
    lines: jint,
    x: jfloat,
    y: jfloat,
    cell_width: jfloat,
    cell_height: jfloat,
) {
    if let Some(app) = app() {
        let place = place(x, y, cell_width, cell_height);
        app.wheel(lines as isize, place, Modifiers::default());
    }
}

/// Selects also where a program asks for the mouse: a finger has no Shift to hold.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_select(
    _: JNIEnv,
    _: JClass,
    action: jint,
    x: jfloat,
    y: jfloat,
    cell_width: jfloat,
    cell_height: jfloat,
    at: jlong,
) {
    let (action, button) = match action {
        0 => (Action::Press, Some(Button::Left)),
        1 => (Action::Release, Some(Button::Left)),
        _ => (Action::Move, None),
    };
    let shift = Modifiers {
        shift: true,
        ..Default::default()
    };
    if let Some(app) = app() {
        let at = Duration::from_millis(at.unsigned_abs());
        app.mouse(action, button, place(x, y, cell_width, cell_height), shift, at);
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_selected(env: JNIEnv, _: JClass) -> jstring {
    given_back(&env, app().and_then(App::selected_text))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_linkAt(
    env: JNIEnv,
    _: JClass,
    x: jfloat,
    y: jfloat,
    cell_width: jfloat,
    cell_height: jfloat,
) -> jstring {
    let place = place(x, y, cell_width, cell_height);
    given_back(&env, app().and_then(|app| app.link_at(place)))
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_type(
    mut env: JNIEnv,
    _: JClass,
    typed: JString,
    held: jint,
) {
    if let (Some(app), Some(typed)) = (app(), text(&mut env, &typed)) {
        app.text(&typed, modifiers(held));
    }
}

#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_key(_: JNIEnv, _: JClass, key: jint, held: jint) {
    const KEYS: [Key; 13] = [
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
    ];
    if let (Some(app), Some(key)) = (app(), usize::try_from(key).ok().and_then(|key| KEYS.get(key))) {
        app.key(*key, modifiers(held));
    }
}

/// The header, then for each cell its code point, foreground, background and flags. A character of
/// several code points is its number in `clusters`, below zero. Null when nothing changed.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_screen(
    env: JNIEnv,
    _: JClass,
    whole: jboolean,
) -> jintArray {
    let nothing = std::ptr::null_mut();
    let Some(app) = app() else { return nothing };
    let mut kept = SCREEN.lock().unwrap();
    if kept.is_none() {
        *kept = Screen::new().ok();
    }
    let Some(screen) = kept.as_mut() else {
        return nothing;
    };
    if !app.draw(screen) && whole == 0 {
        return nothing;
    }
    let cols = usize::from(screen.cols);
    let mut numbers = Vec::with_capacity(HEADER + screen.cells.len() * NUMBERS_PER_CELL);
    numbers.push(cols as jint);
    numbers.push(screen.cells.len().checked_div(cols).unwrap_or(0) as jint);
    let cursor = screen
        .cursor
        .map_or([-1; 3], |c| [c.x.into(), c.y.into(), c.style.into()]);
    numbers.extend(cursor);
    for cell in &screen.cells {
        let hidden = cell.flags & flags::INVISIBLE != 0;
        let codepoint = if hidden { 0 } else { cell.codepoint as jint };
        numbers.extend([
            codepoint,
            cell.foreground as jint,
            cell.background as jint,
            cell.flags as jint,
        ]);
    }
    for (number, (index, _)) in screen.clusters.iter().enumerate() {
        numbers[HEADER + *index as usize * NUMBERS_PER_CELL] = -1 - number as jint;
    }
    let Ok(array) = env.new_int_array(numbers.len() as jint) else {
        return nothing;
    };
    match env.set_int_array_region(&array, 0, &numbers) {
        Ok(()) => array.into_raw(),
        Err(_) => nothing,
    }
}

/// The characters `screen` numbered, a line each.
#[unsafe(no_mangle)]
pub extern "system" fn Java_com_manhpham_agentterm_Core_clusters(env: JNIEnv, _: JClass) -> jstring {
    let kept = SCREEN.lock().unwrap();
    let clusters = kept
        .as_ref()
        .map(|screen| screen.clusters.iter().map(|(_, text)| text.as_str()));
    let joined = clusters
        .map(|texts| texts.collect::<Vec<_>>().join("\n"))
        .unwrap_or_default();
    env.new_string(joined)
        .map_or(JObject::null().into_raw(), |text| text.into_raw())
}
