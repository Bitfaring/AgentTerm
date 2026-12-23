//! Everything around the terminal: the tool bar with what can be started, the bar of places and its
//! list, the tabs, the status bar, menus and dialogs. It is drawn anew each time from the state, and
//! says where what can be clicked is.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use agentterm_model::{App, Computer, State, Status};
use agentterm_protocol::{
    SessionId, SessionInfo, SettingsChange,
    ui::{Area, Notice, View},
};
use qrcodegen::{QrCode, QrCodeEcc};

use crate::{
    draw::{Align, Rect, Renderer, Style},
    fields,
    host::CHANNEL,
    settings::{CursorShape, Settings},
    theme::{self, Color},
    views::{self, Field},
    words,
};

/// What a click does.
#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    /// A place that is not for what is under it.
    Nothing,
    Terminal,
    Scrollbar,
    ListEdge,
    RightEdge,
    BottomEdge,
    ToggleList,
    /// The list of sessions, or nothing in its place when it is there.
    ShowSessions,
    TogglePanel,
    ShowComputers,
    Open(SessionId),
    AskEnd(SessionId),
    End(SessionId),
    ShowStartMenu,
    Start {
        /// The command and title of what a plugin starts, or none for a shell.
        launcher: Option<(String, String)>,
    },
    /// The folder to work in, from now on.
    OpenFolder(String),
    ChooseFolder,
    ShowFolders,
    ForgetFolder(String),
    /// Of another computer, while one is chosen.
    LookInto(String),
    Connect(String),
    AskForget(String),
    Forget(String),
    AddComputer,
    /// With the link that is written in the dialog.
    PairWithIt,
    PairDevice,
    CopyLink,
    RemoveDevice(String),
    TakeControl,
    DismissMessage,
    // Of plugins
    ShowView(String),
    HideView(String),
    ShowViewMenu(String),
    MoveView(String, Area),
    InView {
        view: String,
        action: String,
        /// What a switch is turned to.
        is_on: Option<bool>,
    },
    /// Done only once the user has said yes.
    Ask {
        title: String,
        yes: String,
        action: Box<Action>,
    },
    Answer {
        notice: String,
        action: String,
    },
    HideNotice(String),
    ShowOptions,
    ChangeHost(SettingsChange),
    SaveStartup,
    ShowShells,
    ShowFonts,
    SetFont(String),
    /// Larger by so much, or smaller.
    FontBy(i32),
    SetCursor(CursorShape),
    SetBlinks(bool),
    SetFlashes(bool),
    SetAutostart(bool),
    OpenLink(&'static str),
    ShowPlugins,
    SwitchPlugin(String, bool),
    RemovePlugin(String),
    LookAtPlugin(String),
    ChoosePluginFile,
    TakeOffer,
    ClosePopup,
    Minimize,
    Maximize,
    CloseWindow,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Pointer {
    Arrow,
    Text,
    Hand,
    Resize,
    ResizeHeight,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Hit {
    pub rect: Rect,
    pub action: Action,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Item {
    pub icon: char,
    pub color: Color,
    pub label: String,
    pub keys: &'static str,
    pub action: Action,
    /// A line is drawn above it.
    pub is_apart: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Popup {
    Menu {
        at: (f32, f32),
        items: Vec<Item>,
    },
    Pair,
    AddComputer {
        /// Found in the clipboard.
        link: String,
        /// Which time the dialog is there: each starts anew.
        time: u32,
    },
    /// The folders are in the state.
    Folders,
    Options,
    Plugins,
    /// The plugin is in the state.
    Offer,
    Ask {
        title: String,
        text: String,
        yes: String,
        action: Action,
    },
}

pub mod icons {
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
    pub const DONE: char = '\u{E73E}';
    pub const HOME: char = '\u{E80F}';
    pub const RIGHT: char = '\u{E76C}';
    pub const PLUGIN: char = '\u{EA86}';
    /// Windows has none: it is drawn.
    pub const BRANCH: char = '\u{F0000}';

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
}

const TITLE: f32 = 44.0;
const TABS: f32 = 37.0;
/// The bar of places at the window's left edge.
const PLACES: f32 = 46.0;
const STATUS: f32 = 26.0;
const ROW: f32 = 32.0;
const WINDOW_BUTTON: f32 = 46.0;
/// What stays free to drag the window by.
const GRIP: f32 = 48.0;
const TAB: std::ops::RangeInclusive<f32> = 44.0..=220.0;
const PILL: f32 = 30.0;
const TEXT: f32 = 13.0;
const SMALL: f32 = 12.0;

/// Where the parts of the window are.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Layout {
    /// The tool bar, over the whole width.
    pub title: Rect,
    pub places: Rect,
    /// What the bar of places opens.
    pub list: Rect,
    pub tabs: Rect,
    /// Where the terminal is, or a view in its place.
    pub terminal: Rect,
    pub status: Rect,
    pub top: Rect,
    pub right: Rect,
    pub bottom: Rect,
}

/// How large the areas for views are, before the window's scale. 0 for one that is not there.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Areas {
    /// In pixels already: as high as what is in it.
    pub top: f32,
    pub left: f32,
    pub right: f32,
    pub bottom: f32,
}

impl Layout {
    pub fn new(width: f32, height: f32, scale: f32, areas: Areas, is_bare: bool) -> Self {
        let px = |size: f32| (size * scale).round();
        if is_bare {
            return Self {
                terminal: Rect::new(0.0, 0.0, width, height),
                ..Self::default()
            };
        }
        let (title, tabs, status, places) = (px(TITLE), px(TABS), px(STATUS), px(PLACES));
        // The terminal keeps a part of the window, however large the others were made.
        let room = (width - places).max(0.0);
        let list = px(areas.left).min((room * 0.4).round());
        let right = px(areas.right).min(((room - list) * 0.6).round());
        let (x, middle) = (places + list, room - list - right);
        let below = (height - title).max(0.0);
        let room = (below - tabs - status).max(0.0);
        let bottom = px(areas.bottom).min((room * 0.7).round());
        let top = areas.top.min((room * 0.3).round());
        let first = title + tabs;
        Self {
            title: Rect::new(0.0, 0.0, width, title),
            places: Rect::new(0.0, title, places, below),
            list: Rect::new(places, title, list, below),
            tabs: Rect::new(x, title, middle, tabs),
            top: Rect::new(x, first, middle, top),
            terminal: Rect::new(x, first + top, middle, (room - top - bottom).max(0.0)),
            bottom: Rect::new(x, first + room - bottom, middle, bottom),
            status: Rect::new(x, height - status, middle, status),
            right: Rect::new(x + middle, title, right, below),
        }
    }
}

pub struct Painter<'a> {
    pub to: &'a Renderer,
    pub hits: &'a mut Vec<Hit>,
    pub pointer: Option<(f32, f32)>,
    pub scale: f32,
    /// Whether what is drawn now can be used, and is not behind a dialog.
    pub is_live: bool,
    /// Where the user can write.
    pub fields: Vec<Field>,
    /// What is said of the part under the pointer, and where that is.
    pub tip: Option<(Rect, String)>,
}

impl Painter<'_> {
    pub fn px(&self, size: f32) -> f32 {
        (size * self.scale).round()
    }

    pub fn style(&self, size: f32) -> Style {
        Style::text(size * self.scale)
    }

    pub fn icon(&self, icon: char, rect: Rect, size: f32, color: Color) {
        if icon == icons::BRANCH {
            return self.branch(rect, size * self.scale, color);
        }
        let style = Style::icon(size * self.scale);
        self.to.text(icon.encode_utf8(&mut [0; 4]), rect, style, color);
    }

    fn branch(&self, rect: Rect, size: f32, color: Color) {
        let place = |x: f32, y: f32| {
            (
                rect.x + (rect.w - size) / 2.0 + x * size,
                rect.y + (rect.h - size) / 2.0 + y * size,
            )
        };
        let (width, dot) = (self.scale * 1.1, size * 0.26);
        let circle = |x: f32, y: f32| {
            let (x, y) = place(x, y);
            let around = Rect::new(x - dot / 2.0, y - dot / 2.0, dot, dot);
            self.to.outline(around, dot / 2.0, width, color);
        };
        circle(0.25, 0.14);
        circle(0.25, 0.86);
        circle(0.78, 0.26);
        self.to.line(place(0.25, 0.27), place(0.25, 0.73), width, color);
        self.to.line(place(0.78, 0.39), place(0.72, 0.52), width, color);
        self.to.line(place(0.72, 0.52), place(0.25, 0.62), width, color);
    }

    pub fn hit(&mut self, rect: Rect, action: Action) {
        self.hits.push(Hit { rect, action });
    }

    pub fn is_under(&self, rect: Rect) -> bool {
        self.is_live && self.pointer.is_some_and(|pointer| rect.contains(pointer))
    }

    /// Has it said what an icon stands for, while the pointer is on it.
    pub fn explain(&mut self, rect: Rect, text: &str) {
        if self.is_under(rect) && !text.is_empty() {
            self.tip = Some((rect, text.into()));
        }
    }

    pub fn icon_button(&mut self, icon: char, rect: Rect, size: f32, action: Action) {
        let is_under = self.is_under(rect);
        if is_under {
            self.to.round(rect, self.px(4.0), theme::HOVER);
        }
        self.icon(icon, rect, size, if is_under { theme::TEXT } else { theme::DIM });
        self.hit(rect, action);
    }

    /// What was drawn since `first` was, but is outside of `area`, cannot be clicked there.
    pub fn keep_hits_within(&mut self, first: usize, area: Rect) {
        let mut index = 0;
        self.hits.retain_mut(|hit| {
            index += 1;
            if index <= first {
                return true;
            }
            hit.rect = hit.rect.within(area);
            hit.rect.w > 0.0 && hit.rect.h > 0.0
        });
    }

    pub fn word_button(&mut self, label: &str, rect: Rect, action: Action) {
        let is_under = self.is_under(rect);
        if is_under {
            self.to.round(rect, self.px(4.0), theme::HOVER);
        }
        let color = if is_under { theme::TEXT } else { theme::DIM };
        self.to
            .text(label, rect, self.style(SMALL).aligned(Align::Middle), color);
        self.hit(rect, action);
    }

    pub fn switch(&self, rect: Rect, is_on: bool) {
        let back = if is_on { theme::BLUE } else { theme::EDGE };
        self.to.round(rect, rect.h / 2.0, back);
        let size = rect.h - self.px(6.0);
        let x = if is_on {
            rect.right() - size - self.px(3.0)
        } else {
            rect.x + self.px(3.0)
        };
        let color = if is_on { theme::TERMINAL } else { theme::DIM };
        self.to
            .round(Rect::new(x, rect.y + self.px(3.0), size, size), size / 2.0, color);
    }

    pub fn push_button_width(&self, label: &str) -> f32 {
        self.to.measure(label, self.style(TEXT), f32::MAX).0 + self.px(28.0)
    }

    /// Returns where the button to its left ends.
    pub fn button(&mut self, label: &str, right: f32, y: f32, is_main: bool, action: Action) -> f32 {
        let width = self.push_button_width(label);
        let rect = Rect::new(right - width, y, width, self.px(32.0));
        self.push_button(label, rect, is_main, action);
        rect.x - self.px(8.0)
    }

    /// A button that is of no use yet.
    pub fn idle_button(&mut self, label: &str, right: f32, y: f32) -> f32 {
        let width = self.push_button_width(label);
        let rect = Rect::new(right - width, y, width, self.px(32.0));
        let style = self.style(TEXT).aligned(Align::Middle);
        self.to.round(rect, self.px(5.0), theme::EDGE.faded(0.6));
        self.to.text(label, rect, style, theme::FAINT);
        rect.x - self.px(8.0)
    }

    pub fn push_button(&mut self, label: &str, rect: Rect, is_main: bool, action: Action) {
        let style = self.style(TEXT).aligned(Align::Middle);
        let (back, text) = if is_main {
            (theme::BLUE, theme::TERMINAL)
        } else {
            (theme::EDGE, theme::TEXT)
        };
        self.to.round(rect, self.px(5.0), back);
        if self.is_under(rect) {
            self.to.round(rect, self.px(5.0), theme::HOVER);
        }
        self.to.text(label, rect, style, text);
        self.hit(rect, action);
    }
}

