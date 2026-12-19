//! The pointer: selection gestures, the mouse as programs see it, and the wheel.

use super::{Ghostty, check};
use crate::frame::{KeyAction, KeyInput, MODS_SHIFT};
use at_ghostty_sys as ffi;
use std::ffi::c_void;

/// Where the grid sits in the view, in the same pixels pointer positions are given in.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Geometry {
    pub cell_width: u32,
    pub cell_height: u32,
    pub padding_x: u32,
    pub padding_y: u32,
    /// The whole view.
    pub width: u32,
    pub height: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PointerAction {
    Press,
    Release,
    /// The pointer moved; `buttons` says which buttons are held.
    Motion,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PointerButton {
    None,
    Left,
    Right,
    Middle,
}

#[derive(Clone, Copy, Debug)]
pub struct PointerInput {
    pub action: PointerAction,
    pub button: PointerButton,
    /// The left button is held (for motion).
    pub left_held: bool,
    /// `MODS_*` bits.
    pub mods: u16,
    pub x: f64,
    pub y: f64,
    /// Monotonic time of the event, for double and triple clicks.
    pub time_ns: u64,
    /// How far apart, in time and pixels, clicks still count as one double click.
    pub repeat_interval_ns: u64,
    pub repeat_distance: f64,
    /// Drag a rectangle instead of following the text (Option on a Mac).
    pub rectangle: bool,
}

/// What a pointer event did.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PointerOutcome {
    /// The program asked for the mouse and got the event.
    pub to_program: bool,
    pub selection_changed: bool,
    /// While a drag is past the top (-1) or bottom (1) edge: call `autoscroll` from a timer.
    pub autoscroll: i8,
}

pub(super) struct Pointer {
    gesture: ffi::GhosttySelectionGesture,
    press: ffi::GhosttySelectionGestureEvent,
    release: ffi::GhosttySelectionGestureEvent,
    drag: ffi::GhosttySelectionGestureEvent,
    tick: ffi::GhosttySelectionGestureEvent,
    encoder: ffi::GhosttyMouseEncoder,
    event: ffi::GhosttyMouseEvent,
    geometry: Geometry,
}

impl Pointer {
    pub(super) fn new() -> Self {
        let null = std::ptr::null();
        let mut gesture = std::ptr::null_mut();
        let mut events = [std::ptr::null_mut(); 4];
        let mut encoder = std::ptr::null_mut();
        let mut event = std::ptr::null_mut();
        let types = [
            ffi::GhosttySelectionGestureEventType::GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS,
            ffi::GhosttySelectionGestureEventType::GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE,
            ffi::GhosttySelectionGestureEventType::GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG,
            ffi::GhosttySelectionGestureEventType::GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK,
        ];
        // SAFETY: a null allocator selects the library's default; each call fills one handle.
        unsafe {
            check(
                ffi::ghostty_selection_gesture_new(null, &mut gesture),
                "selection_gesture_new",
            );
            for (slot, kind) in events.iter_mut().zip(types) {
                check(
                    ffi::ghostty_selection_gesture_event_new(null, slot, kind),
                    "selection_gesture_event_new",
                );
            }
            check(
                ffi::ghostty_mouse_encoder_new(null, &mut encoder),
                "mouse_encoder_new",
            );
            check(
                ffi::ghostty_mouse_event_new(null, &mut event),
                "mouse_event_new",
            );
        }
        let [press, release, drag, tick] = events;
        Self {
            gesture,
            press,
            release,
            drag,
            tick,
            encoder,
            event,
            geometry: Geometry::default(),
        }
    }

    /// Frees everything; `terminal` is the terminal the gesture was used with, still alive.
    pub(super) fn free(&mut self, terminal: ffi::GhosttyTerminal) {
        unsafe {
            ffi::ghostty_selection_gesture_free(self.gesture, terminal);
            for event in [self.press, self.release, self.drag, self.tick] {
                ffi::ghostty_selection_gesture_event_free(event);
            }
            ffi::ghostty_mouse_encoder_free(self.encoder);
            ffi::ghostty_mouse_event_free(self.event);
        }
    }
}

