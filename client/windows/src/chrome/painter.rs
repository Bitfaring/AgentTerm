//! Draws what the window's parts are made of, and keeps where they can be clicked.

use agentterm_desktop::rect::Rect;

use super::{Action, SMALL, TEXT, icons};
use crate::{
    draw::{Align, Renderer, Style},
    theme::{self, Color},
    views::Field,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Pointer {
    Arrow,
    Text,
    Hand,
    Resize,
    ResizeHeight,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Hit {
    pub rect: Rect,
    pub action: Action,
}

pub struct Painter<'a> {
    pub to: &'a Renderer,
    pub hits: &'a mut Vec<Hit>,
    pub pointer: Option<(f32, f32)>,
    pub scale: f32,
    /// Whether what is drawn now can be used, and is not behind a dialog.
    pub is_live: bool,
    /// Where the user can write.
    pub fields: Vec<Field>,
    /// What is said of the part under the pointer, and where that is.
    pub tip: Option<(Rect, String)>,
}

impl Painter<'_> {
    pub fn px(&self, size: f32) -> f32 {
        (size * self.scale).round()
    }

    pub fn style(&self, size: f32) -> Style {
        Style::text(size * self.scale)
    }

    pub fn icon(&self, icon: char, rect: Rect, size: f32, color: Color) {
        if icon == icons::BRANCH {
            return self.branch(rect, size * self.scale, color);
        }
        if matches!(icon, icons::SPLIT_RIGHT | icons::SPLIT_DOWN) {
            return self.split(rect, size * self.scale, color, icon == icons::SPLIT_DOWN);
        }
        let style = Style::icon(size * self.scale);
        self.to.text(icon.encode_utf8(&mut [0; 4]), rect, style, color);
    }

    /// A window in two halves.
    fn split(&self, rect: Rect, size: f32, color: Color, is_down: bool) {
        let place = |room: f32, start: f32| (start + (room - size) / 2.0).round() + 0.5;
        let (x, y, size) = (place(rect.w, rect.x), place(rect.h, rect.y), size.round() - 1.0);
        let (width, middle) = (self.scale, (size / 2.0).round());
        let around = Rect::new(x, y, size, size);
        self.to.outline(around, self.px(2.0), width, color);
        let (from, to) = if is_down {
            ((x, y + middle), (x + size, y + middle))
        } else {
            ((x + middle, y), (x + middle, y + size))
        };
        self.to.line(from, to, width, color);
    }

    fn branch(&self, rect: Rect, size: f32, color: Color) {
        let place = |x: f32, y: f32| {
            (
                rect.x + (rect.w - size) / 2.0 + x * size,
                rect.y + (rect.h - size) / 2.0 + y * size,
            )
        };
        let (width, dot) = (self.scale * 1.1, size * 0.26);
        let circle = |x: f32, y: f32| {
            let (x, y) = place(x, y);
            let around = Rect::new(x - dot / 2.0, y - dot / 2.0, dot, dot);
            self.to.outline(around, dot / 2.0, width, color);
        };
        circle(0.25, 0.14);
        circle(0.25, 0.86);
        circle(0.78, 0.26);
        self.to.line(place(0.25, 0.27), place(0.25, 0.73), width, color);
        self.to.line(place(0.78, 0.39), place(0.72, 0.52), width, color);
        self.to.line(place(0.72, 0.52), place(0.25, 0.62), width, color);
    }

    pub fn hit(&mut self, rect: Rect, action: Action) {
        self.hits.push(Hit { rect, action });
    }

    pub fn is_under(&self, rect: Rect) -> bool {
        self.is_live && self.pointer.is_some_and(|pointer| rect.contains(pointer))
    }

    /// Lights it up while the pointer is on it.
    pub fn light(&self, rect: Rect, radius: f32) {
        if self.is_under(rect) {
            self.to.round(rect, self.px(radius), theme::HOVER);
        }
    }

    /// Has it said what an icon stands for, while the pointer is on it.
    pub fn explain(&mut self, rect: Rect, text: &str) {
        if self.is_under(rect) && !text.is_empty() {
            self.tip = Some((rect, text.into()));
        }
    }

    pub fn icon_button(&mut self, icon: char, rect: Rect, size: f32, action: Action) {
        let is_under = self.is_under(rect);
        if is_under {
            self.to.round(rect, self.px(4.0), theme::HOVER);
        }
        self.icon(icon, rect, size, if is_under { theme::TEXT } else { theme::DIM });
        self.hit(rect, action);
    }

    /// What was drawn since `first` was, but is outside of `area`, cannot be clicked there.
    pub fn keep_hits_within(&mut self, first: usize, area: Rect) {
        let mut index = 0;
        self.hits.retain_mut(|hit| {
            index += 1;
            if index <= first {
                return true;
            }
            hit.rect = hit.rect.within(area);
            hit.rect.w > 0.0 && hit.rect.h > 0.0
        });
    }

    pub fn word_button(&mut self, label: &str, rect: Rect, action: Action) {
        let is_under = self.is_under(rect);
        if is_under {
            self.to.round(rect, self.px(4.0), theme::HOVER);
        }
        let color = if is_under { theme::TEXT } else { theme::DIM };
        self.to
            .text(label, rect, self.style(SMALL).aligned(Align::Middle), color);
        self.hit(rect, action);
    }

    pub fn switch(&self, rect: Rect, is_on: bool) {
        let back = if is_on { theme::BLUE } else { theme::EDGE };
        self.to.round(rect, rect.h / 2.0, back);
        let size = rect.h - self.px(6.0);
        let x = if is_on {
            rect.right() - size - self.px(3.0)
        } else {
            rect.x + self.px(3.0)
        };
        let color = if is_on { theme::TERMINAL } else { theme::DIM };
        self.to
            .round(Rect::new(x, rect.y + self.px(3.0), size, size), size / 2.0, color);
    }

    pub fn push_button_width(&self, label: &str) -> f32 {
        self.to.measure(label, self.style(TEXT), f32::MAX).0 + self.px(28.0)
    }

    /// Returns where the button to its left ends.
    pub fn button(&mut self, label: &str, right: f32, y: f32, is_main: bool, action: Action) -> f32 {
        let width = self.push_button_width(label);
        let rect = Rect::new(right - width, y, width, self.px(32.0));
        self.push_button(label, rect, is_main, action);
        rect.x - self.px(8.0)
    }

    /// A button that is of no use yet.
    pub fn idle_button(&mut self, label: &str, right: f32, y: f32) -> f32 {
        let width = self.push_button_width(label);
        let rect = Rect::new(right - width, y, width, self.px(32.0));
        let style = self.style(TEXT).aligned(Align::Middle);
        self.to.round(rect, self.px(5.0), theme::EDGE.faded(0.6));
        self.to.text(label, rect, style, theme::FAINT);
        rect.x - self.px(8.0)
    }

    pub fn push_button(&mut self, label: &str, rect: Rect, is_main: bool, action: Action) {
        let style = self.style(TEXT).aligned(Align::Middle);
        let (back, text) = if is_main {
            (theme::MAIN, theme::WHITE)
        } else {
            (theme::EDGE, theme::TEXT)
        };
        self.to.round(rect, self.px(5.0), back);
        if self.is_under(rect) {
            self.to.round(rect, self.px(5.0), theme::HOVER);
        }
        self.to.text(label, rect, style, text);
        self.hit(rect, action);
    }
}

