//! The sessions, and the views that were opened in the place of the terminal.

use agentterm_desktop::{Axis, Desk, rect::Rect};
use agentterm_model::Side;
use agentterm_protocol::{SessionInfo, ui::Notice};

use super::{Action, Painter, icons};
use crate::{
    theme::{self, Color},
    views, words,
};

const TAB: std::ops::RangeInclusive<f32> = 44.0..=220.0;

/// Those of one half.
pub fn tabs(p: &mut Painter, desk: &Desk, side: Side, area: Rect) {
    p.to.fill(area, theme::CHROME);
    p.hit(area, Action::Nothing);
    let line = p.px(1.0);
    p.to.fill(Rect::new(area.x, area.bottom() - line, area.w, line), theme::EDGE);
    let is_in_use = side == desk.side();
    if is_in_use && desk.split().is_some() {
        p.to.fill(Rect::new(area.x, area.y, area.w, p.px(2.0)), theme::MAIN);
    }
    let center = desk.half_on(side).center.as_ref();
    let shown = desk.state.on(side).shown().filter(|_| center.is_none());
    let sessions = desk.tabs_on(side).map(|session| {
        let (icon, color) = look_of(session);
        Tab {
            icon,
            color,
            title: &session.title,
            is_open: shown == Some(session.id),
            dot: desk.notice_of(session.id).map(dot_of),
            open: Action::Open(session.id),
            close: Action::AskEnd(session.id),
        }
    });
    let views = desk.opened_views_on(side).map(|view| Tab {
        icon: icons::named(&view.icon),
        color: theme::BLUE,
        title: &view.title,
        is_open: center == Some(&view.id),
        dot: None,
        open: Action::ShowView(view.id.clone()),
        close: Action::HideView(view.id.clone()),
    });
    let tabs: Vec<Tab> = sessions.chain(views).collect();
    let (gap, margin, size) = (p.px(4.0), p.px(8.0), p.px(26.0));
    let has_splits = desk.can_split() && desk.is_at_the_corner(side);
    let splits = if has_splits { 2.0 * size + gap } else { 0.0 };
    let room = area.w - 2.0 * margin - size - splits;
    // Each as wide as its name, until they are too many: then all alike.
    let alike = (room / tabs.len().max(1) as f32 - gap).max(p.px(*TAB.start()));
    let widths: Vec<f32> = tabs.iter().map(|tab| tab.width(p)).collect();
    let is_full = widths.iter().map(|width| width + gap).sum::<f32>() > room;
    // The one that is open is always seen; the list of sessions has them all.
    let fitting = ((room / (alike + gap)).floor() as usize).max(1);
    let open = tabs.iter().position(|tab| tab.is_open).unwrap_or(0);
    let first = if is_full {
        (open + 1).saturating_sub(fitting)
    } else {
        0
    };
    let count = if is_full { fitting } else { tabs.len() };
    let mut x = area.x + margin;
    let height = area.h - p.px(10.0);
    for (tab, width) in tabs.into_iter().zip(widths).skip(first).take(count) {
        let width = if is_full { alike.min(width) } else { width };
        tab.draw(p, Rect::new(x, area.y + p.px(5.0), width.floor(), height));
        x += width.floor() + gap;
    }
    if desk.is_connected() {
        let add = Rect::new(x, area.y + (area.h - size) / 2.0, size, size);
        p.icon_button(icons::ADD, add, 11.0, Action::ShowStartMenu);
        p.explain(add, words::START);
    }
    if has_splits {
        split_buttons(p, desk, area, size);
    }
}

/// The one of the way the window is split already makes it one again.
fn split_buttons(p: &mut Painter, desk: &Desk, area: Rect, size: f32) {
    let y = area.y + (area.h - size) / 2.0;
    let mut x = area.right() - p.px(8.0) - size;
    for (axis, icon, name, keys) in [
        (
            Axis::Stacked,
            icons::SPLIT_DOWN,
            words::SPLIT_DOWN,
            words::SPLIT_DOWN_KEYS,
        ),
        (
            Axis::SideBySide,
            icons::SPLIT_RIGHT,
            words::SPLIT_RIGHT,
            words::SPLIT_RIGHT_KEYS,
        ),
    ] {
        let is_so = desk.split().is_some_and(|split| split.axis == axis);
        let button = Rect::new(x, y, size, size);
        if is_so {
            p.to.round(button, p.px(4.0), theme::CHOSEN);
        }
        p.icon_button(icon, button, 14.0, Action::SplitBy(axis));
        p.explain(
            button,
            &format!("{} ({keys})", if is_so { words::JOIN } else { name }),
        );
        x -= size;
    }
}

struct Tab<'a> {
    icon: char,
    color: Color,
    title: &'a str,
    is_open: bool,
    /// Something in it is for the user.
    dot: Option<Color>,
    open: Action,
    close: Action,
}

impl Tab<'_> {
    fn width(&self, p: &Painter) -> f32 {
        let title = p.to.measure(self.title, p.style(12.5), f32::MAX).0;
        (title.ceil() + p.px(66.0)).clamp(p.px(96.0), p.px(*TAB.end()))
    }

    fn draw(self, p: &mut Painter, rect: Rect) {
        let is_open = self.is_open;
        let is_under = p.is_under(rect);
        if is_open {
            p.to.round(rect, p.px(6.0), theme::RAISED);
        } else if is_under {
            p.to.round(rect, p.px(6.0), theme::HOVER);
        }
        p.hit(rect, self.open);
        let mark = Rect::new(rect.x + p.px(8.0), rect.y, p.px(20.0), rect.h);
        p.icon(self.icon, mark, 13.0, self.color);
        if let Some(color) = self.dot {
            dot(p, mark.right(), rect, color);
        }
        let mut end = rect.right() - p.px(10.0);
        let is_wide = rect.w > p.px(90.0);
        if (is_open || is_under) && is_wide {
            let size = p.px(22.0);
            let y = rect.y + (rect.h - size) / 2.0;
            let button = Rect::new(rect.right() - size - p.px(6.0), y, size, size);
            p.icon_button(icons::CLOSE, button, 9.0, self.close);
            end = button.x - p.px(2.0);
        }
        let label = Rect::new(
            mark.right() + p.px(6.0),
            rect.y,
            end - mark.right() - p.px(6.0),
            rect.h,
        );
        if label.w > p.px(12.0) {
            let color = if is_open { theme::TEXT } else { theme::DIM };
            p.to.text(self.title, label, p.style(12.5), color);
        }
    }
}

pub fn dot_of(notice: &Notice) -> Color {
    if notice.is_question {
        theme::YELLOW
    } else {
        theme::GREEN
    }
}

/// Something is for the user there: beside the icon that ends at `right`.
pub fn dot(p: &Painter, right: f32, line: Rect, color: Color) {
    let size = p.px(7.0);
    let y = line.y + line.h / 2.0 - p.px(10.0);
    p.to.round(Rect::new(right - size, y, size, size), size / 2.0, color);
}

pub fn look_of(session: &SessionInfo) -> (char, Color) {
    match session.look() {
        Some(look) => (icons::named(&look.icon), views::color(look.color)),
        None => (icons::TERMINAL, theme::DIM),
    }
}
