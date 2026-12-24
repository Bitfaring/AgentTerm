//! The keyboard, and input methods.

use agentterm_desktop::{Axis, Program, settings::FONT_SIZE};
use agentterm_model::Modifiers;
use agentterm_protocol::SessionId;
use windows::Win32::{
    Foundation::{POINT, RECT},
    UI::Input::{Ime::*, KeyboardAndMouse::*},
};

use super::{After, Window};
use crate::{
    chrome::{Action, Popup},
    grid::Grid,
    keys::{self, Shortcut},
};

impl Window {
    /// True when the key was used, and must not become a character too.
    pub(super) fn key(&mut self, key: VIRTUAL_KEY) -> bool {
        let modifiers = keys::modifiers();
        // An input method has it, or Windows: Alt+F4 and Alt+Space.
        if key == VK_PROCESSKEY || modifiers.alt && matches!(key, VK_F4 | VK_SPACE) {
            return false;
        }
        if self.popup.is_some() {
            match key {
                VK_ESCAPE => self.act(Action::ClosePopup),
                VK_RETURN => match self.popup.clone() {
                    Some(Popup::Ask { action, .. }) => self.act(action),
                    Some(Popup::Pair) => self.act(Action::ClosePopup),
                    _ => {}
                },
                _ => {}
            }
            return true;
        }
        if let Some(shortcut) = keys::shortcut(key, modifiers).filter(|_| !keys::is_alt_gr())
            && self.shortcut(shortcut)
        {
            return true;
        }
        // Nobody types in a terminal that is not seen.
        if self.desk.center().is_some() {
            return true;
        }
        if let Some(key) = keys::special(key) {
            self.touch();
            self.app.key(key, modifiers);
            return true;
        }
        if (modifiers.control || modifiers.alt)
            && !keys::is_alt_gr()
            && let Some(character) = keys::character(key)
        {
            self.touch();
            self.app.text(character.encode_utf8(&mut [0; 4]), modifiers);
            return true;
        }
        false
    }

    /// False when it is the program's key after all.
    fn shortcut(&mut self, shortcut: Shortcut) -> bool {
        let show = |window: &mut Self, session: Option<SessionId>| {
            if let Some(session) = session {
                window.act(Action::Open(session));
            }
        };
        match shortcut {
            Shortcut::NewTerminal => self.act(Action::Start(Program::Terminal)),
            Shortcut::OpenFolder => self.act(Action::ChooseFolder),
            Shortcut::NewWindow => self.act(Action::NewWindow),
            Shortcut::SplitRight => self.act(Action::SplitBy(Axis::SideBySide)),
            Shortcut::SplitDown => self.act(Action::SplitBy(Axis::Stacked)),
            Shortcut::OtherHalf => self.act(Action::OtherHalf),
            Shortcut::CloseTab => {
                if let Some(view) = self.desk.center().cloned() {
                    self.act(Action::HideView(view));
                } else if let Some(open) = self.desk.shown() {
                    self.act(Action::AskEnd(open));
                }
            }
            Shortcut::NextTab => show(self, self.desk.tab_after(1)),
            Shortcut::PreviousTab => show(self, self.desk.tab_after(-1)),
            Shortcut::Tab(place) => show(self, self.desk.tab_at(place)),
            Shortcut::Copy { or_types } => return self.copy() || !or_types,
            Shortcut::Paste => self.paste(),
            Shortcut::SelectAll => self.app.select_all(),
            Shortcut::Larger => self.change_font(self.desk.settings.font_size + 1.0),
            Shortcut::Smaller => self.change_font(self.desk.settings.font_size - 1.0),
            Shortcut::UsualSize => self.change_font(FONT_SIZE),
            Shortcut::List => self.act(Action::ToggleList),
            Shortcut::Options => self.act(Action::ShowOptions),
            Shortcut::FullScreen => {
                self.desk.is_bare = !self.desk.is_bare;
                self.after.push(After::FullScreen(self.desk.is_bare));
            }
            Shortcut::PageUp | Shortcut::PageDown => {
                let page = self.screen().scroll.in_view.saturating_sub(1) as isize;
                let is_up = shortcut == Shortcut::PageUp;
                self.app.scroll(if is_up { -page } else { page });
            }
        }
        true
    }

    /// Characters, from the keyboard or from a program that types for one.
    pub(super) fn typed(&mut self, unit: u16) {
        if self.popup.is_some() || self.desk.center().is_some() {
            return;
        }
        let units = match (self.half.take(), unit) {
            (_, 0xD800..=0xDBFF) => {
                self.half = Some(unit);
                return;
            }
            (Some(half), 0xDC00..=0xDFFF) => vec![half, unit],
            // Keys that write no character were taken when they went down.
            (_, 0..=0x1F | 0x7F) => return,
            _ => vec![unit],
        };
        self.touch();
        self.app
            .text(&String::from_utf16_lossy(&units), Modifiers::default());
    }

    pub(super) fn change_font(&mut self, size: f32) {
        self.desk.settings.set_font_size(size);
        if let Some(renderer) = &self.renderer
            && let Ok(grid) = Grid::new(
                renderer,
                &self.desk.settings.font,
                self.desk.settings.font_size,
                self.scale,
            )
        {
            self.grid = Some(grid);
        }
        self.arrange();
        self.redraw();
    }

    // An input method

    pub(super) fn place_composition(&mut self) {
        let (Some(grid), Some(cursor)) = (&self.grid, self.screen().cursor) else {
            return;
        };
        let cell = grid.cursor_cell(self.origin(self.desk.side()), cursor);
        let at = POINT {
            x: cell.x as i32,
            y: cell.y as i32,
        };
        // SAFETY: a context of this window, given back.
        unsafe {
            let context = ImmGetContext(self.handle);
            let composition = COMPOSITIONFORM {
                dwStyle: CFS_POINT,
                ptCurrentPos: at,
                ..Default::default()
            };
            _ = ImmSetCompositionWindow(context, &composition);
            // The list of candidates goes under the line, not over it.
            let candidates = CANDIDATEFORM {
                dwIndex: 0,
                dwStyle: CFS_EXCLUDE,
                ptCurrentPos: at,
                rcArea: RECT {
                    left: at.x,
                    top: at.y,
                    right: cell.right() as i32,
                    bottom: cell.bottom() as i32,
                },
            };
            _ = ImmSetCandidateWindow(context, &candidates);
            _ = ImmReleaseContext(self.handle, context);
        }
    }

    pub(super) fn compose(&mut self, what: u32) {
        // SAFETY: a context of this window, given back.
        let read = |part: IME_COMPOSITION_STRING| unsafe {
            let context = ImmGetContext(self.handle);
            let size = ImmGetCompositionStringW(context, part, None, 0).max(0) as usize;
            let mut text = vec![0u16; size / 2];
            let place = text.as_mut_ptr().cast();
            ImmGetCompositionStringW(context, part, Some(place), size as u32);
            _ = ImmReleaseContext(self.handle, context);
            String::from_utf16_lossy(&text)
        };
        if what & GCS_RESULTSTR.0 != 0 {
            let text = read(GCS_RESULTSTR);
            self.composing.clear();
            if self.popup.is_none() && self.desk.center().is_none() && !text.is_empty() {
                self.app.text(&text, Modifiers::default());
            }
        }
        if what & GCS_COMPSTR.0 != 0 {
            self.composing = read(GCS_COMPSTR);
        }
        self.place_composition();
        self.touch();
    }
}
