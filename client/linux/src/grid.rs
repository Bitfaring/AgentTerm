//! Draws a terminal's screen. A character is laid out by Pango once, with whichever font has it,
//! and its glyphs are kept; those of the terminal's own font go out a run at a time.

use std::{cell::RefCell, collections::HashMap, rc::Rc};

use agentterm_desktop::{boxes, rect::Rect};
use agentterm_model::{Cell, Screen, cursors, flags};
use gtk::{gsk, pango, prelude::*};

use crate::{
    draw::Painter,
    theme::{self, Color},
};

/// More characters than are on a few full screens.
const KEPT: usize = 8192;
/// How the bold and italic bits of a cell, taken together, number the four faces.
const FACE: u32 = flags::BOLD | flags::ITALIC;
const FAINT: f32 = 0.6;

/// What is drawn over the terminal's own cells.
#[derive(Clone, Debug, Default)]
pub struct Over {
    pub has_focus: bool,
    /// Whether a blinking cursor is lit.
    pub is_lit: bool,
    /// What an input method is composing, not typed yet.
    pub composing: String,
}

struct Face {
    name: pango::FontDescription,
    font: Option<pango::Font>,
}

/// A character's glyphs, and how far they are moved to be in the middle of its cells.
struct Placed {
    parts: Vec<(pango::Font, pango::GlyphString, f32)>,
    left: f32,
    /// The one glyph it is in the face's own font, which can go into a run.
    glyph: Option<u32>,
}

#[derive(PartialEq, Eq, Hash)]
struct Key {
    text: String,
    /// Of the cell: its face, and whether it is wide.
    kind: u32,
}

#[derive(Default)]
struct Run {
    glyphs: Vec<u32>,
    start: usize,
    face: u32,
    color: Option<Color>,
}

pub struct Grid {
    context: pango::Context,
    faces: [Face; 4],
    pub scale: f32,
    /// Of a cell, in pixels, as all below.
    width: f32,
    height: f32,
    baseline: f32,
    /// How thick lines under and through text are, and where they start.
    line: f32,
    underline: f32,
    strike: f32,
    placed: RefCell<HashMap<Key, Rc<Placed>>>,
}

impl Grid {
    /// In the given family, or the system's own for terminals without one. `size` is GTK's pixels.
    pub fn new(context: pango::Context, family: &str, size: f32, scale: f32) -> Self {
        // The cells are on whole pixels of the screen, which may be finer than GTK's.
        context.set_round_glyph_positions(false);
        let faces = [0, 1, 2, 3].map(|bits| {
            let family = if family.is_empty() { "monospace" } else { family };
            let mut name = pango::FontDescription::new();
            name.set_family(&format!("{family}, monospace"));
            name.set_absolute_size(f64::from(size) * f64::from(pango::SCALE));
            if bits & flags::BOLD != 0 {
                name.set_weight(pango::Weight::Bold);
            }
            if bits & flags::ITALIC != 0 {
                name.set_style(pango::Style::Italic);
            }
            let font = context.load_font(&name);
            Face { name, font }
        });
        let metrics = context.metrics(Some(&faces[0].name), None);
        let pixels = |units: i32| units as f32 / pango::SCALE as f32 * scale;
        let layout = pango::Layout::new(&context);
        layout.set_font_description(Some(&faces[0].name));
        layout.set_text("0");
        let width = pixels(layout.size().0).round().max(1.0);
        let (above, below) = (pixels(metrics.ascent()), pixels(metrics.descent()));
        let height = pixels(metrics.height()).max(above + below).round().max(1.0);
        let line = pixels(metrics.underline_thickness()).round().max(1.0);
        let baseline = ((height - above - below) / 2.0 + above).round();
        let underline = (baseline - pixels(metrics.underline_position())).round();
        Self {
            context,
            faces,
            scale,
            width,
            height,
            baseline,
            line,
            underline: underline.max(baseline + 1.0).min(height - line),
            strike: (baseline - pixels(metrics.strikethrough_position())).round(),
            placed: RefCell::default(),
        }
    }

