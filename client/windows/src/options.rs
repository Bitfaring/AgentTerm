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

    /// A name, which `detail` explains under the pointer, and room at the right for what changes it.
    fn row(&mut self, title: &str, detail: &str, control: f32) -> Rect {
        let p = &mut *self.p;
        let line = Rect::new(self.x, self.y, self.w, p.px(40.0));
        let name = Rect::new(line.x, line.y, line.w - control - p.px(12.0), line.h);
        p.to.text(title, name, p.style(TEXT), theme::TEXT);
        if !detail.is_empty() && self.list.contains((name.x, name.y + name.h / 2.0)) {
            p.explain(name, detail);
        }
        self.y = line.bottom();
        Rect::new(line.right() - control, line.y, control, line.h)
    }

    fn switch(&mut self, title: &str, detail: &str, is_on: bool, action: Action) {
        let width = self.p.px(34.0);
        let place = self.row(title, detail, width);
        let knob = middle(place, self.p.px(18.0));
        self.p.switch(knob, is_on);
        let around = knob.inset(-self.p.px(6.0), -self.p.px(6.0));
        self.p.hit(around, action);
    }

    /// Shows what is chosen, and opens what there is.
    fn select(&mut self, rect: Rect, chosen: &str, action: Action) {
        let p = &mut *self.p;
        p.to.round(rect, p.px(5.0), theme::EDGE);
        p.light(rect, 5.0);
        let label = Rect::new(rect.x + p.px(10.0), rect.y, rect.w - p.px(34.0), rect.h);
        p.to.text(chosen, label, p.style(TEXT), theme::TEXT);
        let mark = Rect::new(rect.right() - p.px(26.0), rect.y, p.px(20.0), rect.h);
        p.icon(icons::DOWN, mark, 9.0, theme::DIM);
        p.hit(rect, action);
    }

    /// One of a few that are all seen.
    fn segments(&mut self, rect: Rect, parts: &[(&str, bool, Action)]) {
        let p = &mut *self.p;
        let style = p.style(TEXT).aligned(Align::Middle);
        let each = rect.w / parts.len() as f32;
        p.to.round(rect, p.px(5.0), theme::EDGE);
        for (index, (label, is_chosen, action)) in parts.iter().enumerate() {
            let part = Rect::new(rect.x + index as f32 * each, rect.y, each, rect.h);
            let inner = part.inset(p.px(2.0), p.px(2.0));
            if *is_chosen {
                p.to.round(inner, p.px(4.0), theme::BLUE);
            } else if p.is_under(part) && *action != Action::Nothing {
                p.to.round(inner, p.px(4.0), theme::HOVER);
            }
            let color = if *is_chosen { theme::TERMINAL } else { theme::TEXT };
            p.to.text(label, part, style, color);
            p.hit(part, action.clone());
        }
    }

    /// It is saved with the dialog's end.
    fn startup(&mut self, saved: &str) {
        self.row(words::STARTUP, words::STARTUP_DETAIL, 0.0);
        let p = &mut *self.p;
        let rect = Rect::new(self.x, self.y, self.w, p.px(52.0));
        p.to.round(rect, p.px(5.0), theme::TERMINAL);
        p.to.outline(rect, p.px(5.0), p.px(1.0), theme::EDGE);
        let is_whole = rect.y >= self.list.y && rect.bottom() <= self.list.bottom();
        let is_shown = p.is_live && is_whole;
        if !is_shown {
            // The field itself is a window, which is whole or not there.
            let written = fields::written(STARTUP.0, STARTUP.1);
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
            main: Some(Action::ClosePopup),
            is_in_dialog: false,
        });
        self.y = rect.bottom() + p.px(8.0);
    }
}

/// As high as that, in the middle of `place`.
fn middle(place: Rect, height: f32) -> Rect {
    let y = (place.y + (place.h - height) / 2.0).round();
    Rect::new(place.x, y, place.w, height)
}

/// Another text has another one, so that the field takes over what was changed elsewhere.
fn revision(text: &str) -> u32 {
    text.bytes()
        .fold(7, |sum, byte| sum.wrapping_mul(31).wrapping_add(u32::from(byte)))
}

/// Returns how much taller it all is than the room for it.
pub fn options(p: &mut Painter, window: Rect, desk: &Desk, scrolled: f32) -> f32 {
    let (width, height) = (p.px(520.0), p.px(602.0).min(window.h - p.px(16.0)));
    let area = chrome::dialog(p, window, width, height);
    let line = chrome::heading(p, area, words::OPTIONS);
    let foot = area.bottom() - p.px(32.0);
    let top = line.bottom() + p.px(2.0);
    let list = Rect::new(
        area.x - p.px(8.0),
        top,
        area.w + p.px(16.0),
        foot - p.px(10.0) - top,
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
    terminal(&mut column, &desk.state, &desk.settings);
    general(&mut column, &desk.state, &desk.settings);
    let (end, p) = (column.y, column.p);
    p.to.unclip();
    p.keep_hits_within(first_hit, list);

    p.button(words::DONE, area.right(), foot, true, Action::ClosePopup);
    let mut x = area.x;
    let version = words::about(env!("CARGO_PKG_VERSION"));
    let style = p.style(SMALL);
    let room = p.to.measure(&version, style, f32::MAX).0.ceil() + p.px(10.0);
    p.to.text(
        &version,
        Rect::new(x, foot, room, p.px(32.0)),
        style,
        theme::FAINT,
    );
    x += room;
    for (name, page) in [(words::PROJECT_PAGE, PAGE), (words::SOURCE, SOURCE)] {
        let room = p.to.measure(name, p.style(TEXT), f32::MAX).0.ceil() + p.px(16.0);
        let place = Rect::new(x, foot + p.px(4.0), room, p.px(24.0));
        p.word_button(name, place, Action::OpenLink(page));
        x += room;
    }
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
    let width = column.p.push_button_width(words::RESTART);
    let place = column.row(words::HOST, words::HOST_DETAIL, width);
    let button = middle(place, column.p.px(30.0));
    column
        .p
        .push_button(words::RESTART, button, false, Action::AskRestart);
}

fn terminal(column: &mut Column, state: &State, settings: &Settings) {
    let (wide, high, gap) = (column.p.px(210.0), column.p.px(30.0), column.p.px(8.0));
    column.heading(words::TERMINAL_HEADING);
    if let Some(host) = &state.settings {
        let place = column.row(words::SHELL, words::SHELL_DETAIL, wide);
        column.select(middle(place, high), &host.shell, Action::ShowShells);
    } else {
        column.row(words::SHELL_THERE, "", 0.0);
    }

    let font = match settings.font.as_str() {
        "" => words::USUAL_FONT,
        font => font,
    };
    let sizes = column.p.px(108.0);
    let place = middle(column.row(words::FONT, "", wide + gap + sizes), high);
    column.select(Rect { w: wide, ..place }, font, Action::ShowFonts);
    let size = format!("{}", settings.font_size);
    column.segments(
        Rect::new(place.right() - sizes, place.y, sizes, place.h),
        &[
            ("−", false, Action::FontBy(-1)),
            (&size, false, Action::Nothing),
            ("+", false, Action::FontBy(1)),
        ],
    );

    let place = middle(column.row(words::CURSOR, "", wide), high);
    let shape = |label, shape| (label, settings.cursor == shape, Action::SetCursor(shape));
    column.segments(
        place,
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
    if let Some(host) = &state.settings {
        column.startup(&host.startup);
    }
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