fn look_of(session: &SessionInfo) -> (char, Color) {
    match session.look() {
        Some(look) => (icons::named(&look.icon), views::color(look.color)),
        None => (icons::TERMINAL, theme::DIM),
    }
}

/// The last part of a path, by which people know a folder.
pub fn folder_name(path: &str) -> &str {
    let trimmed = path.trim_end_matches('/');
    match trimmed.rsplit('/').next() {
        Some(name) if !name.is_empty() => name,
        _ => path,
    }
}

/// All that plugins start, and a shell.
pub fn start_items(state: &State) -> Vec<Item> {
    let item = |icon, color, label: &str, keys, launcher| Item {
        icon,
        color,
        label: label.into(),
        keys,
        action: Action::Start { launcher },
        is_apart: false,
    };
    let shell = item(
        icons::TERMINAL,
        theme::TEXT,
        words::TERMINAL,
        words::NEW_TERMINAL_KEYS,
        None,
    );
    let launchers = state.launchers.iter().map(|launcher| {
        let started = Some((launcher.command.clone(), launcher.title.clone()));
        let (icon, color) = (icons::named(&launcher.icon), views::color(launcher.color));
        item(icon, color, &launcher.title, "", started)
    });
    launchers.chain([shell]).collect()
}

/// The computers there are, pairing with another, and forgetting one.
pub fn computer_items(state: &State) -> Vec<Item> {
    let item = |icon, color, label: &str, action| Item {
        icon,
        color,
        label: label.into(),
        keys: "",
        action,
        is_apart: false,
    };
    let current = current_computer(state);
    let known = state.computers.iter().map(|computer| {
        let (icon, color) = match state.status {
            _ if current != Some(computer) => (icons::COMPUTER, theme::DIM),
            Status::Connected => (icons::DONE, theme::GREEN),
            _ => (icons::DONE, theme::ORANGE),
        };
        item(
            icon,
            color,
            name_of(computer),
            Action::Connect(computer.id.clone()),
        )
    });
    let mut items: Vec<_> = known.collect();
    items.push(Item {
        is_apart: true,
        ..item(icons::ADD, theme::DIM, words::ADD_COMPUTER, Action::AddComputer)
    });
    let others = state.computers.iter().filter(|computer| !computer.is_here);
    items.extend(others.map(|computer| {
        let label = words::forget(&computer.name);
        let action = Action::AskForget(computer.id.clone());
        item(icons::REMOVE, theme::DIM, &label, action)
    }));
    items
}