    /// Of a cell, in GTK's pixels.
    pub fn cell(&self) -> (f32, f32) {
        (self.width / self.scale, self.height / self.scale)
    }

    fn rect(&self, x: usize, y: usize) -> Rect {
        Rect::new(
            x as f32 * self.width,
            y as f32 * self.height,
            self.width,
            self.height,
        )
    }

    /// With the first cell's corner at the start of `to`.
    pub fn draw(&self, screen: &Screen, to: &gtk::Snapshot, over: &Over) {
        let cols = usize::from(screen.cols);
        if cols == 0 {
            return;
        }
        let p = Painter {
            to,
            scale: self.scale,
        };
        for (y, row) in screen.cells.chunks(cols).enumerate() {
            self.backgrounds(&p, row, y);
        }
        let mut clusters = screen.clusters.iter().peekable();
        for (y, row) in screen.cells.chunks(cols).enumerate() {
            let mut run = Run::default();
            let mut x = 0;
            while x < cols {
                let index = (y * cols + x) as u32;
                while clusters.next_if(|(at, _)| *at < index).is_some() {}
                let cluster = clusters.peek().filter(|(at, _)| *at == index);
                let text = cluster.map(|(_, text)| text.as_str());
                self.glyph(&p, &row[x], text, (x, y), foreground(&row[x]), &mut run);
                x += if row[x].flags & flags::WIDE != 0 { 2 } else { 1 };
            }
            self.flush(&p, &mut run, y);
            self.lines(&p, row, y);
        }
        self.cursor(&p, screen, over);
    }

    fn backgrounds(&self, p: &Painter, row: &[Cell], y: usize) {
        let mut start = 0;
        for part in row.chunk_by(|one, next| background(one) == background(next)) {
            if let Some(color) = background(&part[0]) {
                let mut rect = self.rect(start, y);
                rect.w *= part.len() as f32;
                p.fill(rect, color);
            }
            start += part.len();
        }
    }

    /// Adds a cell to the run, or draws it by itself.
    fn glyph(
        &self,
        p: &Painter,
        cell: &Cell,
        cluster: Option<&str>,
        (x, y): (usize, usize),
        color: Color,
        run: &mut Run,
    ) {
        if cell.codepoint <= 32 || cell.flags & flags::INVISIBLE != 0 {
            return;
        }
        let is_faint = cell.flags & flags::FAINT != 0;
        let color = if is_faint { color.faded(FAINT) } else { color };
        let rect = self.rect(x, y);
        if boxes::is_drawn(cell.codepoint) {
            return boxes::draw(p, cell.codepoint, rect, color, self.scale);
        }
        let mut one = [0; 4];
        let text = match (cluster, char::from_u32(cell.codepoint)) {
            (Some(cluster), _) => cluster,
            (None, Some(c)) => c.encode_utf8(&mut one),
            (None, None) => return,
        };
        let kind = cell.flags & (FACE | flags::WIDE);
        let placed = self.place(text, kind);
        let Some(glyph) = placed.glyph else {
            for (font, glyphs, at) in &placed.parts {
                let point = p.point(rect.x + placed.left + at, rect.y + self.baseline);
                if let Some(node) = gsk::TextNode::new(font, glyphs, &theme::rgba(color), &point) {
                    p.to.append_node(node);
                }
            }
            return;
        };
        let face = kind & FACE;
        let follows = run.start + run.glyphs.len() == x && run.face == face && run.color == Some(color);
        if !follows {
            self.flush(p, run, y);
            (run.start, run.face, run.color) = (x, face, Some(color));
        }
        run.glyphs.push(glyph);
    }

    fn flush(&self, p: &Painter, run: &mut Run, y: usize) {
        let numbers = std::mem::take(&mut run.glyphs);
        let (Some(color), Some(font)) = (run.color, &self.faces[run.face as usize].font) else {
            return;
        };
        if numbers.is_empty() {
            return;
        }
        let mut glyphs = pango::GlyphString::new();
        glyphs.set_size(numbers.len() as i32);
        let width = (self.width / self.scale * pango::SCALE as f32).round() as i32;
        for (info, number) in glyphs.glyph_info_mut().iter_mut().zip(numbers) {
            info.set_glyph(number);
            let geometry = info.geometry_mut();
            geometry.set_width(width);
            geometry.set_x_offset(0);
            geometry.set_y_offset(0);
        }
        let rect = self.rect(run.start, y);
        let point = p.point(rect.x, rect.y + self.baseline);
        if let Some(node) = gsk::TextNode::new(font, &glyphs, &theme::rgba(color), &point) {
            p.to.append_node(node);
        }
    }

