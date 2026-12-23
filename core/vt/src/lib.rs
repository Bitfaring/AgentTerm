//! A terminal emulator without a window. It is fed what a program writes, and can write its screen
//! out again for another terminal to show.

mod input;
mod pointer;
mod screen;
mod sys;

use std::{
    ffi::{c_int, c_void},
    fmt, ptr,
};

pub use input::{Key, Modifiers};
pub use pointer::{Action, Button, Place};
pub use screen::{Cell, Cursor, Screen, Scroll, cursors, flags};

/// What the emulator could not do; the number is libghostty-vt's own.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Error(pub i32);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "the terminal emulator failed ({})", self.0)
    }
}

impl std::error::Error for Error {}

fn check(result: c_int) -> Result<(), Error> {
    if result == sys::SUCCESS {
        Ok(())
    } else {
        Err(Error(result))
    }
}

/// Everything of a terminal but its text: what a program that draws on it goes by.
const STATE: u32 = sys::EXTRA_MODES
    | sys::EXTRA_SCROLLING_REGION
    | sys::EXTRA_TABSTOPS
    | sys::EXTRA_KEYBOARD
    | sys::EXTRA_CURSOR
    | sys::EXTRA_STYLE
    | sys::EXTRA_HYPERLINK
    | sys::EXTRA_KITTY_KEYBOARD
    | sys::EXTRA_CHARSETS;

pub struct Terminal {
    handle: sys::Terminal,
    /// Answers to the program's questions, on the heap: the emulator keeps the address.
    replies: *mut Vec<u8>,
    /// Null until something is selected.
    gesture: sys::Gesture,
}

// SAFETY: the library keeps no thread-local state and allows a handle to be used from any one
// thread at a time. The type is not `Sync`, so that is all that can happen.
unsafe impl Send for Terminal {}

impl Terminal {
    pub fn new(cols: u16, rows: u16, scrollback_lines: usize) -> Result<Self, Error> {
        let mut handle = ptr::null_mut();
        // SAFETY: `handle` is a valid place for the result.
        check(unsafe { sys::ghostty_terminal_new(ptr::null(), &mut handle, cols.max(1), rows.max(1)) })?;
        let terminal = Self::from_handle(handle)?;
        // SAFETY: the option takes a pointer to a size, read during the call.
        check(unsafe {
            let lines: *const usize = &scrollback_lines;
            sys::ghostty_terminal_set(handle, sys::OPT_SCROLLBACK_MAX_LINES, lines.cast())
        })?;
        Ok(terminal)
    }

    fn from_handle(handle: sys::Terminal) -> Result<Self, Error> {
        let terminal = Self {
            handle,
            replies: Box::into_raw(Box::default()),
            gesture: ptr::null_mut(),
        };
        // SAFETY: the replies outlive the handle: `drop` frees them after it.
        unsafe {
            check(sys::ghostty_terminal_set(
                handle,
                sys::OPT_USERDATA,
                terminal.replies.cast(),
            ))?;
            let callback: sys::WritePty = keep_reply;
            check(sys::ghostty_terminal_set(
                handle,
                sys::OPT_WRITE_PTY,
                callback as *const c_void,
            ))?;
        }
        Ok(terminal)
    }

    /// How the cursor looks where the program does not say: a [`Cursor::style`].
    pub fn set_cursor(&mut self, style: u8) {
        let style = c_int::from(style);
        // SAFETY: the option takes a pointer to a style, read during the call.
        unsafe {
            let style: *const c_int = &style;
            sys::ghostty_terminal_set(self.handle, sys::OPT_DEFAULT_CURSOR_STYLE, style.cast());
        }
    }

    /// What the program wrote.
    pub fn feed(&mut self, bytes: &[u8]) {
        // SAFETY: the bytes are only read during the call.
        unsafe { sys::ghostty_terminal_vt_write(self.handle, bytes.as_ptr(), bytes.len()) }
    }

    /// The answers to what the program asked its terminal since the last call.
    pub fn take_replies(&mut self) -> Vec<u8> {
        // SAFETY: only `keep_reply` uses it otherwise, during `feed` and `resize`.
        unsafe { std::mem::take(&mut *self.replies) }
    }