fn name_of(computer: &Computer) -> &str {
    if computer.is_here {
        words::THIS_COMPUTER
    } else {
        &computer.name
    }
}

fn current_computer(state: &State) -> Option<&Computer> {
    let is_it = |computer: &&Computer| state.current.as_deref() == Some(computer.id.as_str());
    state.computers.iter().find(is_it)
}

/// Plugins and pairing are the business of the computer the window is on.
fn is_here(state: &State) -> bool {
    state.current.as_deref() == Some(App::HERE) && state.status == Status::Connected
}

/// The bar at the window's left edge. The place that is shown hides its list when pressed again.
pub fn places(p: &mut Painter, state: &State, settings: &Settings, area: Rect) {
    p.to.fill(area, theme::PLACES);
    p.hit(area, Action::Nothing);
    let height = p.px(40.0);
    let mut y = area.y + p.px(6.0);
    let shown = views::shown_in(state, settings, Area::Left).map(|view| view.id.as_str());
    let has_sessions = settings.is_list_open && shown.is_none();
    let first = Rect::new(area.x, y, area.w, height);
    place(
        p,
        icons::SESSIONS,
        words::SESSIONS,
        first,
        has_sessions,
        Action::ShowSessions,
    );
    for view in views::views_in(state, settings, Area::Left) {
        y += height;
        let is_shown = shown == Some(view.id.as_str());
        let action = if is_shown {
            Action::HideView(view.id.clone())
        } else {
            Action::ShowView(view.id.clone())
        };
        let rect = Rect::new(area.x, y, area.w, height);
        place(p, icons::named(&view.icon), &view.title, rect, is_shown, action);
    }
    let last = Rect::new(area.x, area.bottom() - height - p.px(6.0), area.w, height);
    let gear = icons::named("settings");
    place(p, gear, words::OPTIONS_KEYS, last, false, Action::ShowOptions);
    if is_here(state) {
        let above = Rect::new(last.x, last.y - height, last.w, height);
        place(
            p,
            icons::PLUGIN,
            words::PLUGINS,
            above,
            false,
            Action::ShowPlugins,
        );
    }
}

fn place(p: &mut Painter, icon: char, label: &str, rect: Rect, is_shown: bool, action: Action) {
    let color = match (is_shown, p.is_under(rect)) {
        (true, _) => theme::TEXT,
        (false, true) => theme::TEXT.faded(0.85),
        (false, false) => theme::DIM,
    };
    p.icon(icon, rect, 17.0, color);
    if is_shown {
        p.to.fill(Rect::new(rect.x, rect.y, p.px(2.0), rect.h), theme::BLUE);
    }
    p.explain(rect, label);
    p.hit(rect, action);
}

/// What the bar of places opened: the sessions, or a view. Returns how much taller it is than the
/// room for it.
pub fn list(p: &mut Painter, state: &State, settings: &Settings, area: Rect, scrolled: f32) -> f32 {
    p.to.fill(area, theme::CHROME);
    p.hit(area, Action::Nothing);
    let view = views::shown_in(state, settings, Area::Left);
    let title = view.map_or(words::SESSIONS, |view| &view.title);
    let head = Rect::new(area.x, area.y, area.w, p.px(TABS));
    let place = Rect::new(head.x + p.px(14.0), head.y, head.w - p.px(56.0), head.h);
    let style = p.style(11.0).strong();
    p.to.text(&title.to_uppercase(), place, style, theme::DIM);
    let room = Rect::new(area.x, head.bottom(), area.w, (area.h - head.h).max(0.0));
    let mut y = room.y - scrolled;
    match view {
        Some(view) => {
            if let Some(content) = state.contents.get(&view.id) {
                y = views::draw(p, &view.id, content, room, y);
            }
        }
        None => {
            if state.status == Status::Connected {
                let size = p.px(26.0);
                let add = Rect::new(
                    head.right() - size - p.px(8.0),
                    head.y + (head.h - size) / 2.0,
                    size,
                    size,
                );
                p.icon_button(icons::ADD, add, 12.0, Action::ShowStartMenu);
            }
            let first_hit = p.hits.len();
            p.to.clip(room);
            let shown = state.opening.or(state.open);
            for session in &state.sessions {
                let (icon, color) = look_of(session);
                let row = Row {
                    icon,
                    color,
                    label: &session.title,
                    detail: folder_name(&session.cwd),
                    dot: notice_of(state, session.id).map(dot_of),
                    is_chosen: shown == Some(session.id),
                    action: Action::Open(session.id),
                    remove: Some(Action::AskEnd(session.id)),
                };
                row.draw(p, area, &mut y);
            }
            p.to.unclip();
            p.keep_hits_within(first_hit, room);
        }
    }
    let line = p.px(1.0);
    p.to.fill(Rect::new(area.right() - line, area.y, line, area.h), theme::EDGE);
    let edge = Rect::new(area.right() - p.px(4.0), area.y, p.px(6.0), area.h);
    p.hit(edge, Action::ListEdge);
    (y + scrolled + p.px(8.0) - room.bottom()).max(0.0)
}

struct Row<'a> {
    icon: char,
    color: Color,
    label: &'a str,
    detail: &'a str,
    dot: Option<Color>,
    is_chosen: bool,
    action: Action,
    /// Shown while the pointer is on the row.
    remove: Option<Action>,
}

impl Row<'_> {
    fn draw(self, p: &mut Painter, area: Rect, y: &mut f32) {
        let rect = Rect::new(area.x + p.px(8.0), *y, area.w - p.px(16.0), p.px(ROW));
        *y += rect.h;
        let is_under = p.is_under(rect);
        if self.is_chosen {
            p.to.round(rect, p.px(5.0), theme::CHOSEN);
        } else if is_under {
            p.to.round(rect, p.px(5.0), theme::HOVER);
        }
        let icon = Rect::new(rect.x + p.px(4.0), rect.y, p.px(28.0), rect.h);
        p.icon(self.icon, icon, 14.0, self.color);
        if let Some(color) = self.dot {
            dot(p, icon.right() - p.px(4.0), rect, color);
        }
        p.hit(rect, self.action);
        let mut end = rect.right() - p.px(8.0);
        if let Some(remove) = self.remove
            && is_under
        {
            let size = p.px(24.0);
            let button = Rect::new(rect.right() - size - p.px(4.0), rect.y + p.px(4.0), size, size);
            p.icon_button(icons::CLOSE, button, 10.0, remove);
            end = button.x;
        }
        let label = Rect::new(
            icon.right() + p.px(4.0),
            rect.y,
            end - icon.right() - p.px(4.0),
            rect.h,
        );
        let color = if self.is_chosen {
            theme::TEXT
        } else {
            theme::TEXT.faded(0.86)
        };
        let style = p.style(TEXT);
        p.to.text(self.label, label, style, color);
        let width = p.to.measure(self.label, style, f32::MAX).0 + p.px(8.0);
        if !self.detail.is_empty() && label.w - width > p.px(24.0) {
            let place = Rect::new(label.x + width, label.y, label.w - width, label.h);
            p.to.text(self.detail, place, p.style(SMALL), theme::FAINT);
        }
    }
}

