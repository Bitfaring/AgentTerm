//! A screen's changed rows as a `frame` message: each row as runs of one style (DESIGN section 9).

use at_proto::{Color, Cursor, FrameHeader, FrameWriter, Run};
use at_session::Screen;
use at_vt::{CELL_SELECTED, CELL_WIDE, CELL_WIDE_TAIL, Cell, Frame};

/// Buffers kept between frames.
#[derive(Default)]
pub struct Scratch {
    text: String,
    runs: Vec<(usize, usize, Style)>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct Style {
    foreground: Color,
    background: Color,
    flags: u16,
    wide: bool,
    /// A cell of several code points: a run of its own.
    cluster: bool,
}

/// Flags that are not style: width travels as `wide`, and the window's selection is its own.
const NOT_STYLE: u16 = CELL_WIDE | CELL_WIDE_TAIL | CELL_SELECTED;

fn style(cell: &Cell, frame: &Frame) -> Style {
    Style {
        foreground: if cell.fg == frame.foreground {
            Color::Default
        } else {
            Color::Rgb(cell.fg)
        },
        background: if cell.bg == frame.background {
            Color::Default
        } else {
            Color::Rgb(cell.bg)
        },
        flags: cell.flags & !NOT_STYLE,
        wide: cell.flags & CELL_WIDE != 0,
        cluster: cell.extra != 0,
    }
}

const BLANK: Style = Style {
    foreground: Color::Default,
    background: Color::Default,
    flags: 0,
    wide: false,
    cluster: false,
};

fn push_cell_text(text: &mut String, cell: &Cell, frame: &Frame) {
    text.push(
        char::from_u32(cell.codepoint)
            .filter(|c| *c != '\0')
            .unwrap_or(' '),
    );
    if cell.extra != 0 {
        let start = cell.extra as usize - 1;
        let count = frame.extra.get(start).copied().unwrap_or(0) as usize;
        for codepoint in frame.extra.iter().skip(start + 1).take(count) {
            if let Some(c) = char::from_u32(*codepoint) {
                text.push(c);
            }
        }
    }
}

/// Writes a frame of the rows that changed after `generation` (all of them when the client's
/// `epoch` is not the screen's) into `out`; returns the (epoch, generation) it brings the client
/// to, or None when the client has the screen already.
pub fn encode(
    out: &mut Vec<u8>,
    scratch: &mut Scratch,
    session: u64,
    epoch: u32,
    generation: u64,
    screen: &Screen,
) -> Option<(u32, u64)> {
    let whole = epoch != screen.epoch;
    if !whole && generation == screen.generation {
        return None;
    }
    let frame = &screen.frame;
    let header = FrameHeader {
        session,
        epoch: screen.epoch,
        generation: screen.generation,
        cols: frame.cols,
        rows: frame.rows,
        cursor: Cursor {
            col: frame.cursor.col,
            row: frame.cursor.row,
            visible: frame.cursor.visible,
            shape: frame.cursor.shape as u8,
        },
    };
    let mut writer = FrameWriter::new(out, &header);
    let cols = frame.cols as usize;
    for (row, changed) in screen.row_generation.iter().enumerate() {
        if !whole && *changed <= generation {
            continue;
        }
        let cells = &frame.cells[row * cols..(row + 1) * cols];
        // Blank cells at the end are left out: the client clears the rest of the line.
        let used = cells
            .iter()
            .rposition(|cell| {
                cell.flags & CELL_WIDE_TAIL != 0
                    || (cell.codepoint != 0 && cell.codepoint != u32::from(' '))
                    || style(cell, frame) != BLANK
            })
            .map_or(0, |last| last + 1);
        scratch.text.clear();
        scratch.runs.clear();
        for cell in &cells[..used] {
            if cell.flags & CELL_WIDE_TAIL != 0 {
                continue;
            }
            let cell_style = style(cell, frame);
            let start = scratch.text.len();
            push_cell_text(&mut scratch.text, cell, frame);
            match scratch.runs.last_mut() {
                Some((_, end, last)) if *last == cell_style && !cell_style.cluster => {
                    *end = scratch.text.len()
                }
                _ => scratch.runs.push((start, scratch.text.len(), cell_style)),
            }
        }
        let text = &scratch.text;
        writer.line(
            row as u16,
            scratch.runs.iter().map(|(start, end, style)| Run {
                foreground: style.foreground,
                background: style.background,
                flags: style.flags,
                wide: style.wide,
                cluster: style.cluster,
                text: &text[*start..*end],
            }),
        );
    }
    writer.finish();
    Some((screen.epoch, screen.generation))
}
