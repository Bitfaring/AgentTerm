//! What the line under the terminal says and opens.

use agentterm_desktop::{Desk, rect::Rect};

use super::{Action, Painter, SMALL, icons, shortened};
use crate::{draw::Align, theme, words};

/// `size` is that of the terminal, in columns and rows.
pub fn status_bar(p: &mut Painter, desk: &Desk, area: Rect, size: Option<(u16, usize)>) {
    p.to.fill(area, theme::CHROME);
    p.to.fill(Rect::new(area.x, area.y, area.w, p.px(1.0)), theme::EDGE);
    p.hit(area, Action::Nothing);
    let inner = area.inset(p.px(12.0), 0.0);
    let mut right = inner.right();
    for (view, is_shown) in desk.loose_views().into_iter().rev() {
        let action = if is_shown {
            Action::HideView(view.id.clone())
        } else {
            Action::ShowView(view.id.clone())
        };
        right = status_button(
            p,
            icons::named(&view.icon),
            &view.title,
            right,
            area,
            is_shown,
            action,
        );
    }
    if let Some((cols, rows)) = size {
        let text = format!("{cols} × {rows}");
        let style = p.style(SMALL).aligned(Align::End);
        let place = Rect::new(inner.x, inner.y, (right - inner.x).max(0.0), inner.h);
        p.to.text(&text, place, style, theme::FAINT);
        right -= p.px(90.0);
    }
    // Which computer it is, the tool bar says.
    let open = desk
        .state
        .on(desk.side())
        .open
        .and_then(|open| desk.session(open));
    let (color, text) = match (desk.is_connected(), open) {
        (true, Some(session)) => (theme::GREEN, session.cwd.as_str()),
        (true, None) => (theme::GREEN, words::CONNECTED),
        (false, _) => (theme::ORANGE, words::CONNECTING),
    };
    let dot = p.px(7.0);
    let place = Rect::new(inner.x, area.y + (area.h - dot) / 2.0, dot, dot);
    p.to.round(place, dot / 2.0, color);
    let left = place.right() + p.px(8.0);
    let rect = Rect::new(left, area.y, right - left, area.h);
    p.to.text(&shortened(p, text, rect.w), rect, p.style(SMALL), theme::DIM);
}

/// Returns where the one to its left ends.
fn status_button(
    p: &mut Painter,
    icon: char,
    label: &str,
    right: f32,
    area: Rect,
    is_chosen: bool,
    action: Action,
) -> f32 {
    let width = p.px(30.0);
    let rect = Rect::new(right - width, area.y + p.px(1.0), width, area.h - p.px(1.0));
    let is_under = p.is_under(rect);
    if is_chosen || is_under {
        let back = if is_chosen { theme::CHOSEN } else { theme::HOVER };
        p.to.fill(rect, back);
    }
    let color = if is_chosen || is_under {
        theme::TEXT
    } else {
        theme::DIM
    };
    p.icon(icon, rect, 13.0, color);
    p.explain(rect, label);
    p.hit(rect, action);
    rect.x - p.px(2.0)
}
