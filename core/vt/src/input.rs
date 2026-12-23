//! What is typed, as the program in the terminal expects it at that moment.

use std::ptr;

use crate::{Error, Terminal, check, sys};

/// Keys that are not text.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum Key {
    Backspace = 53,
    Enter = 58,
    Tab = 64,
    Delete = 68,
    End = 69,
    Home = 71,
    PageDown = 73,
    PageUp = 74,
    Down = 75,
    Left = 76,
    Right = 77,
    Up = 78,
    Escape = 120,
    Insert = 72,
    F1 = 121,
    F2,
    F3,
    F4,
    F5,
    F6,
    F7,
    F8,
    F9,
    F10,
    F11,
    F12,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Modifiers {
    pub shift: bool,
    pub control: bool,
    pub alt: bool,
}

impl Modifiers {
    pub(crate) fn bits(self) -> u16 {
        u16::from(self.shift) | u16::from(self.control) << 1 | u16::from(self.alt) << 2
    }
}

const LETTER_A: i32 = 20;
const DIGIT_0: i32 = 6;

impl Terminal {
    pub fn encode_key(&self, key: Key, modifiers: Modifiers) -> Result<Vec<u8>, Error> {
        self.encode(key as i32, modifiers, None)
    }

    /// A character held together with Control or Alt. Without either it is its own bytes.
    pub fn encode_character(&self, character: char, modifiers: Modifiers) -> Result<Vec<u8>, Error> {
        if !modifiers.control && !modifiers.alt {
            return Ok(character.to_string().into_bytes());
        }
        let key = match character.to_ascii_lowercase() {
            letter @ 'a'..='z' => LETTER_A + (letter as i32 - 'a' as i32),
            digit @ '0'..='9' => DIGIT_0 + (digit as i32 - '0' as i32),
            _ => 0,
        };
        self.encode(key, modifiers, Some(character.to_ascii_lowercase()))
    }

    fn encode(&self, key: i32, modifiers: Modifiers, text: Option<char>) -> Result<Vec<u8>, Error> {
        let (mut encoder, mut event) = (ptr::null_mut(), ptr::null_mut());
        let mut utf8 = [0; 4];
        let mut encoded = [0u8; 128];
        let mut length = 0;
        // SAFETY: both handles are freed whatever happens; null is taken by the free functions.
        unsafe {
            let result = (|| {
                check(sys::ghostty_key_encoder_new(ptr::null(), &mut encoder))?;
                check(sys::ghostty_key_event_new(ptr::null(), &mut event))?;
                check(sys::ghostty_key_encoder_set_from_terminal(encoder, self.handle))?;
                // After the terminal's, which put it back. On Apple's systems an Option key is not
                // Alt unless this says so; whether it is, the app decided before it came here.
                check(sys::ghostty_key_encoder_set(
                    encoder,
                    sys::KEY_ENCODER_OPTION_AS_ALT,
                    ptr::from_ref(&sys::OPTION_AS_ALT_TRUE).cast(),
                ))?;
                check(sys::ghostty_key_event_set_action(event, sys::KEY_PRESS))?;
                check(sys::ghostty_key_event_set_key(event, key))?;
                check(sys::ghostty_key_event_set_mods(event, modifiers.bits()))?;
                if let Some(character) = text {
                    let text = character.encode_utf8(&mut utf8);
                    check(sys::ghostty_key_event_set_utf8(
                        event,
                        sys::Text {
                            ptr: text.as_ptr(),
                            len: text.len(),
                        },
                    ))?;
                    check(sys::ghostty_key_event_set_unshifted_codepoint(
                        event,
                        character as u32,
                    ))?;
                }
                check(sys::ghostty_key_encoder_encode(
                    encoder,
                    event,
                    encoded.as_mut_ptr(),
                    encoded.len(),
                    &mut length,
                ))
            })();
            sys::ghostty_key_event_free(event);
            sys::ghostty_key_encoder_free(encoder);
            result?;
        }
        Ok(encoded[..length].to_vec())
    }

    /// Text from elsewhere. It is marked as pasted for a program that asked for that, and nothing
    /// in it can end the mark.
    pub fn encode_paste(&self, text: &str) -> Result<Vec<u8>, Error> {
        const BRACKETED_PASTE: u16 = 2004;
        let mut mode = sys::ModeValue {
            mode: BRACKETED_PASTE,
            value: false,
        };
        let mut data = text.as_bytes().to_vec();
        let mut encoded = vec![0u8; data.len() + 32];
        let mut length = 0;
        // SAFETY: the types are the header's; `data` may be changed by the call and is a copy.
        unsafe {
            check(sys::ghostty_terminal_get(
                self.handle,
                sys::DATA_MODE,
                (&raw mut mode).cast(),
            ))?;
            check(sys::ghostty_paste_encode(
                data.as_mut_ptr(),
                data.len(),
                mode.value,
                encoded.as_mut_ptr(),
                encoded.len(),
                &mut length,
            ))?;
        }
        encoded.truncate(length);
        Ok(encoded)
    }
}