fn set_option<T>(
    event: ffi::GhosttySelectionGestureEvent,
    option: ffi::GhosttySelectionGestureEventOption::Type,
    value: &T,
) {
    // SAFETY: each option reads a value of the type the header gives, during the call.
    let result = unsafe {
        ffi::ghostty_selection_gesture_event_set(event, option, (value as *const T).cast())
    };
    check(result, "selection_gesture_event_set");
}

impl Ghostty {
    pub fn set_geometry(&mut self, geometry: Geometry) {
        self.pointer.geometry = geometry;
    }

    /// The viewport cell under a position, clamped to the grid.
    fn cell_at(&self, x: f64, y: f64) -> (u16, u16) {
        let g = self.pointer.geometry;
        let size = crate::Emulator::size(self);
        let col = ((x - g.padding_x as f64) / g.cell_width.max(1) as f64).floor();
        let row = ((y - g.padding_y as f64) / g.cell_height.max(1) as f64).floor();
        (
            col.clamp(0.0, size.cols.saturating_sub(1) as f64) as u16,
            row.clamp(0.0, size.rows.saturating_sub(1) as f64) as u16,
        )
    }

    fn grid_ref(&self, col: u16, row: u16) -> Option<ffi::GhosttyGridRef> {
        let point = ffi::GhosttyPoint {
            tag: ffi::GhosttyPointTag::GHOSTTY_POINT_TAG_VIEWPORT,
            value: ffi::GhosttyPointValue {
                coordinate: ffi::GhosttyPointCoordinate {
                    x: col,
                    y: row as u32,
                },
            },
        };
        let mut grid_ref: ffi::GhosttyGridRef = unsafe { std::mem::zeroed() };
        let result = unsafe { ffi::ghostty_terminal_grid_ref(self.raw, point, &mut grid_ref) };
        (result == ffi::GhosttyResult::GHOSTTY_SUCCESS).then_some(grid_ref)
    }