/// Something is for the user there: beside the icon that ends at `right`.
fn dot(p: &Painter, right: f32, line: Rect, color: Color) {
    let size = p.px(7.0);
    let y = line.y + line.h / 2.0 - p.px(10.0);
    p.to.round(Rect::new(right - size, y, size, size), size / 2.0, color);
}

fn notice_of(state: &State, session: SessionId) -> Option<&Notice> {
    let mut notices = state.notices.iter();
    notices.find(|notice| notice.session == Some(session))
}

/// The buttons Windows' own hit testing has to know of: minimize, maximize, close.
pub fn window_buttons(title: Rect, scale: f32) -> [Rect; 3] {
    let width = (WINDOW_BUTTON * scale).round();
    [3.0, 2.0, 1.0].map(|place| Rect::new(title.right() - place * width, 0.0, width, title.h))
}

/// The views that were opened in the place of the terminal, and the one that is there now.
pub struct Center<'a> {
    pub views: Vec<&'a View>,
    pub shown: Option<&'a str>,
}

/// A button of the tool bar.
struct Pill {
    icon: char,
    color: Color,
    label: String,
    /// What it is filled with, when it is more than one more button.
    back: Option<Color>,
    /// Its label is the last to go when there is little room.
    keeps_label: bool,
    has_menu: bool,
    action: Action,
}

impl Pill {
    fn width(&self, p: &Painter, is_labelled: bool) -> f32 {
        let menu = if self.has_menu { p.px(14.0) } else { 0.0 };
        if !is_labelled {
            return p.px(34.0) + menu;
        }
        let style = p.style(TEXT).strong();
        let label = p.to.measure(&self.label, style, f32::MAX).0;
        p.px(44.0) + label.min(p.px(180.0)).ceil() + menu
    }

    fn draw(self, p: &mut Painter, rect: Rect, is_labelled: bool) {
        let radius = p.px(6.0);
        let text = if self.back.is_some() {
            theme::WHITE
        } else {
            theme::TEXT
        };
        p.to.round(rect, radius, self.back.unwrap_or(theme::RAISED));
        if self.back.is_none() {
            p.to.outline(rect, radius, p.px(1.0), theme::EDGE);
        }
        if p.is_under(rect) {
            p.to.round(rect, radius, theme::HOVER);
        }
        let menu = if self.has_menu { p.px(14.0) } else { 0.0 };
        let mark = Rect::new(rect.x + p.px(8.0), rect.y, p.px(18.0), rect.h);
        p.icon(self.icon, mark, 14.0, self.color);
        if is_labelled {
            let x = mark.right() + p.px(6.0);
            let place = Rect::new(x, rect.y, rect.right() - menu - p.px(10.0) - x, rect.h);
            p.to.text(&self.label, place, p.style(TEXT).strong(), text);
        } else {
            p.explain(rect, &self.label);
        }
        if self.has_menu {
            let place = Rect::new(rect.right() - menu - p.px(6.0), rect.y, menu, rect.h);
            p.icon(icons::DOWN, place, 8.0, text);
        }
        p.hit(rect, self.action);
    }
}

/// Which computer all of the window is about, what can be started on it, and pairing.
fn pills(state: &State, folder: Option<&str>) -> Vec<Vec<Pill>> {
    let is_connected = state.status == Status::Connected;
    let mut groups = Vec::new();
    if let Some(computer) = current_computer(state) {
        groups.push(vec![Pill {
            icon: icons::COMPUTER,
            color: if is_connected { theme::WHITE } else { theme::ORANGE },
            label: name_of(computer).into(),
            // Another color for another computer, which is hard to miss.
            back: is_connected.then_some(if computer.is_here {
                theme::MAIN
            } else {
                theme::AWAY
            }),
            keeps_label: true,
            has_menu: true,
            action: Action::ShowComputers,
        }]);
    }
    groups.push(vec![Pill {
        icon: icons::FOLDER,
        color: theme::BLUE,
        label: folder.map_or(words::OPEN_FOLDER, folder_name).into(),
        back: None,
        keeps_label: true,
        has_menu: true,
        action: Action::ShowFolders,
    }]);
    if is_connected {
        let pill = |item: Item| Pill {
            icon: item.icon,
            color: item.color,
            label: item.label,
            back: None,
            keeps_label: false,
            has_menu: false,
            action: item.action,
        };
        groups.push(start_items(state).into_iter().map(pill).collect());
    }
    if is_here(state) {
        let connected = state.devices.iter().find(|device| device.is_connected);
        groups.push(vec![Pill {
            icon: icons::PHONE,
            color: if connected.is_some() {
                theme::GREEN
            } else {
                theme::WHITE
            },
            label: connected.map_or(words::PAIR, |device| &device.name).into(),
            back: connected.is_none().then_some(theme::MAIN),
            keeps_label: true,
            has_menu: false,
            action: Action::PairDevice,
        }]);
    }
    groups
}

pub fn title_bar(
    p: &mut Painter,
    state: &State,
    settings: &Settings,
    folder: Option<&str>,
    area: Rect,
    is_maximized: bool,
) {
    p.to.fill(area, theme::BAR);
    let line = p.px(1.0);
    p.to.fill(Rect::new(area.x, area.bottom() - line, area.w, line), theme::EDGE);
    let [minimize, maximize, close] = window_buttons(area, p.scale);
    let size = if is_maximized {
        icons::RESTORE
    } else {
        icons::MAXIMIZE
    };
    for (rect, icon, action) in [
        (minimize, icons::MINIMIZE, Action::Minimize),
        (maximize, size, Action::Maximize),
        (close, icons::CLOSE_WINDOW, Action::CloseWindow),
    ] {
        // They work behind a dialog too, as every window's do.
        let is_under = p.pointer.is_some_and(|pointer| rect.contains(pointer));
        let is_close = action == Action::CloseWindow;
        if is_under {
            p.to.fill(rect, if is_close { theme::CLOSE } else { theme::HOVER });
        }
        let color = if is_under { theme::WHITE } else { theme::DIM };
        p.icon(icon, rect, 10.0, color);
        p.hit(rect, action);
    }

    let mut end = minimize.x;
    if !views::views_in(state, settings, Area::Right).is_empty() {
        let size = p.px(32.0);
        let place = Rect::new(end - size - p.px(6.0), (area.h - size) / 2.0, size, size);
        p.icon_button(icons::PANEL, place, 15.0, Action::TogglePanel);
        p.explain(place, words::PANEL);
        end = place.x;
    }

    let (gap, wide) = (p.px(8.0), p.px(21.0));
    let start = area.x + p.px(8.0);
    let room = end - p.px(GRIP) - start;
    let starts = usize::from(current_computer(state).is_some()) + 1;
    let mut groups = pills(state, folder);
    let is_labelled = |pill: &Pill, step: u8| step == 0 || step < 3 && pill.keeps_label;
    let total = |p: &Painter, groups: &[Vec<Pill>], step: u8| {
        let inside = |group: &Vec<Pill>| {
            let widths = group.iter().map(|pill| pill.width(p, is_labelled(pill, step)));
            widths.sum::<f32>() + gap * group.len().saturating_sub(1) as f32
        };
        groups.iter().map(inside).sum::<f32>() + wide * groups.len().saturating_sub(1) as f32
    };
    // With less and less room: the names of what can be started go, then all of it into a menu, and
    // the other names last.
    let mut step = 0;
    while step < 3 && total(p, &groups, step) > room {
        step += 1;
        if step == 2
            && state.status == Status::Connected
            && let Some(group) = groups.get_mut(starts)
        {
            *group = vec![Pill {
                icon: icons::ADD,
                color: theme::TEXT,
                label: words::START.into(),
                back: None,
                keeps_label: false,
                has_menu: true,
                action: Action::ShowStartMenu,
            }];
        }
    }
    let width = total(p, &groups, step);
    let mut x = ((area.w - width) / 2.0)
        .min(start + room - width)
        .max(start)
        .round();
    let height = p.px(PILL);
    let y = ((area.h - height) / 2.0).round();
    for (index, group) in groups.into_iter().enumerate() {
        if index > 0 {
            let line = Rect::new(x - (wide / 2.0).round(), y + p.px(7.0), line, height - p.px(14.0));
            p.to.fill(line, theme::EDGE);
        }
        for pill in group {
            let is_labelled = is_labelled(&pill, step);
            let rect = Rect::new(x, y, pill.width(p, is_labelled), height);
            x = rect.right() + gap;
            pill.draw(p, rect, is_labelled);
        }
        x += wide - gap;
    }
}

