//! What is in the place of the terminal while none is open, and over it.

use agentterm_desktop::rect::Rect;
use agentterm_model::{State, Status};

use super::{
    Action, Painter, ROW, TEXT, icons,
    menu::{item_line, start_items},
    panel,
};
use crate::{draw::Align, theme, words};

/// Shown where a terminal would be when none is open.
pub fn start_page(p: &mut Painter, state: &State, area: Rect) {
    let middle = |y: f32, height: f32| Rect::new(area.x, y, area.w, height);
    let is_connected = state.status == Status::Connected;
    let items = if is_connected {
        start_items(state)
    } else {
        Vec::new()
    };
    let height = p.px(96.0) + items.len() as f32 * p.px(ROW + 12.0);
    let mut y = area.y + ((area.h - height) / 2.0).max(p.px(8.0));
    let style = p.style(22.0).strong().aligned(Align::Middle);
    p.to.text(words::APP, middle(y, p.px(34.0)), style, theme::TEXT);
    y += p.px(36.0);
    let line = p.style(TEXT).aligned(Align::Middle);
    let text = if is_connected {
        words::TAGLINE
    } else {
        words::CONNECTING
    };
    p.to.text(text, middle(y, p.px(24.0)), line, theme::DIM);
    y += p.px(48.0);
    let width = p.px(300.0).min(area.w - p.px(24.0));
    for item in items {
        let rect = Rect::new(
            (area.x + (area.w - width) / 2.0).round(),
            y.round(),
            width,
            p.px(ROW + 6.0),
        );
        y += rect.h + p.px(6.0);
        p.to.round(rect, p.px(6.0), theme::PANEL);
        p.light(rect, 6.0);
        item_line(p, &item, rect);
        p.hit(rect, item.action);
    }
}

/// Somebody else uses the terminal that is shown, at their size.
pub fn used_by(p: &mut Painter, name: &str, terminal: Rect) {
    let text = words::used_by(name);
    let style = p.style(TEXT);
    let button = p.to.measure(words::USE_HERE, style, f32::MAX).0 + p.px(28.0);
    let width = p.to.measure(&text, style, f32::MAX).0 + button + p.px(40.0);
    let height = p.px(44.0);
    let x = (terminal.x + (terminal.w - width) / 2.0).round();
    let rect = Rect::new(x, terminal.bottom() - height - p.px(14.0), width, height);
    panel(p, rect);
    let label = Rect::new(rect.x + p.px(16.0), rect.y, rect.w, rect.h);
    p.to.text(&text, label, style, theme::TEXT);
    let y = rect.y + p.px(6.0);
    p.button(
        words::USE_HERE,
        rect.right() - p.px(6.0),
        y,
        true,
        Action::TakeControl,
    );
}

/// At the corner of `area`, over what is beside it when that is narrow.
pub fn message(p: &mut Painter, text: &str, area: Rect, window: Rect) {
    let style = p.style(TEXT).wrapped();
    let width = p.px(380.0).min(window.w - p.px(24.0));
    let (_, height) = p.to.measure(text, style, width - p.px(60.0));
    let height = height + p.px(24.0);
    let rect = Rect::new(
        (area.right() - width - p.px(12.0)).max(window.x + p.px(12.0)),
        area.bottom() - height - p.px(12.0),
        width,
        height,
    );
    panel(p, rect);
    p.to.fill(
        Rect::new(rect.x, rect.y + p.px(8.0), p.px(3.0), height - p.px(16.0)),
        theme::ORANGE,
    );
    let label = Rect::new(
        rect.x + p.px(16.0),
        rect.y + p.px(12.0),
        width - p.px(60.0),
        height,
    );
    p.to.text(text, label, style, theme::TEXT);
    let size = p.px(26.0);
    let close = Rect::new(rect.right() - size - p.px(8.0), rect.y + p.px(8.0), size, size);
    p.icon_button(icons::CLOSE, close, 10.0, Action::DismissMessage);
}
