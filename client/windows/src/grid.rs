//! Draws a terminal's screen. Text in the terminal's own font goes out a run at a time, with the
//! numbers of its glyphs kept; what that font lacks is laid out by DirectWrite, and kept too.

use std::{cell::RefCell, collections::HashMap, mem::ManuallyDrop};

use agentterm_desktop::{boxes, rect::Rect};
use agentterm_model::{
    Cell, Cursor, Screen,
    cursors::{BAR, HOLLOW, UNDERLINE},
    flags,
};
use windows::{
    Win32::Graphics::{Direct2D::*, DirectWrite::*},
    core::{HSTRING, Result, w},
};
use windows_numerics::Vector2;

use crate::{
    draw::{Renderer, installed},
    theme::{self, Color},
};

pub const FAMILIES: [&str; 4] = ["Cascadia Mono", "Cascadia Code", "Consolas", "Courier New"];
/// More characters of other fonts than are on a few full screens.
const LAYOUTS_KEPT: usize = 4096;
/// How the bold and italic bits of a cell, taken together, number the four faces.
const FACE_BITS: u32 = flags::BOLD | flags::ITALIC;

struct Face {
    face: IDWriteFontFace,
    glyphs: RefCell<HashMap<u32, u16>>,
}

/// Text in another font, and how far it is moved to stand on the line and in its cells.
struct Placed {
    layout: IDWriteTextLayout,
    offset: Vector2,
}

pub struct Grid {
    family: HSTRING,
    faces: Vec<Face>,
    /// The size of the font in pixels.
    size: f32,
    pub cell_width: f32,
    pub cell_height: f32,
    baseline: f32,
    /// Of lines under and through text.
    line: f32,
    underline: f32,
    strike: f32,
    scale: f32,
    layouts: RefCell<HashMap<(String, u32), Placed>>,
}

/// A run of cells drawn at once.
#[derive(Default)]
struct Run {
    glyphs: Vec<u16>,
    start: usize,
    face: usize,
    color: Option<Color>,
}

/// What is drawn over the terminal's own cells.
pub struct Over<'a> {
    pub has_focus: bool,
    /// Whether a blinking cursor is lit.
    pub is_lit: bool,
    /// What an input method is composing, not typed yet.
    pub composing: &'a str,
}

impl Grid {
    /// Of `family`, or of the usual one when that is empty or gone.
    pub fn new(renderer: &Renderer, family: &str, size: f32, scale: f32) -> Result<Self> {
        let wanted: Vec<&str> = [family]
            .into_iter()
            .filter(|family| !family.is_empty())
            .chain(FAMILIES)
            .collect();
        let family = installed(&renderer.write, &wanted)?;
        let mut metrics = DWRITE_FONT_METRICS::default();
        let mut advance = DWRITE_GLYPH_METRICS::default();
        let mut faces = Vec::new();
        // SAFETY: valid places for the results.
        unsafe {
            let mut fonts = None;
            renderer.write.GetSystemFontCollection(&mut fonts, false)?;
            let fonts = fonts.unwrap();
            let (mut index, mut exists) = (0, false.into());
            fonts.FindFamilyName(&family, &mut index, &mut exists)?;
            let found = fonts.GetFontFamily(index)?;
            for bits in 0..4 {
                let (weight, slant) = weight_and_slant(bits);
                let font = found.GetFirstMatchingFont(weight, DWRITE_FONT_STRETCH_NORMAL, slant)?;
                faces.push(Face {
                    face: font.CreateFontFace()?,
                    glyphs: RefCell::default(),
                });
            }
            let face = &faces[0].face;
            face.GetMetrics(&mut metrics);
            let mut glyph = 0;
            face.GetGlyphIndices(&u32::from('0'), 1, &mut glyph)?;
            face.GetDesignGlyphMetrics(&glyph, 1, &mut advance, false)?;
        }
        let size = (size * scale).round();
        let pixels = |units: f32| units * size / f32::from(metrics.designUnitsPerEm);
        let (above, below) = (pixels(metrics.ascent.into()), pixels(metrics.descent.into()));
        let cell_height = (above + below + pixels(metrics.lineGap.into())).round().max(1.0);
        let line = pixels(metrics.underlineThickness.into()).round().max(1.0);
        let baseline = ((cell_height - above - below) / 2.0 + above).round();
        Ok(Self {
            family,
            faces,
            size,
            cell_width: pixels(advance.advanceWidth as f32).round().max(1.0),
            cell_height,
            baseline,
            line,
            underline: (baseline - pixels(metrics.underlinePosition.into()))
                .round()
                .clamp(baseline + 1.0, cell_height - line),
            strike: (baseline - pixels(metrics.strikethroughPosition.into())).round(),
            scale,
            layouts: RefCell::default(),
        })
    }

