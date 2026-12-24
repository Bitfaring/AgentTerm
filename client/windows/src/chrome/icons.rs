//! The signs of Windows' own icon font, by what they stand for here.

pub const TERMINAL: char = '\u{E756}';
pub const AGENT: char = '\u{E99A}';
pub const COMPUTER: char = '\u{E977}';
pub const FOLDER: char = '\u{E8B7}';
pub const PHONE: char = '\u{E8EA}';
pub const ADD: char = '\u{E710}';
pub const CLOSE: char = '\u{E711}';
pub const DOWN: char = '\u{E70D}';
pub const UP: char = '\u{E74A}';
pub const PANEL: char = '\u{E90D}';
pub const SESSIONS: char = '\u{E756}';
pub const REMOVE: char = '\u{E74D}';
pub const MINIMIZE: char = '\u{E921}';
pub const MAXIMIZE: char = '\u{E922}';
pub const RESTORE: char = '\u{E923}';
pub const CLOSE_WINDOW: char = '\u{E8BB}';
pub const NEW_WINDOW: char = '\u{E78B}';
pub const DONE: char = '\u{E73E}';
pub const HOME: char = '\u{E80F}';
pub const RIGHT: char = '\u{E76C}';
pub const PLUGIN: char = '\u{EA86}';
/// Windows has none of these: they are drawn.
pub const BRANCH: char = '\u{F0000}';
pub const SPLIT_RIGHT: char = '\u{F0001}';
pub const SPLIT_DOWN: char = '\u{F0002}';

/// By the names plugins use, which docs/PLUGINS.md lists. Another is shown as a plugin's.
pub fn named(name: &str) -> char {
    match name {
        "agent" => AGENT,
        "terminal" => TERMINAL,
        "computer" => COMPUTER,
        "folder" => FOLDER,
        "phone" => PHONE,
        "add" => ADD,
        "remove" => REMOVE,
        "close" => CLOSE,
        "check" => DONE,
        "up" => UP,
        "home" => HOME,
        "file" => '\u{E8A5}',
        "refresh" => '\u{E72C}',
        "undo" => '\u{E7A7}',
        "edit" => '\u{E70F}',
        "search" => '\u{E721}',
        "settings" => '\u{E713}',
        "book" => '\u{E82D}',
        "server" => '\u{E968}',
        "link" => '\u{E71B}',
        "history" => '\u{E81C}',
        "star" => '\u{E734}',
        "warning" => '\u{E7BA}',
        "bolt" => '\u{E945}',
        "branch" => BRANCH,
        "download" => '\u{E896}',
        "upload" => '\u{E898}',
        "open" => '\u{E8A7}',
        _ => PLUGIN,
    }
}