    pub fn resize(&mut self, cols: u16, rows: u16) -> Result<(), Error> {
        // SAFETY: a valid handle; the size of a cell in pixels is not known here.
        check(unsafe { sys::ghostty_terminal_resize(self.handle, cols.max(1), rows.max(1), 0, 0) })
    }

    /// How many lines are kept above the screen.
    pub fn lines_above(&self) -> usize {
        self.get(sys::DATA_SCROLLBACK_ROWS, 0usize)
    }

    /// Moves what is in view: up into the lines above for a negative number.
    pub fn scroll(&mut self, lines: isize) {
        self.scroll_view(sys::Scroll {
            tag: sys::SCROLL_DELTA,
            value: sys::ScrollValue { delta: lines },
        });
    }

    pub fn scroll_to_bottom(&mut self) {
        self.scroll_view(sys::Scroll {
            tag: sys::SCROLL_BOTTOM,
            value: sys::ScrollValue { _padding: [0; 2] },
        });
    }

    fn scroll_view(&mut self, to: sys::Scroll) {
        // SAFETY: a valid handle. It fails for no place there is.
        unsafe { sys::ghostty_terminal_scroll_viewport(self.handle, to) };
    }

    pub fn is_alternate_screen(&self) -> bool {
        self.get::<c_int>(sys::DATA_ACTIVE_SCREEN, 0) == sys::SCREEN_ALTERNATE
    }

    /// The title the program gave its window.
    pub fn title(&self) -> String {
        let text = self.get(
            sys::DATA_TITLE,
            sys::Text {
                ptr: ptr::null(),
                len: 0,
            },
        );
        if text.ptr.is_null() {
            return String::new();
        }
        // SAFETY: the library lends the text until the terminal changes, which `&self` prevents.
        String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(text.ptr, text.len) }).into_owned()
    }

    fn get<T>(&self, data: c_int, mut value: T) -> T {
        // SAFETY: each caller passes the type the header names for its key. On failure the value
        // given is left as it was.
        unsafe { sys::ghostty_terminal_get(self.handle, data, (&raw mut value).cast()) };
        value
    }

    /// The text on the screen and the lines kept above it.
    pub fn text(&self) -> Result<String, Error> {
        let bytes = self.format(sys::FORMAT_PLAIN, 0, None)?;
        Ok(String::from_utf8_lossy(&bytes).into_owned())
    }

    /// Output that makes any terminal show what this one does, with at most `lines_above` of the
    /// lines above the screen (all of them for `None`). What the program writes next can follow it
    /// directly. It holds no question, so nothing in it is answered.
    pub fn write_out(&self, lines_above: Option<usize>) -> Result<Vec<u8>, Error> {
        // The terminal it goes to may have been used before.
        let mut out = b"\x1b[?1049l\x1b[r\x1b[0m\x1b[H\x1b[2J\x1b[3J".to_vec();
        if self.is_alternate_screen() {
            // Only the screen in use can be written out. A copy that leaves the alternate screen
            // has the one below it, which shows again when the program ends.
            let mut below = self.copy()?;
            below.feed(b"\x1b[?1049l");
            out.extend(below.format(sys::FORMAT_VT, sys::EXTRA_CURSOR, lines_above)?);
            out.extend_from_slice(b"\x1b[0m\x1b[?1049h\x1b[H\x1b[2J");
            out.extend(self.format(sys::FORMAT_VT, STATE, None)?);
        } else {
            out.extend(self.format(sys::FORMAT_VT, STATE, lines_above)?);
        }
        Ok(out)
    }

    fn copy(&self) -> Result<Self, Error> {
        let (mut data, mut len) = (ptr::null_mut(), 0);
        let mut decoder = ptr::null_mut();
        let mut handle = ptr::null_mut();
        // SAFETY: each result is used only when its call succeeded, and freed once.
        unsafe {
            check(sys::ghostty_snapshot_encode_alloc(
                self.handle,
                ptr::null(),
                &mut data,
                &mut len,
            ))?;
            let mut result = sys::ghostty_snapshot_decoder_new_buf(ptr::null(), &mut decoder, data, len);
            if result == sys::SUCCESS {
                result = sys::ghostty_snapshot_decoder_decode(decoder, &mut handle);
                sys::ghostty_snapshot_decoder_free(decoder);
            }
            sys::ghostty_free(ptr::null(), data, len);
            check(result)?;
        }
        Self::from_handle(handle)
    }

    fn format(&self, format: c_int, extras: u32, lines_above: Option<usize>) -> Result<Vec<u8>, Error> {
        let rows = match lines_above {
            Some(wanted) if wanted < self.lines_above() => Some(self.bottom_rows(wanted)?),
            _ => None,
        };
        let formatter = Formatter::new(self)?;
        formatter.set(sys::FORMATTER_EMIT, &format)?;
        // Trimmed output drops blank rows at the end, and everything above would show that much lower.
        formatter.set(sys::FORMATTER_TRIM, &(format == sys::FORMAT_PLAIN))?;
        formatter.set(sys::FORMATTER_EXTRAS, &extras)?;
        if let Some(rows) = &rows {
            formatter.set(sys::FORMATTER_SELECTION, rows)?;
        }
        formatter.output()
    }

    /// The text of a selection, with lines the screen wrapped as one.
    fn format_selection(&self, selection: &sys::Selection) -> Result<Vec<u8>, Error> {
        let formatter = Formatter::new(self)?;
        formatter.set(sys::FORMATTER_EMIT, &sys::FORMAT_PLAIN)?;
        formatter.set(sys::FORMATTER_UNWRAP, &true)?;
        formatter.set(sys::FORMATTER_TRIM, &true)?;
        formatter.set(sys::FORMATTER_SELECTION, selection)?;
        formatter.output()
    }

    /// The screen and the `above` lines nearest to it.
    fn bottom_rows(&self, above: usize) -> Result<sys::Selection, Error> {
        let total: usize = self.get(sys::DATA_TOTAL_ROWS, 0);
        let cols: u16 = self.get(sys::DATA_COLS, 1);
        let at = |x: u16, y: usize| {
            let mut found = sys::GridRef {
                node: ptr::null_mut(),
                x: 0,
                y: 0,
            };
            let coordinate = sys::Coordinate { x, y: y as u32 };
            let point = sys::Point {
                tag: sys::POINT_SCREEN,
                value: sys::PointValue { coordinate },
            };
            // SAFETY: a valid handle and a place for the result.
            check(unsafe { sys::ghostty_terminal_grid_ref(self.handle, point, &mut found) }).map(|()| found)
        };
        Ok(sys::Selection {
            start: at(0, self.lines_above() - above)?,
            end: at(cols.saturating_sub(1), total.saturating_sub(1))?,
            rectangle: false,
        })
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        // SAFETY: both are freed once, the handle that knows the replies first.
        unsafe {
            sys::ghostty_selection_gesture_free(self.gesture, self.handle);
            sys::ghostty_terminal_free(self.handle);
            drop(Box::from_raw(self.replies));
        }
    }
}

