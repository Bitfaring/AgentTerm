//! Where the user writes in a view: Windows' own fields, with all they know of keyboards, input
//! methods and the clipboard, over what is drawn.

use std::{cell::RefCell, collections::HashMap};

use serde_json::{Map, Value};
use windows::{
    Win32::{
        Foundation::{COLORREF, HWND, LPARAM, LRESULT, WPARAM},
        Graphics::Gdi::*,
        UI::{
            Controls::{EM_SETCUEBANNER, EM_SETSEL},
            Input::KeyboardAndMouse::*,
            WindowsAndMessaging::*,
        },
    },
    core::{HSTRING, w},
};

use crate::{chrome::Action, theme, views::Field};

struct Made {
    field: Field,
    handle: HWND,
}

#[derive(Default)]
struct Fields {
    made: Vec<Made>,
    /// What was written in those that are gone, for when they come back.
    written: HashMap<(String, String), (u32, String)>,
    font: Option<(i32, HFONT)>,
    back: Option<HBRUSH>,
}

thread_local! {
    static FIELDS: RefCell<Fields> = RefCell::default();
}

/// Has exactly these. The window is not borrowed meanwhile: Windows calls it for each.
pub fn arrange(parent: HWND, wanted: Vec<Field>, font_size: f32) {
    let mut fields = FIELDS.take();
    let is_wanted = |made: &Made| {
        wanted
            .iter()
            .any(|field| (&field.view, &field.id) == (&made.field.view, &made.field.id))
    };
    let (kept, gone): (Vec<_>, Vec<_>) = fields.made.into_iter().partition(is_wanted);
    fields.made = kept;
    // SAFETY: windows this has made, each destroyed once.
    unsafe {
        for made in gone {
            let key = (made.field.view, made.field.id);
            fields
                .written
                .insert(key, (made.field.revision, text_of(made.handle)));
            if GetFocus() == made.handle {
                _ = SetFocus(Some(parent));
            }
            _ = DestroyWindow(made.handle);
        }
        let font = font(&mut fields.font, font_size);
        for field in wanted {
            let index = fields
                .made
                .iter()
                .position(|made| (&made.field.view, &made.field.id) == (&field.view, &field.id));
            let Some(index) = index else {
                let key = (field.view.clone(), field.id.clone());
                let written = fields.written.remove(&key);
                let text = written.filter(|(revision, _)| *revision == field.revision);
                let text = text.map_or(field.value.clone(), |(_, text)| text);
                if let Some(handle) = make(parent, &field, &text, font) {
                    fields.made.push(Made { field, handle });
                }
                continue;
            };
            let made = &mut fields.made[index];
            if made.field.revision != field.revision {
                _ = SetWindowTextW(made.handle, &HSTRING::from(for_windows(&field.value)));
            }
            if made.field.rect != field.rect {
                place(made.handle, &field, font);
            }
            if made.field.is_shown != field.is_shown {
                show(parent, made.handle, field.is_shown);
            }
            made.field = field;
        }
    }
    FIELDS.set(fields);
}

unsafe fn font(kept: &mut Option<(i32, HFONT)>, size: f32) -> HFONT {
    let height = -(size.round() as i32);
    if let Some((known, font)) = kept
        && *known == height
    {
        return *font;
    }
    // SAFETY: plain calls; the old font is of no field once they are all placed anew.
    unsafe {
        let font = CreateFontW(
            height,
            0,
            0,
            0,
            FW_NORMAL.0 as i32,
            0,
            0,
            0,
            DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY,
            0,
            w!("Segoe UI"),
        );
        *kept = Some((height, font));
        font
    }
}

unsafe fn make(parent: HWND, field: &Field, text: &str, font: HFONT) -> Option<HWND> {
    let how = if field.is_long {
        ES_MULTILINE | ES_WANTRETURN | ES_AUTOVSCROLL
    } else {
        ES_AUTOHSCROLL
    };
    // SAFETY: a child of a window that is there.
    unsafe {
        let handle = CreateWindowExW(
            WINDOW_EX_STYLE(0),
            w!("EDIT"),
            &HSTRING::from(for_windows(text)),
            WS_CHILD | WINDOW_STYLE(how as u32),
            0,
            0,
            1,
            1,
            Some(parent),
            None,
            None,
            None,
        )
        .ok()?;
        let hint = HSTRING::from(&field.hint);
        SendMessageW(
            handle,
            EM_SETCUEBANNER,
            Some(WPARAM(1)),
            Some(LPARAM(hint.as_ptr() as isize)),
        );
        place(handle, field, font);
        show(parent, handle, field.is_shown);
        if field.is_in_dialog {
            _ = SetFocus(Some(handle));
            SendMessageW(handle, EM_SETSEL, Some(WPARAM(0)), Some(LPARAM(-1)));
        }
        Some(handle)
    }
}