    fn cell(&self, at: (f32, f32), x: usize, y: usize) -> Rect {
        Rect::new(
            at.0 + x as f32 * self.cell_width,
            at.1 + y as f32 * self.cell_height,
            self.cell_width,
            self.cell_height,
        )
    }

    /// The cell the cursor is in, for an input method's own window.
    pub fn cursor_cell(&self, at: (f32, f32), cursor: Cursor) -> Rect {
        self.cell(at, cursor.x.into(), cursor.y.into())
    }

    pub fn draw(&self, to: &Renderer, screen: &Screen, at: (f32, f32), over: &Over) -> Result<()> {
        let cols = usize::from(screen.cols);
        if cols == 0 {
            return Ok(());
        }
        let mut clusters = screen.clusters.iter().peekable();
        for (y, row) in screen.cells.chunks(cols).enumerate() {
            self.backgrounds(to, row, at, y);
            let mut run = Run::default();
            let mut x = 0;
            while x < row.len() {
                let cell = &row[x];
                let index = (y * cols + x) as u32;
                while clusters.next_if(|(known, _)| *known < index).is_some() {}
                let cluster = clusters.next_if(|(known, _)| *known == index);
                let cluster = cluster.map(|(_, text)| text.as_str());
                self.glyph(to, cell, cluster, at, (x, y), &mut run)?;
                x += if cell.flags & flags::WIDE != 0 { 2 } else { 1 };
            }
            self.flush(to, &mut run, at, y);
            self.lines(to, row, at, y);
        }
        if let Some(cursor) = screen.cursor {
            self.cursor(to, screen, cursor, at, over)?;
        }
        Ok(())
    }

    fn backgrounds(&self, to: &Renderer, row: &[Cell], at: (f32, f32), y: usize) {
        let mut start = 0;
        while start < row.len() {
            let color = background(&row[start]);
            let same = row[start..].iter().take_while(|cell| background(cell) == color);
            let end = start + same.count();
            if let Some(color) = color {
                let first = self.cell(at, start, y);
                let width = (end - start) as f32 * self.cell_width;
                to.fill(Rect::new(first.x, first.y, width, first.h), color);
            }
            start = end;
        }
    }

    /// Adds a cell to the run, or draws it by itself.
    fn glyph(
        &self,
        to: &Renderer,
        cell: &Cell,
        cluster: Option<&str>,
        at: (f32, f32),
        (x, y): (usize, usize),
        run: &mut Run,
    ) -> Result<()> {
        if cell.flags & flags::INVISIBLE != 0 || cell.codepoint <= 32 && cluster.is_none() {
            return Ok(());
        }
        let color = foreground(cell);
        let is_wide = cell.flags & flags::WIDE != 0;
        if cluster.is_none() && boxes::is_drawn(cell.codepoint) {
            boxes::draw(to, cell.codepoint, self.cell(at, x, y), color, self.scale);
            return Ok(());
        }
        let face = (cell.flags & FACE_BITS) as usize;
        let glyph = match cluster {
            None if !is_wide => self.glyph_number(face, cell.codepoint)?,
            _ => 0,
        };
        if glyph == 0 {
            let mut one = [0; 4];
            let text = match (cluster, char::from_u32(cell.codepoint)) {
                (Some(text), _) => text,
                (None, Some(character)) => character.encode_utf8(&mut one),
                (None, None) => return Ok(()),
            };
            return self.other_font(to, text, cell.flags, self.cell(at, x, y), color);
        }
        let follows = run.start + run.glyphs.len() == x;
        if !run.glyphs.is_empty() && !(follows && run.face == face && run.color == Some(color)) {
            self.flush(to, run, at, y);
        }
        if run.glyphs.is_empty() {
            (run.start, run.face, run.color) = (x, face, Some(color));
        }
        run.glyphs.push(glyph);
        Ok(())
    }

    /// 0 when the font has none.
    fn glyph_number(&self, face: usize, codepoint: u32) -> Result<u16> {
        let face = &self.faces[face];
        if let Some(glyph) = face.glyphs.borrow().get(&codepoint) {
            return Ok(*glyph);
        }
        let mut glyph = 0;
        // SAFETY: one number in, one out.
        unsafe { face.face.GetGlyphIndices(&codepoint, 1, &mut glyph)? };
        face.glyphs.borrow_mut().insert(codepoint, glyph);
        Ok(glyph)
    }

