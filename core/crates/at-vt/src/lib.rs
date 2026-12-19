//! The terminal emulator, behind one trait.
//!
//! This is the only crate that knows which emulator is in use (DESIGN section 6). For M0 it has
//! two, so they can be measured side by side: libghostty-vt (feature `ghostty`) and
//! `alacritty_terminal` (feature `alacritty`). The trait grows as later milestones need more of
//! the emulator; it holds only what M0 measures and checks.

/// A grid size in cells.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct GridSize {
    pub cols: u16,
    pub rows: u16,
}

/// What a session's emulator is created with.
#[derive(Clone, Copy, Debug)]
pub struct EmulatorOptions {
    pub size: GridSize,
    /// Lines kept above the screen.
    pub scrollback_lines: usize,
}

/// What compressing idle scrollback did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Compression {
    /// This emulator cannot compress.
    Unsupported,
    /// Some pages were looked at; call again while idle.
    Pending,
    /// Every eligible page was looked at.
    Complete,
}

pub trait Emulator {
    /// The emulator's name, for reports.
    fn name(&self) -> &'static str;

    /// PTY output in.
    fn feed(&mut self, bytes: &[u8]);

    fn resize(&mut self, size: GridSize);

    fn size(&self) -> GridSize;

    /// Lines currently kept above the screen.
    fn scrollback_len(&self) -> usize;

    /// The visible text of one row of the screen, trailing blanks removed. For tests.
    fn screen_row_text(&self, row: u16) -> String;

    /// Compresses scrollback nobody is looking at. Called when the session is idle.
    fn compress_idle(&mut self) -> Compression;

    /// What the emulator itself says its grid uses, when it can say.
    fn memory_usage(&self) -> Option<MemoryUsage> {
        None
    }
}

/// An emulator's own account of its grid memory.
#[derive(Clone, Copy, Debug)]
pub struct MemoryUsage {
    /// Physical memory of the grid's pages; a compressed page counts its compressed size.
    pub resident_bytes: u64,
    /// The part of `resident_bytes` that is compressed data.
    pub compressed_bytes: u64,
    /// Whether compressing can free memory on this platform.
    pub compression_supported: bool,
}

/// Every emulator compiled in, by name.
pub fn available() -> Vec<&'static str> {
    vec![
        #[cfg(feature = "ghostty")]
        ghostty::NAME,
        #[cfg(feature = "alacritty")]
        alacritty::NAME,
    ]
}

/// Creates the emulator called `name`, if it is compiled in.
pub fn create(name: &str, options: EmulatorOptions) -> Option<Box<dyn Emulator>> {
    match name {
        #[cfg(feature = "ghostty")]
        ghostty::NAME => Some(Box::new(ghostty::Ghostty::new(options))),
        #[cfg(feature = "alacritty")]
        alacritty::NAME => Some(Box::new(alacritty::Alacritty::new(options))),
        _ => None,
    }
}

#[cfg(feature = "ghostty")]
pub mod ghostty {
    //! libghostty-vt 1.1.0 through our own bindings (`at-ghostty-sys`).

    use super::{Compression, Emulator, EmulatorOptions, GridSize, MemoryUsage};
    use at_ghostty_sys as ffi;
    use std::ffi::c_void;

    pub const NAME: &str = "ghostty";

    /// One libghostty-vt terminal. Not thread-safe: the library says so for every call, so a
    /// session keeps it on one thread at a time behind its lock.
    pub struct Ghostty {
        raw: ffi::GhosttyTerminal,
    }

    fn check(result: ffi::GhosttyResult::Type, what: &str) {
        assert_eq!(
            result,
            ffi::GhosttyResult::GHOSTTY_SUCCESS,
            "libghostty-vt: {what} failed ({result})"
        );
    }

    impl Ghostty {
        pub fn new(options: EmulatorOptions) -> Self {
            let mut raw: ffi::GhosttyTerminal = std::ptr::null_mut();
            // SAFETY: a null allocator selects the library's default; `raw` receives a new handle.
            let result = unsafe {
                ffi::ghostty_terminal_new(
                    std::ptr::null(),
                    &mut raw,
                    options.size.cols,
                    options.size.rows,
                )
            };
            check(result, "terminal_new");
            let terminal = Self { raw };
            terminal.set_size_option(
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES,
                options.scrollback_lines,
            );
            // No byte limit: M0 limits by lines so the two emulators keep the same history.
            terminal.set_size_option(
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES,
                usize::MAX,
            );
            terminal
        }