    fn mouse_tracking(&self) -> bool {
        let mut tracking = false;
        let result = unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING,
                (&raw mut tracking).cast::<c_void>(),
            )
        };
        result == ffi::GhosttyResult::GHOSTTY_SUCCESS && tracking
    }

    fn on_alternate_screen(&self) -> bool {
        let mut screen = ffi::GhosttyTerminalScreen::GHOSTTY_TERMINAL_SCREEN_PRIMARY;
        unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN,
                (&raw mut screen).cast::<c_void>(),
            )
        };
        screen != ffi::GhosttyTerminalScreen::GHOSTTY_TERMINAL_SCREEN_PRIMARY
    }

    pub(super) fn install_selection(&mut self, selection: Option<&ffi::GhosttySelection>) {
        let value: *const c_void = selection.map_or(std::ptr::null(), |s| {
            (s as *const ffi::GhosttySelection).cast()
        });
        // SAFETY: SELECTION takes a `GhosttySelection*` copied during the call, or NULL to clear.
        unsafe {
            ffi::ghostty_terminal_set(
                self.raw,
                ffi::GhosttyTerminalOption::GHOSTTY_TERMINAL_OPT_SELECTION,
                value,
            )
        };
    }

    pub fn has_selection(&self) -> bool {
        let mut selection: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
        let result = unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_SELECTION,
                (&raw mut selection).cast::<c_void>(),
            )
        };
        result == ffi::GhosttyResult::GHOSTTY_SUCCESS
    }

    pub fn clear_selection(&mut self) -> bool {
        if !self.has_selection() {
            return false;
        }
        self.install_selection(None);
        true
    }

    pub fn select_all(&mut self) {
        let mut selection: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
        if unsafe { ffi::ghostty_terminal_select_all(self.raw, &mut selection) }
            == ffi::GhosttyResult::GHOSTTY_SUCCESS
        {
            self.install_selection(Some(&selection));
        }
    }

    /// The selected text as it is copied: wrapped lines joined, trailing blanks trimmed.
    pub fn selection_text(&self) -> Option<String> {
        let mut selection: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
        let result = unsafe {
            ffi::ghostty_terminal_get(
                self.raw,
                ffi::GhosttyTerminalData::GHOSTTY_TERMINAL_DATA_SELECTION,
                (&raw mut selection).cast::<c_void>(),
            )
        };
        if result != ffi::GhosttyResult::GHOSTTY_SUCCESS {
            return None;
        }
        self.format_selection(&selection)
    }

    fn format_selection(&self, selection: &ffi::GhosttySelection) -> Option<String> {
        let selection = *selection;
        let mut formatter: ffi::GhosttyFormatter = std::ptr::null_mut();
        unsafe {
            check(
                ffi::ghostty_formatter_terminal_new(std::ptr::null(), &mut formatter, self.raw),
                "formatter_terminal_new",
            );
            let yes = true;
            ffi::ghostty_formatter_set(
                formatter,
                ffi::GhosttyFormatterOption::GHOSTTY_FORMATTER_OPT_UNWRAP,
                (&raw const yes).cast(),
            );
            ffi::ghostty_formatter_set(
                formatter,
                ffi::GhosttyFormatterOption::GHOSTTY_FORMATTER_OPT_TRIM,
                (&raw const yes).cast(),
            );
            ffi::ghostty_formatter_set(
                formatter,
                ffi::GhosttyFormatterOption::GHOSTTY_FORMATTER_OPT_SELECTION,
                (&raw const selection).cast(),
            );
            let mut ptr: *mut u8 = std::ptr::null_mut();
            let mut len = 0usize;
            let result = ffi::ghostty_formatter_format_alloc(
                formatter,
                std::ptr::null(),
                &mut ptr,
                &mut len,
            );
            let text =
                (result == ffi::GhosttyResult::GHOSTTY_SUCCESS && !ptr.is_null()).then(|| {
                    String::from_utf8_lossy(std::slice::from_raw_parts(ptr, len)).into_owned()
                });
            if !ptr.is_null() {
                ffi::ghostty_free(std::ptr::null(), ptr, len);
            }
            ffi::ghostty_formatter_free(formatter);
            text
        }
    }

    /// Encodes one mouse event the way the program asked for (X10, SGR...); nothing when its
    /// tracking mode does not report this event.
    fn encode_mouse(
        &mut self,
        action: ffi::GhosttyMouseAction::Type,
        button: Option<ffi::GhosttyMouseButton::Type>,
        any_held: bool,
        mods: u16,
        (x, y): (f64, f64),
        out: &mut Vec<u8>,
    ) {
        let g = self.pointer.geometry;
        let mut size: ffi::GhosttyMouseEncoderSize = unsafe { std::mem::zeroed() };
        size.size = std::mem::size_of::<ffi::GhosttyMouseEncoderSize>();
        size.screen_width = g.width;
        size.screen_height = g.height;
        size.cell_width = g.cell_width.max(1);
        size.cell_height = g.cell_height.max(1);
        size.padding_left = g.padding_x;
        size.padding_right = g.padding_x;
        size.padding_top = g.padding_y;
        size.padding_bottom = g.padding_y;
        let (encoder, event) = (self.pointer.encoder, self.pointer.event);
        let mut buf = [0u8; 64];
        let mut written = 0usize;
        // SAFETY: encoder and event are ours; each option reads its documented type during the call.
        unsafe {
            ffi::ghostty_mouse_encoder_set_from_terminal(encoder, self.raw);
            ffi::ghostty_mouse_encoder_set(
                encoder,
                ffi::GhosttyMouseEncoderOption::GHOSTTY_MOUSE_ENCODER_OPT_SIZE,
                (&raw const size).cast(),
            );
            ffi::ghostty_mouse_encoder_set(
                encoder,
                ffi::GhosttyMouseEncoderOption::GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED,
                (&raw const any_held).cast(),
            );
            ffi::ghostty_mouse_event_set_action(event, action);
            match button {
                Some(button) => {
                    ffi::ghostty_mouse_event_set_button(event, button);
                }
                None => {
                    ffi::ghostty_mouse_event_clear_button(event);
                }
            }
            ffi::ghostty_mouse_event_set_mods(event, mods);
            ffi::ghostty_mouse_event_set_position(
                event,
                ffi::GhosttyMousePosition {
                    x: x as f32,
                    y: y as f32,
                },
            );
            if ffi::ghostty_mouse_encoder_encode(
                encoder,
                event,
                buf.as_mut_ptr(),
                buf.len(),
                &mut written,
            ) == ffi::GhosttyResult::GHOSTTY_SUCCESS
            {
                out.extend_from_slice(&buf[..written]);
            }
        }
    }

    fn autoscroll_direction(&self) -> i8 {
        let mut direction =
            ffi::GhosttySelectionGestureAutoscroll::GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE;
        unsafe {
            ffi::ghostty_selection_gesture_get(
                self.pointer.gesture,
                self.raw,
                ffi::GhosttySelectionGestureData::GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL,
                (&raw mut direction).cast(),
            )
        };
        match direction {
            ffi::GhosttySelectionGestureAutoscroll::GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_UP => -1,
            ffi::GhosttySelectionGestureAutoscroll::GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_DOWN => 1,
            _ => 0,
        }
    }

    fn drag_geometry(&self) -> ffi::GhosttySelectionGestureGeometry {
        let g = self.pointer.geometry;
        ffi::GhosttySelectionGestureGeometry {
            columns: crate::Emulator::size(self).cols as u32,
            cell_width: g.cell_width.max(1),
            padding_left: g.padding_x,
            screen_height: g.height.max(1),
        }
    }

    /// A button or a move. Goes to the program when it asked for the mouse (Shift keeps it for
    /// selecting, as in other terminals); otherwise the left button selects text.
    pub fn pointer(&mut self, input: &PointerInput, out: &mut Vec<u8>) -> PointerOutcome {
        if self.mouse_tracking() && input.mods & MODS_SHIFT == 0 {
            let action = match input.action {
                PointerAction::Press => ffi::GhosttyMouseAction::GHOSTTY_MOUSE_ACTION_PRESS,
                PointerAction::Release => ffi::GhosttyMouseAction::GHOSTTY_MOUSE_ACTION_RELEASE,
                PointerAction::Motion => ffi::GhosttyMouseAction::GHOSTTY_MOUSE_ACTION_MOTION,
            };
            let button = match (input.action, input.button) {
                (PointerAction::Motion, _) => input
                    .left_held
                    .then_some(ffi::GhosttyMouseButton::GHOSTTY_MOUSE_BUTTON_LEFT),
                (_, PointerButton::None) => None,
                (_, PointerButton::Left) => {
                    Some(ffi::GhosttyMouseButton::GHOSTTY_MOUSE_BUTTON_LEFT)
                }
                (_, PointerButton::Right) => {
                    Some(ffi::GhosttyMouseButton::GHOSTTY_MOUSE_BUTTON_RIGHT)
                }
                (_, PointerButton::Middle) => {
                    Some(ffi::GhosttyMouseButton::GHOSTTY_MOUSE_BUTTON_MIDDLE)
                }
            };
            let held = input.left_held || input.action == PointerAction::Press;
            self.encode_mouse(action, button, held, input.mods, (input.x, input.y), out);
            return PointerOutcome {
                to_program: true,
                ..PointerOutcome::default()
            };
        }
        let mut outcome = PointerOutcome::default();
        let (col, row) = self.cell_at(input.x, input.y);
        let Some(grid_ref) = self.grid_ref(col, row) else {
            return outcome;
        };
        let position = ffi::GhosttySurfacePosition {
            x: input.x,
            y: input.y,
        };
        let mut selection: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
        use ffi::GhosttySelectionGestureEventOption as O;
        let result = match (input.action, input.button, input.left_held) {
            (PointerAction::Press, PointerButton::Left, _) => {
                let event = self.pointer.press;
                set_option(event, O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &grid_ref);
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION,
                    &position,
                );
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS,
                    &input.time_ns,
                );
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS,
                    &input.repeat_interval_ns,
                );
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_DISTANCE,
                    &input.repeat_distance,
                );
                let result = unsafe {
                    ffi::ghostty_selection_gesture_event(
                        self.pointer.gesture,
                        self.raw,
                        event,
                        &mut selection,
                    )
                };
                if result != ffi::GhosttyResult::GHOSTTY_SUCCESS {
                    // A single click selects nothing and clears what was selected.
                    outcome.selection_changed = self.clear_selection();
                    return outcome;
                }
                result
            }
            (PointerAction::Motion, _, true) => {
                let event = self.pointer.drag;
                let geometry = self.drag_geometry();
                set_option(event, O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &grid_ref);
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION,
                    &position,
                );
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY,
                    &geometry,
                );
                set_option(
                    event,
                    O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE,
                    &input.rectangle,
                );
                unsafe {
                    ffi::ghostty_selection_gesture_event(
                        self.pointer.gesture,
                        self.raw,
                        event,
                        &mut selection,
                    )
                }
            }
            (PointerAction::Release, PointerButton::Left, _) => {
                let event = self.pointer.release;
                set_option(event, O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &grid_ref);
                unsafe {
                    ffi::ghostty_selection_gesture_event(
                        self.pointer.gesture,
                        self.raw,
                        event,
                        std::ptr::null_mut(),
                    )
                };
                return outcome;
            }
            _ => return outcome,
        };
        if result == ffi::GhosttyResult::GHOSTTY_SUCCESS {
            self.install_selection(Some(&selection));
            outcome.selection_changed = true;
        }
        outcome.autoscroll = if input.action == PointerAction::Motion {
            self.autoscroll_direction()
        } else {
            0
        };
        outcome
    }

    /// One step of scrolling while a selection drag is held past an edge.
    pub fn autoscroll(&mut self, x: f64, y: f64, rectangle: bool) -> PointerOutcome {
        let (col, row) = self.cell_at(x, y);
        let event = self.pointer.tick;
        let geometry = self.drag_geometry();
        let viewport = ffi::GhosttyPointCoordinate {
            x: col,
            y: row as u32,
        };
        let position = ffi::GhosttySurfacePosition { x, y };
        use ffi::GhosttySelectionGestureEventOption as O;
        set_option(
            event,
            O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT,
            &viewport,
        );
        set_option(
            event,
            O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY,
            &geometry,
        );
        set_option(
            event,
            O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION,
            &position,
        );
        set_option(
            event,
            O::GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE,
            &rectangle,
        );
        let mut selection: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
        let result = unsafe {
            ffi::ghostty_selection_gesture_event(
                self.pointer.gesture,
                self.raw,
                event,
                &mut selection,
            )
        };
        let mut outcome = PointerOutcome::default();
        if result == ffi::GhosttyResult::GHOSTTY_SUCCESS {
            self.install_selection(Some(&selection));
            outcome.selection_changed = true;
            outcome.autoscroll = self.autoscroll_direction();
        }
        outcome
    }

    /// The wheel, `rows` lines (negative is up). Returns true when the view itself scrolled.
    /// A program that asked for the mouse gets wheel buttons; a full-screen program (less, vim)
    /// without it gets arrow keys, as mode 1007 asks; otherwise the scrollback moves.
    pub fn wheel(&mut self, rows: i32, x: f64, y: f64, mods: u16, out: &mut Vec<u8>) -> bool {
        if rows == 0 {
            return false;
        }
        if self.mouse_tracking() && mods & MODS_SHIFT == 0 {
            let button = if rows < 0 {
                ffi::GhosttyMouseButton::GHOSTTY_MOUSE_BUTTON_FOUR
            } else {
                ffi::GhosttyMouseButton::GHOSTTY_MOUSE_BUTTON_FIVE
            };
            for _ in 0..rows.unsigned_abs() {
                self.encode_mouse(
                    ffi::GhosttyMouseAction::GHOSTTY_MOUSE_ACTION_PRESS,
                    Some(button),
                    false,
                    mods,
                    (x, y),
                    out,
                );
            }
            return false;
        }
        if self.on_alternate_screen() && self.mode(MODE_ALTERNATE_SCROLL) {
            let key = if rows < 0 {
                ffi::GhosttyKey::GHOSTTY_KEY_ARROW_UP
            } else {
                ffi::GhosttyKey::GHOSTTY_KEY_ARROW_DOWN
            };
            let input = KeyInput {
                key,
                mods: 0,
                consumed_mods: 0,
                action: KeyAction::Press,
                text: "",
                unshifted: 0,
                composing: false,
            };
            for _ in 0..rows.unsigned_abs() {
                self.encode_key(&input, out);
            }
            return false;
        }
        self.scroll(rows as isize);
        true
    }
}

