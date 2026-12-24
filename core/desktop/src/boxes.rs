//! Lines, blocks and arrows that have to meet across cells, drawn to the pixel. A font's own leave
//! gaps wherever a cell is not exactly as it was designed.

use crate::{rect::Rect, theme::Color};

/// What draws them: each app's own.
pub trait Canvas {
    fn fill(&self, rect: Rect, color: Color);
    fn line(&self, from: (f32, f32), to: (f32, f32), width: f32, color: Color);
    /// From one point to another, by way of the corner `by`.
    fn curve(&self, from: (f32, f32), by: (f32, f32), to: (f32, f32), width: f32, color: Color);
    fn shape(&self, points: &[(f32, f32)], color: Color);
}

/// What each character of U+2500..U+2580 has going up, right, down and left, two bits each: nothing,
/// a light line, a heavy or a double one. From the characters' Unicode names; none for the dashed,
/// round and slanted ones, which are drawn apart.
#[rustfmt::skip]
const ARMS: [u8; 128] = [
    0x44, 0x88, 0x11, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x14, 0x18, 0x24, 0x28,
    0x50, 0x90, 0x60, 0xA0, 0x05, 0x09, 0x06, 0x0A, 0x41, 0x81, 0x42, 0x82, 0x15, 0x19, 0x16, 0x25,
    0x26, 0x1A, 0x29, 0x2A, 0x51, 0x91, 0x52, 0x61, 0x62, 0x92, 0xA1, 0xA2, 0x54, 0x94, 0x58, 0x98,
    0x64, 0xA4, 0x68, 0xA8, 0x45, 0x85, 0x49, 0x89, 0x46, 0x86, 0x4A, 0x8A, 0x55, 0x95, 0x59, 0x99,
    0x56, 0x65, 0x66, 0x96, 0x5A, 0xA5, 0x69, 0x9A, 0xA9, 0xA6, 0x6A, 0xAA, 0x00, 0x00, 0x00, 0x00,
    0xCC, 0x33, 0x1C, 0x34, 0x3C, 0xD0, 0x70, 0xF0, 0x0D, 0x07, 0x0F, 0xC1, 0x43, 0xC3, 0x1D, 0x37,
    0x3F, 0xD1, 0x73, 0xF3, 0xDC, 0x74, 0xFC, 0xCD, 0x47, 0xCF, 0xDD, 0x77, 0xFF, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x40, 0x01, 0x04, 0x10, 0x80, 0x02, 0x08, 0x20, 0x48, 0x21, 0x84, 0x12,
];
const HEAVY: u8 = 2;
const DOUBLE: u8 = 3;

pub fn is_drawn(codepoint: u32) -> bool {
    matches!(codepoint, 0x2500..=0x259F | 0xE0B0..=0xE0B3)
}

pub fn draw(to: &impl Canvas, codepoint: u32, cell: Rect, color: Color, scale: f32) {
    let light = (scale * 1.1).round().max(1.0);
    match codepoint {
        0x2504..=0x250B | 0x254C..=0x254F => dashes(to, codepoint, cell, color, light),
        0x256D..=0x2570 => arc(to, codepoint, cell, color, light),
        0x2571..=0x2573 => slants(to, codepoint, cell, color, light),
        0x2500..=0x257F => lines(to, ARMS[(codepoint - 0x2500) as usize], cell, color, light),
        0x2580..=0x259F => blocks(to, codepoint, cell, color),
        _ => arrow(to, codepoint, cell, color, light),
    }
}

/// The middle line of a cell, as thick as asked and on whole pixels.
fn middle(start: f32, size: f32, thickness: f32) -> f32 {
    (start + (size - thickness) / 2.0).round()
}