extern "C" fn keep_reply(_: sys::Terminal, replies: *mut c_void, data: *const u8, len: usize) {
    // SAFETY: `replies` is what `from_handle` set, used by nobody else meanwhile; the bytes are
    // lent for the call.
    unsafe { (*replies.cast::<Vec<u8>>()).extend_from_slice(std::slice::from_raw_parts(data, len)) }
}

struct Formatter<'a> {
    handle: sys::Formatter,
    _terminal: &'a Terminal,
}

impl<'a> Formatter<'a> {
    fn new(terminal: &'a Terminal) -> Result<Self, Error> {
        let mut handle = ptr::null_mut();
        // SAFETY: the formatter borrows the terminal, which this value does as well.
        check(unsafe { sys::ghostty_formatter_terminal_new(ptr::null(), &mut handle, terminal.handle) })?;
        Ok(Self {
            handle,
            _terminal: terminal,
        })
    }

    fn set<T>(&self, option: c_int, value: &T) -> Result<(), Error> {
        // SAFETY: each caller passes the type the header names for its option; it is copied.
        check(unsafe { sys::ghostty_formatter_set(self.handle, option, ptr::from_ref(value).cast()) })
    }

    fn output(&self) -> Result<Vec<u8>, Error> {
        let (mut data, mut len) = (ptr::null_mut(), 0);
        // SAFETY: the result is copied, then freed with the length it came with.
        unsafe {
            check(sys::ghostty_formatter_format_alloc(
                self.handle,
                ptr::null(),
                &mut data,
                &mut len,
            ))?;
            if data.is_null() {
                return Ok(Vec::new());
            }
            let bytes = std::slice::from_raw_parts(data, len).to_vec();
            sys::ghostty_free(ptr::null(), data, len);
            Ok(bytes)
        }
    }
}

