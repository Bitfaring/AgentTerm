//! Text to and from the clipboard.

use std::ptr;

use windows::{
    Win32::{
        Foundation::{GlobalFree, HANDLE, HGLOBAL, HWND},
        System::{DataExchange::*, Memory::*, Ole::CF_UNICODETEXT},
    },
    core::Result,
};

struct Open;

impl Open {
    fn new(window: HWND) -> Result<Self> {
        // SAFETY: a plain call; `drop` closes it.
        unsafe { OpenClipboard(Some(window)) }.map(|()| Self)
    }
}

impl Drop for Open {
    fn drop(&mut self) {
        // SAFETY: it is open.
        _ = unsafe { CloseClipboard() };
    }
}

pub fn write(window: HWND, text: &str) -> Result<()> {
    let text: Vec<u16> = text.replace('\n', "\r\n").encode_utf16().chain([0]).collect();
    let _open = Open::new(window)?;
    // SAFETY: the memory is as large as the text, and belongs to Windows once it was taken.
    unsafe {
        EmptyClipboard()?;
        let memory = GlobalAlloc(GMEM_MOVEABLE, size_of_val(&text[..]))?;
        let place = GlobalLock(memory).cast::<u16>();
        if place.is_null() {
            _ = GlobalFree(Some(memory));
            return Err(windows::core::Error::from_thread());
        }
        ptr::copy_nonoverlapping(text.as_ptr(), place, text.len());
        _ = GlobalUnlock(memory);
        if let Err(error) = SetClipboardData(CF_UNICODETEXT.0.into(), Some(HANDLE(memory.0))) {
            _ = GlobalFree(Some(memory));
            return Err(error);
        }
    }
    Ok(())
}

/// `None` when there is no text on it.
pub fn read(window: HWND) -> Option<String> {
    let _open = Open::new(window).ok()?;
    // SAFETY: the memory stays while the clipboard is open, and is read within its size.
    unsafe {
        let memory = HGLOBAL(GetClipboardData(CF_UNICODETEXT.0.into()).ok()?.0);
        let place = GlobalLock(memory).cast::<u16>();
        if place.is_null() {
            return None;
        }
        let text = std::slice::from_raw_parts(place, GlobalSize(memory) / 2);
        let end = text.iter().position(|unit| *unit == 0).unwrap_or(text.len());
        let text = String::from_utf16_lossy(&text[..end]);
        _ = GlobalUnlock(memory);
        Some(text)
    }
}
