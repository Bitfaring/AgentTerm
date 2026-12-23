//! The folder the window works in: chosen when it opens, and where all that is started from it
//! starts. This computer's folders are chosen in Windows' own dialog, another's in one drawn here.

use agentterm_client::local;
use agentterm_model::{App, State};
use agentterm_protocol::Listing;
use windows::{
    Win32::{
        Foundation::HWND,
        System::Com::{
            CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
            CoUninitialize,
        },
        UI::Shell::{
            FOS_FORCEFILESYSTEM, FOS_PICKFOLDERS, FileOpenDialog, IFileOpenDialog, IShellItem,
            SHCreateItemFromParsingName, SIGDN_FILESYSPATH,
        },
    },
    core::{HSTRING, Result},
};

use crate::{
    chrome::{self, Action, Item, Painter, icons},
    draw::{Align, Rect},
    settings::Settings,
    theme, words,
};

const ROW: f32 = 40.0;

/// As it is said to a host, and written the same however it was chosen.
pub fn written(folder: &str) -> String {
    let folder = folder.trim().replace('\\', "/");
    let short = folder.trim_end_matches('/');
    // `C:/` and `/` are whole as they are.
    if short.is_empty() || short.ends_with(':') {
        format!("{short}/")
    } else {
        short.into()
    }
}

pub fn is_same(one: &str, other: &str) -> bool {
    written(one).to_lowercase() == written(other).to_lowercase()
}

/// The user's own folder of this computer.
fn home(state: &State) -> Option<String> {
    let is_here = state.current.as_deref() == Some(App::HERE);
    let folder = is_here.then(local::home)?.ok()?;
    Some(written(&folder.to_string_lossy()))
}

fn recent<'a>(state: &State, settings: &'a Settings) -> &'a [String] {
    settings.recent_on(state.current.as_deref().unwrap_or_default())
}

/// What the button that says the folder opens.
pub fn items(state: &State, settings: &Settings, now: Option<&str>) -> Vec<Item> {
    let item = |icon, label: String, action| Item {
        icon,
        color: theme::DIM,
        label,
        keys: "",
        action,
        is_apart: false,
    };
    let is_now = |folder: &str| now.is_some_and(|now| is_same(now, folder));
    let known = recent(state, settings).iter().map(|folder| {
        let icon = if is_now(folder) {
            icons::DONE
        } else {
            icons::FOLDER
        };
        item(icon, folder.clone(), Action::OpenFolder(folder.clone()))
    });
    let mut items: Vec<_> = known.collect();
    items.push(Item {
        is_apart: !items.is_empty(),
        keys: words::OPEN_FOLDER_KEYS,
        ..item(
            icons::named("open"),
            words::OPEN_FOLDER.into(),
            Action::ChooseFolder,
        )
    });
    items
}