    fn place(&self, text: &str, kind: u32) -> Rc<Placed> {
        let key = Key {
            text: text.into(),
            kind,
        };
        if let Some(known) = self.placed.borrow().get(&key) {
            return known.clone();
        }
        let made = Rc::new(self.lay_out(text, kind));
        let mut placed = self.placed.borrow_mut();
        if placed.len() >= KEPT {
            placed.clear();
        }
        placed.insert(key, made.clone());
        made
    }

    fn lay_out(&self, text: &str, kind: u32) -> Placed {
        let face = &self.faces[(kind & FACE) as usize];
        let is_wide = kind & flags::WIDE != 0;
        let room = self.width * if is_wide { 2.0 } else { 1.0 };
        let layout = pango::Layout::new(&self.context);
        layout.set_font_description(Some(&face.name));
        // A sign one cell wide, as ✓ and ⏺, is text in the text's color. Emoji take two.
        let is_sign = !is_wide && !text.is_ascii() && text.chars().count() == 1;
        if is_sign && is_often_a_picture(text) {
            layout.set_text(&format!("{text}\u{FE0E}"));
        } else {
            layout.set_text(text);
        }
        let taken = || layout.size().0 as f32 / pango::SCALE as f32 * self.scale;
        let mut width = taken();
        if width > room * 1.1 {
            // Made to fit rather than cut off, or drawn over the next cell.
            let mut smaller = face.name.clone();
            smaller.set_absolute_size(f64::from(face.name.size()) * f64::from(room / width));
            layout.set_font_description(Some(&smaller));
            width = taken();
        }
        let mut at = 0.0;
        let mut parts = Vec::new();
        for run in layout
            .line_readonly(0)
            .map(|line| line.runs())
            .unwrap_or_default()
        {
            let glyphs = run.glyph_string();
            let taken = glyphs.width() as f32 / pango::SCALE as f32 * self.scale;
            parts.push((run.item().analysis().font(), glyphs, at));
            at += taken;
        }
        let glyph = match &parts[..] {
            [(font, glyphs, _)] if !is_wide && face.font.as_ref() == Some(font) => {
                match glyphs.glyph_info() {
                    [one] if one.geometry().x_offset() == 0 && one.geometry().y_offset() == 0 => {
                        Some(one.glyph())
                    }
                    _ => None,
                }
            }
            _ => None,
        };
        Placed {
            parts,
            left: ((room - width) / 2.0).round(),
            glyph,
        }
    }

    fn lines(&self, p: &Painter, row: &[Cell], y: usize) {
        for (x, cell) in row.iter().enumerate() {
            let kind = (cell.flags & flags::UNDERLINE) >> flags::UNDERLINE.trailing_zeros();
            let is_struck = cell.flags & flags::STRIKETHROUGH != 0;
            if kind == 0 && !is_struck {
                continue;
            }
            let (area, line) = (self.rect(x, y), self.line);
            let color = foreground(cell);
            let color = if cell.flags & flags::FAINT != 0 {
                color.faded(FAINT)
            } else {
                color
            };
            let fill = |left: f32, top: f32, width: f32| p.fill(Rect::new(left, top, width, line), color);
            if is_struck {
                fill(area.x, area.y + self.strike, area.w);
            }
            let top = area.y + self.underline;
            match kind {
                0 => {}
                2 => {
                    fill(area.x, (top + line).min(area.bottom() - line), area.w);
                    fill(area.x, top - line, area.w);
                }
                3 => {
                    // Up on the first half of each cell and down on the other.
                    let (low, high) = (area.bottom() - line, top - line);
                    let points = [(area.x, low), (area.x + area.w / 2.0, high), (area.right(), low)];
                    p.lines(&points, line, color);
                }
                4 | 5 => {
                    let count = if kind == 4 { 4 } else { 2 };
                    let step = area.w / count as f32;
                    for part in 0..count {
                        fill(area.x + part as f32 * step, top, (step * 0.6).max(1.0));
                    }
                }
                _ => fill(area.x, top, area.w),
            }
        }
    }

