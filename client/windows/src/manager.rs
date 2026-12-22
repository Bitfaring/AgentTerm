//! The plugins of the computer: those that are there, those that can be, and what the user agrees
//! to before one is installed.

use agentterm_model::State;
use agentterm_protocol::ui::{Notice, PluginInfo};

use crate::{
    chrome::{self, Action, Painter, icons},
    draw::Rect,
    theme, words,
};

/// Returns how much taller the list is than the room for it.
pub fn plugins(p: &mut Painter, window: Rect, state: &State, scrolled: f32) -> f32 {
    let (width, height) = (p.px(560.0), p.px(600.0).min(window.h - p.px(16.0)));
    let area = chrome::dialog(p, window, width, height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(words::PLUGINS, line, p.style(16.0).strong(), theme::TEXT);
    let foot = area.bottom() - p.px(32.0);
    let top = line.bottom() + p.px(8.0);
    let list = Rect::new(
        area.x - p.px(8.0),
        top,
        area.w + p.px(16.0),
        foot - p.px(12.0) - top,
    );
    let first_hit = p.hits.len();
    p.to.clip(list);
    let mut y = list.y - scrolled;
    for plugin in &state.plugins {
        y += installed(p, plugin, list, y);
    }
    y += p.px(12.0);
    let heading = Rect::new(area.x, y, area.w, p.px(26.0));
    p.to.text(words::MARKET, heading, p.style(11.5).strong(), theme::FAINT);
    y = heading.bottom();
    let said = match &state.market {
        None => Some((words::MARKET_WAIT, theme::DIM)),
        Some(market) => {
            for plugin in &market.plugins {
                y += offered(p, plugin, list, y);
            }
            match &market.problem {
                Some(problem) => Some((problem.as_str(), theme::ORANGE)),
                None if market.plugins.is_empty() => Some((words::MARKET_EMPTY, theme::DIM)),
                None => None,
            }
        }
    };
    if let Some((text, color)) = said {
        let style = p.style(13.0).wrapped();
        let height = p.to.measure(text, style, area.w).1;
        p.to.text(
            text,
            Rect::new(area.x, y + p.px(4.0), area.w, height),
            style,
            color,
        );
        y += height + p.px(8.0);
    }
    p.to.unclip();
    p.keep_hits_within(first_hit, list);
    let next = p.button(words::DONE, area.right(), foot, true, Action::ClosePopup);
    p.button(words::INSTALL_FILE, next, foot, false, Action::ChoosePluginFile);
    (y + scrolled - list.bottom()).max(0.0)
}

/// A name with its version, and what it is for. Returns the rectangle of it all.
fn about(p: &mut Painter, plugin: &PluginInfo, list: Rect, y: f32, room: f32) -> Rect {
    let x = list.x + p.px(8.0);
    let name = Rect::new(x, y + p.px(8.0), list.w - p.px(16.0) - room, p.px(22.0));
    let strong = p.style(13.0).strong();
    let width = p.to.measure(&plugin.name, strong, f32::MAX).0;
    p.to.text(&plugin.name, name, strong, theme::TEXT);
    let version = Rect::new(
        name.x + width + p.px(8.0),
        name.y,
        (name.w - width - p.px(8.0)).max(0.0),
        name.h,
    );
    p.to.text(&plugin.version, version, p.style(12.0), theme::FAINT);
    let (text, color) = match &plugin.problem {
        Some(problem) => (problem, theme::ORANGE),
        None => (&plugin.description, theme::DIM),
    };
    let style = p.style(12.5).wrapped();
    let height = p.to.measure(text, style, name.w).1;
    p.to.text(text, Rect::new(x, name.bottom(), name.w, height), style, color);
    Rect::new(list.x, y, list.w, p.px(8.0) + name.h + height + p.px(8.0))
}

fn installed(p: &mut Painter, plugin: &PluginInfo, list: Rect, y: f32) -> f32 {
    let rect = about(p, plugin, list, y, p.px(96.0));
    let size = p.px(28.0);
    let middle = (rect.y + (rect.h - size) / 2.0).round();
    let remove = Rect::new(rect.right() - size - p.px(8.0), middle, size, size);
    let ask = Action::Ask {
        title: words::remove_plugin_question(&plugin.name),
        yes: words::REMOVE.into(),
        action: Box::new(Action::RemovePlugin(plugin.id.clone())),
    };
    p.icon_button(icons::REMOVE, remove, 13.0, ask);
    let knob = Rect::new(remove.x - p.px(44.0), middle + p.px(5.0), p.px(34.0), p.px(18.0));
    p.switch(knob, plugin.is_on);
    p.hit(
        knob.inset(-p.px(4.0), -p.px(5.0)),
        Action::SwitchPlugin(plugin.id.clone(), !plugin.is_on),
    );
    rect.h
}

fn offered(p: &mut Painter, plugin: &PluginInfo, list: Rect, y: f32) -> f32 {
    let rect = about(p, plugin, list, y, p.px(110.0));
    let title = if plugin.replaces.is_some() {
        words::UPDATE
    } else {
        words::INSTALL
    };
    let y = (rect.y + (rect.h - p.px(32.0)) / 2.0).round();
    let look = Action::LookAtPlugin(plugin.id.clone());
    p.button(title, rect.right() - p.px(8.0), y, false, look);
    rect.h
}

/// What the plugin is and may do, before it is there.
pub fn offer(p: &mut Painter, window: Rect, plugin: &PluginInfo) {
    let width = p.px(460.0).min(window.w - p.px(16.0));
    let text = p.style(13.0).wrapped();
    let room = width - p.px(48.0);
    let about = p.to.measure(&plugin.description, text, room).1;
    let lines: Vec<(&str, f32)> = plugin
        .may
        .iter()
        .map(|what| {
            (
                what.as_str(),
                p.to.measure(what, text, room - p.px(20.0)).1 + p.px(6.0),
            )
        })
        .collect();
    let may: f32 = lines.iter().map(|(_, height)| height).sum();
    let height = p.px(40.0 + 26.0 + 24.0 + 36.0 + 60.0) + about + may;
    let area = chrome::dialog(p, window, width, height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    let title = words::install_question(&plugin.name);
    p.to.text(&title, line, p.style(16.0).strong(), theme::TEXT);
    let version = Rect::new(area.x, line.bottom(), area.w, p.px(24.0));
    let said = words::version(&plugin.version, plugin.replaces.as_deref());
    p.to.text(&said, version, p.style(12.0), theme::FAINT);
    let mut y = version.bottom() + p.px(4.0);
    p.to.text(
        &plugin.description,
        Rect::new(area.x, y, area.w, about),
        text,
        theme::DIM,
    );
    y += about + p.px(8.0);
    let heading = if lines.is_empty() {
        words::MAY_NOTHING
    } else {
        words::MAY
    };
    p.to.text(
        heading,
        Rect::new(area.x, y, area.w, p.px(26.0)),
        p.style(13.0).strong(),
        theme::TEXT,
    );
    y += p.px(28.0);
    for (what, height) in lines {
        let mark = Rect::new(area.x, y, p.px(14.0), p.px(18.0));
        p.icon(icons::named("check"), mark, 10.0, theme::ORANGE);
        let place = Rect::new(area.x + p.px(20.0), y, area.w - p.px(20.0), height);
        p.to.text(what, place, text, theme::TEXT);
        y += height;
    }
    let foot = area.bottom() - p.px(32.0);
    let next = p.button(words::INSTALL, area.right(), foot, true, Action::TakeOffer);
    p.button(words::CANCEL, next, foot, false, Action::ClosePopup);
}

/// What waits for the user in sessions that are not on screen, in the corner of the terminal.
/// Returns where the topmost starts.
pub fn notices<'a>(p: &mut Painter, notices: impl Iterator<Item = &'a Notice>, area: Rect) -> f32 {
    const MOST: usize = 3;
    let mut bottom = area.bottom() - p.px(12.0);
    for notice in notices.take(MOST) {
        let width = p.px(380.0).min(area.w - p.px(24.0));
        let room = width - p.px(32.0);
        let text = p.style(13.0).wrapped();
        let mut said = notice.text.trim().to_owned();
        if said.chars().count() > 300 {
            said = said.chars().take(299).chain(['…']).collect();
        }
        let height = p.to.measure(&said, text, room).1.min(p.px(120.0));
        let has_buttons = !notice.buttons.is_empty();
        let foot = if has_buttons { p.px(40.0) } else { 0.0 };
        let whole = p.px(12.0 + 24.0 + 12.0) + height + foot;
        let rect = Rect::new(area.right() - width - p.px(12.0), bottom - whole, width, whole);
        if rect.y < area.y {
            break;
        }
        chrome::panel(p, rect);
        if let Some(session) = notice.session {
            p.hit(rect, Action::Open(session));
        }
        let title = Rect::new(
            rect.x + p.px(16.0),
            rect.y + p.px(10.0),
            room - p.px(26.0),
            p.px(24.0),
        );
        p.to.text(&notice.title, title, p.style(13.0).strong(), theme::YELLOW);
        let size = p.px(24.0);
        let close = Rect::new(rect.right() - size - p.px(8.0), rect.y + p.px(8.0), size, size);
        p.icon_button(icons::CLOSE, close, 10.0, Action::HideNotice(notice.id.clone()));
        let place = Rect::new(title.x, title.bottom() + p.px(2.0), room, height);
        p.to.clip(place);
        p.to.text(&said, place, text, theme::TEXT.faded(0.86));
        p.to.unclip();
        let mut x = title.x;
        for (index, button) in notice.buttons.iter().enumerate() {
            let width = p.push_button_width(&button.title);
            if x + width > rect.right() - p.px(8.0) {
                break;
            }
            let place = Rect::new(x, rect.bottom() - p.px(40.0), width, p.px(28.0));
            let answer = Action::Answer {
                notice: notice.id.clone(),
                action: button.action.clone(),
            };
            p.push_button(&button.title, place, index == 0, answer);
            x += width + p.px(8.0);
        }
        bottom = rect.y - p.px(10.0);
    }
    bottom
}