/// What the window opens with: nothing runs until a folder is chosen.
pub fn page(p: &mut Painter, state: &State, settings: &Settings, area: Rect) {
    let recent = recent(state, settings);
    let home = home(state).filter(|home| !recent.iter().any(|folder| is_same(folder, home)));
    let count = recent.len() + usize::from(home.is_some());
    let (row, gap) = (p.px(ROW), p.px(4.0));
    let head = p.px(36.0 + 24.0 + 20.0 + 42.0 + 18.0 + 26.0);
    let room = (area.h - head - p.px(16.0)).max(0.0);
    let shown = count.min((room / (row + gap)) as usize);
    let height = head + shown as f32 * (row + gap);
    let mut y = (area.y + ((area.h - height) / 2.0).max(p.px(8.0))).round();
    let width = p.px(440.0).min(area.w - p.px(24.0));
    let x = (area.x + (area.w - width) / 2.0).round();
    let title = p.style(22.0).strong().aligned(Align::Middle);
    let line = Rect::new(area.x, y, area.w, p.px(34.0));
    p.to.text(words::APP, line, title, theme::TEXT);
    y += p.px(36.0);
    let style = p.style(13.0).aligned(Align::Middle);
    let line = Rect::new(area.x, y, area.w, p.px(24.0));
    p.to.text(words::FOLDER_WHY, line, style, theme::DIM);
    y += p.px(24.0 + 20.0);
    let open = Rect::new(x, y, width, p.px(42.0));
    p.push_button(words::OPEN_FOLDER, open, true, Action::ChooseFolder);
    y = open.bottom() + p.px(18.0);
    if shown == 0 {
        return;
    }
    let heading = Rect::new(x + p.px(10.0), y, width, p.px(22.0));
    p.to.text(words::RECENT, heading, p.style(11.5).strong(), theme::FAINT);
    y += p.px(26.0);
    let known = recent.iter().map(|folder| (icons::FOLDER, folder.clone(), true));
    let own = home.into_iter().map(|folder| (icons::HOME, folder, false));
    for (icon, folder, can_go) in known.chain(own).take(shown) {
        let rect = Rect::new(x, y, width, row);
        y += row + gap;
        let is_under = p.is_under(rect);
        p.to.round(rect, p.px(6.0), theme::PANEL);
        if is_under {
            p.to.round(rect, p.px(6.0), theme::HOVER);
        }
        p.hit(rect, Action::OpenFolder(folder.clone()));
        let mark = Rect::new(rect.x + p.px(8.0), rect.y, p.px(28.0), rect.h);
        p.icon(icon, mark, 15.0, theme::BLUE);
        let mut end = rect.right() - p.px(12.0);
        if can_go && is_under {
            let size = p.px(26.0);
            let place = Rect::new(end - size + p.px(4.0), rect.y + (rect.h - size) / 2.0, size, size);
            p.icon_button(icons::CLOSE, place, 10.0, Action::ForgetFolder(folder.clone()));
            p.explain(place, words::FORGET_FOLDER);
            end = place.x;
        }
        let name = if icon == icons::HOME {
            words::HOME
        } else {
            chrome::folder_name(&folder)
        };
        let label = Rect::new(
            mark.right() + p.px(4.0),
            rect.y,
            end - mark.right() - p.px(8.0),
            rect.h,
        );
        let strong = p.style(13.0).strong();
        p.to.text(name, label, strong, theme::TEXT);
        let used = p.to.measure(name, strong, f32::MAX).0 + p.px(12.0);
        if label.w - used > p.px(40.0) {
            let place = Rect::new(label.x + used, label.y, label.w - used, label.h);
            let small = p.style(12.0);
            let path = chrome::shortened(p, &folder, place.w);
            p.to.text(&path, place, small.aligned(Align::End), theme::FAINT);
        }
    }
}

