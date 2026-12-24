//! What plugins show, drawn as they say it, in whatever area of the window it is.

use agentterm_desktop::{Desk, rect::Rect};
use agentterm_model::State;
use agentterm_protocol::ui::{self, Content, LineKind, Part, View};

use crate::{
    chrome::{Action, Painter, icons},
    draw::{Align, Style},
    theme::{self, Color},
    words,
};

const ROW: f32 = 28.0;
const LINE: f32 = 18.0;
const FIELD: f32 = 30.0;
const TEXT: f32 = 13.0;
const SMALL: f32 = 12.0;
/// For one level of a tree.
const STEP: f32 = 14.0;

/// A text the user writes: the window puts one of Windows' own fields there.
#[derive(Clone, Debug, PartialEq)]
pub struct Field {
    pub view: String,
    pub id: String,
    pub rect: Rect,
    pub value: String,
    pub revision: u32,
    pub hint: String,
    pub is_long: bool,
    /// Not while it is scrolled away, or behind a dialog.
    pub is_shown: bool,
    /// What Return does.
    pub main: Option<Action>,
    /// It takes the keys when it comes, and Escape closes the dialog.
    pub is_in_dialog: bool,
}

pub fn color(color: ui::Color) -> Color {
    match color {
        ui::Color::Red => theme::RED,
        ui::Color::Orange => theme::ORANGE,
        ui::Color::Yellow => theme::YELLOW,
        ui::Color::Green => theme::GREEN,
        ui::Color::Blue => theme::BLUE,
        ui::Color::Purple => theme::PURPLE,
        ui::Color::Dim => theme::DIM,
    }
}

/// Draws the view from `y` down, as wide as `area`, and returns where it ends. Only what is in
/// `area` is seen, and can be used.
pub fn draw(p: &mut Painter, view: &str, content: &Content, area: Rect, mut y: f32) -> f32 {
    let main = content.0.iter().find_map(|part| match part {
        Part::Buttons { buttons } => buttons.iter().find(|button| button.is_main),
        _ => None,
    });
    let mut drawing = Drawing {
        main: main.map(|button| act(view, button)),
        view,
        area,
    };
    let first_hit = p.hits.len();
    p.to.clip(area);
    for part in &content.0 {
        y += drawing.part(p, part, y);
    }
    p.to.unclip();
    p.keep_hits_within(first_hit, area);
    y
}

fn act(view: &str, button: &ui::Button) -> Action {
    let act = Action::InView {
        view: view.into(),
        action: button.action.clone(),
        is_on: None,
    };
    match &button.ask {
        Some(ask) => Action::Ask {
            title: ask.clone(),
            yes: button.title.clone(),
            action: Box::new(act),
        },
        None => act,
    }
}

struct Drawing<'a> {
    view: &'a str,
    area: Rect,
    main: Option<Action>,
}

