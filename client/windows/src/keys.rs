//! Which key is what: for the window, or for the program in the terminal.

use agentterm_model::{Key, Modifiers};
use windows::Win32::UI::Input::KeyboardAndMouse::*;

/// What the window does itself.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Shortcut {
    NewTerminal,
    OpenFolder,
    NewWindow,
    SplitRight,
    SplitDown,
    OtherHalf,
    CloseTab,
    NextTab,
    PreviousTab,
    Tab(usize),
    /// Without a selection it is the program's, when it is Ctrl+C.
    Copy {
        or_types: bool,
    },
    Paste,
    SelectAll,
    Larger,
    Smaller,
    UsualSize,
    List,
    Options,
    FullScreen,
    PageUp,
    PageDown,
}

pub fn shortcut(key: VIRTUAL_KEY, modifiers: Modifiers) -> Option<Shortcut> {
    let Modifiers { shift, alt, control } = modifiers;
    let found = match (control, shift, alt) {
        (true, true, false) => match key {
            VK_T => Shortcut::NewTerminal,
            VK_O => Shortcut::OpenFolder,
            VK_N => Shortcut::NewWindow,
            VK_D => Shortcut::SplitRight,
            VK_E => Shortcut::SplitDown,
            VK_J => Shortcut::OtherHalf,
            VK_W => Shortcut::CloseTab,
            VK_TAB => Shortcut::PreviousTab,
            VK_C => Shortcut::Copy { or_types: false },
            VK_V => Shortcut::Paste,
            VK_A => Shortcut::SelectAll,
            VK_B => Shortcut::List,
            VK_OEM_PLUS => Shortcut::Larger,
            _ => return None,
        },
        (true, false, false) => match key {
            VK_TAB => Shortcut::NextTab,
            VK_C => Shortcut::Copy { or_types: true },
            VK_INSERT => Shortcut::Copy { or_types: false },
            VK_V => Shortcut::Paste,
            VK_OEM_PLUS | VK_ADD => Shortcut::Larger,
            VK_OEM_MINUS | VK_SUBTRACT => Shortcut::Smaller,
            VK_0 | VK_NUMPAD0 => Shortcut::UsualSize,
            VK_OEM_COMMA => Shortcut::Options,
            _ => return None,
        },
        (true, false, true) if (VK_1.0..=VK_9.0).contains(&key.0) => {
            Shortcut::Tab(usize::from(key.0 - VK_1.0))
        }
        (false, true, false) => match key {
            VK_INSERT => Shortcut::Paste,
            VK_PRIOR => Shortcut::PageUp,
            VK_NEXT => Shortcut::PageDown,
            _ => return None,
        },
        (false, false, false) if key == VK_F11 => Shortcut::FullScreen,
        _ => return None,
    };
    Some(found)
}

/// The keys that are no character.
pub fn special(key: VIRTUAL_KEY) -> Option<Key> {
    let found = match key {
        VK_BACK => Key::Backspace,
        VK_RETURN => Key::Enter,
        VK_TAB => Key::Tab,
        VK_ESCAPE => Key::Escape,
        VK_DELETE => Key::Delete,
        VK_INSERT => Key::Insert,
        VK_HOME => Key::Home,
        VK_END => Key::End,
        VK_PRIOR => Key::PageUp,
        VK_NEXT => Key::PageDown,
        VK_UP => Key::Up,
        VK_DOWN => Key::Down,
        VK_LEFT => Key::Left,
        VK_RIGHT => Key::Right,
        VK_F1 => Key::F1,
        VK_F2 => Key::F2,
        VK_F3 => Key::F3,
        VK_F4 => Key::F4,
        VK_F5 => Key::F5,
        VK_F6 => Key::F6,
        VK_F7 => Key::F7,
        VK_F8 => Key::F8,
        VK_F9 => Key::F9,
        VK_F10 => Key::F10,
        VK_F11 => Key::F11,
        VK_F12 => Key::F12,
        _ => return None,
    };
    Some(found)
}

fn is_down(key: VIRTUAL_KEY) -> bool {
    // SAFETY: a plain call.
    unsafe { GetKeyState(key.0.into()) < 0 }
}

pub fn modifiers() -> Modifiers {
    Modifiers {
        shift: is_down(VK_SHIFT),
        alt: is_down(VK_MENU),
        control: is_down(VK_CONTROL),
    }
}

/// AltGr, which Windows says as Ctrl with the right Alt, is for characters of the layout.
pub fn is_alt_gr() -> bool {
    is_down(VK_RMENU) && is_down(VK_CONTROL)
}

/// What a key is on this keyboard without any other held.
pub fn character(key: VIRTUAL_KEY) -> Option<char> {
    /// Set for an accent that waits for its letter.
    const DEAD: u32 = 1 << 31;
    // SAFETY: a plain call.
    let mapped = unsafe { MapVirtualKeyW(key.0.into(), MAPVK_VK_TO_CHAR) };
    let character = char::from_u32(mapped & !DEAD).filter(|c| !c.is_control())?;
    Some(character.to_ascii_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn held(control: bool, shift: bool, alt: bool) -> Modifiers {
        Modifiers { shift, alt, control }
    }

    #[test]
    fn the_window_takes_only_its_own_keys() {
        let control = held(true, false, false);
        assert_eq!(shortcut(VK_C, control), Some(Shortcut::Copy { or_types: true }));
        assert_eq!(shortcut(VK_V, control), Some(Shortcut::Paste));
        assert_eq!(shortcut(VK_TAB, control), Some(Shortcut::NextTab));
        assert_eq!(shortcut(VK_3, held(true, false, true)), Some(Shortcut::Tab(2)));
        // What shells, tmux and the agents use stays theirs.
        for key in [VK_A, VK_B, VK_D, VK_E, VK_K, VK_L, VK_O, VK_R, VK_T, VK_W, VK_Z] {
            assert_eq!(shortcut(key, control), None);
        }
        for key in [VK_UP, VK_HOME, VK_RETURN, VK_F4, VK_TAB] {
            assert_eq!(shortcut(key, held(false, false, false)), None);
        }
        assert_eq!(shortcut(VK_TAB, held(false, true, false)), None);
    }

    #[test]
    fn a_key_is_named_as_on_the_keyboard() {
        assert_eq!(special(VK_F12), Some(Key::F12));
        assert_eq!(special(VK_A), None);
        assert_eq!(character(VK_A), Some('a'));
        assert_eq!(character(VK_SPACE), Some(' '));
        assert_eq!(character(VK_SHIFT), None);
    }
}
