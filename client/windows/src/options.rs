//! What the user can have otherwise: of this window, and of how the computer it is on starts shells.

use agentterm_desktop::{
    Desk,
    rect::Rect,
    settings::{CursorShape, Settings},
};
use agentterm_model::State;
use agentterm_protocol::SettingsChange;

use crate::{
    autostart, chrome,
    chrome::{Action, Item, Painter, icons},
    draw::Align,
    fields, theme,
    views::Field,
    words,
};

const TEXT: f32 = 13.0;
const SMALL: f32 = 12.0;
/// The field of what is typed first, by its view and id.
pub const STARTUP: (&str, &str) = ("window/options", "startup");
pub const PAGE: &str = "https://bitfaring.com/products/agentterm/";
pub const SOURCE: &str = "https://github.com/Bitfaring/AgentTerm";

struct Column<'a, 'b> {
    p: &'a mut Painter<'b>,
    /// What is in view of it.
    list: Rect,
    x: f32,
    w: f32,
    y: f32,
}

impl Column<'_, '_> {
    fn heading(&mut self, text: &str) {
        let line = Rect::new(self.x, self.y + self.p.px(6.0), self.w, self.p.px(26.0));
        self.p
            .to
            .text(text, line, self.p.style(11.5).strong(), theme::FAINT);
        self.y = line.bottom() + self.p.px(2.0);
    }

    /// A name with a line under it, and room at the right for what changes it.
    fn row(&mut self, title: &str, detail: &str, control: f32) -> Rect {
        let p = &mut *self.p;
        let room = self.w - control - p.px(16.0);
        let small = p.style(SMALL).wrapped();
        let under = if detail.is_empty() {
            0.0
        } else {
            p.to.measure(detail, small, room).1 + p.px(2.0)
        };
        let height = p.px(20.0) + under + p.px(16.0);
        let name = Rect::new(self.x, self.y + p.px(8.0), room, p.px(20.0));
        p.to.text(title, name, p.style(TEXT), theme::TEXT);
        if !detail.is_empty() {
            let place = Rect::new(self.x, name.bottom() + p.px(2.0), room, under);
            p.to.text(detail, place, small, theme::DIM);
        }
        let rect = Rect::new(self.x + self.w - control, self.y, control, height);
        self.y += height;
        rect
    }

    fn switch(&mut self, title: &str, detail: &str, is_on: bool, action: Action) {
        let width = self.p.px(34.0);
        let place = self.row(title, detail, width);
        let height = self.p.px(18.0);
        let knob = Rect::new(
            place.x,
            (place.y + (place.h - height) / 2.0).round(),
            width,
            height,
        );
        self.p.switch(knob, is_on);
        let around = knob.inset(-self.p.px(6.0), -self.p.px(6.0));
        self.p.hit(around, action);
    }

    /// Shows what is chosen, and opens what there is.
    fn select(&mut self, title: &str, detail: &str, chosen: &str, action: Action) {
        let width = self.p.px(190.0);
        let place = self.row(title, detail, width);
        let p = &mut *self.p;
        let height = p.px(30.0);
        let rect = Rect::new(
            place.x,
            (place.y + (place.h - height) / 2.0).round(),
            width,
            height,
        );
        p.to.round(rect, p.px(5.0), theme::EDGE);
        p.light(rect, 5.0);
        let label = Rect::new(rect.x + p.px(10.0), rect.y, rect.w - p.px(34.0), rect.h);
        p.to.text(chosen, label, p.style(TEXT), theme::TEXT);
        let mark = Rect::new(rect.right() - p.px(26.0), rect.y, p.px(20.0), rect.h);
        p.icon(icons::DOWN, mark, 9.0, theme::DIM);
        p.hit(rect, action);
    }

    /// One of a few that are all seen.
    fn segments(&mut self, title: &str, parts: &[(&str, bool, Action)]) {
        let style = self.p.style(TEXT).aligned(Align::Middle);
        let each = self.p.px(72.0);
        let width = each * parts.len() as f32;
        let place = self.row(title, "", width);
        let p = &mut *self.p;
        let height = p.px(30.0);
        let rect = Rect::new(
            place.x,
            (place.y + (place.h - height) / 2.0).round(),
            width,
            height,
        );
        p.to.round(rect, p.px(5.0), theme::EDGE);
        for (index, (label, is_chosen, action)) in parts.iter().enumerate() {
            let part = Rect::new(rect.x + index as f32 * each, rect.y, each, height);
            let inner = part.inset(p.px(2.0), p.px(2.0));
            if *is_chosen {
                p.to.round(inner, p.px(4.0), theme::BLUE);
            } else if p.is_under(part) {
                p.to.round(inner, p.px(4.0), theme::HOVER);
            }
            let color = if *is_chosen { theme::TERMINAL } else { theme::TEXT };
            p.to.text(label, part, style, color);
            p.hit(part, action.clone());
        }
    }

    fn startup(&mut self, saved: &str) {
        self.row(words::STARTUP, words::STARTUP_DETAIL, 0.0);
        let p = &mut *self.p;
        let rect = Rect::new(self.x, self.y, self.w, p.px(72.0));
        p.to.round(rect, p.px(5.0), theme::TERMINAL);
        p.to.outline(rect, p.px(5.0), p.px(1.0), theme::EDGE);
        let is_whole = rect.y >= self.list.y && rect.bottom() <= self.list.bottom();
        let is_shown = p.is_live && is_whole;
        let written = fields::written(STARTUP.0, STARTUP.1);
        if !is_shown {
            // The field itself is a window, which is whole or not there.
            let text = written.as_deref().unwrap_or(saved);
            let place = rect.inset(p.px(13.0), p.px(8.0));
            p.to.text(text, place, p.style(TEXT).wrapped(), theme::TEXT);
        }
        p.fields.push(Field {
            view: STARTUP.0.into(),
            id: STARTUP.1.into(),
            rect: rect.inset(p.px(10.0), p.px(8.0)),
            value: saved.into(),
            revision: revision(saved),
            hint: String::new(),
            is_long: true,
            is_shown,
            main: Some(Action::SaveStartup),
            is_in_dialog: false,
        });
        let y = rect.bottom() + p.px(8.0);
        let right = self.x + self.w;
        // Not written yet is not changed either: the field comes after it was drawn once.
        let is_changed = written.is_some_and(|text| text != saved);
        if is_changed {
            p.button(words::SAVE, right, y, true, Action::SaveStartup);
        } else {
            p.idle_button(words::SAVE, right, y);
        }
        self.y = y + p.px(32.0 + 8.0);
    }
}

