//! The mouse.

use agentterm_model::{Action as Press, Button, Place};
use agentterm_protocol::ui::Area;
use windows::Win32::{
    Foundation::{LPARAM, LRESULT, POINT, WPARAM},
    Graphics::Gdi::ScreenToClient,
    UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

use super::{After, SCROLL, Window, point};
use crate::{
    chrome::{Action, Hit, Pointer, Popup},
    keys,
};

/// While the pointer is held over the terminal's edge, in milliseconds.
const SCROLL_EVERY: u32 = 40;
/// At the top, by which the window is resized.
const EDGE: f32 = 6.0;
const WHEEL_STEP: f32 = 120.0;

/// What the held left button does.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) enum Drag {
    Terminal,
    /// Where on the thumb it is held.
    Scrollbar(f32),
    List,
    Right,
    Bottom,
}

impl Window {
    pub(super) fn to_client(&self, (x, y): (i32, i32)) -> (f32, f32) {
        let mut point = POINT { x, y };
        // SAFETY: a valid place for the result.
        unsafe { _ = ScreenToClient(self.handle, &mut point) };
        (point.x as f32, point.y as f32)
    }

    pub(super) fn hit_at(&self, at: (f32, f32)) -> Option<&Hit> {
        self.hits.iter().rev().find(|hit| hit.rect.contains(at))
    }

    /// What of a window is where the pointer is, for Windows to move and resize it by.
    pub(super) fn part_at(&self, l: LPARAM) -> Option<LRESULT> {
        // SAFETY: the same question to Windows, which knows its own borders.
        let part = unsafe { DefWindowProcW(self.handle, WM_NCHITTEST, WPARAM(0), l) };
        if part.0 as u32 != HTCLIENT || self.desk.is_bare {
            return Some(part);
        }
        let at = self.to_client(point(l));
        // SAFETY: a plain call.
        let is_maximized = unsafe { IsZoomed(self.handle).as_bool() };
        if !is_maximized && at.1 < self.px(EDGE) {
            return Some(LRESULT(HTTOP as isize));
        }
        let found = match self.hit_at(at).map(|hit| &hit.action) {
            Some(Action::Minimize) => HTMINBUTTON,
            Some(Action::Maximize) => HTMAXBUTTON,
            Some(Action::CloseWindow) => HTCLOSE,
            None | Some(Action::Nothing | Action::ClosePopup)
                if at.1 < self.layout.title.h && !matches!(self.popup, Some(Popup::Menu { .. })) =>
            {
                HTCAPTION
            }
            _ => HTCLIENT,
        };
        Some(LRESULT(found as isize))
    }

    pub(super) fn pointer_shape(&self) -> Pointer {
        match self.drag {
            Some(Drag::List | Drag::Right) => return Pointer::Resize,
            Some(Drag::Bottom) => return Pointer::ResizeHeight,
            _ => {}
        }
        let found = self.pointer.and_then(|at| self.hit_at(at));
        match found.map(|hit| &hit.action) {
            Some(Action::Terminal) if self.link.is_some() => Pointer::Hand,
            Some(Action::Terminal) => Pointer::Text,
            Some(Action::ListEdge | Action::RightEdge) => Pointer::Resize,
            Some(Action::BottomEdge) => Pointer::ResizeHeight,
            _ => Pointer::Arrow,
        }
    }

    fn place(&self, at: (f32, f32)) -> Option<Place> {
        let (grid, origin) = (self.grid.as_ref()?, self.origin());
        Some(Place {
            x: f64::from(at.0 - origin.0),
            y: f64::from(at.1 - origin.1),
            cell_width: f64::from(grid.cell_width),
            cell_height: f64::from(grid.cell_height),
        })
    }

    pub(super) fn mouse(&self, action: Press, button: Option<Button>, at: (f32, f32)) {
        if let Some(place) = self.place(at) {
            self.app
                .mouse(action, button, place, keys::modifiers(), self.started.elapsed());
        }
    }