    fn flush(&self, to: &Renderer, run: &mut Run, at: (f32, f32), y: usize) {
        let Some(color) = run.color.take() else { return };
        let first = self.cell(at, run.start, y);
        let advances = vec![self.cell_width; run.glyphs.len()];
        let mut glyphs = DWRITE_GLYPH_RUN {
            fontFace: ManuallyDrop::new(Some(self.faces[run.face].face.clone())),
            fontEmSize: self.size,
            glyphCount: run.glyphs.len() as u32,
            glyphIndices: run.glyphs.as_ptr(),
            glyphAdvances: advances.as_ptr(),
            ..Default::default()
        };
        let origin = Vector2 {
            x: first.x,
            y: first.y + self.baseline,
        };
        // SAFETY: the glyphs and advances outlive the call; the face is let go once, after it.
        unsafe {
            to.context.DrawGlyphRun(
                origin,
                &glyphs,
                None,
                to.paint(color),
                DWRITE_MEASURING_MODE_NATURAL,
            );
            ManuallyDrop::drop(&mut glyphs.fontFace);
        }
        run.glyphs.clear();
    }

    fn other_font(&self, to: &Renderer, text: &str, flags: u32, cell: Rect, color: Color) -> Result<()> {
        // A sign one cell wide, as ✓ and ⏺, is text in the text's color. Emoji take two.
        let is_picture = flags & flags::WIDE != 0;
        let key = (text.to_owned(), flags & (FACE_BITS | flags::WIDE));
        let mut layouts = self.layouts.borrow_mut();
        if layouts.len() >= LAYOUTS_KEPT {
            layouts.clear();
        }
        let placed = match layouts.entry(key) {
            std::collections::hash_map::Entry::Occupied(known) => known.into_mut(),
            std::collections::hash_map::Entry::Vacant(new) => new.insert(self.place(to, text, flags)?),
        };
        let origin = Vector2 {
            x: cell.x + placed.offset.x,
            y: cell.y + placed.offset.y,
        };
        // SAFETY: a plain call.
        unsafe {
            to.context.DrawTextLayout(
                origin,
                &placed.layout,
                to.paint(color),
                if is_picture {
                    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT
                } else {
                    D2D1_DRAW_TEXT_OPTIONS_NONE
                },
            );
        }
        Ok(())
    }

    fn place(&self, to: &Renderer, text: &str, flags: u32) -> Result<Placed> {
        let room = if flags & flags::WIDE != 0 { 2.0 } else { 1.0 } * self.cell_width;
        let text: Vec<u16> = text.encode_utf16().collect();
        let (weight, slant) = weight_and_slant(flags & FACE_BITS);
        let lay = |size: f32| -> Result<(IDWriteTextLayout, f32, f32)> {
            // SAFETY: valid places for the results.
            unsafe {
                let (family, stretch) = (&self.family, DWRITE_FONT_STRETCH_NORMAL);
                let format =
                    to.write
                        .CreateTextFormat(family, None, weight, slant, stretch, size, w!("en-us"))?;
                format.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
                let layout = to.write.CreateTextLayout(&text, &format, 10_000.0, 10_000.0)?;
                let mut metrics = DWRITE_TEXT_METRICS::default();
                layout.GetMetrics(&mut metrics)?;
                let (mut line, mut count) = ([DWRITE_LINE_METRICS::default()], 0);
                _ = layout.GetLineMetrics(Some(&mut line), &mut count);
                Ok((layout, metrics.width, line[0].baseline))
            }
        };
        let (mut layout, mut width, mut baseline) = lay(self.size)?;
        if width > room * 1.02 {
            // Made to fit rather than cut off, or drawn over the next cell.
            (layout, width, baseline) = lay((self.size * room / width).max(1.0))?;
        }
        let offset = Vector2 {
            x: ((room - width) / 2.0).round(),
            y: self.baseline - baseline,
        };
        Ok(Placed { layout, offset })
    }

    fn lines(&self, to: &Renderer, row: &[Cell], at: (f32, f32), y: usize) {
        for (x, cell) in row.iter().enumerate() {
            let kind = (cell.flags & flags::UNDERLINE) / (flags::UNDERLINE & flags::UNDERLINE.wrapping_neg());
            let is_struck = cell.flags & flags::STRIKETHROUGH != 0;
            if kind == 0 && !is_struck {
                continue;
            }
            let color = foreground(cell);
            let area = self.cell(at, x, y);
            if is_struck {
                to.fill(Rect::new(area.x, area.y + self.strike, area.w, self.line), color);
            }
            let top = area.y + self.underline;
            let under = |top: f32| to.fill(Rect::new(area.x, top, area.w, self.line), color);
            match kind {
                0 => {}
                2 => {
                    under((top + self.line).min(area.bottom() - self.line));
                    under(top - self.line);
                }
                3 => {
                    // Up on the first half of each cell and down on the other.
                    let (low, high) = (area.bottom() - self.line, top - self.line);
                    let half = area.x + area.w / 2.0;
                    to.line((area.x, low), (half, high), self.line, color);
                    to.line((half, high), (area.right(), low), self.line, color);
                }
                4 | 5 => {
                    let parts = if kind == 4 { 4 } else { 2 };
                    let step = area.w / parts as f32;
                    for part in 0..parts {
                        let from = area.x + part as f32 * step;
                        to.fill(Rect::new(from, top, (step * 0.6).max(1.0), self.line), color);
                    }
                }
                _ => under(top),
            }
        }
    }