unsafe fn place(handle: HWND, field: &Field, font: HFONT) {
    let rect = field.rect;
    // SAFETY: a window that is there, and a font that stays.
    unsafe {
        SendMessageW(handle, WM_SETFONT, Some(WPARAM(font.0 as usize)), Some(LPARAM(1)));
        let flags = SWP_NOZORDER | SWP_NOACTIVATE;
        let (x, y, w, h) = (rect.x as i32, rect.y as i32, rect.w as i32, rect.h as i32);
        _ = SetWindowPos(handle, None, x, y, w, h, flags);
    }
}

unsafe fn show(parent: HWND, handle: HWND, is_shown: bool) {
    // SAFETY: windows that are there.
    unsafe {
        if !is_shown && GetFocus() == handle {
            _ = SetFocus(Some(parent));
        }
        _ = ShowWindow(handle, if is_shown { SW_SHOWNOACTIVATE } else { SW_HIDE });
    }
}

fn for_windows(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\n', "\r\n")
}

fn text_of(handle: HWND) -> String {
    // SAFETY: as much room as is said.
    unsafe {
        let mut text = vec![0; GetWindowTextLengthW(handle) as usize + 1];
        let length = GetWindowTextW(handle, &mut text) as usize;
        String::from_utf16_lossy(&text[..length]).replace("\r\n", "\n")
    }
}

/// All that is written in a view, by the fields' ids.
pub fn written_in(view: &str) -> Map<String, Value> {
    FIELDS.with_borrow(|fields| {
        let its = fields.made.iter().filter(|made| made.field.view == view);
        its.map(|made| (made.field.id.clone(), text_of(made.handle).into()))
            .collect()
    })
}

/// What is written in one field, or nothing while it is not there.
pub fn text_in(view: &str, id: &str) -> String {
    FIELDS.with_borrow(|fields| {
        let mut made = fields.made.iter();
        let it = made.find(|made| (made.field.view.as_str(), made.field.id.as_str()) == (view, id));
        it.map(|made| text_of(made.handle)).unwrap_or_default()
    })
}

/// The colors of a field, when Windows is about to draw one.
pub fn paint(w: WPARAM) -> LRESULT {
    let context = HDC(w.0 as *mut _);
    FIELDS.with(|fields| {
        // Asked for while they are being arranged too: then it is made anew the next time.
        let brush = fields.try_borrow_mut().map(|mut fields| {
            *fields
                .back
                .get_or_insert_with(|| unsafe { CreateSolidBrush(native(theme::TERMINAL)) })
        });
        // SAFETY: the context is Windows' own, for this call.
        unsafe {
            SetTextColor(context, native(theme::TEXT));
            SetBkColor(context, native(theme::TERMINAL));
        }
        LRESULT(brush.map_or(0, |brush| brush.0 as isize))
    })
}

fn native(color: theme::Color) -> COLORREF {
    let [_, red, green, blue] = color.0.to_be_bytes();
    COLORREF(u32::from_le_bytes([red, green, blue, 0]))
}

/// What a key in a field does beyond what the field does with it itself.
pub enum Key {
    /// It was all there is to do.
    Used,
    Act(Action),
}

pub fn key(message: &MSG) -> Option<Key> {
    let (field, next) = FIELDS.with_borrow(|fields| {
        let index = fields.made.iter().position(|made| made.handle == message.hwnd)?;
        let made = &fields.made;
        let others = made.iter().cycle().skip(index + 1).take(made.len());
        let next = others.into_iter().find(|made| made.field.is_shown);
        Some((made[index].field.clone(), next.map(|made| made.handle)))
    })?;
    // SAFETY: plain calls about windows that are there.
    unsafe {
        let is_control = GetKeyState(VK_CONTROL.0.into()) < 0;
        match VIRTUAL_KEY(message.wParam.0 as u16) {
            VK_ESCAPE if field.is_in_dialog => return Some(Key::Act(Action::ClosePopup)),
            VK_ESCAPE => _ = SetFocus(GetParent(message.hwnd).ok()),
            VK_TAB => _ = SetFocus(next),
            VK_A if is_control => {
                SendMessageW(message.hwnd, EM_SETSEL, Some(WPARAM(0)), Some(LPARAM(-1)));
            }
            VK_RETURN if !field.is_long || is_control => return field.main.map(Key::Act),
            _ => return None,
        }
    }
    Some(Key::Used)
}