impl Drawing<'_> {
    /// The place for something as high as `height`, a little in from the sides.
    fn line(&self, p: &Painter, y: f32, height: f32) -> Rect {
        let side = p.px(14.0);
        Rect::new(self.area.x + side, y, (self.area.w - 2.0 * side).max(1.0), height)
    }

    fn is_seen(&self, rect: Rect) -> bool {
        rect.bottom() > self.area.y && rect.y < self.area.bottom()
    }

    /// Returns how high it is.
    fn part(&mut self, p: &mut Painter, part: &Part, y: f32) -> f32 {
        match part {
            Part::Heading { text } => {
                let rect = self.line(p, y + p.px(8.0), p.px(24.0));
                p.to.text(text, rect, p.style(11.5).strong(), theme::FAINT);
                p.px(34.0)
            }
            Part::Text { text, color: tint } => {
                let style = p.style(TEXT).wrapped();
                let room = self.line(p, y + p.px(4.0), 0.0);
                let (_, height) = p.to.measure(text, style, room.w);
                let tint = tint.map_or(theme::TEXT.faded(0.86), color);
                p.to.text(text, Rect::new(room.x, room.y, room.w, height), style, tint);
                height + p.px(8.0)
            }
            Part::Row(row) => self.row(p, row, y),
            Part::Buttons { buttons } => self.buttons(p, buttons, y),
            Part::Input(input) => self.input(p, input, y),
            Part::Switch {
                action,
                title,
                detail,
                is_on,
            } => {
                let act = Action::InView {
                    view: self.view.into(),
                    action: action.clone(),
                    is_on: Some(!is_on),
                };
                let rect = self.line(p, y, 0.0);
                switch_row(p, rect, title, detail, *is_on, act)
            }
            Part::Code { lines } => self.code(p, lines, y),
        }
    }

    fn row(&self, p: &mut Painter, row: &ui::Row, y: f32) -> f32 {
        let side = p.px(6.0);
        let height = p.px(ROW);
        let rect = Rect::new(self.area.x + side, y, self.area.w - 2.0 * side, height);
        if !self.is_seen(rect) {
            return height;
        }
        let is_under = p.is_under(rect) && p.is_under(self.area);
        if row.is_chosen {
            p.to.round(rect, p.px(4.0), theme::CHOSEN);
        } else if is_under && row.action.is_some() {
            p.to.round(rect, p.px(4.0), theme::HOVER);
        }
        if let Some(action) = &row.action {
            let action = Action::InView {
                view: self.view.into(),
                action: action.clone(),
                is_on: None,
            };
            p.hit(rect, action);
        }
        let mut x = rect.x + p.px(4.0) + f32::from(row.depth.min(20)) * p.px(STEP);
        let mark = |x: f32, width: f32| Rect::new(x, rect.y, width, rect.h);
        if let Some(is_open) = row.is_open {
            let icon = if is_open { icons::DOWN } else { icons::RIGHT };
            p.icon(icon, mark(x, p.px(16.0)), 9.0, theme::DIM);
            x += p.px(16.0);
        }
        let tint = row.color.map(color);
        if !row.icon.is_empty() {
            p.icon(
                icons::named(&row.icon),
                mark(x, p.px(22.0)),
                13.0,
                tint.unwrap_or(theme::DIM),
            );
            x += p.px(24.0);
        } else {
            x += p.px(4.0);
        }
        let mut end = rect.right() - p.px(8.0);
        if is_under {
            for button in row.buttons.iter().rev() {
                let width = if button.icon.is_empty() {
                    p.to.measure(&button.title, p.style(SMALL), f32::MAX).0 + p.px(12.0)
                } else {
                    p.px(24.0)
                };
                let place = Rect::new(end - width, rect.y + p.px(2.0), width, rect.h - p.px(4.0));
                if button.icon.is_empty() {
                    p.word_button(&button.title, place, act(self.view, button));
                } else {
                    p.icon_button(icons::named(&button.icon), place, 11.0, act(self.view, button));
                    p.explain(place, &button.title);
                }
                end = place.x - p.px(2.0);
            }
        }
        if !row.badge.is_empty() && !(is_under && !row.buttons.is_empty()) {
            let style = p.style(SMALL).strong().aligned(Align::End);
            let width = p.to.measure(&row.badge, style, f32::MAX).0;
            p.to.text(
                &row.badge,
                mark(end - width, width),
                style,
                tint.unwrap_or(theme::DIM),
            );
            end -= width + p.px(8.0);
        }
        let style = p.style(TEXT);
        let room = (end - x).max(0.0);
        let title = p.to.measure(&row.title, style, f32::MAX).0.min(room);
        p.to.text(&row.title, mark(x, title), style, theme::TEXT.faded(0.9));
        let detail = x + title + p.px(8.0);
        if !row.detail.is_empty() && end - detail > p.px(20.0) {
            p.to.text(
                &row.detail,
                mark(detail, end - detail),
                p.style(SMALL),
                theme::FAINT,
            );
        }
        height
    }

    /// Side by side, and on a line below when they do not fit.
    fn buttons(&self, p: &mut Painter, buttons: &[ui::Button], y: f32) -> f32 {
        let (gap, height) = (p.px(8.0), p.px(28.0));
        let room = self.line(p, y + p.px(6.0), height);
        let (mut x, mut top) = (room.x, room.y);
        for button in buttons {
            let width = p.push_button_width(&button.title).min(room.w);
            if x > room.x && x + width > room.right() {
                x = room.x;
                top += height + gap;
            }
            let rect = Rect::new(x, top, width, height);
            p.push_button(&button.title, rect, button.is_main, act(self.view, button));
            x += width + gap;
        }
        top + height + p.px(6.0) - y
    }

    fn input(&self, p: &mut Painter, input: &ui::Input, y: f32) -> f32 {
        let is_long = input.lines > 1;
        // Windows' own hint is for fields of one line.
        let mut y = y;
        let top = y;
        if is_long && !input.hint.is_empty() {
            let label = self.line(p, y + p.px(4.0), p.px(20.0));
            p.to.text(&input.hint, label, p.style(SMALL), theme::DIM);
            y += p.px(22.0);
        }
        let height = if is_long {
            f32::from(input.lines.min(20)) * p.px(LINE) + p.px(12.0)
        } else {
            p.px(FIELD)
        };
        let rect = self.line(p, y + p.px(4.0), height);
        p.to.round(rect, p.px(4.0), theme::TERMINAL);
        p.to.outline(rect, p.px(4.0), p.px(1.0), theme::EDGE);
        let inner = if is_long {
            rect.inset(p.px(8.0), p.px(6.0))
        } else {
            let text = p.px(20.0);
            Rect::new(
                rect.x + p.px(8.0),
                rect.y + ((rect.h - text) / 2.0).round(),
                rect.w - p.px(16.0),
                text,
            )
        };
        let is_whole = rect.y >= self.area.y && rect.bottom() <= self.area.bottom();
        let is_shown = p.is_live && is_whole;
        p.fields.push(Field {
            view: self.view.into(),
            id: input.id.clone(),
            rect: inner,
            value: input.value.clone(),
            revision: input.revision,
            hint: input.hint.clone(),
            is_long,
            is_shown,
            main: self.main.clone(),
            is_in_dialog: false,
        });
        y - top + height + p.px(8.0)
    }

    fn code(&self, p: &mut Painter, lines: &[ui::Line], y: f32) -> f32 {
        let height = p.px(LINE);
        let style = Style::code(12.5 * p.scale);
        let last = lines.iter().filter_map(|line| line.number).max();
        let gutter = last.map_or(p.px(10.0), |last| {
            p.to.measure(&last.to_string(), style, f32::MAX).0 + p.px(22.0)
        });
        // A file can have many thousands, of which a few are seen.
        let first = ((self.area.y - y) / height).floor().max(0.0) as usize;
        let count = (self.area.h / height).ceil() as usize + 1;
        for (index, line) in lines.iter().enumerate().skip(first).take(count) {
            let rect = Rect::new(self.area.x, y + index as f32 * height, self.area.w, height);
            let (back, tint) = match line.kind {
                LineKind::Added => (Some(theme::GREEN), theme::TERMINAL_TEXT),
                LineKind::Removed => (Some(theme::RED), theme::TERMINAL_TEXT),
                LineKind::Heading => (None, theme::BLUE),
                LineKind::Plain => (None, theme::TERMINAL_TEXT.faded(0.85)),
            };
            if let Some(back) = back {
                p.to.fill(rect, back.faded(0.16));
            }
            if let Some(number) = line.number {
                let place = Rect::new(rect.x, rect.y, gutter - p.px(12.0), rect.h);
                p.to.text(
                    &number.to_string(),
                    place,
                    style.aligned(Align::End),
                    theme::FAINT,
                );
            }
            let place = Rect::new(rect.x + gutter, rect.y, rect.w - gutter - p.px(6.0), rect.h);
            // DirectWrite's tabs stop where nobody's editor does.
            p.to.text(&line.text.replace('\t', "    "), place, style, tint);
        }
        lines.len() as f32 * height + p.px(4.0)
    }
}