/// What may start a link written as plain text.
const LINK_SCHEMES: [&str; 6] = [
    "https://", "http://", "file://", "mailto:", "ftp://", "ssh://",
];
/// Characters that end a link written as plain text, besides spaces.
const LINK_BOUNDARIES: &str = " \t\"'<>`|{}[]()";
/// Punctuation a sentence puts after a link, not part of it.
const LINK_TRAILING: &[char] = &['.', ',', ';', ':', '!', '?', '\'', '"', ')', ']', '>'];

impl Ghostty {
    /// The link under a position: a hyperlink the program marked (OSC 8), or a URL in the text.
    pub fn link_at(&self, x: f64, y: f64) -> Option<String> {
        let (col, row) = self.cell_at(x, y);
        let grid_ref = self.grid_ref(col, row)?;
        let mut length = 0usize;
        // SAFETY: the ref is fresh; the first call asks for the size, the second fills the buffer.
        let marked = unsafe {
            ffi::ghostty_grid_ref_hyperlink_uri(&grid_ref, std::ptr::null_mut(), 0, &mut length)
        };
        if marked == ffi::GhosttyResult::GHOSTTY_OUT_OF_SPACE && length > 0 {
            let mut uri = vec![0u8; length];
            let filled = unsafe {
                ffi::ghostty_grid_ref_hyperlink_uri(
                    &grid_ref,
                    uri.as_mut_ptr(),
                    length,
                    &mut length,
                )
            };
            if filled == ffi::GhosttyResult::GHOSTTY_SUCCESS {
                uri.truncate(length);
                return String::from_utf8(uri).ok();
            }
        }
        let boundaries: Vec<u32> = LINK_BOUNDARIES.chars().map(|c| c as u32).collect();
        let mut options: ffi::GhosttyTerminalSelectWordOptions = unsafe { std::mem::zeroed() };
        options.size = std::mem::size_of::<ffi::GhosttyTerminalSelectWordOptions>();
        options.ref_ = grid_ref;
        options.boundary_codepoints = boundaries.as_ptr();
        options.boundary_codepoints_len = boundaries.len();
        let mut word: ffi::GhosttySelection = unsafe { std::mem::zeroed() };
        if unsafe { ffi::ghostty_terminal_select_word(self.raw, &options, &mut word) }
            != ffi::GhosttyResult::GHOSTTY_SUCCESS
        {
            return None;
        }
        let text = self.format_selection(&word)?.replace('\n', "");
        let start = LINK_SCHEMES
            .iter()
            .filter_map(|scheme| text.find(scheme))
            .min()?;
        let link = text[start..].trim_end_matches(LINK_TRAILING);
        let after_scheme = link
            .split_once(':')
            .map_or("", |(_, rest)| rest.trim_start_matches('/'));
        (!after_scheme.is_empty()).then(|| link.to_owned())
    }
}

/// DEC private mode 1007: the wheel sends arrow keys on the alternate screen.
const MODE_ALTERNATE_SCROLL: ffi::GhosttyMode = 1007;
