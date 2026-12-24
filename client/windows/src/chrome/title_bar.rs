//! The tool bar, over the whole width.

use agentterm_desktop::{Desk, folders, rect::Rect};
use agentterm_protocol::ui::Area;

use super::{
    Action, Item, Painter, TEXT, icons,
    layout::window_buttons,
    menu::{name_of, start_items},
};
use crate::{
    theme::{self, Color},
    words,
};

/// What stays free to drag the window by.
const GRIP: f32 = 48.0;
const PILL: f32 = 30.0;

/// A button of the tool bar.
struct Pill {
    icon: char,
    color: Color,
    label: String,
    /// What it is filled with, when it is more than one more button.
    back: Option<Color>,
    /// Its label is the last to go when there is little room.
    keeps_label: bool,
    has_menu: bool,
    action: Action,
}

impl Pill {
    fn width(&self, p: &Painter, is_labelled: bool) -> f32 {
        let menu = if self.has_menu { p.px(14.0) } else { 0.0 };
        if !is_labelled {
            return p.px(34.0) + menu;
        }
        let style = p.style(TEXT).strong();
        let label = p.to.measure(&self.label, style, f32::MAX).0;
        p.px(44.0) + label.min(p.px(180.0)).ceil() + menu
    }

    fn draw(self, p: &mut Painter, rect: Rect, is_labelled: bool) {
        let radius = p.px(6.0);
        let text = if self.back.is_some() {
            theme::WHITE
        } else {
            theme::TEXT
        };
        p.to.round(rect, radius, self.back.unwrap_or(theme::RAISED));
        if self.back.is_none() {
            p.to.outline(rect, radius, p.px(1.0), theme::EDGE);
        }
        if p.is_under(rect) {
            p.to.round(rect, radius, theme::HOVER);
        }
        let menu = if self.has_menu { p.px(14.0) } else { 0.0 };
        let mark = Rect::new(rect.x + p.px(8.0), rect.y, p.px(18.0), rect.h);
        p.icon(self.icon, mark, 14.0, self.color);
        if is_labelled {
            let x = mark.right() + p.px(6.0);
            let place = Rect::new(x, rect.y, rect.right() - menu - p.px(10.0) - x, rect.h);
            p.to.text(&self.label, place, p.style(TEXT).strong(), text);
        } else {
            p.explain(rect, &self.label);
        }
        if self.has_menu {
            let place = Rect::new(rect.right() - menu - p.px(6.0), rect.y, menu, rect.h);
            p.icon(icons::DOWN, place, 8.0, text);
        }
        p.hit(rect, self.action);
    }
}

/// Which computer all of the window is about, what can be started on it, and pairing.
fn pills(desk: &Desk) -> Vec<Vec<Pill>> {
    let (state, is_connected) = (&desk.state, desk.is_connected());
    let mut groups = Vec::new();
    if let Some(computer) = desk.computer() {
        groups.push(vec![Pill {
            icon: icons::COMPUTER,
            color: if is_connected { theme::WHITE } else { theme::ORANGE },
            label: name_of(computer).into(),
            // Another color for another computer, which is hard to miss.
            back: is_connected.then_some(if computer.is_here {
                theme::MAIN
            } else {
                theme::AWAY
            }),
            keeps_label: true,
            has_menu: true,
            action: Action::ShowComputers,
        }]);
    }
    groups.push(vec![Pill {
        icon: icons::FOLDER,
        color: theme::BLUE,
        label: desk
            .folder
            .as_deref()
            .map_or(words::OPEN_FOLDER, folders::name)
            .into(),
        back: None,
        keeps_label: true,
        has_menu: true,
        action: Action::ShowFolders,
    }]);
    if is_connected {
        let pill = |item: Item| Pill {
            icon: item.icon,
            color: item.color,
            label: item.label,
            back: None,
            keeps_label: false,
            has_menu: false,
            action: item.action,
        };
        groups.push(start_items(state).into_iter().map(pill).collect());
    }
    if desk.is_here() {
        let connected = state.devices.iter().find(|device| device.is_connected);
        groups.push(vec![Pill {
            icon: icons::PHONE,
            color: if connected.is_some() {
                theme::GREEN
            } else {
                theme::WHITE
            },
            label: connected.map_or(words::PAIR, |device| &device.name).into(),
            back: connected.is_none().then_some(theme::MAIN),
            keeps_label: true,
            has_menu: false,
            action: Action::PairDevice,
        }]);
    }
    groups
}