/// A switch with what it is for. Returns how high it is.
pub fn switch_row(p: &mut Painter, at: Rect, title: &str, detail: &str, is_on: bool, action: Action) -> f32 {
    let room = at.w - p.px(52.0);
    let small = p.style(SMALL).wrapped();
    let under = if detail.is_empty() {
        0.0
    } else {
        p.to.measure(detail, small, room).1
    };
    let height = p.px(32.0) + under;
    let line = Rect::new(at.x, at.y + p.px(4.0), room, p.px(24.0));
    p.to.text(title, line, p.style(TEXT), theme::TEXT.faded(0.9));
    p.to.text(
        detail,
        Rect::new(at.x, line.bottom(), room, under),
        small,
        theme::FAINT,
    );
    let knob = Rect::new(at.right() - p.px(36.0), at.y + p.px(7.0), p.px(34.0), p.px(18.0));
    p.switch(knob, is_on);
    p.hit(Rect::new(at.x, at.y, at.w, height), action);
    height
}

/// Behind a panel, its head and where the button that closes it goes.
fn panel_head(p: &mut Painter, area: Rect) -> (Rect, Rect) {
    p.to.fill(area, theme::CHROME);
    p.hit(area, Action::Nothing);
    let head = Rect::new(area.x, area.y, area.w, p.px(37.0));
    let line = p.px(1.0);
    p.to.fill(Rect::new(head.x, head.bottom() - line, head.w, line), theme::EDGE);
    let size = p.px(26.0);
    let close = Rect::new(
        head.right() - size - p.px(6.0),
        head.y + (head.h - size) / 2.0,
        size,
        size,
    );
    (head, close)
}

