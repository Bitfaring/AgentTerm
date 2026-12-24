//! The bar at the left edge, and what it opens: the sessions, or a view.

use agentterm_desktop::{Desk, folders, rect::Rect};
use agentterm_protocol::ui::Area;

use super::{
    Action, Painter, ROW, SMALL, TEXT, icons,
    layout::TABS,
    tabs::{dot, dot_of, look_of},
};
use crate::{
    theme::{self, Color},
    views, words,
};

/// The bar at the window's left edge. The place that is shown hides its list when pressed again.
pub fn places(p: &mut Painter, desk: &Desk, area: Rect) {
    p.to.fill(area, theme::PLACES);
    p.hit(area, Action::Nothing);
    let height = p.px(40.0);
    let mut y = area.y + p.px(6.0);
    let shown = desk.shown_in(Area::Left).map(|view| view.id.as_str());
    let has_sessions = desk.settings.is_list_open && shown.is_none();
    let first = Rect::new(area.x, y, area.w, height);
    place(
        p,
        icons::SESSIONS,
        words::SESSIONS,
        first,
        has_sessions,
        Action::ShowSessions,
    );
    for view in desk.views_in(Area::Left) {
        y += height;
        let is_shown = shown == Some(view.id.as_str());
        let action = if is_shown {
            Action::HideView(view.id.clone())
        } else {
            Action::ShowView(view.id.clone())
        };
        let rect = Rect::new(area.x, y, area.w, height);
        place(p, icons::named(&view.icon), &view.title, rect, is_shown, action);
    }
    let last = Rect::new(area.x, area.bottom() - height - p.px(6.0), area.w, height);
    let gear = icons::named("settings");
    place(p, gear, words::OPTIONS_KEYS, last, false, Action::ShowOptions);
    if desk.is_here() {
        let above = Rect::new(last.x, last.y - height, last.w, height);
        place(
            p,
            icons::PLUGIN,
            words::PLUGINS,
            above,
            false,
            Action::ShowPlugins,
        );
    }
}

fn place(p: &mut Painter, icon: char, label: &str, rect: Rect, is_shown: bool, action: Action) {
    let color = match (is_shown, p.is_under(rect)) {
        (true, _) => theme::TEXT,
        (false, true) => theme::TEXT.faded(0.85),
        (false, false) => theme::DIM,
    };
    p.icon(icon, rect, 17.0, color);
    if is_shown {
        p.to.fill(Rect::new(rect.x, rect.y, p.px(2.0), rect.h), theme::BLUE);
    }
    p.explain(rect, label);
    p.hit(rect, action);
}

/// What the bar of places opened: the sessions, or a view. Returns how much taller it is than the
/// room for it.
pub fn list(p: &mut Painter, desk: &Desk, area: Rect, scrolled: f32) -> f32 {
    p.to.fill(area, theme::CHROME);
    p.hit(area, Action::Nothing);
    let view = desk.shown_in(Area::Left);
    let title = view.map_or(words::SESSIONS, |view| &view.title);
    let head = Rect::new(area.x, area.y, area.w, p.px(TABS));
    let place = Rect::new(head.x + p.px(14.0), head.y, head.w - p.px(56.0), head.h);
    let style = p.style(11.0).strong();
    p.to.text(&title.to_uppercase(), place, style, theme::DIM);
    let room = Rect::new(area.x, head.bottom(), area.w, (area.h - head.h).max(0.0));
    let mut y = room.y - scrolled;
    match view {
        Some(view) => {
            if let Some(content) = desk.state.contents.get(&view.id) {
                y = views::draw(p, &view.id, content, room, y);
            }
        }
        None => {
            if desk.is_connected() {
                let size = p.px(26.0);
                let add = Rect::new(
                    head.right() - size - p.px(8.0),
                    head.y + (head.h - size) / 2.0,
                    size,
                    size,
                );
                p.icon_button(icons::ADD, add, 12.0, Action::ShowStartMenu);
            }
            let first_hit = p.hits.len();
            p.to.clip(room);
            let shown = desk.shown();
            for session in &desk.state.sessions {
                let (icon, color) = look_of(session);
                let row = Row {
                    icon,
                    color,
                    label: &session.title,
                    detail: folders::name(&session.cwd),
                    dot: desk.notice_of(session.id).map(dot_of),
                    is_chosen: shown == Some(session.id),
                    action: Action::Open(session.id),
                    remove: Some(Action::AskEnd(session.id)),
                };
                row.draw(p, area, &mut y);
            }
            p.to.unclip();
            p.keep_hits_within(first_hit, room);
        }
    }
    let line = p.px(1.0);
    p.to.fill(Rect::new(area.right() - line, area.y, line, area.h), theme::EDGE);
    let edge = Rect::new(area.right() - p.px(4.0), area.y, p.px(6.0), area.h);
    p.hit(edge, Action::ListEdge);
    (y + scrolled + p.px(8.0) - room.bottom()).max(0.0)
}

struct Row<'a> {
    icon: char,
    color: Color,
    label: &'a str,
    detail: &'a str,
    dot: Option<Color>,
    is_chosen: bool,
    action: Action,
    /// Shown while the pointer is on the row.
    remove: Option<Action>,
}

impl Row<'_> {
    fn draw(self, p: &mut Painter, area: Rect, y: &mut f32) {
        let rect = Rect::new(area.x + p.px(8.0), *y, area.w - p.px(16.0), p.px(ROW));
        *y += rect.h;
        let is_under = p.is_under(rect);
        if self.is_chosen {
            p.to.round(rect, p.px(5.0), theme::CHOSEN);
        } else if is_under {
            p.to.round(rect, p.px(5.0), theme::HOVER);
        }
        let icon = Rect::new(rect.x + p.px(4.0), rect.y, p.px(28.0), rect.h);
        p.icon(self.icon, icon, 14.0, self.color);
        if let Some(color) = self.dot {
            dot(p, icon.right() - p.px(4.0), rect, color);
        }
        p.hit(rect, self.action);
        let mut end = rect.right() - p.px(8.0);
        if let Some(remove) = self.remove
            && is_under
        {
            let size = p.px(24.0);
            let button = Rect::new(rect.right() - size - p.px(4.0), rect.y + p.px(4.0), size, size);
            p.icon_button(icons::CLOSE, button, 10.0, remove);
            end = button.x;
        }
        let label = Rect::new(
            icon.right() + p.px(4.0),
            rect.y,
            end - icon.right() - p.px(4.0),
            rect.h,
        );
        let color = if self.is_chosen {
            theme::TEXT
        } else {
            theme::TEXT.faded(0.86)
        };
        let style = p.style(TEXT);
        p.to.text(self.label, label, style, color);
        let width = p.to.measure(self.label, style, f32::MAX).0 + p.px(8.0);
        if !self.detail.is_empty() && label.w - width > p.px(24.0) {
            let place = Rect::new(label.x + width, label.y, label.w - width, label.h);
            p.to.text(self.detail, place, p.style(SMALL), theme::FAINT);
        }
    }
}