    fn cursor(&self, p: &Painter, screen: &Screen, over: &Over) {
        let Some(cursor) = screen.cursor else { return };
        let (x, y) = (usize::from(cursor.x), usize::from(cursor.y));
        let index = y * usize::from(screen.cols) + x;
        let Some(cell) = screen.cells.get(index) else {
            return;
        };
        let mut area = self.rect(x, y);
        if !over.composing.is_empty() {
            return self.composition(p, &over.composing, area);
        }
        if cell.flags & flags::WIDE != 0 {
            area.w *= 2.0;
        }
        let bar = (2.0 * self.scale).round().max(1.0);
        if !over.has_focus {
            return p.outline(area, self.line, theme::CURSOR.faded(FAINT));
        }
        if !over.is_lit {
            return;
        }
        match cursor.style {
            cursors::BAR => p.fill(Rect { w: bar, ..area }, theme::CURSOR),
            cursors::UNDERLINE => {
                let low = Rect::new(area.x, area.bottom() - bar, area.w, bar);
                p.fill(low, theme::CURSOR);
            }
            cursors::HOLLOW => p.outline(area, self.line, theme::CURSOR),
            _ => {
                p.fill(area, theme::CURSOR);
                // The character under it, in the color behind it.
                let mut under = *cell;
                under.flags &= FACE | flags::WIDE;
                let cluster = screen.clusters.iter().find(|(at, _)| *at as usize == index);
                let text = cluster.map(|(_, text)| text.as_str());
                let mut run = Run::default();
                self.glyph(p, &under, text, (x, y), theme::TERMINAL, &mut run);
                self.flush(p, &mut run, y);
            }
        }
    }

    fn composition(&self, p: &Painter, text: &str, cell: Rect) {
        let layout = pango::Layout::new(&self.context);
        layout.set_font_description(Some(&self.faces[0].name));
        layout.set_text(text);
        let pixels = |units: i32| units as f32 / pango::SCALE as f32 * self.scale;
        let taken = pixels(layout.size().0).ceil();
        let bar = (2.0 * self.scale).round();
        let behind = Rect {
            w: taken + bar,
            ..cell
        };
        p.fill(behind, theme::TERMINAL);
        p.to.save();
        p.to.translate(&p.point(cell.x, cell.y + self.baseline - pixels(layout.baseline())));
        p.to.append_layout(&layout, &theme::rgba(theme::TERMINAL_TEXT));
        p.to.restore();
        let under = Rect::new(cell.x, cell.y + self.underline, taken, self.line);
        p.fill(under, theme::CURSOR);
        p.fill(Rect::new(cell.x + taken, cell.y, bar, cell.h), theme::CURSOR);
    }
}

/// Whether fonts for emoji may have it, and one cell of it is asked to be text.
fn is_often_a_picture(text: &str) -> bool {
    text.chars()
        .all(|c| matches!(u32::from(c), 0x203C..=0x3299 | 0x1F000..=0x1FAFF))
}

fn foreground(cell: &Cell) -> Color {
    let given = |argb: u32, usual: Color| if argb == 0 { usual } else { Color(argb) };
    if cell.flags & flags::INVERSE != 0 {
        given(cell.background, theme::TERMINAL)
    } else {
        given(cell.foreground, theme::TERMINAL_TEXT)
    }
}

/// `None` where it is the terminal's own.
fn background(cell: &Cell) -> Option<Color> {
    if cell.flags & flags::SELECTED != 0 {
        return Some(theme::SELECTION);
    }
    if cell.flags & flags::INVERSE != 0 {
        return Some(match cell.foreground {
            0 => theme::TERMINAL_TEXT,
            argb => Color(argb),
        });
    }
    (cell.background != 0).then_some(Color(cell.background))
}