/// The sessions, and the views that were opened in the place of the terminal.
pub fn tabs(p: &mut Painter, state: &State, area: Rect, center: &Center) {
    p.to.fill(area, theme::CHROME);
    p.hit(area, Action::Nothing);
    let line = p.px(1.0);
    p.to.fill(Rect::new(area.x, area.bottom() - line, area.w, line), theme::EDGE);
    let shown = state.opening.or(state.open).filter(|_| center.shown.is_none());
    let sessions = state.sessions.iter().map(|session| {
        let (icon, color) = look_of(session);
        Tab {
            icon,
            color,
            title: &session.title,
            is_open: shown == Some(session.id),
            dot: notice_of(state, session.id).map(dot_of),
            open: Action::Open(session.id),
            close: Action::AskEnd(session.id),
        }
    });
    let views = center.views.iter().map(|view| Tab {
        icon: icons::named(&view.icon),
        color: theme::BLUE,
        title: &view.title,
        is_open: center.shown == Some(view.id.as_str()),
        dot: None,
        open: Action::ShowView(view.id.clone()),
        close: Action::HideView(view.id.clone()),
    });
    let tabs: Vec<Tab> = sessions.chain(views).collect();
    let (gap, side, size) = (p.px(4.0), p.px(8.0), p.px(26.0));
    let room = area.w - 2.0 * side - size;
    // Each as wide as its name, until they are too many: then all alike.
    let alike = (room / tabs.len().max(1) as f32 - gap).max(p.px(*TAB.start()));
    let widths: Vec<f32> = tabs.iter().map(|tab| tab.width(p)).collect();
    let is_full = widths.iter().map(|width| width + gap).sum::<f32>() > room;
    // The one that is open is always seen; the list of sessions has them all.
    let fitting = ((room / (alike + gap)).floor() as usize).max(1);
    let open = tabs.iter().position(|tab| tab.is_open).unwrap_or(0);
    let first = if is_full {
        (open + 1).saturating_sub(fitting)
    } else {
        0
    };
    let count = if is_full { fitting } else { tabs.len() };
    let mut x = area.x + side;
    let height = area.h - p.px(10.0);
    for (tab, width) in tabs.into_iter().zip(widths).skip(first).take(count) {
        let width = if is_full { alike.min(width) } else { width };
        tab.draw(p, Rect::new(x, area.y + p.px(5.0), width.floor(), height));
        x += width.floor() + gap;
    }
    if state.status == Status::Connected {
        let add = Rect::new(x, area.y + (area.h - size) / 2.0, size, size);
        p.icon_button(icons::ADD, add, 11.0, Action::Start { launcher: None });
        p.explain(
            add,
            &format!("{} ({})", words::NEW_TERMINAL, words::NEW_TERMINAL_KEYS),
        );
    }
}

fn dot_of(notice: &Notice) -> Color {
    if notice.is_question {
        theme::YELLOW
    } else {
        theme::GREEN
    }
}

struct Tab<'a> {
    icon: char,
    color: Color,
    title: &'a str,
    is_open: bool,
    /// Something in it is for the user.
    dot: Option<Color>,
    open: Action,
    close: Action,
}

impl Tab<'_> {
    fn width(&self, p: &Painter) -> f32 {
        let title = p.to.measure(self.title, p.style(12.5), f32::MAX).0;
        (title.ceil() + p.px(66.0)).clamp(p.px(96.0), p.px(*TAB.end()))
    }

    fn draw(self, p: &mut Painter, rect: Rect) {
        let is_open = self.is_open;
        let is_under = p.is_under(rect);
        if is_open {
            p.to.round(rect, p.px(6.0), theme::RAISED);
        } else if is_under {
            p.to.round(rect, p.px(6.0), theme::HOVER);
        }
        p.hit(rect, self.open);
        let mark = Rect::new(rect.x + p.px(8.0), rect.y, p.px(20.0), rect.h);
        p.icon(self.icon, mark, 13.0, self.color);
        if let Some(color) = self.dot {
            dot(p, mark.right(), rect, color);
        }
        let mut end = rect.right() - p.px(10.0);
        let is_wide = rect.w > p.px(90.0);
        if (is_open || is_under) && is_wide {
            let size = p.px(22.0);
            let y = rect.y + (rect.h - size) / 2.0;
            let button = Rect::new(rect.right() - size - p.px(6.0), y, size, size);
            p.icon_button(icons::CLOSE, button, 9.0, self.close);
            end = button.x - p.px(2.0);
        }
        let label = Rect::new(
            mark.right() + p.px(6.0),
            rect.y,
            end - mark.right() - p.px(6.0),
            rect.h,
        );
        if label.w > p.px(12.0) {
            let color = if is_open { theme::TEXT } else { theme::DIM };
            p.to.text(self.title, label, p.style(12.5), color);
        }
    }
}

pub fn status_bar(
    p: &mut Painter,
    state: &State,
    settings: &Settings,
    area: Rect,
    center: &Center,
    size: Option<(u16, usize)>,
) {
    p.to.fill(area, theme::CHROME);
    p.to.fill(Rect::new(area.x, area.y, area.w, p.px(1.0)), theme::EDGE);
    p.hit(area, Action::Nothing);
    let inner = area.inset(p.px(12.0), 0.0);
    let mut right = inner.right();
    for view in state.views.iter().rev() {
        let place = views::area_of(view, settings);
        let is_shown = match place {
            // They have places of their own.
            Area::Left | Area::Right => continue,
            // The plugin's other views open it, with something in it.
            Area::Center if is_opened_by_another(view, &state.views) => continue,
            Area::Center => center.shown == Some(view.id.as_str()),
            _ => settings.shown.get(&place) == Some(&view.id),
        };
        let action = if is_shown {
            Action::HideView(view.id.clone())
        } else {
            Action::ShowView(view.id.clone())
        };
        right = status_button(
            p,
            icons::named(&view.icon),
            &view.title,
            right,
            area,
            is_shown,
            action,
        );
    }
    if let Some((cols, rows)) = size {
        let text = format!("{cols} × {rows}");
        let style = p.style(SMALL).aligned(Align::End);
        let place = Rect::new(inner.x, inner.y, (right - inner.x).max(0.0), inner.h);
        p.to.text(&text, place, style, theme::FAINT);
        right -= p.px(90.0);
    }
    // Which computer it is, the tool bar says.
    let open = state
        .sessions
        .iter()
        .find(|session| state.open == Some(session.id));
    let (color, text) = match (state.status, open) {
        (Status::Connected, Some(session)) => (theme::GREEN, session.cwd.as_str()),
        (Status::Connected, None) => (theme::GREEN, words::CONNECTED),
        _ => (theme::ORANGE, words::CONNECTING),
    };
    let dot = p.px(7.0);
    let place = Rect::new(inner.x, area.y + (area.h - dot) / 2.0, dot, dot);
    p.to.round(place, dot / 2.0, color);
    let left = place.right() + p.px(8.0);
    let rect = Rect::new(left, area.y, right - left, area.h);
    p.to.text(&shortened(p, text, rect.w), rect, p.style(SMALL), theme::DIM);
}