/// The panel at the right while no view is in it: why, and where to get one.
pub fn empty_panel(p: &mut Painter, desk: &Desk, area: Rect) {
    let (head, close) = panel_head(p, area);
    p.icon_button(icons::CLOSE, close, 10.0, Action::TogglePanel);
    if !desk.is_connected() {
        return;
    }
    let side = p.px(14.0);
    let (x, width) = (area.x + side, area.w - 2.0 * side);
    let style = p.style(TEXT).wrapped();
    let height = p.to.measure(words::PANEL_EMPTY, style, width).1.ceil();
    let line = Rect::new(x, head.bottom() + side, width, height);
    p.to.text(words::PANEL_EMPTY, line, style, theme::DIM);
    if desk.is_here() {
        let width = p.push_button_width(words::PLUGINS);
        let button = Rect::new(x, line.bottom() + p.px(12.0), width, p.px(32.0));
        p.push_button(words::PLUGINS, button, false, Action::ShowPlugins);
    }
}

/// A panel of the window: its views as tabs, and the one that is shown. Returns what
/// [`page`] does.
pub fn panel(
    p: &mut Painter,
    state: &State,
    views: &[&View],
    shown: &View,
    area: Rect,
    scrolled: f32,
) -> f32 {
    let (head, close) = panel_head(p, area);
    let start = head.x + p.px(8.0);
    let style = p.style(SMALL).strong();
    let width_of =
        |p: &Painter, view: &View| p.to.measure(&view.title, style, f32::MAX).0.ceil() + p.px(40.0);
    // Without room for all the names only the one that is shown has its own.
    let has_names = views.iter().map(|view| width_of(p, view)).sum::<f32>() <= close.x - start;
    let mut x = start;
    for view in views {
        let is_shown = view.id == shown.id;
        let is_named = has_names || is_shown;
        let width = if is_named { width_of(p, view) } else { p.px(30.0) };
        let rect = Rect::new(x, head.y + p.px(5.0), width, head.h - p.px(10.0));
        let is_under = p.is_under(rect);
        if is_shown || is_under {
            let back = if is_shown { theme::RAISED } else { theme::HOVER };
            p.to.round(rect, p.px(6.0), back);
        }
        let tint = if is_shown || is_under {
            theme::TEXT
        } else {
            theme::DIM
        };
        let icon = Rect::new(rect.x + p.px(6.0), rect.y, p.px(18.0), rect.h);
        p.icon(icons::named(&view.icon), icon, 13.0, tint);
        if is_named {
            let left = icon.right() + p.px(5.0);
            let label = Rect::new(left, rect.y, rect.right() - left, rect.h);
            p.to.text(&view.title, label, style, tint);
        } else {
            p.explain(rect, &view.title);
        }
        p.hit(rect, Action::ShowView(view.id.clone()));
        x += width;
    }
    p.icon_button(icons::CLOSE, close, 10.0, Action::HideView(shown.id.clone()));
    let body = Rect::new(area.x, head.bottom(), area.w, (area.h - head.h).max(0.0));
    page(p, state, &shown.id, body, scrolled)
}

/// Returns how much taller the view is than the room for it, or less than 0 when there is room left.
pub fn page(p: &mut Painter, state: &State, view: &str, area: Rect, scrolled: f32) -> f32 {
    let Some(content) = state.contents.get(view) else {
        return 0.0;
    };
    let end = draw(p, view, content, area, area.y - scrolled);
    let over = end + scrolled + p.px(8.0) - area.bottom();
    if over > 0.0 {
        let height = (area.h * area.h / (area.h + over)).max(p.px(24.0)).min(area.h);
        let y = area.y + (area.h - height) * (scrolled / over).min(1.0);
        let bar = Rect::new(area.right() - p.px(5.0), y, p.px(3.0), height);
        p.to.round(bar, p.px(1.5), theme::DIM.faded(0.35));
    }
    over
}
