//! What a mouse does on a terminal: it selects text, or the program is told of it.

use std::{ffi::c_int, ptr, time::Duration};

use crate::{Error, Modifiers, Terminal, check, sys};

/// Where a pointer is, in the window's own units from the corner of the first cell.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Place {
    pub x: f64,
    pub y: f64,
    pub cell_width: f64,
    pub cell_height: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum Button {
    Left = 1,
    Right = 2,
    Middle = 3,
    WheelUp = 4,
    WheelDown = 5,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum Action {
    Press = 0,
    Release = 1,
    Move = 2,
}

/// What an address on the screen does not go on through: blanks, quotes and the lines of boxes.
const AROUND_LINKS: &[char] = &[
    '\0', ' ', '\t', '\u{a0}', '"', '`', '<', '>', '|', '│', '┃', '║', '“', '”',
];

/// The address in a word of the screen, without what belongs to the sentence around it.
fn address_in(word: &str) -> Option<&str> {
    let start = [word.find("https://"), word.find("http://")];
    let mut link = &word[start.into_iter().flatten().min()?..];
    loop {
        let last = link.chars().next_back()?;
        let is_open = |open: char, close: char| {
            last == close && link.matches(close).count() > link.matches(open).count()
        };
        let is_around =
            ".,;:!?'’*…".contains(last) || is_open('(', ')') || is_open('[', ']') || is_open('{', '}');
        if !is_around {
            break;
        }
        link = &link[..link.len() - last.len_utf8()];
    }
    is_web(link).then_some(link)
}

/// A program can name any address: only the web's are opened, never a file or a program.
fn is_web(link: &str) -> bool {
    let rest = link.strip_prefix("https://").or(link.strip_prefix("http://"));
    rest.is_some_and(|rest| !rest.is_empty() && !rest.starts_with('/'))
        && !link.chars().any(|c| c.is_control() || c.is_whitespace())
}

const DOUBLE_CLICK: Duration = Duration::from_millis(500);

/// Said by the program with OSC 8.
fn given_link(cell: &sys::GridRef) -> Option<String> {
    let mut len = 0;
    // SAFETY: a cell of a terminal that does not change meanwhile; first only the size is asked.
    let result = unsafe { sys::ghostty_grid_ref_hyperlink_uri(cell, ptr::null_mut(), 0, &mut len) };
    if result != sys::OUT_OF_SPACE {
        return None;
    }
    let mut link = vec![0; len];
    // SAFETY: as above, with as much room as was asked for.
    let result = unsafe { sys::ghostty_grid_ref_hyperlink_uri(cell, link.as_mut_ptr(), len, &mut len) };
    (result == sys::SUCCESS).then(|| String::from_utf8(link).ok())?
}

impl Terminal {
    fn columns(&self) -> u16 {
        self.get(sys::DATA_COLS, 0)
    }

    fn rows(&self) -> u16 {
        self.get(sys::DATA_ROWS, 0)
    }

    /// The nearest cell in view.
    fn cell_at(&self, place: Place) -> Result<sys::GridRef, Error> {
        let nearest = |at: f64, size: f64, count: u16| (at / size).clamp(0.0, f64::from(count.max(1) - 1));
        let point = sys::Point {
            tag: sys::POINT_VIEWPORT,
            value: sys::PointValue {
                coordinate: sys::Coordinate {
                    x: nearest(place.x, place.cell_width, self.columns()) as u16,
                    y: nearest(place.y, place.cell_height, self.rows()) as u32,
                },
            },
        };
        let mut found = sys::GridRef {
            node: ptr::null_mut(),
            x: 0,
            y: 0,
        };
        // SAFETY: a valid handle, and a valid place for the result.
        check(unsafe { sys::ghostty_terminal_grid_ref(self.handle, point, &mut found) })?;
        Ok(found)
    }

    /// Starts a selection. The second press in the same place selects by words, the third by
    /// lines. `at` is the time of any clock that only goes forward.
    pub fn select_from(&mut self, place: Place, at: Duration) -> Result<(), Error> {
        let cell = self.cell_at(place)?;
        self.gesture(sys::GESTURE_PRESS, |event| {
            event.set(sys::GESTURE_REF, &cell)?;
            event.set(sys::GESTURE_POSITION, &[place.x, place.y])?;
            event.set(sys::GESTURE_REPEAT_DISTANCE, &place.cell_width)?;
            event.set(sys::GESTURE_TIME, &(at.as_nanos() as u64))?;
            event.set(sys::GESTURE_REPEAT_INTERVAL, &(DOUBLE_CLICK.as_nanos() as u64))
        })
    }

    /// The pointer moved with the button held.
    pub fn select_to(&mut self, place: Place, is_block: bool) -> Result<(), Error> {
        let cell = self.cell_at(place)?;
        let geometry = sys::GestureGeometry {
            columns: self.columns().into(),
            cell_width: place.cell_width.round().max(1.0) as u32,
            padding_left: 0,
            screen_height: (place.cell_height * f64::from(self.rows())).round().max(1.0) as u32,
        };
        self.gesture(sys::GESTURE_DRAG, |event| {
            event.set(sys::GESTURE_REF, &cell)?;
            event.set(sys::GESTURE_POSITION, &[place.x, place.y])?;
            event.set(sys::GESTURE_RECTANGLE, &is_block)?;
            event.set(sys::GESTURE_GEOMETRY, &geometry)
        })
    }

    pub fn end_select(&mut self) -> Result<(), Error> {
        let mut event = GestureEvent::new(sys::GESTURE_RELEASE)?;
        let gesture = self.gesture_handle()?;
        let mut selection = sys::Selection::NONE;
        // Nothing comes of it but that the button is up.
        // SAFETY: valid handles, and a valid place for the result.
        unsafe { sys::ghostty_selection_gesture_event(gesture, self.handle, event.handle(), &mut selection) };
        Ok(())
    }

    fn gesture(
        &mut self,
        kind: c_int,
        fill: impl FnOnce(&GestureEvent) -> Result<(), Error>,
    ) -> Result<(), Error> {
        let mut event = GestureEvent::new(kind)?;
        fill(&event)?;
        let gesture = self.gesture_handle()?;
        let mut selection = sys::Selection::NONE;
        // SAFETY: valid handles; the selection is used before the terminal changes.
        unsafe {
            let result =
                sys::ghostty_selection_gesture_event(gesture, self.handle, event.handle(), &mut selection);
            let selected = match result {
                sys::SUCCESS => (&raw const selection).cast(),
                // One press selects nothing, and ends what was selected.
                sys::NO_VALUE => ptr::null(),
                failed => return Err(Error(failed)),
            };
            check(sys::ghostty_terminal_set(
                self.handle,
                sys::OPT_SELECTION,
                selected,
            ))
        }
    }

    fn gesture_handle(&mut self) -> Result<sys::Gesture, Error> {
        if self.gesture.is_null() {
            // SAFETY: a valid place for the result. The terminal frees it.
            check(unsafe { sys::ghostty_selection_gesture_new(ptr::null(), &mut self.gesture) })?;
        }
        Ok(self.gesture)
    }

    /// The web address at a place: the one a program gave its text, or one that is written there.
    pub fn link_at(&self, place: Place) -> Option<String> {
        let cell = self.cell_at(place).ok()?;
        if let Some(link) = given_link(&cell) {
            return is_web(&link).then_some(link);
        }
        let boundaries: Vec<u32> = AROUND_LINKS.iter().map(|c| u32::from(*c)).collect();
        let options = sys::SelectWord {
            size: size_of::<sys::SelectWord>(),
            at: cell,
            boundaries: boundaries.as_ptr(),
            boundary_count: boundaries.len(),
        };
        let mut selection = sys::Selection::NONE;
        // SAFETY: a valid handle; the selection is used before the terminal changes.
        let result = unsafe { sys::ghostty_terminal_select_word(self.handle, &options, &mut selection) };
        if result != sys::SUCCESS {
            return None;
        }
        let word = String::from_utf8(self.format_selection(&selection).ok()?).ok()?;
        address_in(&word).map(Into::into)
    }

    pub fn select_all(&mut self) -> Result<(), Error> {
        let mut selection = sys::Selection::NONE;
        // SAFETY: valid handles; the selection is used before the terminal changes.
        unsafe {
            check(sys::ghostty_terminal_select_all(self.handle, &mut selection))?;
            check(sys::ghostty_terminal_set(
                self.handle,
                sys::OPT_SELECTION,
                (&raw const selection).cast(),
            ))
        }
    }

    pub fn clear_selection(&mut self) {
        // SAFETY: a valid handle; null clears it.
        unsafe { sys::ghostty_terminal_set(self.handle, sys::OPT_SELECTION, ptr::null()) };
    }

    /// The selected text, with lines the screen wrapped as one. `None` when nothing is selected.
    pub fn selected_text(&self) -> Option<String> {
        let mut selection = sys::Selection::NONE;
        // SAFETY: a valid handle, and the type the header names.
        let result = unsafe {
            sys::ghostty_terminal_get(self.handle, sys::DATA_SELECTION, (&raw mut selection).cast())
        };
        if result != sys::SUCCESS {
            return None;
        }
        let bytes = self.format_selection(&selection).ok()?;
        Some(String::from_utf8_lossy(&bytes).into_owned())
    }

    /// Whether the program asked to be told of the mouse.
    pub fn wants_mouse(&self) -> bool {
        self.get(sys::DATA_MOUSE_TRACKING, false)
    }

    /// What tells the program, empty when it did not ask for this.
    pub fn encode_mouse(
        &self,
        action: Action,
        button: Option<Button>,
        place: Place,
        modifiers: Modifiers,
    ) -> Result<Vec<u8>, Error> {
        let size = sys::MouseSize {
            size: size_of::<sys::MouseSize>(),
            screen_width: (place.cell_width * f64::from(self.columns())).round() as u32,
            screen_height: (place.cell_height * f64::from(self.rows())).round() as u32,
            cell_width: place.cell_width.round().max(1.0) as u32,
            cell_height: place.cell_height.round().max(1.0) as u32,
            padding: [0; 4],
        };
        // In whole units for a cell, or a place far to the right is taken for the next one.
        let position = sys::MousePosition {
            x: ((place.x / place.cell_width).max(0.0) * f64::from(size.cell_width)) as f32,
            y: ((place.y / place.cell_height).max(0.0) * f64::from(size.cell_height)) as f32,
        };
        let is_held = button.is_some() && action != Action::Release;
        let (mut encoder, mut event) = (ptr::null_mut(), ptr::null_mut());
        let mut encoded = [0u8; 64];
        let mut length = 0;
        // SAFETY: both handles are freed whatever happens; null is taken by the free functions.
        unsafe {
            let result = (|| {
                check(sys::ghostty_mouse_encoder_new(ptr::null(), &mut encoder))?;
                check(sys::ghostty_mouse_event_new(ptr::null(), &mut event))?;
                check(sys::ghostty_mouse_encoder_set_from_terminal(encoder, self.handle))?;
                let size = (&raw const size).cast();
                check(sys::ghostty_mouse_encoder_set(encoder, sys::MOUSE_SIZE, size))?;
                let held = (&raw const is_held).cast();
                check(sys::ghostty_mouse_encoder_set(encoder, sys::MOUSE_IS_HELD, held))?;
                check(sys::ghostty_mouse_event_set_action(event, action as c_int))?;
                if let Some(button) = button {
                    check(sys::ghostty_mouse_event_set_button(event, button as c_int))?;
                }
                check(sys::ghostty_mouse_event_set_mods(event, modifiers.bits()))?;
                check(sys::ghostty_mouse_event_set_position(event, position))?;
                let (out, room) = (encoded.as_mut_ptr(), encoded.len());
                check(sys::ghostty_mouse_encoder_encode(
                    encoder,
                    event,
                    out,
                    room,
                    &mut length,
                ))
            })();
            sys::ghostty_mouse_event_free(event);
            sys::ghostty_mouse_encoder_free(encoder);
            result?;
        }
        Ok(encoded[..length].to_vec())
    }
}

struct GestureEvent(sys::GestureEvent);

impl GestureEvent {
    fn new(kind: c_int) -> Result<Self, Error> {
        let mut event = ptr::null_mut();
        // SAFETY: a valid place for the result.
        check(unsafe { sys::ghostty_selection_gesture_event_new(ptr::null(), &mut event, kind) })?;
        Ok(Self(event))
    }

    fn handle(&mut self) -> sys::GestureEvent {
        self.0
    }

    /// Each caller passes the type the header names for the option.
    fn set<T>(&self, option: c_int, value: &T) -> Result<(), Error> {
        // SAFETY: as above; the value is copied.
        check(unsafe {
            sys::ghostty_selection_gesture_event_set(self.0, option, ptr::from_ref(value).cast())
        })
    }
}

impl Drop for GestureEvent {
    fn drop(&mut self) {
        // SAFETY: freed once.
        unsafe { sys::ghostty_selection_gesture_event_free(self.0) };
    }
}