/// Another text has another one, so that the field takes over what was changed elsewhere.
fn revision(text: &str) -> u32 {
    text.bytes()
        .fold(7, |sum, byte| sum.wrapping_mul(31).wrapping_add(u32::from(byte)))
}

/// Returns how much taller it all is than the room for it.
pub fn options(p: &mut Painter, window: Rect, desk: &Desk, scrolled: f32) -> f32 {
    let (width, height) = (p.px(560.0), p.px(640.0).min(window.h - p.px(16.0)));
    let area = chrome::dialog(p, window, width, height);
    let line = chrome::heading(p, area, words::OPTIONS);
    let foot = area.bottom() - p.px(32.0);
    let top = line.bottom() + p.px(6.0);
    let list = Rect::new(
        area.x - p.px(8.0),
        top,
        area.w + p.px(16.0),
        foot - p.px(12.0) - top,
    );
    let first_hit = p.hits.len();
    p.to.clip(list);
    let mut column = Column {
        list,
        x: area.x,
        w: area.w,
        y: list.y - scrolled,
        p,
    };

    general(&mut column, &desk.state, &desk.settings);
    terminal(&mut column, &desk.state, &desk.settings);
    column.heading(words::ABOUT);
    let place = column.row(&words::about(env!("CARGO_PKG_VERSION")), "", 0.0);
    let (y, end) = (place.y, column.y);
    let p = column.p;
    let next = p.button(words::SOURCE, area.right(), y, false, Action::OpenLink(SOURCE));
    p.button(words::PROJECT_PAGE, next, y, false, Action::OpenLink(PAGE));
    p.to.unclip();
    p.keep_hits_within(first_hit, list);
    p.button(words::DONE, area.right(), foot, true, Action::ClosePopup);
    (end + scrolled - list.bottom()).max(0.0)
}

fn general(column: &mut Column, state: &State, settings: &Settings) {
    column.heading(words::GENERAL);
    let starts = autostart::is_on();
    column.switch(
        words::AUTOSTART,
        words::AUTOSTART_DETAIL,
        starts,
        Action::SetAutostart(!starts),
    );
    if let Some(is_on) = state.settings.as_ref().and_then(|settings| settings.keep_awake) {
        let change = SettingsChange {
            keep_awake: Some(!is_on),
            ..Default::default()
        };
        column.switch(
            words::KEEP_AWAKE,
            words::KEEP_AWAKE_DETAIL,
            is_on,
            Action::ChangeHost(change),
        );
    }
    column.switch(
        words::FLASHES,
        words::FLASHES_DETAIL,
        settings.notifies,
        Action::SetFlashes(!settings.notifies),
    );
}

fn terminal(column: &mut Column, state: &State, settings: &Settings) {
    column.heading(words::TERMINAL_HEADING);
    match &state.settings {
        Some(host) => {
            column.select(words::SHELL, words::SHELL_DETAIL, &host.shell, Action::ShowShells);
            column.startup(&host.startup);
        }
        None => _ = column.row(words::SHELL, words::SHELL_THERE, 0.0),
    }
    let font = match settings.font.as_str() {
        "" => words::USUAL_FONT,
        font => font,
    };
    column.select(words::FONT, "", font, Action::ShowFonts);
    let size = format!("{}", settings.font_size);
    column.segments(
        words::FONT_SIZE,
        &[
            ("−", false, Action::FontBy(-1)),
            (&size, false, Action::Nothing),
            ("+", false, Action::FontBy(1)),
        ],
    );
    let shape = |label, shape| (label, settings.cursor == shape, Action::SetCursor(shape));
    column.segments(
        words::CURSOR,
        &[
            shape(words::CURSOR_BLOCK, CursorShape::Block),
            shape(words::CURSOR_LINE, CursorShape::Underline),
            shape(words::CURSOR_BAR, CursorShape::Bar),
        ],
    );
    column.switch(
        words::BLINKS,
        "",
        settings.blinks,
        Action::SetBlinks(!settings.blinks),
    );
}

fn item(label: &str, is_chosen: bool, action: Action) -> Item {
    let icon = if is_chosen { icons::DONE } else { ' ' };
    Item::new(icon, label, action).colored(theme::GREEN)
}

pub fn shells(state: &State) -> Vec<Item> {
    let Some(settings) = &state.settings else {
        return Vec::new();
    };
    let shells = settings.shells.iter().map(|shell| {
        let change = SettingsChange {
            shell: Some(shell.clone()),
            ..Default::default()
        };
        item(shell, *shell == settings.shell, Action::ChangeHost(change))
    });
    shells.collect()
}

pub fn fonts(there: &[String], chosen: &str) -> Vec<Item> {
    let usual = item(
        words::USUAL_FONT,
        chosen.is_empty(),
        Action::SetFont(String::new()),
    );
    let others = there
        .iter()
        .map(|font| item(font, font == chosen, Action::SetFont(font.clone())));
    [usual].into_iter().chain(others).collect()
}