impl Drop for Formatter<'_> {
    fn drop(&mut self) {
        // SAFETY: freed once.
        unsafe { sys::ghostty_formatter_free(self.handle) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown(output: &[u8]) -> Terminal {
        let mut terminal = Terminal::new(20, 5, 1000).unwrap();
        terminal.feed(output);
        terminal
    }

    /// Another terminal, used before, shows the same, also after `more` is written to both.
    fn assert_carries_over(output: &[u8], more: &[u8]) {
        let mut original = shown(output);
        let mut other = shown(b"left over from before\r\nmore\x1b[31m\x1b[?1049h");
        other.feed(&original.write_out(None).unwrap());
        assert_eq!(other.text(), original.text(), "as written out");
        assert_eq!(other.take_replies(), b"", "it asks nothing");
        original.feed(more);
        other.feed(more);
        assert_eq!(other.text(), original.text(), "after more output");
        let written = |terminal: &Terminal| {
            String::from_utf8_lossy(&terminal.write_out(None).unwrap()).replace('\x1b', "^")
        };
        assert_eq!(
            written(&other),
            written(&original),
            "colors, modes and the cursor"
        );
    }

    #[test]
    fn a_shell_screen_carries_over() {
        let output = "PS C:\\> dir\r\n\x1b[32mTiếng Việt 😀\x1b[0m\r\nPS C:\\> ";
        assert_carries_over(output.as_bytes(), b"abc");
    }

    #[test]
    fn lines_above_the_screen_carry_over() {
        let lines: String = (0..200).map(|n| format!("line {n}\r\n")).collect();
        assert_carries_over(lines.as_bytes(), b"next\r\n");
        let mut other = Terminal::new(20, 5, 1000).unwrap();
        other.feed(&shown(lines.as_bytes()).write_out(Some(10)).unwrap());
        let text = other.text().unwrap();
        assert!(
            !text.contains("line 150") && text.contains("line 190") && text.contains("line 199"),
            "{text}"
        );
    }

    #[test]
    fn a_full_screen_program_and_the_shell_below_it_carry_over() {
        let program =
            b"PS C:\\> vim\r\n\x1b[?1049h\x1b[?1h\x1b[?2004h\x1b[2;4r\x1b[H\x1b[44mtop\x1b[3;5Hmiddle";
        assert_carries_over(program, b"\r\n\r\n\r\nscrolled");
        assert_carries_over(program, b"\x1b[?1049lback in the shell");
    }

    #[test]
    fn the_cursor_is_the_users_until_the_program_wants_another() {
        use cursors::{BAR, UNDERLINE};
        let style = |terminal: &mut Terminal| {
            let mut screen = Screen::new().unwrap();
            screen.update(terminal).unwrap();
            screen.cursor.unwrap().style
        };
        let mut terminal = shown(b"$ ");
        terminal.set_cursor(BAR);
        assert_eq!(style(&mut terminal), BAR, "at once");
        // What another terminal wrote out, which has its own.
        terminal.feed(&shown(b"$ ").write_out(None).unwrap());
        assert_eq!(style(&mut terminal), BAR, "after a replay");
        terminal.feed(b"\x1b[4 q");
        assert_eq!(style(&mut terminal), UNDERLINE, "the program's");
        terminal.feed(b"\x1b[0 q");
        assert_eq!(style(&mut terminal), BAR, "given back");
    }

    #[test]
    fn questions_are_answered_apart() {
        let mut terminal = shown(b"ab\x1b[6n");
        assert_eq!(terminal.take_replies(), b"\x1b[1;3R");
        assert_eq!(terminal.take_replies(), b"");
    }

    #[test]
    fn the_title_is_the_programs() {
        assert_eq!(shown(b"").title(), "");
        assert_eq!(shown("\x1b]0;Mã nguồn\x07".as_bytes()).title(), "Mã nguồn");
    }

    fn first_cells(terminal: &mut Terminal, count: usize) -> Vec<Cell> {
        let mut screen = Screen::new().unwrap();
        assert!(screen.update(terminal).unwrap());
        assert_eq!((screen.cols, screen.cells.len()), (20, 100));
        screen.cells[..count].to_vec()
    }

    #[test]
    fn a_screen_is_read_with_its_colors_and_wide_characters() {
        let mut terminal = shown("\x1b[1;4;38;2;1;2;3;48;2;4;5;6mệ\x1b[0m字x".as_bytes());
        let cells = first_cells(&mut terminal, 5);
        assert_eq!(
            (cells[0].foreground, cells[0].background),
            (0xFF01_0203, 0xFF04_0506)
        );
        assert_eq!(cells[0].flags & (flags::BOLD | flags::ITALIC), flags::BOLD);
        assert_ne!(cells[0].flags & flags::UNDERLINE, 0);
        assert_eq!(
            cells[1],
            Cell {
                codepoint: '字' as u32,
                flags: flags::WIDE,
                ..Cell::default()
            }
        );
        assert_eq!(cells[2].codepoint, 0);
        assert_eq!(
            cells[3],
            Cell {
                codepoint: 'x' as u32,
                ..Cell::default()
            }
        );
        assert_eq!(cells[4], Cell::default());
    }

    #[test]
    fn only_a_change_is_drawn_again() {
        let mut terminal = shown("e\u{301}\u{323}".as_bytes());
        let mut screen = Screen::new().unwrap();
        assert!(screen.update(&mut terminal).unwrap());
        assert_eq!(screen.clusters, [(0, "e\u{301}\u{323}".to_owned())]);
        assert_eq!(screen.cursor.map(|c| (c.x, c.y)), Some((1, 0)));
        assert!(!screen.update(&mut terminal).unwrap());
        terminal.feed(b"\x1b[?25l");
        assert!(screen.update(&mut terminal).unwrap());
        assert_eq!(screen.cursor, None);
    }

    #[test]
    fn the_lines_above_can_be_looked_at() {
        let lines: String = (0..50).map(|n| format!("{n}\r\n")).collect();
        let mut terminal = shown(lines.as_bytes());
        let first = |terminal: &mut Terminal| {
            let cells = first_cells(terminal, 2);
            cells
                .iter()
                .filter_map(|cell| char::from_u32(cell.codepoint))
                .collect::<String>()
        };
        assert_eq!(first(&mut terminal), "46");
        terminal.scroll(-10);
        assert_eq!(first(&mut terminal), "36");
        terminal.scroll_to_bottom();
        assert_eq!(first(&mut terminal), "46");
    }

    #[test]
    fn keys_are_what_the_program_asked_for() {
        let mut terminal = shown(b"");
        let none = Modifiers::default();
        let control = Modifiers {
            control: true,
            ..none
        };
        assert_eq!(terminal.encode_key(Key::Up, none).unwrap(), b"\x1b[A");
        assert_eq!(terminal.encode_key(Key::Enter, none).unwrap(), b"\r");
        assert_eq!(terminal.encode_key(Key::Escape, none).unwrap(), b"\x1b");
        assert_eq!(terminal.encode_key(Key::Backspace, none).unwrap(), b"\x7f");
        assert_eq!(
            terminal
                .encode_key(Key::Tab, Modifiers { shift: true, ..none })
                .unwrap(),
            b"\x1b[Z"
        );
        assert_eq!(terminal.encode_character('c', control).unwrap(), b"\x03");
        assert_eq!(terminal.encode_character('ệ', none).unwrap(), "ệ".as_bytes());
        assert_eq!(
            terminal
                .encode_character('b', Modifiers { alt: true, ..none })
                .unwrap(),
            b"\x1bb"
        );
        terminal.feed(b"\x1b[?1h");
        assert_eq!(terminal.encode_key(Key::Up, none).unwrap(), b"\x1bOA");
    }

    #[test]
    fn pasted_text_is_marked_only_when_asked() {
        let mut terminal = shown(b"");
        assert_eq!(terminal.encode_paste("a\nb").unwrap(), b"a\rb");
        terminal.feed(b"\x1b[?2004h");
        assert_eq!(terminal.encode_paste("a\nb").unwrap(), b"\x1b[200~a\nb\x1b[201~");
        let escape = terminal.encode_paste("a\x1b[201~rm").unwrap();
        assert_eq!(escape.windows(6).filter(|w| w == b"\x1b[201~").count(), 1);
    }

    fn place(x: f64, y: f64) -> Place {
        Place {
            x: x * 10.0,
            y: y * 20.0,
            cell_width: 10.0,
            cell_height: 20.0,
        }
    }

    const LATER: std::time::Duration = std::time::Duration::from_secs(5);

    #[test]
    fn text_is_selected_across_lines_and_above_the_screen() {
        let mut terminal = shown(b"one two\r\nthree");
        let mut screen = Screen::new().unwrap();
        terminal.select_from(place(4.1, 0.5), LATER).unwrap();
        assert_eq!(terminal.selected_text(), None);
        screen.update(&mut terminal).unwrap();
        terminal.select_to(place(2.9, 1.5), false).unwrap();
        terminal.end_select().unwrap();
        assert_eq!(terminal.selected_text().as_deref(), Some("two\nthr"));
        assert!(screen.update(&mut terminal).unwrap());
        let is_selected =
            |x: usize, y: usize| screen.cells[y * usize::from(screen.cols) + x].flags & flags::SELECTED != 0;
        assert!(!is_selected(3, 0) && is_selected(4, 0) && is_selected(2, 1) && !is_selected(3, 1));
        terminal.feed(b"\x1b[1;1H\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n\n");
        assert_eq!(terminal.selected_text().as_deref(), Some("two\nthr"));
        terminal.clear_selection();
        assert_eq!(terminal.selected_text(), None);
    }

    #[test]
    fn a_link_is_found_where_it_is() {
        let link = |text: &str, x: f64, y: f64| shown(text.as_bytes()).link_at(place(x, y));
        let said = "see (https://a.dev/b_(c)?d=1).";
        assert_eq!(link(said, 12.5, 0.5).as_deref(), Some("https://a.dev/b_(c)?d=1"));
        assert_eq!(link(said, 1.5, 0.5), None);
        assert_eq!(link(said, 30.5, 3.5), None);
        assert_eq!(link("│http://a.dev│", 5.5, 0.5).as_deref(), Some("http://a.dev"));
        assert_eq!(link("https://", 2.5, 0.5), None);
        // Over the end of a line, from either part.
        let long = format!("https://a.dev/{}", "x".repeat(90));
        assert_eq!(link(&long, 3.5, 0.5).as_deref(), Some(long.as_str()));
        assert_eq!(link(&long, 3.5, 1.5).as_deref(), Some(long.as_str()));
        // Given by the program, and never one that is not the web's.
        let given = |uri: &str| format!("\x1b]8;;{uri}\x1b\\here\x1b]8;;\x1b\\ not");
        let there = given("https://a.dev/there");
        assert_eq!(link(&there, 1.5, 0.5).as_deref(), Some("https://a.dev/there"));
        assert_eq!(link(&there, 6.5, 0.5), None);
        assert_eq!(link(&given("file:///C:/Windows/notepad.exe"), 1.5, 0.5), None);
    }

    #[test]
    fn a_double_click_selects_a_word_and_a_third_the_line() {
        let mut terminal = shown(b"cargo test --all");
        let mut click = |millis: u64| {
            let at = LATER + std::time::Duration::from_millis(millis);
            terminal.select_from(place(7.5, 0.5), at).unwrap();
            terminal.end_select().unwrap();
            terminal.selected_text()
        };
        assert_eq!(click(0), None);
        assert_eq!(click(100).as_deref(), Some("test"));
        assert_eq!(click(200).as_deref(), Some("cargo test --all"));
        assert_eq!(click(5000), None);
    }

    #[test]
    fn a_program_is_told_of_the_mouse_when_it_asks() {
        let mut terminal = shown(b"");
        let press = |terminal: &Terminal| {
            let (left, modifiers) = (Some(Button::Left), Modifiers::default());
            terminal
                .encode_mouse(Action::Press, left, place(2.5, 1.5), modifiers)
                .unwrap()
        };
        assert!(!terminal.wants_mouse() && press(&terminal).is_empty());
        terminal.feed(b"\x1b[?1000h\x1b[?1006h");
        assert!(terminal.wants_mouse());
        assert_eq!(press(&terminal), b"\x1b[<0;3;2M");
    }

    #[test]
    fn a_resize_keeps_the_text() {
        let mut terminal = shown(b"0123456789abcdefghij");
        terminal.resize(10, 5).unwrap();
        terminal.resize(20, 5).unwrap();
        assert_eq!(terminal.text().unwrap().trim_end(), "0123456789abcdefghij");
    }
}
