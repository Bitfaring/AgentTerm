//! What is copied, pasted and dropped.

use windows::Win32::UI::Shell::{DragFinish, DragQueryFileW, HDROP};

use super::Window;
use crate::clipboard;

impl Window {
    /// False when nothing is selected.
    pub(super) fn copy(&mut self) -> bool {
        let Some(text) = self.app.selected_text().filter(|text| !text.is_empty()) else {
            return false;
        };
        // Another program may have the clipboard open: the selection stays, to try again.
        if clipboard::write(self.handle, &text).is_ok() {
            self.app.clear_selection();
        }
        true
    }

    pub(super) fn paste(&mut self) {
        if let Some(text) = clipboard::read(self.handle) {
            self.touch();
            self.app.paste(&text);
        }
    }

    pub(super) fn copy_or_paste(&mut self) {
        if !self.copy() {
            self.paste();
        }
    }

    /// The paths of files, in quotes where they need them.
    pub(super) fn dropped(&mut self, files: HDROP) {
        // SAFETY: what the message gives, let go once.
        let paths = unsafe {
            let count = DragQueryFileW(files, u32::MAX, None);
            let read = |index| {
                let mut path = vec![0; DragQueryFileW(files, index, None) as usize + 1];
                let length = DragQueryFileW(files, index, Some(&mut path)) as usize;
                String::from_utf16_lossy(&path[..length])
            };
            let paths: Vec<String> = (0..count).map(read).collect();
            DragFinish(files);
            paths
        };
        if !self.desk.is_on_this_computer() {
            // They are of no use on another computer.
            return;
        }
        if let [file] = &paths[..]
            && file.to_ascii_lowercase().ends_with(".wasm")
        {
            return self.app.look_at_plugin(Some(file), None);
        }
        let quoted = |path: &String| {
            if path.contains(|c: char| c.is_whitespace() || "&'()".contains(c)) {
                format!("\"{path}\"")
            } else {
                path.clone()
            }
        };
        let text = paths.iter().map(quoted).collect::<Vec<_>>().join(" ");
        if self.popup.is_none() && self.desk.center().is_none() {
            self.app.paste(&text);
        }
    }
}