    pub(super) fn moved(&mut self, at: (f32, f32), is_outside: bool) {
        let before = self.pointer.replace(at);
        if before.is_none() || is_outside {
            let mut wanted = TRACKMOUSEEVENT {
                cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                dwFlags: if is_outside {
                    TME_LEAVE | TME_NONCLIENT
                } else {
                    TME_LEAVE
                },
                hwndTrack: self.handle,
                dwHoverTime: 0,
            };
            // SAFETY: as Windows wants it.
            _ = unsafe { TrackMouseEvent(&mut wanted) };
        }
        match self.drag {
            Some(Drag::Terminal) => return self.mouse(Press::Move, None, at),
            Some(Drag::Scrollbar(held)) => return self.scroll_to(at.1, held),
            Some(Drag::List) => {
                let width = (at.0 - self.layout.list.x) / self.scale;
                self.desk.settings.set_list_width(width);
                self.arrange();
                return self.redraw();
            }
            Some(Drag::Right) => {
                let width = (self.size.0 - at.0) / self.scale;
                self.desk.settings.set_right_width(width);
                self.arrange();
                return self.redraw();
            }
            Some(Drag::Bottom) => {
                let height = (self.layout.status.y - at.1) / self.scale;
                self.desk.settings.set_bottom_height(height);
                self.arrange();
                return self.redraw();
            }
            None => {}
        }
        let link = self.link_under(at);
        if link != self.link {
            self.link = link;
            self.redraw();
        }
        let found = self.hit_at(at).cloned();
        if found.as_ref().map(|hit| &hit.action) == Some(&Action::Terminal) {
            self.mouse(Press::Move, None, at);
        }
        let old = before.and_then(|before| self.hit_at(before)).cloned();
        if old != found {
            self.redraw();
        }
    }

    pub(super) fn press(&mut self, at: (f32, f32), button: Button) {
        self.pointer = Some(at);
        if !self.has_focus {
            self.after.push(After::Focus);
        }
        let Some(hit) = self.hit_at(at).cloned() else {
            return;
        };
        if button == Button::Right
            && let Action::ShowView(view) | Action::HideView(view) = hit.action
        {
            return self.act(Action::ShowViewMenu(view));
        }
        if button == Button::Middle
            && let Action::Open(session) = hit.action
        {
            return self.act(Action::AskEnd(session));
        }
        match hit.action {
            Action::Terminal => {
                self.touch();
                if button == Button::Left
                    && let Some(link) = self.link_under(at)
                {
                    return self.browse(&link);
                }
                if button != Button::Left && !self.wants_mouse() {
                    return if button == Button::Right {
                        self.copy_or_paste();
                    };
                }
                self.mouse(Press::Press, Some(button), at);
                if button == Button::Left {
                    self.hold(Drag::Terminal);
                    // SAFETY: a timer of this window.
                    unsafe { SetTimer(Some(self.handle), SCROLL, SCROLL_EVERY, None) };
                }
            }
            _ if button != Button::Left => {}
            Action::Scrollbar => {
                if let Some((_, thumb)) = self.scrollbar() {
                    let held = if thumb.contains(at) {
                        at.1 - thumb.y
                    } else {
                        thumb.h / 2.0
                    };
                    self.hold(Drag::Scrollbar(held));
                    self.scroll_to(at.1, held);
                }
            }
            Action::ListEdge => self.hold(Drag::List),
            Action::RightEdge => self.hold(Drag::Right),
            Action::BottomEdge => self.hold(Drag::Bottom),
            // A tab is there on the press, as everywhere; a button does its work on the release.
            Action::Open(_) | Action::ClosePopup if hit.rect.contains(at) => self.act(hit.action),
            action => self.pressed = Some(action),
        }
    }

    fn hold(&mut self, drag: Drag) {
        self.drag = Some(drag);
        // SAFETY: a plain call.
        unsafe { SetCapture(self.handle) };
    }

