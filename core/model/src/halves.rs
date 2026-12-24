//! The window can be split in two halves, each with a session of its own. All is the first one's
//! until it is.

use std::ops::Deref;

use agentterm_protocol::{SessionId, TermSize};
use agentterm_vt::Button;
use serde::{Deserialize, Serialize};

use crate::{State, session::OpenSession};

/// Which of the two.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Side {
    #[default]
    First,
    Second,
}

impl Side {
    pub const BOTH: [Self; 2] = [Self::First, Self::Second];

    #[must_use]
    pub const fn other(self) -> Self {
        match self {
            Self::First => Self::Second,
            Self::Second => Self::First,
        }
    }
}

/// What a half shows.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OnScreen {
    /// The session on screen.
    pub open: Option<SessionId>,
    /// The one asked for, until it is there.
    pub opening: Option<SessionId>,
    /// Whether it has this window's size; else who it is used by.
    pub is_ours: bool,
    pub used_by: Option<String>,
}

impl OnScreen {
    /// The session on screen, or the one that will be.
    pub fn shown(&self) -> Option<SessionId> {
        self.opening.or(self.open)
    }
}

/// What most of a window asks for is of the half in use.
impl Deref for State {
    type Target = OnScreen;

    fn deref(&self) -> &OnScreen {
        &self.on_screen
    }
}

impl State {
    pub fn on(&self, side: Side) -> &OnScreen {
        if side == self.side {
            &self.on_screen
        } else {
            &self.beside
        }
    }
}

/// Who a held mouse button belongs to, from the press to the release.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Held {
    Selection,
    Program(Button),
}

pub struct Half {
    pub on_screen: OnScreen,
    pub session: Option<OpenSession>,
    /// What there is room for.
    pub size: TermSize,
    /// The session was opened here, and is used here unless somebody else uses it.
    pub wants_size: bool,
    /// The number of what was asked to start here.
    pub creating: Option<i64>,
    pub held: Option<Held>,
    /// The cell a program was last told the mouse is in.
    pub pointed: Option<(i64, i64)>,
    /// Whether the user sees it. What is told of its session is seen then.
    pub is_in_front: bool,
}

impl Default for Half {
    fn default() -> Self {
        Self {
            on_screen: OnScreen::default(),
            session: None,
            size: TermSize::DEFAULT,
            wants_size: false,
            creating: None,
            held: None,
            pointed: None,
            is_in_front: false,
        }
    }
}

impl Half {
    /// Returns the session that was on screen, which goes on.
    pub fn empty(&mut self) -> Option<SessionId> {
        let shown = std::mem::take(&mut self.on_screen);
        (self.session, self.creating) = (None, None);
        (self.held, self.pointed) = (None, None);
        shown.open
    }
}