/// Without the first of its folders when there is no room for them: the last ones tell more.
pub fn shortened(p: &Painter, path: &str, room: f32) -> String {
    let fits = |text: &str| p.to.measure(text, p.style(SMALL), f32::MAX).0 <= room;
    if fits(path) {
        return path.into();
    }
    let mut cuts = path.match_indices('/').map(|(at, _)| format!("…{}", &path[at..]));
    cuts.find(|cut| fits(cut)).unwrap_or_else(|| path.into())
}

fn is_opened_by_another(view: &View, views: &[View]) -> bool {
    let plugin = |view: &View| view.id.split('/').next().map(str::to_owned);
    let is_other = |other: &View| other.area != Area::Center && plugin(other) == plugin(view);
    view.area == Area::Center && views.iter().any(is_other)
}

/// Returns where the one to its left ends.
fn status_button(
    p: &mut Painter,
    icon: char,
    label: &str,
    right: f32,
    area: Rect,
    is_chosen: bool,
    action: Action,
) -> f32 {
    let width = p.px(30.0);
    let rect = Rect::new(right - width, area.y + p.px(1.0), width, area.h - p.px(1.0));
    let is_under = p.is_under(rect);
    if is_chosen || is_under {
        let back = if is_chosen { theme::CHOSEN } else { theme::HOVER };
        p.to.fill(rect, back);
    }
    let color = if is_chosen || is_under {
        theme::TEXT
    } else {
        theme::DIM
    };
    p.icon(icon, rect, 13.0, color);
    p.explain(rect, label);
    p.hit(rect, action);
    rect.x - p.px(2.0)
}

/// Says what is under the pointer, over everything else.
pub fn tip(p: &mut Painter, window: Rect) {
    let Some((under, text)) = p.tip.take() else {
        return;
    };
    let style = p.style(SMALL).aligned(Align::Middle);
    let (width, height) = (p.to.measure(&text, style, f32::MAX).0 + p.px(18.0), p.px(26.0));
    let above = under.y - height - p.px(4.0);
    let (x, y) = if under.x == window.x {
        // In the bar at the left: beside it, not over the one above.
        (under.right() + p.px(4.0), under.y + (under.h - height) / 2.0)
    } else {
        let x = under.x + (under.w - width) / 2.0;
        let y = if above < 0.0 {
            under.bottom() + p.px(4.0)
        } else {
            above
        };
        (x, y)
    };
    let x = x.clamp(0.0, (window.w - width - p.px(4.0)).max(0.0));
    let rect = Rect::new(x.round(), y.round(), width, height);
    p.to.round(rect, p.px(5.0), theme::PANEL);
    p.to.outline(rect, p.px(5.0), p.px(1.0), theme::EDGE);
    p.to.text(&text, rect, style, theme::TEXT);
}

/// Shown where a terminal would be when none is open.
pub fn start_page(p: &mut Painter, state: &State, area: Rect) {
    let middle = |y: f32, height: f32| Rect::new(area.x, y, area.w, height);
    let is_connected = state.status == Status::Connected;
    let items = if is_connected {
        start_items(state)
    } else {
        Vec::new()
    };
    let height = p.px(96.0) + items.len() as f32 * p.px(ROW + 12.0);
    let mut y = area.y + ((area.h - height) / 2.0).max(p.px(8.0));
    let style = p.style(22.0).strong().aligned(Align::Middle);
    p.to.text(words::APP, middle(y, p.px(34.0)), style, theme::TEXT);
    y += p.px(36.0);
    let line = p.style(TEXT).aligned(Align::Middle);
    let text = if is_connected {
        words::TAGLINE
    } else {
        words::CONNECTING
    };
    p.to.text(text, middle(y, p.px(24.0)), line, theme::DIM);
    y += p.px(48.0);
    let width = p.px(300.0).min(area.w - p.px(24.0));
    for item in items {
        let rect = Rect::new(
            (area.x + (area.w - width) / 2.0).round(),
            y.round(),
            width,
            p.px(ROW + 6.0),
        );
        y += rect.h + p.px(6.0);
        p.to.round(rect, p.px(6.0), theme::PANEL);
        if p.is_under(rect) {
            p.to.round(rect, p.px(6.0), theme::HOVER);
        }
        item_line(p, &item, rect);
        p.hit(rect, item.action);
    }
}

fn item_line(p: &mut Painter, item: &Item, rect: Rect) {
    let icon = Rect::new(rect.x + p.px(6.0), rect.y, p.px(30.0), rect.h);
    p.icon(item.icon, icon, 14.0, item.color);
    let label = Rect::new(
        icon.right() + p.px(4.0),
        rect.y,
        rect.right() - icon.right() - p.px(16.0),
        rect.h,
    );
    let style = p.style(TEXT);
    p.to.text(&item.label, label, style, theme::TEXT);
    p.to.text(item.keys, label, style.aligned(Align::End), theme::FAINT);
}

/// Somebody else uses the terminal that is shown, at their size.
pub fn used_by(p: &mut Painter, name: &str, terminal: Rect) {
    let text = words::used_by(name);
    let style = p.style(TEXT);
    let button = p.to.measure(words::USE_HERE, style, f32::MAX).0 + p.px(28.0);
    let width = p.to.measure(&text, style, f32::MAX).0 + button + p.px(40.0);
    let height = p.px(44.0);
    let x = (terminal.x + (terminal.w - width) / 2.0).round();
    let rect = Rect::new(x, terminal.bottom() - height - p.px(14.0), width, height);
    panel(p, rect);
    let label = Rect::new(rect.x + p.px(16.0), rect.y, rect.w, rect.h);
    p.to.text(&text, label, style, theme::TEXT);
    let y = rect.y + p.px(6.0);
    p.button(
        words::USE_HERE,
        rect.right() - p.px(6.0),
        y,
        true,
        Action::TakeControl,
    );
}

/// At the corner of `area`, over what is beside it when that is narrow.
pub fn message(p: &mut Painter, text: &str, area: Rect, window: Rect) {
    let style = p.style(TEXT).wrapped();
    let width = p.px(380.0).min(window.w - p.px(24.0));
    let (_, height) = p.to.measure(text, style, width - p.px(60.0));
    let height = height + p.px(24.0);
    let rect = Rect::new(
        (area.right() - width - p.px(12.0)).max(window.x + p.px(12.0)),
        area.bottom() - height - p.px(12.0),
        width,
        height,
    );
    panel(p, rect);
    p.to.fill(
        Rect::new(rect.x, rect.y + p.px(8.0), p.px(3.0), height - p.px(16.0)),
        theme::ORANGE,
    );
    let label = Rect::new(
        rect.x + p.px(16.0),
        rect.y + p.px(12.0),
        width - p.px(60.0),
        height,
    );
    p.to.text(text, label, style, theme::TEXT);
    let size = p.px(26.0);
    let close = Rect::new(rect.right() - size - p.px(8.0), rect.y + p.px(8.0), size, size);
    p.icon_button(icons::CLOSE, close, 10.0, Action::DismissMessage);
}