        fn set_size_option(&self, option: ffi::GhosttyTerminalOption::Type, value: usize) {
            // SAFETY: both scrollback options take a `size_t*` that only has to live for the call.
            let result = unsafe {
                ffi::ghostty_terminal_set(self.raw, option, (&raw const value).cast::<c_void>())
            };
            check(result, "terminal_set");
        }

        fn get<T: Default>(&self, data: ffi::GhosttyTerminalData::Type) -> T {
            let mut value = T::default();
            // SAFETY: the caller picks `T` to match the output type the header gives for `data`.
            let result = unsafe {
                ffi::ghostty_terminal_get(self.raw, data, (&raw mut value).cast::<c_void>())
            };
            check(result, "terminal_get");
            value
        }
    }

    impl Drop for Ghostty {
        fn drop(&mut self) {
            // SAFETY: `raw` came from ghostty_terminal_new and is freed once.
            unsafe { ffi::ghostty_terminal_free(self.raw) };
        }
    }

    impl Emulator for Ghostty {
        fn name(&self) -> &'static str {
            NAME
        }

        fn feed(&mut self, bytes: &[u8]) {
            // SAFETY: the library reads `len` bytes and keeps no pointer to them.
            unsafe { ffi::ghostty_terminal_vt_write(self.raw, bytes.as_ptr(), bytes.len()) };
        }

        fn resize(&mut self, size: GridSize) {
            let result =
                unsafe { ffi::ghostty_terminal_resize(self.raw, size.cols, size.rows, 0, 0) };
            check(result, "terminal_resize");
        }

        fn size(&self) -> GridSize {
            GridSize {
                cols: self.get::<u16>(ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_COLS),
                rows: self.get::<u16>(ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_ROWS),
            }
        }

        fn scrollback_len(&self) -> usize {
            self.get::<usize>(ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS)
        }

        fn screen_row_text(&self, row: u16) -> String {
            let mut formatter: ffi::GhosttyFormatter = std::ptr::null_mut();
            let result = unsafe {
                ffi::ghostty_formatter_terminal_new(std::ptr::null(), &mut formatter, self.raw)
            };
            check(result, "formatter_terminal_new");
            let mut ptr: *mut u8 = std::ptr::null_mut();
            let mut len = 0usize;
            let result = unsafe {
                ffi::ghostty_formatter_format_alloc(formatter, std::ptr::null(), &mut ptr, &mut len)
            };
            check(result, "formatter_format_alloc");
            // SAFETY: the library allocated `len` bytes at `ptr` with the default allocator.
            let text = String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(ptr, len) })
                .into_owned();
            unsafe {
                ffi::ghostty_free(std::ptr::null(), ptr, len);
                ffi::ghostty_formatter_free(formatter);
            }
            // The plain formatter writes every scrollback row, then the screen, but leaves out blank
            // rows at the very end even untrimmed: count from the top, not from the end.
            let index = self.scrollback_len() + row as usize;
            text.split('\n')
                .nth(index)
                .map(|l| l.trim_end().to_owned())
                .unwrap_or_default()
        }

        fn compress_idle(&mut self) -> Compression {
            let mut outcome = ffi::GhosttyTerminalCompressionResult::GHOSTTY_TERMINAL_COMPRESSION_RESULT_UNSUPPORTED;
            let result = unsafe {
                ffi::ghostty_terminal_compress(
                    self.raw,
                    ffi::GhosttyTerminalCompressionMode::GHOSTTY_TERMINAL_COMPRESSION_MODE_FULL,
                    &mut outcome,
                )
            };
            check(result, "terminal_compress");
            match outcome {
                ffi::GhosttyTerminalCompressionResult::GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE => Compression::Complete,
                ffi::GhosttyTerminalCompressionResult::GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING => Compression::Pending,
                _ => Compression::Unsupported,
            }
        }

        fn memory_usage(&self) -> Option<MemoryUsage> {
            // SAFETY: a sized struct: zeroed, then `size` set, as GHOSTTY_INIT_SIZED does.
            let mut usage: ffi::GhosttyTerminalMemoryUsage = unsafe { std::mem::zeroed() };
            usage.size = std::mem::size_of::<ffi::GhosttyTerminalMemoryUsage>();
            let result = unsafe {
                ffi::ghostty_terminal_get(
                    self.raw,
                    ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_MEMORY_USAGE,
                    (&raw mut usage).cast::<c_void>(),
                )
            };
            check(result, "terminal_get memory usage");
            Some(MemoryUsage {
                resident_bytes: usage.primary_resident_bytes + usage.alternate_resident_bytes,
                compressed_bytes: usage.primary_compressed_bytes + usage.alternate_compressed_bytes,
                compression_supported: usage.compression_supported,
            })
        }
    }
}