/// Another computer's folders, one level at a time. Returns how much taller they are than the
/// room for them.
pub fn browse(p: &mut Painter, window: Rect, listing: Option<&Listing>, name: &str, scrolled: f32) -> f32 {
    let height = p.px(480.0).min(window.h - p.px(16.0));
    let area = chrome::dialog(p, window, p.px(460.0), height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(&words::folder_on(name), line, p.style(16.0).strong(), theme::TEXT);
    let path = Rect::new(area.x, line.bottom(), area.w, p.px(24.0));
    let foot = area.bottom() - p.px(32.0);
    let top = path.bottom() + p.px(8.0);
    let list = Rect::new(
        area.x - p.px(8.0),
        top,
        area.w + p.px(16.0),
        foot - p.px(12.0) - top,
    );
    let mut over = 0.0;
    if let Some(listing) = listing {
        let said = if listing.path.is_empty() {
            words::DRIVES
        } else {
            &listing.path
        };
        let said = chrome::shortened(p, said, path.w);
        p.to.text(&said, path, p.style(12.0), theme::DIM);
        let first_hit = p.hits.len();
        p.to.clip(list);
        let mut y = list.y - scrolled;
        let row = p.px(30.0);
        let up = listing
            .parent
            .iter()
            .map(|parent| (icons::UP, words::ENCLOSING.to_owned(), parent.clone()));
        let folders = listing.folders.iter();
        let down = folders.map(|folder| (icons::FOLDER, folder.clone(), listing.path_of(folder)));
        for (icon, label, to) in up.chain(down) {
            let rect = Rect::new(list.x, y, list.w, row);
            y += row;
            if rect.bottom() < list.y || rect.y > list.bottom() {
                continue;
            }
            if p.is_under(rect) && list.contains(p.pointer.unwrap_or_default()) {
                p.to.round(rect, p.px(5.0), theme::HOVER);
            }
            let mark = Rect::new(rect.x + p.px(4.0), rect.y, p.px(28.0), rect.h);
            p.icon(icon, mark, 14.0, theme::DIM);
            let place = Rect::new(
                mark.right() + p.px(4.0),
                rect.y,
                rect.right() - mark.right() - p.px(8.0),
                rect.h,
            );
            p.to.text(&label, place, p.style(13.0), theme::TEXT);
            p.hit(rect, Action::LookInto(to));
        }
        if listing.folders.is_empty() {
            let place = Rect::new(area.x, y + p.px(4.0), area.w, row);
            p.to.text(words::NO_FOLDERS, place, p.style(13.0), theme::FAINT);
        }
        p.to.unclip();
        p.keep_hits_within(first_hit, list);
        over = (y + scrolled - list.bottom()).max(0.0);
    } else {
        p.to.text(words::LOADING_FOLDERS, path, p.style(12.0), theme::DIM);
    }
    let there = listing
        .map(|listing| listing.path.as_str())
        .filter(|path| !path.is_empty());
    let next = match there {
        Some(path) => {
            let open = Action::OpenFolder(path.into());
            p.button(words::OPEN_THIS, area.right(), foot, true, open)
        }
        None => p.idle_button(words::OPEN_THIS, area.right(), foot),
    };
    p.button(words::CANCEL, next, foot, false, Action::ClosePopup);
    over
}

/// Windows' own dialog, which blocks until the user is done with it. `None` when they are not
/// to open one after all.
pub fn choose(window: HWND, first: Option<&str>) -> Result<Option<String>> {
    // SAFETY: each call as its documentation has it; the text is freed once it was read.
    unsafe {
        // Fine too when this thread has it already.
        let is_ready = CoInitializeEx(None, COINIT_APARTMENTTHREADED).is_ok();
        let choose = || -> Result<Option<String>> {
            let dialog: IFileOpenDialog = CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
            dialog.SetOptions(dialog.GetOptions()? | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM)?;
            dialog.SetTitle(&HSTRING::from(words::OPEN_FOLDER.trim_end_matches('…')))?;
            if let Some(first) = first {
                let first = HSTRING::from(first.replace('/', "\\"));
                // Where it opens does not matter when that is gone.
                if let Ok(item) = SHCreateItemFromParsingName::<_, _, IShellItem>(&first, None) {
                    _ = dialog.SetFolder(&item);
                }
            }
            if dialog.Show(Some(window)).is_err() {
                return Ok(None);
            }
            let name = dialog.GetResult()?.GetDisplayName(SIGDN_FILESYSPATH)?;
            let folder = name.to_string();
            CoTaskMemFree(Some(name.0.cast()));
            Ok(folder.ok())
        };
        let chosen = choose();
        if is_ready {
            CoUninitialize();
        }
        chosen
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_is_written_one_way() {
        for (chosen, meant) in [
            ("C:\\Users\\me\\", "C:/Users/me"),
            ("C:\\", "C:/"),
            ("C:", "C:/"),
            ("/", "/"),
            ("/home/me/", "/home/me"),
        ] {
            assert_eq!(written(chosen), meant);
        }
        assert!(is_same("c:\\users\\ME", "C:/Users/me/") && !is_same("C:/a", "C:/ab"));
    }
}
