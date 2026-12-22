//! Everything around the terminal: the side bar, the tabs, the status bar, menus and dialogs. It is
//! drawn anew each time from the state, and says where what can be clicked is.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use agentterm_model::{App, State, Status};
use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Area, Notice, View},
};
use qrcodegen::{QrCode, QrCodeEcc};

use crate::{
    draw::{Align, Rect, Renderer, Style},
    host::CHANNEL,
    settings::Settings,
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
    SidebarEdge,
    RightEdge,
    BottomEdge,
    ToggleSidebar,
    Open(SessionId),
    AskEnd(SessionId),
    End(SessionId),
    ShowStartMenu,
    Start {
        /// The command and title of what a plugin starts, or none for a shell.
        launcher: Option<(String, String)>,
        folder: Option<String>,
    },
    ShowFolderMenu(String),
    RemoveFolder(String),
    ChooseFolder,
    ListFolder(Option<String>),
    AddFolder(String),
    Connect(String),
    AskForget(String),
    Forget(String),
    AddComputer,
    PairDevice,
    CopyLink,
    RemoveDevice(String),
    TakeControl,
    DismissMessage,
    // Of plugins
    /// Opens or closes one in the side bar.
    FoldView(String),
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
}

#[derive(Clone, Debug, PartialEq)]
pub enum Popup {
    Menu {
        at: (f32, f32),
        items: Vec<Item>,
    },
    Pair,
    Folder,
    Plugins,
    /// The plugin is in the state.
    Offer,
    Ask {
        title: String,
        text: &'static str,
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
    pub const SIDEBAR: char = '\u{E700}';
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

const TITLE: f32 = 40.0;
const STATUS: f32 = 26.0;
const ROW: f32 = 32.0;
const WINDOW_BUTTON: f32 = 46.0;
/// What stays free to drag the window by.
const GRIP: f32 = 48.0;
const TAB: std::ops::RangeInclusive<f32> = 44.0..=220.0;
const TEXT: f32 = 13.0;
const SMALL: f32 = 12.0;

/// Where the parts of the window are.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Layout {
    pub sidebar: Rect,
    pub title: Rect,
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
    pub right: f32,
    pub bottom: f32,
}

impl Layout {
    pub fn new(
        width: f32,
        height: f32,
        scale: f32,
        settings: &Settings,
        areas: Areas,
        is_bare: bool,
    ) -> Self {
        let px = |size: f32| (size * scale).round();
        if is_bare {
            return Self {
                terminal: Rect::new(0.0, 0.0, width, height),
                ..Self::default()
            };
        }
        let side = if settings.has_sidebar {
            px(settings.sidebar_width).min(width / 2.0).round()
        } else {
            0.0
        };
        let (title, status) = (px(TITLE), px(STATUS));
        // The terminal keeps a part of the window, however large the others were made.
        let (room_x, room_y) = (width - side, (height - title - status).max(0.0));
        let right = px(areas.right).min((room_x * 0.6).round());
        let bottom = px(areas.bottom).min((room_y * 0.7).round());
        let top = areas.top.min((room_y * 0.3).round());
        let middle = room_x - right;
        Self {
            sidebar: Rect::new(0.0, 0.0, side, height),
            title: Rect::new(side, 0.0, room_x, title),
            top: Rect::new(side, title, middle, top),
            terminal: Rect::new(side, title + top, middle, (room_y - top - bottom).max(0.0)),
            bottom: Rect::new(side, title + room_y - bottom, middle, bottom),
            right: Rect::new(side + middle, title, right, room_y),
            status: Rect::new(side, height - status, room_x, status),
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

pub fn folder_name(path: &str) -> &str {
    let trimmed = path.trim_end_matches('/');
    match trimmed.rsplit('/').next() {
        Some(name) if !name.is_empty() => name,
        _ => path,
    }
}

/// A shell and all that plugins start, in `folder`.
pub fn start_items(state: &State, folder: Option<&str>) -> Vec<Item> {
    let item = |icon, color, label: &str, keys, launcher| Item {
        icon,
        color,
        label: label.into(),
        keys,
        action: Action::Start {
            launcher,
            folder: folder.map(Into::into),
        },
    };
    let keys = if folder.is_none() {
        words::NEW_TERMINAL_KEYS
    } else {
        ""
    };
    let shell = item(icons::TERMINAL, theme::TEXT, words::TERMINAL, keys, None);
    let launchers = state.launchers.iter().map(|launcher| {
        let started = Some((launcher.command.clone(), launcher.title.clone()));
        let (icon, color) = (icons::named(&launcher.icon), views::color(launcher.color));
        item(icon, color, &launcher.title, "", started)
    });
    [shell].into_iter().chain(launchers).collect()
}

/// Returns how much taller its list is than the room for it.
pub fn sidebar(p: &mut Painter, state: &State, settings: &Settings, area: Rect, scrolled: f32) -> f32 {
    p.to.fill(area, theme::CHROME);
    p.hit(area, Action::Nothing);
    let title = p.px(TITLE);
    let head = Rect::new(area.x, 0.0, area.w, title);
    let style = p.style(14.0).strong();
    let name = Rect::new(p.px(16.0), 0.0, area.w - title - p.px(16.0), title);
    p.to.text(words::APP, name, style, theme::TEXT);
    let toggle = Rect::new(area.right() - title, 0.0, title, title).inset(p.px(5.0), p.px(5.0));
    p.icon_button(icons::SIDEBAR, toggle, 14.0, Action::ToggleSidebar);

    // Pairing is the business of the computer the window is on.
    let is_here = state.current.as_deref() == Some(App::HERE) && state.status == Status::Connected;
    let foot = if is_here { p.px(ROW + 16.0) } else { 0.0 };
    let list = Rect::new(area.x, head.bottom(), area.w, area.h - title - foot);
    p.to.clip(list);
    let first_hit = p.hits.len();
    let mut y = list.y + p.px(4.0) - scrolled;

    heading(p, words::COMPUTERS, area, &mut y);
    for computer in &state.computers {
        let is_current = state.current.as_deref() == Some(computer.id.as_str());
        let color = match state.status {
            _ if !is_current => theme::FAINT,
            Status::Connected => theme::GREEN,
            _ => theme::ORANGE,
        };
        let row = Row {
            icon: icons::COMPUTER,
            color,
            label: &computer.name,
            is_chosen: is_current,
            action: Action::Connect(computer.id.clone()),
            remove: (!computer.is_here).then(|| Action::AskForget(computer.id.clone())),
        };
        row.draw(p, area, &mut y);
    }
    add_row(p, words::ADD_COMPUTER, area, &mut y, Action::AddComputer);

    if state.status == Status::Connected {
        heading(p, words::START, area, &mut y);
        for item in start_items(state, None) {
            let row = Row {
                icon: item.icon,
                color: item.color,
                label: &item.label,
                is_chosen: false,
                action: item.action,
                remove: None,
            };
            row.draw(p, area, &mut y);
        }
        heading(p, words::FOLDERS, area, &mut y);
        for folder in &state.folders {
            let row = Row {
                icon: icons::FOLDER,
                color: theme::DIM,
                label: folder_name(folder),
                is_chosen: false,
                action: Action::ShowFolderMenu(folder.clone()),
                remove: Some(Action::RemoveFolder(folder.clone())),
            };
            row.draw(p, area, &mut y);
        }
        add_row(p, words::ADD_FOLDER, area, &mut y, Action::ChooseFolder);
        for view in views::views_in(state, settings, Area::Left) {
            let is_open = settings.unfolded.contains(&view.id);
            fold(p, view, is_open, area, &mut y);
            if let Some(content) = state.contents.get(&view.id).filter(|_| is_open) {
                y = views::draw(p, &view.id, content, list, y);
            }
        }
    }
    p.to.unclip();
    p.keep_hits_within(first_hit, list);

    if is_here {
        let edge = Rect::new(area.x, list.bottom(), area.w, p.px(1.0));
        p.to.fill(edge, theme::EDGE);
        let mut y = list.bottom() + p.px(8.0);
        let connected = state.devices.iter().find(|device| device.is_connected);
        let row = Row {
            icon: icons::PHONE,
            color: if connected.is_some() {
                theme::GREEN
            } else {
                theme::DIM
            },
            label: connected.map_or(words::PAIR, |device| &device.name),
            is_chosen: false,
            action: Action::PairDevice,
            remove: None,
        };
        row.draw(p, area, &mut y);
    }
    let line = Rect::new(area.right() - p.px(1.0), 0.0, p.px(1.0), area.h);
    p.to.fill(line, theme::EDGE);
    let edge = Rect::new(area.right() - p.px(4.0), title, p.px(6.0), area.h);
    p.hit(edge, Action::SidebarEdge);
    (y + scrolled + p.px(8.0) - list.bottom()).max(0.0)
}

/// The heading of a view in the side bar, which opens and closes it.
fn fold(p: &mut Painter, view: &View, is_open: bool, area: Rect, y: &mut f32) {
    *y += p.px(8.0);
    let rect = Rect::new(area.x + p.px(8.0), *y, area.w - p.px(16.0), p.px(26.0));
    if p.is_under(rect) {
        p.to.round(rect, p.px(4.0), theme::HOVER);
    }
    let label = Rect::new(area.x + p.px(16.0), *y, area.w - p.px(56.0), rect.h);
    p.to.text(&view.title, label, p.style(11.5).strong(), theme::FAINT);
    let mark = Rect::new(rect.right() - p.px(26.0), *y, p.px(22.0), rect.h);
    p.icon(
        if is_open { icons::DOWN } else { icons::RIGHT },
        mark,
        9.0,
        theme::FAINT,
    );
    p.hit(rect, Action::FoldView(view.id.clone()));
    *y += rect.h;
}

fn heading(p: &mut Painter, text: &str, area: Rect, y: &mut f32) {
    *y += p.px(8.0);
    let rect = Rect::new(area.x + p.px(16.0), *y, area.w - p.px(32.0), p.px(26.0));
    let style = p.style(11.5).strong();
    p.to.text(text, rect, style, theme::FAINT);
    *y += rect.h;
}

struct Row<'a> {
    icon: char,
    color: Color,
    label: &'a str,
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
        p.to.text(self.label, label, p.style(TEXT), color);
    }
}

fn add_row(p: &mut Painter, label: &str, area: Rect, y: &mut f32, action: Action) {
    let row = Row {
        icon: icons::ADD,
        color: theme::FAINT,
        label,
        is_chosen: false,
        action,
        remove: None,
    };
    row.draw(p, area, y);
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

pub fn title_bar(
    p: &mut Painter,
    state: &State,
    area: Rect,
    center: &Center,
    has_sidebar: bool,
    is_maximized: bool,
) {
    p.to.fill(area, theme::CHROME);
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

    let mut x = area.x + p.px(8.0);
    if !has_sidebar {
        let toggle = Rect::new(area.x, 0.0, area.h, area.h).inset(p.px(5.0), p.px(5.0));
        p.icon_button(icons::SIDEBAR, toggle, 14.0, Action::ToggleSidebar);
        x = area.x + area.h;
    }
    if state.status != Status::Connected && state.sessions.is_empty() {
        return;
    }
    let small = p.px(30.0);
    let room = minimize.x - p.px(GRIP) - 2.0 * small - x;
    let count = (state.sessions.len() + center.views.len()).max(1) as f32;
    let width = (room / count).clamp(p.px(*TAB.start()), p.px(*TAB.end())).floor();
    let shown = state.opening.or(state.open).filter(|_| center.shown.is_none());
    for session in &state.sessions {
        if x + width > minimize.x - 2.0 * small {
            break;
        }
        let rect = Rect::new(x, p.px(6.0), width, area.h - p.px(6.0));
        let notice = state
            .notices
            .iter()
            .find(|notice| notice.session == Some(session.id));
        let (icon, color) = look_of(session);
        let label = Tab {
            icon,
            color,
            title: &session.title,
            is_open: shown == Some(session.id),
            dot: notice.map(dot_of),
            open: Action::Open(session.id),
            close: Action::AskEnd(session.id),
        };
        label.draw(p, rect);
        x += width;
    }
    for view in &center.views {
        if x + width > minimize.x - 2.0 * small {
            break;
        }
        let label = Tab {
            icon: icons::named(&view.icon),
            color: theme::BLUE,
            title: &view.title,
            is_open: center.shown == Some(view.id.as_str()),
            dot: None,
            open: Action::ShowView(view.id.clone()),
            close: Action::HideView(view.id.clone()),
        };
        label.draw(p, Rect::new(x, p.px(6.0), width, area.h - p.px(6.0)));
        x += width;
    }
    let y = (area.h - small) / 2.0 + p.px(2.0);
    let start = Action::Start {
        launcher: None,
        folder: None,
    };
    let add = Rect::new(x + p.px(4.0), y, small, small);
    p.icon_button(icons::ADD, add, 11.0, start);
    let more = Rect::new(add.right(), y, small, small);
    p.icon_button(icons::DOWN, more, 9.0, Action::ShowStartMenu);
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
    fn draw(self, p: &mut Painter, rect: Rect) {
        let is_open = self.is_open;
        let is_under = p.is_under(rect);
        if is_open {
            // Round above only: it goes over into the terminal.
            p.to.clip(rect);
            let round = Rect::new(rect.x, rect.y, rect.w, rect.h + p.px(8.0));
            p.to.round(round, p.px(7.0), theme::TERMINAL);
            p.to.unclip();
        } else if is_under {
            let inner = Rect::new(rect.x, rect.y, rect.w, rect.h - p.px(4.0));
            p.to.round(inner, p.px(6.0), theme::HOVER);
        }
        p.hit(rect, self.open);
        let mark = Rect::new(rect.x + p.px(8.0), rect.y, p.px(20.0), rect.h);
        p.icon(self.icon, mark, 13.0, self.color);
        if let Some(color) = self.dot {
            let size = p.px(7.0);
            let middle = rect.y + rect.h / 2.0;
            let dot = Rect::new(mark.right() - size, middle - p.px(10.0), size, size);
            p.to.round(dot, size / 2.0, color);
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
    let current = state
        .computers
        .iter()
        .find(|computer| state.current.as_deref() == Some(computer.id.as_str()));
    let inner = area.inset(p.px(12.0), 0.0);
    let mut right = inner.right();
    // Plugins are the business of the computer they are on.
    if state.current.as_deref() == Some(App::HERE) && state.status == Status::Connected {
        right = status_button(
            p,
            icons::PLUGIN,
            words::PLUGINS,
            right,
            area,
            false,
            Action::ShowPlugins,
        );
    }
    for view in state.views.iter().rev() {
        let place = views::area_of(view, settings);
        let is_shown = match place {
            Area::Left => continue,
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
    let Some(computer) = current else { return };
    let (color, said) = match state.status {
        Status::Connected => (theme::GREEN, words::CONNECTED),
        _ => (theme::ORANGE, words::CONNECTING),
    };
    let dot = p.px(7.0);
    let place = Rect::new(inner.x, area.y + (area.h - dot) / 2.0, dot, dot);
    p.to.round(place, dot / 2.0, color);
    let open = state
        .sessions
        .iter()
        .find(|session| state.open == Some(session.id));
    let mut text = format!("{}  ·  {said}", computer.name);
    if let Some(session) = open {
        text += &format!("  ·  {}", session.cwd);
    }
    let left = place.right() + p.px(8.0);
    let rect = Rect::new(left, area.y, right - left, area.h);
    p.to.text(&text, rect, p.style(SMALL), theme::DIM);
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
    let x = (under.x + (under.w - width) / 2.0).clamp(0.0, (window.w - width - p.px(4.0)).max(0.0));
    let above = under.y - height - p.px(4.0);
    let y = if above < 0.0 {
        under.bottom() + p.px(4.0)
    } else {
        above
    };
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
        start_items(state, None)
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

pub fn message(p: &mut Painter, text: &str, area: Rect) {
    let style = p.style(TEXT).wrapped();
    let width = p.px(380.0).min(area.w - p.px(24.0));
    let (_, height) = p.to.measure(text, style, width - p.px(60.0));
    let height = height + p.px(24.0);
    let rect = Rect::new(
        area.right() - width - p.px(12.0),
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

pub fn menu(p: &mut Painter, at: (f32, f32), items: &[Item], window: Rect) {
    p.hit(window, Action::ClosePopup);
    let style = p.style(TEXT);
    let widest = items
        .iter()
        .map(|item| p.to.measure(&item.label, style, f32::MAX).0 + p.to.measure(item.keys, style, f32::MAX).0)
        .fold(0.0, f32::max);
    let width = (widest + p.px(92.0)).max(p.px(200.0));
    let row = p.px(ROW);
    let height = items.len() as f32 * row + p.px(8.0);
    let x = at.0.min(window.right() - width - p.px(6.0)).max(0.0);
    let y = at.1.min(window.bottom() - height - p.px(6.0)).max(0.0);
    let rect = Rect::new(x.round(), y.round(), width, height);
    panel(p, rect);
    for (index, item) in items.iter().enumerate() {
        let line = Rect::new(
            rect.x + p.px(4.0),
            rect.y + p.px(4.0) + index as f32 * row,
            rect.w - p.px(8.0),
            row,
        );
        if p.is_under(line) {
            p.to.round(line, p.px(5.0), theme::HOVER);
        }
        item_line(p, item, line);
        p.hit(line, item.action.clone());
    }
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

/// Returns how much taller the list of folders is than the room for it.
pub fn folder(p: &mut Painter, window: Rect, state: &State, scrolled: f32) -> f32 {
    let (width, height) = (p.px(480.0), p.px(440.0).min(window.h - p.px(16.0)));
    let area = dialog(p, window, width, height);
    let line = Rect::new(area.x, area.y, area.w, p.px(26.0));
    p.to.text(words::ADD_FOLDER, line, p.style(16.0).strong(), theme::TEXT);
    let buttons = area.bottom() - p.px(32.0);
    let Some(listing) = &state.directory else {
        p.button(words::CANCEL, area.right(), buttons, false, Action::ClosePopup);
        return 0.0;
    };
    let path = Rect::new(area.x, line.bottom() + p.px(4.0), area.w, p.px(24.0));
    p.to.text(&listing.path, path, p.style(TEXT), theme::DIM);
    let top = path.bottom() + p.px(8.0);
    let list = Rect::new(area.x, top, area.w, buttons - p.px(12.0) - top);
    p.to.round(list, p.px(6.0), theme::CHROME);
    p.to.clip(list);
    let around = Rect::new(list.x - p.px(4.0), list.y, list.w + p.px(8.0), list.h);
    let mut y = list.y + p.px(4.0) - scrolled;
    let first_hit = p.hits.len();
    let mut row = |p: &mut Painter, icon, label: &str, action| {
        let row = Row {
            icon,
            color: theme::DIM,
            label,
            is_chosen: false,
            action,
            remove: None,
        };
        row.draw(p, around, &mut y);
    };
    if let Some(parent) = &listing.parent {
        row(
            p,
            icons::UP,
            words::PARENT,
            Action::ListFolder(Some(parent.clone())),
        );
    }
    if !listing.is_home {
        row(p, icons::HOME, words::HOME, Action::ListFolder(None));
    }
    for name in &listing.folders {
        let path = format!("{}/{name}", listing.path.trim_end_matches('/'));
        row(p, icons::FOLDER, name, Action::ListFolder(Some(path)));
    }
    if listing.folders.is_empty() {
        let rect = Rect::new(list.x + p.px(12.0), y, list.w, p.px(ROW));
        p.to.text(words::NO_FOLDERS, rect, p.style(TEXT), theme::FAINT);
    }
    p.to.unclip();
    p.keep_hits_within(first_hit, list);
    let next = p.button(
        words::USE_FOLDER,
        area.right(),
        buttons,
        true,
        Action::AddFolder(listing.path.clone()),
    );
    p.button(words::CANCEL, next, buttons, false, Action::ClosePopup);
    (y + scrolled + p.px(4.0) - list.bottom()).max(0.0)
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
        let mut settings = Settings::default();
        let layout = Layout::new(1000.0, 700.0, 1.0, &settings, Areas::default(), false);
        assert_eq!(layout.sidebar.right(), layout.terminal.x);
        assert_eq!(layout.title.bottom(), layout.terminal.y);
        assert_eq!(layout.terminal.bottom(), layout.status.y);
        assert_eq!((layout.status.right(), layout.status.bottom()), (1000.0, 700.0));
        let areas = Areas {
            top: 40.0,
            right: 300.0,
            bottom: 200.0,
        };
        let layout = Layout::new(1200.0, 900.0, 1.0, &settings, areas, false);
        assert_eq!(layout.top.bottom(), layout.terminal.y);
        assert_eq!(layout.terminal.bottom(), layout.bottom.y);
        assert_eq!(layout.bottom.bottom(), layout.status.y);
        assert_eq!(layout.terminal.right(), layout.right.x);
        assert_eq!(
            (layout.right.right(), layout.right.bottom()),
            (1200.0, layout.status.y)
        );
        settings.has_sidebar = false;
        assert_eq!(
            Layout::new(1000.0, 700.0, 1.0, &settings, Areas::default(), false)
                .terminal
                .x,
            0.0
        );
        let bare = Layout::new(1000.0, 700.0, 1.5, &settings, Areas::default(), true);
        assert_eq!(bare.terminal, Rect::new(0.0, 0.0, 1000.0, 700.0));
    }
}