    fn cursor(
        &self,
        to: &Renderer,
        screen: &Screen,
        cursor: Cursor,
        at: (f32, f32),
        over: &Over,
    ) -> Result<()> {
        let (x, y) = (usize::from(cursor.x), usize::from(cursor.y));
        let mut area = self.cell(at, x, y);
        if !over.composing.is_empty() {
            let mut end = area.x;
            for character in over.composing.chars() {
                let is_wide = u32::from(character) >= 0x1100 && self.glyph_number(0, character.into())? == 0;
                let flags = if is_wide { flags::WIDE } else { 0 };
                let width = self.cell_width * if is_wide { 2.0 } else { 1.0 };
                let place = Rect::new(end, area.y, width, area.h);
                to.fill(place, theme::TERMINAL);
                let mut one = [0; 4];
                let text = character.encode_utf8(&mut one);
                self.other_font(to, text, flags, place, theme::TERMINAL_TEXT)?;
                to.fill(
                    Rect::new(end, area.y + self.underline, width, self.line),
                    theme::CURSOR,
                );
                end += width;
            }
            to.fill(
                Rect::new(end, area.y, (2.0 * self.scale).round(), area.h),
                theme::CURSOR,
            );
            return Ok(());
        }
        let Some(cell) = screen.cells.get(y * usize::from(screen.cols) + x) else {
            return Ok(());
        };
        if cell.flags & flags::WIDE != 0 {
            area.w *= 2.0;
        }
        let bar = (2.0 * self.scale).round().max(1.0);
        match cursor.style {
            _ if !over.has_focus => to.outline(area, 0.0, self.line, theme::CURSOR.faded(0.7)),
            _ if !over.is_lit => {}
            BAR => to.fill(Rect::new(area.x, area.y, bar, area.h), theme::CURSOR),
            UNDERLINE => to.fill(Rect::new(area.x, area.bottom() - bar, area.w, bar), theme::CURSOR),
            HOLLOW => to.outline(area, 0.0, self.line, theme::CURSOR),
            _ => {
                to.fill(area, theme::CURSOR);
                // The character under it, in the color behind it.
                let under = Cell {
                    foreground: theme::TERMINAL.0,
                    flags: cell.flags & (FACE_BITS | flags::WIDE),
                    ..*cell
                };
                let index = (y * usize::from(screen.cols) + x) as u32;
                let cluster = screen.clusters.iter().find(|(known, _)| *known == index);
                let mut run = Run::default();
                let cluster = cluster.map(|(_, text)| text.as_str());
                self.glyph(to, &under, cluster, at, (x, y), &mut run)?;
                self.flush(to, &mut run, at, y);
            }
        }
        Ok(())
    }
}

fn weight_and_slant(bits: u32) -> (DWRITE_FONT_WEIGHT, DWRITE_FONT_STYLE) {
    let weight = if bits & flags::BOLD != 0 {
        DWRITE_FONT_WEIGHT_BOLD
    } else {
        DWRITE_FONT_WEIGHT_NORMAL
    };
    let slant = if bits & flags::ITALIC != 0 {
        DWRITE_FONT_STYLE_ITALIC
    } else {
        DWRITE_FONT_STYLE_NORMAL
    };
    (weight, slant)
}

fn or(color: u32, own: Color) -> Color {
    if color == 0 { own } else { Color(color) }
}

fn foreground(cell: &Cell) -> Color {
    let color = if cell.flags & flags::INVERSE != 0 {
        or(cell.background, theme::TERMINAL)
    } else {
        or(cell.foreground, theme::TERMINAL_TEXT)
    };
    if cell.flags & flags::FAINT != 0 {
        color.faded(0.6)
    } else {
        color
    }
}

/// `None` where it is the terminal's own.
fn background(cell: &Cell) -> Option<Color> {
    if cell.flags & flags::SELECTED != 0 {
        Some(theme::SELECTION)
    } else if cell.flags & flags::INVERSE != 0 {
        Some(or(cell.foreground, theme::TERMINAL_TEXT))
    } else {
        (cell.background != 0).then_some(Color(cell.background))
    }
}