    pub(super) fn release(&mut self, at: (f32, f32), button: Button) {
        if button != Button::Left {
            if self.wants_mouse() {
                self.mouse(Press::Release, Some(button), at);
            }
            return;
        }
        if let Some(drag) = self.drag.take() {
            if drag == Drag::Terminal {
                self.mouse(Press::Release, Some(button), at);
            }
            // SAFETY: a plain call.
            _ = unsafe { ReleaseCapture() };
            return self.redraw();
        }
        let pressed = self.pressed.take();
        let found = self.hit_at(at).map(|hit| hit.action.clone());
        if let Some(action) = pressed.filter(|action| found.as_ref() == Some(action)) {
            self.act(action);
        }
    }

    /// The one in the terminal under the pointer, while Control is held.
    fn link_under(&self, at: (f32, f32)) -> Option<String> {
        if !keys::modifiers().control || self.hit_at(at)?.action != Action::Terminal {
            return None;
        }
        self.app.link_at(self.place(at)?)
    }

    fn wants_mouse(&self) -> bool {
        self.app.wants_mouse() && !keys::modifiers().shift
    }

    pub(super) fn turned(&mut self, at: (f32, f32), turned: f32) {
        let modifiers = keys::modifiers();
        if modifiers.control {
            let step = if turned > 0.0 { 1.0 } else { -1.0 };
            return self.change_font(self.desk.settings.font_size + step);
        }
        let mut lines = 3u32;
        // SAFETY: a valid place for the result, which stays 3 when it fails.
        unsafe {
            let place = (&raw mut lines).cast();
            _ = SystemParametersInfoW(
                SPI_GETWHEELSCROLLLINES,
                0,
                Some(place),
                SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
            );
        }
        // More than anybody means is Windows' way to say a screen at a time.
        self.wheel -= turned / WHEEL_STEP * lines.min(20) as f32;
        let whole = self.wheel.trunc();
        if self.choices.is_some() {
            let step = self.wheel * self.px(12.0);
            self.wheel = 0.0;
            self.chosen_from.0 = (self.chosen_from.0 + step).clamp(0.0, self.chosen_from.1);
            return self.redraw();
        }
        if self.popup.is_none()
            && let Some(view) = self.view_at(at)
        {
            let step = self.wheel * self.px(18.0);
            self.wheel = 0.0;
            if let Some((scrolled, most)) = self.turned.get_mut(&view) {
                *scrolled = (*scrolled + step).clamp(0.0, *most);
            }
            return self.redraw();
        }
        let is_in_list = matches!(self.popup, Some(Popup::Plugins | Popup::Folders | Popup::Options));
        if is_in_list || self.popup.is_none() && self.layout.list.contains(at) {
            let step = self.wheel * self.px(12.0);
            self.wheel = 0.0;
            let (place, most) = if is_in_list {
                (&mut self.scrolled.1, self.can_scroll.1)
            } else {
                (&mut self.scrolled.0, self.can_scroll.0)
            };
            *place = (*place + step).clamp(0.0, most);
            return self.redraw();
        }
        self.wheel -= whole;
        if whole != 0.0
            && self.popup.is_none()
            && let Some(place) = self.place(at)
        {
            self.app.wheel(whole as isize, place, modifiers);
        }
    }

    /// The view that is scrolled there.
    fn view_at(&self, at: (f32, f32)) -> Option<String> {
        let layout = &self.layout;
        for (area, rect) in [
            (Area::Top, layout.top),
            (Area::Bottom, layout.bottom),
            (Area::Right, layout.right),
        ] {
            if rect.contains(at) {
                return self.desk.shown_in(area).map(|view| view.id.clone());
            }
        }
        self.desk.center.clone().filter(|_| layout.terminal.contains(at))
    }
}

pub(super) fn is_window_button(part: WPARAM) -> bool {
    matches!(part.0 as u32, HTMINBUTTON | HTMAXBUTTON | HTCLOSE)
}

pub(super) fn button_of(message: u32) -> Button {
    match message {
        WM_LBUTTONDOWN | WM_LBUTTONUP => Button::Left,
        WM_RBUTTONDOWN | WM_RBUTTONUP => Button::Right,
        _ => Button::Middle,
    }
}
