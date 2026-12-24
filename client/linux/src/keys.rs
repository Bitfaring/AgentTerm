//! Which key is what: for the window, or for the program in the terminal.

use agentterm_desktop::Axis;
use agentterm_model::{Key, Modifiers};
use gtk::{gdk, prelude::*};

/// What the window does itself.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Shortcut {
    NewTerminal,
    OpenFolder,
    NewWindow,
    CloseTab,
    NextTab,
    PreviousTab,
    Tab(usize),
    Copy,
    Paste,
    SelectAll,
    Larger,
    Smaller,
    UsualSize,
    List,
    Panel,
    Options,
    FullScreen,
    Split(Axis),
    OtherHalf,
}

/// As in the terminals of Linux: what is held with Control alone is the program's, but for what no
/// program has a use for.
pub fn shortcut(key: gdk::Key, modifiers: Modifiers) -> Option<Shortcut> {
    let Modifiers { shift, alt, control } = modifiers;
    let found = match (control, shift, alt) {
        (true, true, false) => match key.to_lower() {
            gdk::Key::t => Shortcut::NewTerminal,
            gdk::Key::o => Shortcut::OpenFolder,
            gdk::Key::n => Shortcut::NewWindow,
            gdk::Key::w => Shortcut::CloseTab,
            gdk::Key::ISO_Left_Tab | gdk::Key::Tab => Shortcut::PreviousTab,
            gdk::Key::c => Shortcut::Copy,
            gdk::Key::v => Shortcut::Paste,
            gdk::Key::a => Shortcut::SelectAll,
            gdk::Key::b => Shortcut::List,
            gdk::Key::p => Shortcut::Panel,
            gdk::Key::d => Shortcut::Split(Axis::SideBySide),
            gdk::Key::e => Shortcut::Split(Axis::Stacked),
            gdk::Key::j => Shortcut::OtherHalf,
            gdk::Key::plus | gdk::Key::equal => Shortcut::Larger,
            _ => return None,
        },
        (true, false, false) => match key {
            gdk::Key::Tab => Shortcut::NextTab,
            gdk::Key::Insert => Shortcut::Copy,
            gdk::Key::plus | gdk::Key::equal | gdk::Key::KP_Add => Shortcut::Larger,
            gdk::Key::minus | gdk::Key::KP_Subtract => Shortcut::Smaller,
            gdk::Key::_0 | gdk::Key::KP_0 => Shortcut::UsualSize,
            gdk::Key::comma => Shortcut::Options,
            _ => return None,
        },
        (false, false, true) => match key.to_unicode().and_then(|c| c.to_digit(10)) {
            Some(digit @ 1..=9) => Shortcut::Tab(digit as usize - 1),
            _ => return None,
        },
        (false, true, false) if key == gdk::Key::Insert => Shortcut::Paste,
        (false, false, false) if key == gdk::Key::F11 => Shortcut::FullScreen,
        _ => return None,
    };
    Some(found)
}

/// The keys that are no character.
pub fn special(key: gdk::Key) -> Option<Key> {
    Some(match key {
        gdk::Key::BackSpace => Key::Backspace,
        gdk::Key::Return | gdk::Key::KP_Enter | gdk::Key::ISO_Enter => Key::Enter,
        gdk::Key::Tab | gdk::Key::ISO_Left_Tab | gdk::Key::KP_Tab => Key::Tab,
        gdk::Key::Escape => Key::Escape,
        gdk::Key::Delete | gdk::Key::KP_Delete => Key::Delete,
        gdk::Key::Insert | gdk::Key::KP_Insert => Key::Insert,
        gdk::Key::Home | gdk::Key::KP_Home => Key::Home,
        gdk::Key::End | gdk::Key::KP_End => Key::End,
        gdk::Key::Page_Up | gdk::Key::KP_Page_Up => Key::PageUp,
        gdk::Key::Page_Down | gdk::Key::KP_Page_Down => Key::PageDown,
        gdk::Key::Up | gdk::Key::KP_Up => Key::Up,
        gdk::Key::Down | gdk::Key::KP_Down => Key::Down,
        gdk::Key::Left | gdk::Key::KP_Left => Key::Left,
        gdk::Key::Right | gdk::Key::KP_Right => Key::Right,
        gdk::Key::F1 => Key::F1,
        gdk::Key::F2 => Key::F2,
        gdk::Key::F3 => Key::F3,
        gdk::Key::F4 => Key::F4,
        gdk::Key::F5 => Key::F5,
        gdk::Key::F6 => Key::F6,
        gdk::Key::F7 => Key::F7,
        gdk::Key::F8 => Key::F8,
        gdk::Key::F9 => Key::F9,
        gdk::Key::F10 => Key::F10,
        gdk::Key::F11 => Key::F11,
        gdk::Key::F12 => Key::F12,
        _ => return None,
    })
}

pub fn modifiers(state: gdk::ModifierType) -> Modifiers {
    Modifiers {
        shift: state.contains(gdk::ModifierType::SHIFT_MASK),
        control: state.contains(gdk::ModifierType::CONTROL_MASK),
        alt: state.contains(gdk::ModifierType::ALT_MASK),
    }
}

/// The key as a Latin keyboard has it, for what is held with Control or Alt: Ctrl+C is the same
/// key while the layout is of another script.
pub fn latin(key: gdk::Key, code: u32) -> gdk::Key {
    let is_latin = |key: &gdk::Key| key.to_unicode().is_none_or(|c| c.is_ascii());
    if is_latin(&key) {
        return key;
    }
    let all = gdk::Display::default().and_then(|display| display.map_keycode(code));
    let plain = all.into_iter().flatten().filter(|(place, _)| place.level() == 0);
    plain
        .map(|(_, key)| key)
        .find(|key| key.to_unicode().is_some_and(|c| c.is_ascii()))
        .unwrap_or(key)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_programs_use_is_left_to_them() {
        let control = Modifiers {
            control: true,
            ..Modifiers::default()
        };
        for key in [gdk::Key::c, gdk::Key::v, gdk::Key::w, gdk::Key::a, gdk::Key::t] {
            assert_eq!(shortcut(key, control), None);
        }
        let both = Modifiers {
            shift: true,
            ..control
        };
        assert_eq!(shortcut(gdk::Key::C, both), Some(Shortcut::Copy));
        let alt = Modifiers {
            alt: true,
            ..Modifiers::default()
        };
        assert_eq!(shortcut(gdk::Key::_3, alt), Some(Shortcut::Tab(2)));
        assert_eq!(shortcut(gdk::Key::b, alt), None);
    }
}
