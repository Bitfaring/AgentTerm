//! What a click does, and what is over the window until it is done.

use agentterm_desktop::{Axis, Program, settings::CursorShape};
use agentterm_model::Side;
use agentterm_protocol::{SessionId, SettingsChange, ui::Area};

use crate::theme::{self, Color};

/// What a click does.
#[derive(Clone, Debug, PartialEq)]
pub enum Action {
    /// A place that is not for what is under it.
    Nothing,
    Terminal(Side),
    Scrollbar(Side),
    /// Between the halves.
    SplitEdge,
    SplitBy(Axis),
    OtherHalf,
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
    NewWindow,
    Start(Program),
    /// The folder to work in, from now on.
    OpenFolder(String),
    ChooseFolder,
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
    ShowShells,
    ShowFonts,
    SetFont(String),
    /// Larger by so much, or smaller.
    FontBy(i32),
    SetCursor(CursorShape),
    SetBlinks(bool),
    SetFlashes(bool),
    SetAutostart(bool),
    AskRestart,
    Restart,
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

impl Item {
    pub fn new(icon: char, label: &str, action: Action) -> Self {
        Self {
            icon,
            color: theme::DIM,
            label: label.into(),
            keys: "",
            action,
            is_apart: false,
        }
    }

    pub fn colored(self, color: Color) -> Self {
        Self { color, ..self }
    }

    pub fn with_keys(self, keys: &'static str) -> Self {
        Self { keys, ..self }
    }

    pub fn apart(self) -> Self {
        Self {
            is_apart: true,
            ..self
        }
    }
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