pub fn panel(p: &mut Painter, rect: Rect) {
    let radius = p.px(8.0);
    // A shadow of a few soft edges, which is enough to lift it.
    for (grow, part) in [(6.0, 0.10), (3.0, 0.16), (1.0, 0.24)] {
        let grow = p.px(grow);
        let around = rect.inset(-grow, -grow);
        p.to.round(around, radius + grow, Color::rgb(0).faded(part));
    }
    p.to.round(rect, radius, theme::PANEL);
    p.to.outline(rect, radius, p.px(1.0), theme::EDGE);
    p.hit(rect, Action::Nothing);
}

/// Without the first of its folders when there is no room for them: the last ones tell more.
pub fn shortened(p: &Painter, path: &str, room: f32) -> String {
    let fits = |text: &str| p.to.measure(text, p.style(SMALL), f32::MAX).0 <= room;
    if fits(path) {
        return path.into();
    }
    let mut cuts = path.match_indices('/').map(|(at, _)| format!("…{}", &path[at..]));
    cuts.find(|cut| fits(cut)).unwrap_or_else(|| path.into())
}

/// Says what is under the pointer, over everything else.
pub fn tip(p: &mut Painter, window: Rect) {
    let Some((under, text)) = p.tip.take() else {
        return;
    };
    let style = p.style(SMALL).aligned(Align::Middle);
    let (width, height) = (p.to.measure(&text, style, f32::MAX).0 + p.px(18.0), p.px(26.0));
    let above = under.y - height - p.px(4.0);
    let (x, y) = if under.x == window.x {
        // In the bar at the left: beside it, not over the one above.
        (under.right() + p.px(4.0), under.y + (under.h - height) / 2.0)
    } else {
        let x = under.x + (under.w - width) / 2.0;
        let y = if above < 0.0 {
            under.bottom() + p.px(4.0)
        } else {
            above
        };
        (x, y)
    };
    let x = x.clamp(0.0, (window.w - width - p.px(4.0)).max(0.0));
    let rect = Rect::new(x.round(), y.round(), width, height);
    p.to.round(rect, p.px(5.0), theme::PANEL);
    p.to.outline(rect, p.px(5.0), p.px(1.0), theme::EDGE);
    p.to.text(&text, rect, style, theme::TEXT);
}