pub fn panel(p: &mut Painter, rect: Rect) {
    let radius = p.px(8.0);
    // A shadow of a few soft edges, which is enough to lift it.
    for (grow, part) in [(6.0, 0.10), (3.0, 0.16), (1.0, 0.24)] {
        let grow = p.px(grow);
        let around = rect.inset(-grow, -grow);
        p.to.round(around, radius + grow, Color::rgb(0).faded(part));
    }
    p.to.round(rect, radius, theme::PANEL);
    p.to.outline(rect, radius, p.px(1.0), theme::EDGE);
    p.hit(rect, Action::Nothing);
}

/// Returns how much taller it is than the window.
pub fn menu(p: &mut Painter, at: (f32, f32), items: &[Item], window: Rect, scrolled: f32) -> f32 {
    p.hit(window, Action::ClosePopup);
    let style = p.style(TEXT);
    let widest = items
        .iter()
        .map(|item| p.to.measure(&item.label, style, f32::MAX).0 + p.to.measure(item.keys, style, f32::MAX).0)
        .fold(0.0, f32::max);
    let width = (widest + p.px(92.0)).max(p.px(200.0));
    let row = p.px(ROW);
    let apart = p.px(9.0);
    let lines = items.iter().filter(|item| item.is_apart).count() as f32;
    let whole = items.len() as f32 * row + lines * apart + p.px(8.0);
    let height = whole.min(window.h - p.px(16.0));
    let x = at.0.min(window.right() - width - p.px(6.0)).max(0.0);
    let y = at.1.min(window.bottom() - height - p.px(6.0)).max(0.0);
    let rect = Rect::new(x.round(), y.round(), width, height);
    panel(p, rect);
    let first_hit = p.hits.len();
    p.to.clip(rect);
    let mut y = rect.y + p.px(4.0) - scrolled;
    for item in items {
        if item.is_apart {
            let line = Rect::new(rect.x, y + p.px(4.0), rect.w, p.px(1.0));
            p.to.fill(line, theme::EDGE);
            y += apart;
        }
        let line = Rect::new(rect.x + p.px(4.0), y, rect.w - p.px(8.0), row);
        y += row;
        if p.is_under(line) {
            p.to.round(line, p.px(5.0), theme::HOVER);
        }
        item_line(p, item, line);
        p.hit(line, item.action.clone());
    }
    p.to.unclip();
    p.keep_hits_within(first_hit, rect);
    whole - height
}

/// A dialog in the middle of the window, and the window dimmed behind it.
pub fn dialog(p: &mut Painter, window: Rect, width: f32, height: f32) -> Rect {
    p.to.fill(window, theme::SHADE);
    p.hit(window, Action::ClosePopup);
    // The window can still be closed and moved.
    let [first, ..] = window_buttons(Rect::new(0.0, 0.0, window.w, p.px(TITLE)), p.scale);
    for (offset, action) in [Action::Minimize, Action::Maximize, Action::CloseWindow]
        .into_iter()
        .enumerate()
    {
        let rect = Rect::new(first.x + offset as f32 * first.w, 0.0, first.w, first.h);
        p.hit(rect, action);
    }
    let width = width.min(window.w - p.px(16.0));
    let rect = Rect::new(
        ((window.w - width) / 2.0).round(),
        ((window.h - height) / 2.0).round().max(p.px(8.0)),
        width,
        height,
    );
    panel(p, rect);
    rect.inset(p.px(24.0), p.px(20.0))
}

pub fn ask(p: &mut Painter, window: Rect, title: &str, text: &str, yes: &str, action: &Action) {
    let (width, height) = (p.px(400.0), p.px(168.0));
    let area = dialog(p, window, width, height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(title, line, p.style(16.0).strong(), theme::TEXT);
    let under = Rect::new(area.x, line.bottom() + p.px(8.0), area.w, p.px(40.0));
    p.to.text(text, under, p.style(TEXT).wrapped(), theme::DIM);
    let y = area.bottom() - p.px(32.0);
    let next = p.button(yes, area.right(), y, true, action.clone());
    p.button(words::CANCEL, next, y, false, Action::ClosePopup);
}

/// The field of the dialog, by its view and id.
pub const LINK: (&str, &str) = ("window/add", "link");

/// Pairs with another computer, by the link that shows.
pub fn add_computer(p: &mut Painter, window: Rect, state: &State, link: &str, time: u32) {
    let width = p.px(480.0).min(window.w - p.px(16.0));
    let room = width - p.px(48.0);
    let (text, small) = (p.style(TEXT).wrapped(), p.style(SMALL).wrapped());
    let steps = p.to.measure(words::ADD_STEPS, text, room).1;
    let network = p.to.measure(words::ADD_NETWORK, small, room).1;
    let problem = state.adding.as_ref().and_then(|adding| adding.problem.as_deref());
    let is_adding = state.adding.is_some() && problem.is_none();
    let mark = p.px(24.0);
    let said = problem.map_or(0.0, |problem| {
        p.to.measure(problem, text, room - mark).1 + p.px(12.0)
    });
    let height = p.px(40.0 + 26.0 + 8.0 + 14.0 + 34.0 + 12.0 + 20.0 + 32.0) + steps + said + network;
    let area = dialog(p, window, width, height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(words::ADD_TITLE, line, p.style(16.0).strong(), theme::TEXT);
    let mut y = line.bottom() + p.px(8.0);
    p.to.text(
        words::ADD_STEPS,
        Rect::new(area.x, y, area.w, steps),
        text,
        theme::DIM,
    );
    y += steps + p.px(14.0);
    let field = Rect::new(area.x, y, area.w, p.px(34.0));
    p.to.round(field, p.px(5.0), theme::TERMINAL);
    p.to.outline(field, p.px(5.0), p.px(1.0), theme::EDGE);
    let is_written = fields::written(LINK.0, LINK.1).is_some_and(|link| !link.trim().is_empty());
    let can_pair = is_written && !is_adding;
    p.fields.push(Field {
        view: LINK.0.into(),
        id: LINK.1.into(),
        rect: field.inset(p.px(10.0), p.px(7.0)),
        value: link.into(),
        revision: time,
        hint: format!("{}://pair?…", CHANNEL.link_scheme()),
        is_long: false,
        is_shown: true,
        main: Some(if can_pair {
            Action::PairWithIt
        } else {
            Action::Nothing
        }),
        is_in_dialog: true,
    });
    y = field.bottom() + p.px(12.0);
    if let Some(problem) = problem {
        let sign = Rect::new(area.x, y, p.px(16.0), p.px(18.0));
        p.icon(icons::named("warning"), sign, 14.0, theme::ORANGE);
        let place = Rect::new(area.x + mark, y, area.w - mark, said);
        p.to.text(problem, place, text, theme::ORANGE);
        y += said;
    }
    let place = Rect::new(area.x, y, area.w, network);
    p.to.text(words::ADD_NETWORK, place, small, theme::FAINT);
    let foot = area.bottom() - p.px(32.0);
    let next = if can_pair {
        p.button(words::ADD, area.right(), foot, true, Action::PairWithIt)
    } else {
        p.idle_button(words::ADD, area.right(), foot)
    };
    p.button(words::CANCEL, next, foot, false, Action::ClosePopup);
    if is_adding {
        let place = Rect::new(area.x, foot, p.px(200.0), p.px(32.0));
        p.to.text(words::ADDING, place, p.style(TEXT), theme::DIM);
    }
}

pub fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::ZERO)
        .as_secs_f64()
}