fn lines(to: &impl Canvas, arms: u8, cell: Rect, color: Color, light: f32) {
    let [up, right, down, left] = [0, 2, 4, 6].map(|shift| arms >> shift & 3);
    let (x, y) = (middle(cell.x, cell.w, light), middle(cell.y, cell.h, light));
    // How thick a line of this weight is, and where it starts beside the light one in the middle.
    let span = |weight: u8| {
        let thick = if weight == HEAVY { light * 2.0 } else { light };
        (-((thick - light) / 2.0).round(), thick)
    };
    // `before` and `after` are the arms across it, on the side of the lower and of the higher
    // coordinate; `opposite` is the one it goes on in.
    let arm = |weight: u8, is_level: bool, is_forward: bool, before: u8, after: u8, opposite: u8| {
        if weight == 0 {
            return;
        }
        let (start, end, across, along) = if is_level {
            (cell.x, cell.right(), y, x)
        } else {
            (cell.y, cell.bottom(), x, y)
        };
        // From the edge of the cell up to and with a line `at` this far from the middle.
        let part = |offset: f32, thick: f32, at: f32, at_thick: f32| {
            let (from, until) = if is_forward {
                (along + at, end)
            } else {
                (start, along + at + at_thick)
            };
            let length = until - from;
            to.fill(
                if is_level {
                    Rect::new(from, across + offset, length, thick)
                } else {
                    Rect::new(across + offset, from, thick, length)
                },
                color,
            );
        };
        let outward = if is_forward { light } else { -light };
        if weight != DOUBLE {
            let (offset, thick) = span(weight);
            let (at, at_thick) = match (before == DOUBLE, after == DOUBLE) {
                // Up to the near one of the two it meets, or through both.
                (true, true) if opposite == 0 => (outward, light),
                (false, false) => span(before.max(after)),
                (true, true) => (0.0, light),
                // Up to the far one, whose corner it is.
                _ => (-outward, light),
            };
            return part(offset, thick, at, at_thick);
        }
        for (offset, near, far) in [(-light, before, after), (light, after, before)] {
            // Each of the two turns the corner by itself: inside with a line on its own side,
            // outside with one only on the other.
            let at = match (near, far) {
                (DOUBLE, _) => outward,
                (0, DOUBLE) => -outward,
                _ => 0.0,
            };
            part(offset, light, at, light);
        }
    };
    arm(up, false, false, left, right, down);
    arm(down, false, true, left, right, up);
    arm(left, true, false, up, down, right);
    arm(right, true, true, up, down, left);
}

fn dashes(to: &impl Canvas, codepoint: u32, cell: Rect, color: Color, light: f32) {
    let index = codepoint - 0x2504;
    let count = match codepoint {
        0x2504..=0x2507 => 3,
        0x2508..=0x250B => 4,
        _ => 2,
    };
    let thick = if index.is_multiple_of(2) {
        light
    } else {
        light * 2.0
    };
    let is_level = index & 2 == 0;
    let length = if is_level { cell.w } else { cell.h };
    let step = length / count as f32;
    let gap = (step * 0.35).round().max(1.0);
    for i in 0..count {
        let from = (i as f32 * step + gap / 2.0).round();
        let size = (step - gap).round().max(1.0);
        to.fill(
            if is_level {
                Rect::new(cell.x + from, middle(cell.y, cell.h, thick), size, thick)
            } else {
                Rect::new(middle(cell.x, cell.w, thick), cell.y + from, thick, size)
            },
            color,
        );
    }
}

fn arc(to: &impl Canvas, codepoint: u32, cell: Rect, color: Color, light: f32) {
    let x = middle(cell.x, cell.w, light) + light / 2.0;
    let y = middle(cell.y, cell.h, light) + light / 2.0;
    // Short of the edge, where the next cell's line begins.
    let radius = cell.w.min(cell.h) / 2.0 - light;
    let (across, down) = match codepoint {
        0x256D => (1.0, 1.0),
        0x256E => (-1.0, 1.0),
        0x256F => (-1.0, -1.0),
        _ => (1.0, -1.0),
    };
    let side = if across > 0.0 { cell.right() } else { cell.x };
    let end = if down > 0.0 { cell.bottom() } else { cell.y };
    let (from, to_) = ((x, y + down * radius), (x + across * radius, y));
    let half = light / 2.0;
    let upright = Rect::new(x - half, from.1.min(end), light, (end - from.1).abs());
    let level = Rect::new(to_.0.min(side), y - half, (side - to_.0).abs(), light);
    to.fill(upright, color);
    to.fill(level, color);
    to.curve(from, (x, y), to_, light, color);
}

fn slants(to: &impl Canvas, codepoint: u32, cell: Rect, color: Color, light: f32) {
    if codepoint != 0x2572 {
        to.line((cell.right(), cell.y), (cell.x, cell.bottom()), light, color);
    }
    if codepoint != 0x2571 {
        to.line((cell.x, cell.y), (cell.right(), cell.bottom()), light, color);
    }
}