#[cfg(feature = "alacritty")]
pub mod alacritty {
    use super::{Compression, Emulator, EmulatorOptions, GridSize};
    use alacritty_terminal::event::VoidListener;
    use alacritty_terminal::grid::Dimensions;
    use alacritty_terminal::index::{Column, Line};
    use alacritty_terminal::term::{Config, Term};
    use alacritty_terminal::vte::ansi::Processor;

    pub const NAME: &str = "alacritty";

    struct Size(GridSize);

    impl Dimensions for Size {
        fn total_lines(&self) -> usize {
            self.0.rows as usize
        }
        fn screen_lines(&self) -> usize {
            self.0.rows as usize
        }
        fn columns(&self) -> usize {
            self.0.cols as usize
        }
    }

    pub struct Alacritty {
        term: Term<VoidListener>,
        parser: Processor,
    }

    impl Alacritty {
        pub fn new(options: EmulatorOptions) -> Self {
            let config = Config {
                scrolling_history: options.scrollback_lines,
                ..Config::default()
            };
            Self {
                term: Term::new(config, &Size(options.size), VoidListener),
                parser: Processor::new(),
            }
        }
    }

    impl Emulator for Alacritty {
        fn name(&self) -> &'static str {
            NAME
        }

        fn feed(&mut self, bytes: &[u8]) {
            self.parser.advance(&mut self.term, bytes);
        }

        fn resize(&mut self, size: GridSize) {
            self.term.resize(Size(size));
        }

        fn size(&self) -> GridSize {
            GridSize {
                cols: self.term.columns() as u16,
                rows: self.term.screen_lines() as u16,
            }
        }

        fn scrollback_len(&self) -> usize {
            self.term.grid().history_size()
        }

        fn screen_row_text(&self, row: u16) -> String {
            let grid = self.term.grid();
            let line = &grid[Line(row as i32)];
            let mut text = String::new();
            for col in 0..grid.columns() {
                let cell = &line[Column(col)];
                if cell
                    .flags
                    .contains(alacritty_terminal::term::cell::Flags::WIDE_CHAR_SPACER)
                {
                    continue;
                }
                text.push(cell.c);
                if let Some(zerowidth) = cell.zerowidth() {
                    text.extend(zerowidth);
                }
            }
            text.trim_end().to_owned()
        }

        fn compress_idle(&mut self) -> Compression {
            Compression::Unsupported
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn each_emulator(test: impl Fn(Box<dyn Emulator>)) {
        let names = available();
        assert!(!names.is_empty(), "build with --features ghostty,alacritty");
        for name in names {
            let options = EmulatorOptions {
                size: GridSize { cols: 40, rows: 5 },
                scrollback_lines: 100,
            };
            test(create(name, options).expect("compiled in"));
        }
    }

    #[test]
    fn text_lands_on_the_screen() {
        each_emulator(|mut emulator| {
            emulator.feed(b"hello\r\n\x1b[31mred\x1b[0m world");
            assert_eq!(emulator.screen_row_text(0), "hello", "{}", emulator.name());
            assert_eq!(
                emulator.screen_row_text(1),
                "red world",
                "{}",
                emulator.name()
            );
        });
    }

    #[test]
    fn vietnamese_and_wide_characters_survive() {
        each_emulator(|mut emulator| {
            emulator.feed("Tiếng Việt có dấu — 日本 👍\r\n".as_bytes());
            assert_eq!(
                emulator.screen_row_text(0),
                "Tiếng Việt có dấu — 日本 👍",
                "{}",
                emulator.name()
            );
        });
    }

    #[test]
    fn lines_scroll_into_scrollback_up_to_the_limit() {
        each_emulator(|mut emulator| {
            const WRITTEN: usize = 50_000;
            for i in 0..WRITTEN {
                emulator.feed(format!("line {i}\r\n").as_bytes());
            }
            let kept = emulator.scrollback_len();
            // alacritty keeps exactly the limit; libghostty-vt prunes whole pages, so it keeps the
            // limit plus up to a page of lines (its header says so), but far fewer than written.
            assert!(kept >= 100, "{}: kept {kept}", emulator.name());
            assert!(
                kept < WRITTEN / 4,
                "{}: kept {kept}, did not prune",
                emulator.name()
            );
            assert_eq!(
                emulator.screen_row_text(3),
                format!("line {}", WRITTEN - 1),
                "{}",
                emulator.name()
            );
        });
    }

    #[test]
    fn resize_changes_the_grid() {
        each_emulator(|mut emulator| {
            emulator.resize(GridSize {
                cols: 100,
                rows: 30,
            });
            assert_eq!(
                emulator.size(),
                GridSize {
                    cols: 100,
                    rows: 30
                },
                "{}",
                emulator.name()
            );
        });
    }
}
