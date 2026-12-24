//! What is asked of Windows about its window, whatever is in it.

use std::cell::RefCell;

use agentterm_desktop::settings::Settings;
use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM},
        Graphics::Gdi::*,
        UI::{Controls::Dialogs::*, HiDpi::*, WindowsAndMessaging::*},
    },
    core::{PCWSTR, PWSTR},
};

use super::{CLASS, USUAL_STYLE};
use crate::words;

/// Wide and high, until the user has it otherwise.
const USUAL: (f32, f32) = (1180.0, 760.0);
/// How far a window is from the one before it.
const STEP: f32 = 32.0;

/// Puts the window where it was, when a screen is still there.
pub(super) fn place(handle: HWND, settings: &Settings) -> SHOW_WINDOW_CMD {
    // SAFETY: plain calls about a window that is there.
    unsafe {
        let mut wanted = settings.place.map(|[left, top, right, bottom]| RECT {
            left,
            top,
            right,
            bottom,
        });
        if let Some(rect) = &wanted
            && MonitorFromRect(rect, MONITOR_DEFAULTTONULL).is_invalid()
        {
            wanted = None;
        }
        let rect = wanted.unwrap_or_else(|| {
            let monitor = MonitorFromWindow(handle, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            _ = GetMonitorInfoW(monitor, &mut info);
            let (work, scale) = (info.rcWork, scale_of(handle));
            let (room_x, room_y) = (work.right - work.left, work.bottom - work.top);
            let width = ((USUAL.0 * scale) as i32).min(room_x * 9 / 10);
            let height = ((USUAL.1 * scale) as i32).min(room_y * 9 / 10);
            let (left, top) = (work.left + (room_x - width) / 2, work.top + (room_y - height) / 2);
            RECT {
                left,
                top,
                right: left + width,
                bottom: top + height,
            }
        });
        let rect = beside_others(handle, rect);
        move_to(handle, rect, SWP_FRAMECHANGED);
        if settings.is_maximized && wanted.is_some() {
            SW_SHOWMAXIMIZED
        } else {
            SW_SHOWNORMAL
        }
    }
}

/// A little lower than the app's other windows, which would be hidden under it.
fn beside_others(handle: HWND, wanted: RECT) -> RECT {
    let step = (STEP * scale_of(handle)) as i32;
    let mut others = Vec::new();
    let mut last = None;
    // SAFETY: plain calls, which fail when there is no other, and a valid place for the result.
    unsafe {
        while let Ok(other) = FindWindowExW(None, last, CLASS, None) {
            let mut placement = WINDOWPLACEMENT {
                length: size_of::<WINDOWPLACEMENT>() as u32,
                ..Default::default()
            };
            if other != handle && GetWindowPlacement(other, &mut placement).is_ok() {
                let place = placement.rcNormalPosition;
                others.push((place.left, place.top));
            }
            last = Some(other);
        }
    }
    let mut rect = wanted;
    while others.contains(&(rect.left, rect.top)) {
        rect = RECT {
            left: rect.left + step,
            top: rect.top + step,
            right: rect.right + step,
            bottom: rect.bottom + step,
        };
    }
    rect
}

pub(super) fn move_to(handle: HWND, rect: RECT, flags: SET_WINDOW_POS_FLAGS) {
    let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
    let flags = flags | SWP_NOZORDER | SWP_NOACTIVATE;
    // SAFETY: a plain call.
    _ = unsafe { SetWindowPos(handle, None, rect.left, rect.top, width, height, flags) };
}

pub(super) fn scale_of(handle: HWND) -> f32 {
    // SAFETY: a plain call; 0 for a window that is gone.
    unsafe { GetDpiForWindow(handle) }.max(96) as f32 / 96.0
}

pub(super) fn choose_plugin_file(handle: HWND) -> Option<String> {
    let mut path = vec![0u16; 4096];
    let filter: Vec<u16> = format!("{}\0*.wasm\0\0", words::PLUGIN_FILES)
        .encode_utf16()
        .collect();
    let mut dialog = OPENFILENAMEW {
        lStructSize: size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: handle,
        lpstrFilter: PCWSTR(filter.as_ptr()),
        lpstrFile: PWSTR(path.as_mut_ptr()),
        nMaxFile: path.len() as u32,
        Flags: OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_HIDEREADONLY,
        ..Default::default()
    };
    // SAFETY: the texts stay as long as the dialog does, and the path has the room it is said to.
    if !unsafe { GetOpenFileNameW(&mut dialog) }.as_bool() {
        return None;
    }
    let end = path.iter().position(|unit| *unit == 0)?;
    Some(String::from_utf16_lossy(&path[..end]))
}

pub(super) fn full_screen(handle: HWND, is_full: bool) {
    thread_local! {
        static BEFORE: RefCell<WINDOWPLACEMENT> = RefCell::default();
    }
    // SAFETY: plain calls about a window that is there, with valid places for the results.
    unsafe {
        if !is_full {
            SetWindowLongPtrW(handle, GWL_STYLE, (USUAL_STYLE | WS_VISIBLE).0 as isize);
            _ = BEFORE.with_borrow(|before| SetWindowPlacement(handle, before));
            let flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED;
            _ = SetWindowPos(handle, None, 0, 0, 0, 0, flags);
            return;
        }
        let mut before = WINDOWPLACEMENT {
            length: size_of::<WINDOWPLACEMENT>() as u32,
            ..Default::default()
        };
        _ = GetWindowPlacement(handle, &mut before);
        BEFORE.with_borrow_mut(|kept| *kept = before);
        let mut info = MONITORINFO {
            cbSize: size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        _ = GetMonitorInfoW(MonitorFromWindow(handle, MONITOR_DEFAULTTONEAREST), &mut info);
        SetWindowLongPtrW(
            handle,
            GWL_STYLE,
            (WS_POPUP | WS_CLIPCHILDREN | WS_VISIBLE).0 as isize,
        );
        move_to(handle, info.rcMonitor, SWP_FRAMECHANGED);
    }
}

/// The whole window is the program's but for the borders Windows resizes it by, which are not seen.
pub(super) unsafe fn frame(handle: HWND, w: WPARAM, l: LPARAM) -> LRESULT {
    // SAFETY: with a `w` that is not 0 this is what `l` points to.
    unsafe {
        let sizes = l.0 as *mut NCCALCSIZE_PARAMS;
        let top = (*sizes).rgrc[0].top;
        let answer = DefWindowProcW(handle, WM_NCCALCSIZE, w, l);
        if answer.0 != 0 {
            return answer;
        }
        // A maximized window hangs over the edges of the screen by its border.
        let over = if IsZoomed(handle).as_bool() {
            let dpi = GetDpiForWindow(handle);
            GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi)
        } else {
            0
        };
        (*sizes).rgrc[0].top = top + over;
    }
    LRESULT(0)
}