pub fn pair(p: &mut Painter, window: Rect, state: &State, is_copied: bool) {
    let device_row = p.px(36.0);
    let shown = state.devices.len().min(5);
    let devices = if shown == 0 {
        0.0
    } else {
        p.px(40.0) + shown as f32 * device_row
    };
    let code_side = p.px(220.0);
    let (width, height) = (p.px(440.0), p.px(208.0) + code_side + devices);
    let area = dialog(p, window, width, height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(words::PAIR, line, p.style(16.0).strong(), theme::TEXT);
    let steps = Rect::new(area.x, line.bottom() + p.px(6.0), area.w, p.px(40.0));
    let small = p.style(TEXT).wrapped();
    p.to.text(words::PAIR_STEPS, steps, small, theme::DIM);

    let left = (area.x + (area.w - code_side) / 2.0).round();
    let code = Rect::new(left, steps.bottom() + p.px(10.0), code_side, code_side);
    let under = Rect::new(area.x, code.bottom() + p.px(6.0), area.w, p.px(24.0));
    let middle = p.style(SMALL).aligned(Align::Middle);
    let left_for = state
        .pairing
        .as_ref()
        .map_or(0.0, |pairing| pairing.expires_at - now());
    let mut link = None;
    if let Some(name) = &state.paired {
        p.icon(icons::DONE, code, 56.0, theme::GREEN);
        p.to.text(&words::paired(name), under, middle, theme::TEXT);
    } else if let Some(pairing) = state.pairing.as_ref().filter(|_| left_for > 0.0) {
        link = Some(());
        qr(p, &pairing.link.to_url(CHANNEL), code);
        p.to.text(&words::good_for(left_for as u64), under, middle, theme::DIM);
    } else if let Some(reason) = &state.unreachable {
        let style = small.aligned(Align::Middle);
        let (_, height) = p.to.measure(reason, style, area.w);
        let y = code.y + (code.h - height) / 2.0;
        p.to.text(reason, Rect::new(area.x, y, area.w, height), style, theme::ORANGE);
    } else if state.pairing.is_none() {
        p.to.text(words::PAIR_WAIT, code, middle, theme::DIM);
    }

    if shown > 0 {
        let heading = Rect::new(area.x, under.bottom() + p.px(10.0), area.w, p.px(30.0));
        p.to.text(words::DEVICES, heading, p.style(TEXT).strong(), theme::TEXT);
        for (index, device) in state.devices.iter().take(shown).enumerate() {
            let y = heading.bottom() + index as f32 * device_row;
            let color = if device.is_connected {
                theme::GREEN
            } else {
                theme::FAINT
            };
            p.icon(
                icons::PHONE,
                Rect::new(area.x, y, p.px(24.0), device_row),
                14.0,
                color,
            );
            let label = Rect::new(area.x + p.px(32.0), y, area.w - p.px(130.0), device_row);
            p.to.text(&device.name, label, p.style(TEXT), theme::TEXT);
            let size = p.px(28.0);
            let button = Rect::new(area.right() - size, y + p.px(4.0), size, size);
            p.icon_button(
                icons::REMOVE,
                button,
                13.0,
                Action::RemoveDevice(device.id.clone()),
            );
        }
    }

    let y = area.bottom() - p.px(32.0);
    if link.is_some() {
        let next = p.button(words::OK, area.right(), y, true, Action::ClosePopup);
        let copy = if is_copied {
            words::COPIED
        } else {
            words::COPY_LINK
        };
        p.button(copy, next, y, false, Action::CopyLink);
    } else {
        let next = p.button(words::OK, area.right(), y, true, Action::ClosePopup);
        if state.paired.is_some() || state.pairing.is_some() || state.unreachable.is_some() {
            p.button(words::PAIR_AGAIN, next, y, false, Action::PairDevice);
        }
    }
}

fn qr(p: &mut Painter, link: &str, area: Rect) {
    const QUIET: i32 = 3;
    // A name too long for a code would be a wonder; the link can still be copied.
    let Ok(code) = QrCode::encode_text(link, QrCodeEcc::Low) else {
        return;
    };
    let count = code.size() + 2 * QUIET;
    // Whole pixels, or cameras see lines between the parts.
    let side = (area.w / count as f32).floor().max(1.0);
    let whole = side * count as f32;
    let (x, y) = (
        (area.x + (area.w - whole) / 2.0).round(),
        (area.y + (area.h - whole) / 2.0).round(),
    );
    p.to.round(Rect::new(x, y, whole, whole), p.px(6.0), theme::WHITE);
    for row in 0..code.size() {
        for col in (0..code.size()).filter(|col| code.get_module(*col, row)) {
            let place = |at: i32| (at + QUIET) as f32 * side;
            p.to.fill(
                Rect::new(x + place(col), y + place(row), side, side),
                Color::rgb(0x101218),
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_is_called_by_its_last_part() {
        assert_eq!(folder_name("C:/Users/me/code"), "code");
        assert_eq!(folder_name("/home/me/"), "me");
        assert_eq!(folder_name("/"), "/");
    }

    #[test]
    fn the_parts_fill_the_window() {
        let layout = Layout::new(1000.0, 700.0, 1.0, Areas::default(), false);
        assert_eq!((layout.title.w, layout.title.bottom()), (1000.0, layout.places.y));
        assert_eq!(layout.places.right(), layout.terminal.x);
        assert_eq!(layout.tabs.bottom(), layout.terminal.y);
        assert_eq!(layout.terminal.bottom(), layout.status.y);
        assert_eq!((layout.status.right(), layout.status.bottom()), (1000.0, 700.0));
        let areas = Areas {
            top: 40.0,
            left: 200.0,
            right: 300.0,
            bottom: 200.0,
        };
        let layout = Layout::new(1200.0, 900.0, 1.0, areas, false);
        assert_eq!(layout.places.right(), layout.list.x);
        assert_eq!(layout.list.right(), layout.tabs.x);
        assert_eq!(layout.tabs.bottom(), layout.top.y);
        assert_eq!(layout.top.bottom(), layout.terminal.y);
        assert_eq!(layout.terminal.bottom(), layout.bottom.y);
        assert_eq!(layout.bottom.bottom(), layout.status.y);
        assert_eq!(layout.terminal.right(), layout.right.x);
        assert_eq!((layout.right.y, layout.right.bottom()), (layout.title.h, 900.0));
        assert_eq!(layout.right.right(), 1200.0);
        let small = Layout::new(420.0, 300.0, 1.0, areas, false);
        assert!(small.terminal.w > 80.0 && small.terminal.h > 10.0, "{small:?}");
        let bare = Layout::new(1000.0, 700.0, 1.5, areas, true);
        assert_eq!(bare.terminal, Rect::new(0.0, 0.0, 1000.0, 700.0));
    }
}