fn blocks(to: &impl Canvas, codepoint: u32, cell: Rect, color: Color) {
    let part = |x: f32, y: f32, w: f32, h: f32| {
        let (left, top) = ((cell.x + cell.w * x).round(), (cell.y + cell.h * y).round());
        let (right, bottom) = (
            (cell.x + cell.w * (x + w)).round(),
            (cell.y + cell.h * (y + h)).round(),
        );
        to.fill(Rect::new(left, top, right - left, bottom - top), color);
    };
    match codepoint {
        0x2580 => part(0.0, 0.0, 1.0, 0.5),
        0x2581..=0x2588 => {
            let height = (codepoint - 0x2580) as f32 / 8.0;
            part(0.0, 1.0 - height, 1.0, height);
        }
        0x2589..=0x258F => part(0.0, 0.0, (0x2590 - codepoint) as f32 / 8.0, 1.0),
        0x2590 => part(0.5, 0.0, 0.5, 1.0),
        0x2591..=0x2593 => to.fill(cell, color.faded((codepoint - 0x2590) as f32 * 0.25)),
        0x2594 => part(0.0, 0.0, 1.0, 0.125),
        0x2595 => part(0.875, 0.0, 0.125, 1.0),
        _ => {
            // Which quarters are filled: upper left, upper right, lower left, lower right.
            const QUARTERS: [u8; 10] = [
                0b0100, 0b1000, 0b0001, 0b1101, 0b1001, 0b0111, 0b1011, 0b0010, 0b0110, 0b1110,
            ];
            let filled = QUARTERS[(codepoint - 0x2596) as usize];
            for quarter in (0..4).filter(|quarter| filled >> quarter & 1 == 1) {
                part((quarter % 2) as f32 * 0.5, (quarter / 2) as f32 * 0.5, 0.5, 0.5);
            }
        }
    }
}

/// The separators of status lines (Powerline).
fn arrow(to: &impl Canvas, codepoint: u32, cell: Rect, color: Color, light: f32) {
    let is_right = codepoint < 0xE0B2;
    let (base, tip) = if is_right {
        (cell.x, cell.right())
    } else {
        (cell.right(), cell.x)
    };
    let points = [
        (base, cell.y),
        (tip, cell.y + cell.h / 2.0),
        (base, cell.bottom()),
    ];
    if codepoint.is_multiple_of(2) {
        return to.shape(&points, color);
    }
    to.line(points[0], points[1], light, color);
    to.line(points[1], points[2], light, color);
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;

    use super::*;

    /// Keeps what is filled.
    #[derive(Default)]
    struct Filled(RefCell<Vec<Rect>>);

    impl Canvas for Filled {
        fn fill(&self, rect: Rect, _color: Color) {
            self.0.borrow_mut().push(rect);
        }
        fn line(&self, _from: (f32, f32), _to: (f32, f32), _width: f32, _color: Color) {}
        fn curve(&self, _from: (f32, f32), _by: (f32, f32), _to: (f32, f32), _width: f32, _color: Color) {}
        fn shape(&self, _points: &[(f32, f32)], _color: Color) {}
    }

    const CELL: Rect = Rect::new(16.0, 32.0, 8.0, 16.0);

    fn covers(character: char, at: (f32, f32)) -> bool {
        let canvas = Filled::default();
        draw(&canvas, character as u32, CELL, Color::rgb(0), 1.0);
        canvas.0.into_inner().iter().any(|rect| rect.contains(at))
    }

    #[test]
    fn lines_reach_the_edges_of_their_cell() {
        let (left, right) = ((CELL.x, 40.0), (CELL.right() - 1.0, 40.0));
        let (top, bottom) = ((20.0, CELL.y), (20.0, CELL.bottom() - 1.0));
        for (character, reached) in [
            ('─', [true, true, false, false]),
            ('│', [false, false, true, true]),
            ('┌', [false, true, false, true]),
            ('┼', [true; 4]),
            ('━', [true, true, false, false]),
        ] {
            let found = [left, right, top, bottom].map(|at| covers(character, at));
            assert_eq!(found, reached, "{character}");
        }
    }

    #[test]
    fn blocks_fill_their_part() {
        let corners = [(17.0, 33.0), (23.0, 33.0), (17.0, 47.0), (23.0, 47.0)];
        for (character, filled) in [
            ('█', [true; 4]),
            ('▀', [true, true, false, false]),
            ('▌', [true, false, true, false]),
            ('▚', [true, false, false, true]),
        ] {
            assert_eq!(corners.map(|at| covers(character, at)), filled, "{character}");
        }
    }
}
