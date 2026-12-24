//! The Mac's window: `Desk` of core/desktop, which is there until the program ends.

use std::{ffi::c_char, path::PathBuf, ptr};

use agentterm_desktop::{Beginning, Desk, Next, Outcome, settings::Settings};
use agentterm_model::App;

use crate::{given, read};

/// Bits of what came with a new state, as in the header.
const ELSEWHERE: i32 = 1 << 0;
const OFFERED: i32 = 1 << 1;

const UNKNOWN: i32 = 0;
const DONE: i32 = 1;
const CHOOSE_FOLDER: i32 = 2;
const OPEN_WINDOW: i32 = 3;

// Each takes the desk that `at_desk_new` gave, on the main thread only: that is what "as the header
// says" stands for here.

/// # Safety
/// A text as for [`read`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_new(file: *const c_char) -> *mut Desk {
    // SAFETY: as the caller promises.
    let file = unsafe { read(file) };
    file.map_or(ptr::null_mut(), |file| {
        let settings = Settings::load(PathBuf::from(file));
        Box::into_raw(Box::new(Desk::new(settings)))
    })
}

/// # Safety
/// As the header says, with texts as for [`read`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_begin(desk: &mut Desk, computer: *const c_char, folder: *const c_char) {
    // SAFETY: as the caller promises.
    if let (Some(computer), Some(folder)) = unsafe { (read(computer), read(folder)) } {
        desk.begin_in(Beginning {
            computer: computer.into(),
            folder: folder.into(),
        });
    }
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_follow(desk: &mut Desk, app: &App) -> i32 {
    let news = desk.follow(app.state());
    desk.tell(app);
    go_on(news.next, app);
    let elsewhere = if news.is_elsewhere { ELSEWHERE } else { 0 };
    let offered = if news.is_offered { OFFERED } else { 0 };
    elsewhere | offered
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_state(desk: &Desk) -> *mut c_char {
    given(serde_json::to_string(&*desk.state).ok())
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_shown(desk: &Desk) -> *mut c_char {
    given(serde_json::to_string(&desk.to_show()).ok())
}

/// # Safety
/// As the header says, with texts as for [`read`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_act(
    desk: &mut Desk,
    app: Option<&App>,
    name: *const c_char,
    value: *const c_char,
) -> i32 {
    // SAFETY: as the caller promises.
    let (name, value) = unsafe { (read(name), read(value)) };
    let outcome = desk.act_by_name(name.unwrap_or_default(), value);
    if let Some(app) = app {
        desk.tell(app);
    }
    match (outcome, app) {
        (Outcome::Unknown, _) => UNKNOWN,
        (Outcome::Done(next), Some(app)) => go_on(next, app),
        (Outcome::Failed(why), Some(app)) => {
            app.say(&why);
            DONE
        }
        // Nothing can be started yet.
        (_, None) => DONE,
    }
}

fn go_on(next: Option<Next>, app: &App) -> i32 {
    match next.and_then(|next| next.go_on(app)) {
        Some(Next::ChooseFolder) => CHOOSE_FOLDER,
        Some(Next::OpenWindow(_)) => OPEN_WINDOW,
        _ => DONE,
    }
}

/// # Safety
/// As the header says.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn at_desk_save(desk: &mut Desk) -> *mut c_char {
    given(desk.settings.save().err().map(|error| error.to_string()))
}

#[cfg(test)]
mod tests {
    use std::ffi::CString;

    use super::*;
    use crate::tests::taken;

    #[test]
    fn a_window_remembers_what_was_done() {
        let folder = std::env::temp_dir().join(format!("agentterm-desk-{}", std::process::id()));
        let file = CString::new(folder.join("window.json").to_str().unwrap()).unwrap();
        // SAFETY: valid texts, and what `at_desk_new` gave.
        unsafe {
            let desk = at_desk_new(file.as_ptr()).as_mut().unwrap();
            let change = c"{\"fontSize\": 20}".as_ptr();
            assert_eq!(at_desk_act(desk, None, c"changeSettings".as_ptr(), change), DONE);
            assert_eq!(at_desk_act(desk, None, c"no such".as_ptr(), ptr::null()), UNKNOWN);
            assert_eq!(taken(at_desk_save(desk)), None);
            let again = at_desk_new(file.as_ptr()).as_ref().unwrap();
            let shown = taken(at_desk_shown(again)).unwrap();
            assert!(shown.contains("\"fontSize\":20.0"), "{shown}");
            assert!(taken(at_desk_state(again)).unwrap().contains("\"sessions\":[]"));
        }
        std::fs::remove_dir_all(folder).unwrap();
    }
}