pub fn title_bar(p: &mut Painter, desk: &Desk, area: Rect, is_maximized: bool) {
    p.to.fill(area, theme::BAR);
    let line = p.px(1.0);
    p.to.fill(Rect::new(area.x, area.bottom() - line, area.w, line), theme::EDGE);
    let mut end = window_controls(p, area, is_maximized);
    if !desk.views_in(Area::Right).is_empty() {
        let size = p.px(32.0);
        let place = Rect::new(end - size - p.px(6.0), (area.h - size) / 2.0, size, size);
        p.icon_button(icons::PANEL, place, 15.0, Action::TogglePanel);
        p.explain(place, words::PANEL);
        end = place.x;
    }
    pills_between(p, desk, area, end);
}

/// Windows' own three, drawn here. Returns where they start.
fn window_controls(p: &mut Painter, area: Rect, is_maximized: bool) -> f32 {
    let [minimize, maximize, close] = window_buttons(area, p.scale);
    let size = if is_maximized {
        icons::RESTORE
    } else {
        icons::MAXIMIZE
    };
    for (rect, icon, action) in [
        (minimize, icons::MINIMIZE, Action::Minimize),
        (maximize, size, Action::Maximize),
        (close, icons::CLOSE_WINDOW, Action::CloseWindow),
    ] {
        // They work behind a dialog too, as every window's do.
        let is_under = p.pointer.is_some_and(|pointer| rect.contains(pointer));
        let is_close = action == Action::CloseWindow;
        if is_under {
            p.to.fill(rect, if is_close { theme::CLOSE } else { theme::HOVER });
        }
        let color = if is_under { theme::WHITE } else { theme::DIM };
        p.icon(icon, rect, 10.0, color);
        p.hit(rect, action);
    }
    minimize.x
}

/// In the middle of the bar, and left of `end` with as much of their names as there is room for.
fn pills_between(p: &mut Painter, desk: &Desk, area: Rect, end: f32) {
    let (gap, wide) = (p.px(8.0), p.px(21.0));
    let start = area.x + p.px(8.0);
    let room = end - p.px(GRIP) - start;
    let starts = usize::from(desk.computer().is_some()) + 1;
    let mut groups = pills(desk);
    let is_labelled = |pill: &Pill, step: u8| step == 0 || step < 3 && pill.keeps_label;
    let total = |p: &Painter, groups: &[Vec<Pill>], step: u8| {
        let inside = |group: &Vec<Pill>| {
            let widths = group.iter().map(|pill| pill.width(p, is_labelled(pill, step)));
            widths.sum::<f32>() + gap * group.len().saturating_sub(1) as f32
        };
        groups.iter().map(inside).sum::<f32>() + wide * groups.len().saturating_sub(1) as f32
    };
    // With less and less room: the names of what can be started go, then all of it into a menu, and
    // the other names last.
    let mut step = 0;
    while step < 3 && total(p, &groups, step) > room {
        step += 1;
        if step == 2
            && desk.is_connected()
            && let Some(group) = groups.get_mut(starts)
        {
            *group = vec![Pill {
                icon: icons::ADD,
                color: theme::TEXT,
                label: words::START.into(),
                back: None,
                keeps_label: false,
                has_menu: true,
                action: Action::ShowStartMenu,
            }];
        }
    }
    let width = total(p, &groups, step);
    let mut x = ((area.w - width) / 2.0)
        .min(start + room - width)
        .max(start)
        .round();
    let height = p.px(PILL);
    let y = ((area.h - height) / 2.0).round();
    for (index, group) in groups.into_iter().enumerate() {
        if index > 0 {
            let line = Rect::new(
                x - (wide / 2.0).round(),
                y + p.px(7.0),
                p.px(1.0),
                height - p.px(14.0),
            );
            p.to.fill(line, theme::EDGE);
        }
        for pill in group {
            let is_labelled = is_labelled(&pill, step);
            let rect = Rect::new(x, y, pill.width(p, is_labelled), height);
            x = rect.right() + gap;
            pill.draw(p, rect, is_labelled);
        }
        x += wide - gap;
    }
}
