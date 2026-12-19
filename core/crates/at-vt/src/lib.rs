//! The terminal emulator, behind one trait.
//!
//! This is the only crate that knows which emulator is in use (DESIGN section 6): libghostty-vt,
//! chosen on the M0 figures (D2). It stays behind a trait so another can be measured beside it.
//! The trait grows as later milestones need more of the emulator.

/// A grid size in cells.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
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
    /// Memory the scrollback may use, as the emulator counts it.
    pub scrollback_bytes: usize,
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
    ]
}

/// Creates the emulator called `name`, if it is compiled in.
pub fn create(name: &str, options: EmulatorOptions) -> Option<Box<dyn Emulator>> {
    // Unused when no emulator is compiled in (a remote client's build).
    let _ = &options;
    match name {
        #[cfg(feature = "ghostty")]
        ghostty::NAME => Some(Box::new(ghostty::Ghostty::new(options))),
        _ => None,
    }
}

#[cfg(feature = "ghostty")]
pub mod ghostty;

mod frame;
pub use frame::*;

#[cfg(test)]
mod tests {
    #[test]
    fn key_names_go_both_ways() {
        let enter = super::key_from_w3c("Enter");
        assert_ne!(enter, 0);
        assert_eq!(super::w3c_name(enter), Some("Enter"));
        let return_key = super::key_from_native(super::NativeKeys::MacOs, 0x24);
        assert_eq!(super::w3c_name(return_key), Some("Enter"));
        assert_eq!(super::key_from_w3c("NoSuchKey"), 0);
    }

    #[test]
    fn the_a_key_is_known_on_macos() {
        // kVK_ANSI_A is 0, which the other platforms use for "no key".
        let a = super::key_from_native(super::NativeKeys::MacOs, 0);
        assert_eq!(super::w3c_name(a), Some("KeyA"));
    }

    use super::*;

    fn each_emulator(test: impl Fn(Box<dyn Emulator>)) {
        let names = available();
        assert!(!names.is_empty(), "build with --features ghostty");
        for name in names {
            let options = EmulatorOptions {
                size: GridSize { cols: 40, rows: 5 },
                scrollback_lines: 100,
                scrollback_bytes: usize::MAX,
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
            // libghostty-vt prunes whole pages, so it keeps the limit plus up to a page of lines
            // (its header says so), but far fewer than were written.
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

mod keymap;

/// Which platform's key codes a native key code is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeKeys {
    /// `NSEvent.keyCode`.
    MacOs,
    /// Scan codes.
    Windows,
    Xkb,
}

/// The key libghostty-vt numbers for a W3C key code name ("Enter", "ArrowUp", "KeyC"), as remote
/// clients send keys; 0 when unknown.
pub fn key_from_w3c(name: &str) -> u32 {
    keymap::W3C
        .binary_search_by_key(&name, |(code, _)| *code)
        .map(|i| keymap::W3C[i].1)
        .unwrap_or(0)
}

/// The W3C name of a key libghostty-vt numbers, for sending keys to a host; None when unknown.
pub fn w3c_name(key: u32) -> Option<&'static str> {
    keymap::W3C
        .iter()
        .find(|(_, number)| *number == key)
        .map(|(name, _)| *name)
}

/// The W3C key code (as libghostty-vt numbers it) for a native key code; 0 when unknown.
pub fn key_from_native(platform: NativeKeys, code: u16) -> u32 {
    let table = match platform {
        NativeKeys::MacOs => keymap::MACOS,
        NativeKeys::Windows => keymap::WINDOWS,
        NativeKeys::Xkb => keymap::XKB,
    };
    table
        .binary_search_by_key(&code, |(native, _)| *native)
        .map(|i| table[i].1)
        .unwrap_or(0)
}
