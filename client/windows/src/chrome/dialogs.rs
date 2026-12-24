//! A dialog, and the one that asks before something is done.

use agentterm_desktop::rect::Rect;

use super::{
    Action, Painter, TEXT,
    layout::{TITLE, window_buttons},
    panel,
};
use crate::{theme, words};

/// A dialog in the middle of the window, and the window dimmed behind it.
pub fn dialog(p: &mut Painter, window: Rect, width: f32, height: f32) -> Rect {
    p.to.fill(window, theme::SHADE);
    p.hit(window, Action::ClosePopup);
    // The window can still be closed and moved.
    let [first, ..] = window_buttons(Rect::new(0.0, 0.0, window.w, p.px(TITLE)), p.scale);
    for (offset, action) in [Action::Minimize, Action::Maximize, Action::CloseWindow]
        .into_iter()
        .enumerate()
    {
        let rect = Rect::new(first.x + offset as f32 * first.w, 0.0, first.w, first.h);
        p.hit(rect, action);
    }
    let width = width.min(window.w - p.px(16.0));
    let rect = Rect::new(
        ((window.w - width) / 2.0).round(),
        ((window.h - height) / 2.0).round().max(p.px(8.0)),
        width,
        height,
    );
    panel(p, rect);
    rect.inset(p.px(24.0), p.px(20.0))
}

/// What a dialog is about, at its top. Returns the line it is in.
pub fn heading(p: &Painter, area: Rect, text: &str) -> Rect {
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(text, line, p.style(16.0).strong(), theme::TEXT);
    line
}

pub fn ask(p: &mut Painter, window: Rect, title: &str, text: &str, yes: &str, action: &Action) {
    let (width, height) = (p.px(400.0), p.px(168.0));
    let area = dialog(p, window, width, height);
    let line = heading(p, area, title);
    let under = Rect::new(area.x, line.bottom() + p.px(8.0), area.w, p.px(40.0));
    p.to.text(text, under, p.style(TEXT).wrapped(), theme::DIM);
    let y = area.bottom() - p.px(32.0);
    let next = p.button(yes, area.right(), y, true, action.clone());
    p.button(words::CANCEL, next, y, false, Action::ClosePopup);
}
