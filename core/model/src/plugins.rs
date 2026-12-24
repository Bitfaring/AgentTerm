//! What the computer's plugins show and ask. This knows none of them: it keeps what they say, as
//! the window shows it, and carries back what the user does.

use std::{
    collections::{BTreeMap, HashMap},
    time::{SystemTime, UNIX_EPOCH},
};

use agentterm_protocol::{
    ClientMessage, SessionId,
    ui::{Content, FromClient, FromHost, Notice, PluginInfo},
};
use serde::Serialize;
use serde_json::{Map, Value};

use crate::{App, Inner};

/// Leave is given from afar only for what a notification shows whole.
const LONGEST_SHOWN: usize = 300;
const MOST_LINES_SHOWN: usize = 6;
/// Seconds. What was told longer ago when it is first heard of is no news.
const NEWS: f64 = 10.0 * 60.0;

/// What could be installed.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Market {
    pub plugins: Vec<PluginInfo>,
    pub problem: Option<String>,
}

/// The window's own side of it.
#[derive(Default)]
pub struct Panes {
    /// The views the window has room for.
    wanted: Vec<String>,
    /// Its number for each view.
    numbers: HashMap<String, u32>,
    /// Those asked for, and the session each was asked for with.
    open: HashMap<String, Option<SessionId>>,
    /// All there are, also those the user has seen.
    notices: Vec<Notice>,
    seen: HashMap<String, f64>,
}

impl Panes {
    /// The connection is a new one: the host knows nothing of what was shown.
    pub fn forget(&mut self) {
        self.open.clear();
        self.notices.clear();
    }
}

impl App {
    /// The views the window shows now. They follow the session on screen by themselves.
    pub fn show_views(&self, views: &[String]) {
        if self.lock().panes.wanted != views {
            self.update(|inner| inner.panes.wanted = views.to_vec());
        }
    }

    /// The user clicked something in a view. `inputs` is all that is written in it.
    pub fn act(&self, view: &str, action: &str, is_on: Option<bool>, inputs: Map<String, Value>) {
        self.update(|inner| {
            if let Some(pane) = inner.pane(view) {
                inner.say(FromClient::ViewAction {
                    pane,
                    action: action.into(),
                    is_on,
                    inputs,
                });
            }
        });
    }

    /// Whether the user sees the terminal. What is told of the session on screen is seen then.
    pub fn set_in_front(&self, is_in_front: bool) {
        self.update(|inner| {
            self.half(inner).is_in_front = is_in_front;
            inner.look_at_notices();
        });
    }

    /// With one of the notice's buttons, or a text. False when it could not be sent.
    pub fn answer(&self, notice: &str, action: Option<&str>, text: Option<&str>) -> bool {
        let mut is_sent = false;
        self.update(|inner| {
            is_sent = inner.connection.is_some();
            inner.say(FromClient::NoticeAnswer {
                notice: notice.into(),
                action: action.map(Into::into),
                text: text.map(Into::into),
            });
        });
        is_sent
    }

    // The plugins themselves

    pub fn switch_plugin(&self, id: &str, is_on: bool) {
        self.update(|inner| inner.say(FromClient::PluginSwitch { id: id.into(), is_on }));
    }

    pub fn remove_plugin(&self, id: &str) {
        self.update(|inner| inner.say(FromClient::PluginRemove { id: id.into() }));
    }

    /// Asks what could be installed: [`State::market`](crate::State::market).
    pub fn visit_market(&self) {
        self.update(|inner| {
            inner.state.market = None;
            inner.say(FromClient::PluginMarket {});
        });
    }

    /// Asks what a plugin is, before it is installed: [`State::offered`](crate::State::offered).
    pub fn look_at_plugin(&self, file: Option<&str>, id: Option<&str>) {
        self.update(|inner| {
            inner.state.offered = None;
            inner.say(FromClient::PluginLook {
                file: file.map(Into::into),
                id: id.map(Into::into),
            });
        });
    }

    /// Installs what was offered, or leaves it.
    pub fn take_offer(&self, is_wanted: bool) {
        self.update(|inner| {
            if let Some(offered) = inner.state.offered.take()
                && is_wanted
            {
                inner.say(FromClient::PluginInstall {
                    sha256: offered.sha256,
                });
                // What was listed as new is not any more.
                inner.say(FromClient::PluginMarket {});
            }
        });
    }
}

impl Inner {
    fn say(&mut self, message: FromClient) {
        let (name, body) = message.into_named();
        self.send(&ClientMessage::Other { name, body });
    }

    fn pane(&self, view: &str) -> Option<u32> {
        self.panes.open.get(view)?;
        self.panes.numbers.get(view).copied()
    }

    /// False when it is not for this.
    pub fn heard(&mut self, name: &str, body: Value) -> bool {
        let Some(message) = FromHost::read(name, body) else {
            return false;
        };
        match message {
            FromHost::Views { views } => self.state.views = views,
            FromHost::Launchers { launchers } => self.state.launchers = launchers,
            FromHost::Notices { notices } => {
                self.panes.notices = notices;
                self.look_at_notices();
            }
            FromHost::ViewContent { pane, content } => {
                let numbers = &self.panes.numbers;
                let view = numbers
                    .iter()
                    .find(|(_, number)| **number == pane)
                    .map(|(view, _)| view);
                if let Some(view) = view.filter(|view| self.panes.open.contains_key(*view)) {
                    self.state.contents.insert(view.clone(), content);
                }
            }
            FromHost::ViewReveal { view } => {
                let count = self.state.revealed.as_ref().map_or(0, |(count, _)| *count);
                self.state.revealed = Some((count + 1, view));
            }
            FromHost::Plugins { plugins } => self.state.plugins = plugins,
            FromHost::PluginMarket { plugins, problem } => {
                self.state.market = Some(Market { plugins, problem });
            }
            FromHost::PluginLook { plugin } => self.state.offered = Some(plugin),
            FromHost::HookHeard {} | FromHost::HookAnswer { .. } => {}
        }
        true
    }

    /// Has the host show what the window wants to see, beside the session that is on screen.
    pub fn follow_views(&mut self) {
        if self.connection.is_none() || self.state.status != crate::Status::Connected {
            return;
        }
        let beside = self.halves[self.state.side as usize].on_screen.shown();
        let views = &self.state.views;
        let wanted: Vec<String> = self
            .panes
            .wanted
            .iter()
            .filter(|view| is_there(views, view))
            .cloned()
            .collect();
        let left: Vec<String> = self
            .panes
            .open
            .keys()
            .filter(|view| !wanted.contains(view))
            .cloned()
            .collect();
        for view in left {
            if let Some(pane) = self.pane(&view)
                && is_there(&self.state.views, &view)
            {
                self.say(FromClient::ViewClose { pane });
            }
            self.panes.open.remove(&view);
            self.state.contents.remove(&view);
        }
        for view in wanted {
            if self.panes.open.get(&view) == Some(&beside) {
                continue;
            }
            let next = self.panes.numbers.len() as u32 + 1;
            let pane = *self.panes.numbers.entry(view.clone()).or_insert(next);
            // What was shown is of another folder: what is clicked in it would be done in this one.
            self.state.contents.remove(&view);
            self.panes.open.insert(view.clone(), beside);
            self.say(FromClient::ViewOpen {
                pane,
                view,
                session: beside,
            });
        }
    }

    /// What is told is news until its session was seen. What waits for the user stays.
    pub fn look_at_notices(&mut self) {
        let (panes, before) = (&mut self.panes, &self.state.notices);
        let seen = self.halves.iter().filter(|half| half.is_in_front);
        let seen: Vec<SessionId> = seen.filter_map(|half| half.on_screen.open).collect();
        let (mut news, mut asked) = (Vec::new(), Vec::new());
        for notice in &panes.notices {
            let is_looked_at = notice.session.is_some_and(|session| seen.contains(&session));
            if !notice.is_question {
                let is_known = before.iter().any(|known| known.id == notice.id);
                if is_looked_at || (!is_known && now() - notice.since > NEWS) {
                    panes.seen.insert(notice.id.clone(), notice.since);
                }
                if panes.seen.get(&notice.id) == Some(&notice.since) {
                    continue;
                }
            }
            let text = &notice.text;
            let is_whole = text.chars().count() <= LONGEST_SHOWN && text.lines().count() <= MOST_LINES_SHOWN;
            let mut notice = notice.clone();
            notice.buttons.retain(|button| is_whole || !button.is_careful);
            if is_looked_at { &mut asked } else { &mut news }.push(notice);
        }
        let notices = &panes.notices;
        panes
            .seen
            .retain(|id, _| notices.iter().any(|notice| notice.id == *id));
        self.state.notices = news;
        self.state.asked = asked;
    }
}

fn is_there(views: &[agentterm_protocol::ui::View], view: &str) -> bool {
    views.iter().any(|known| known.id == view)
}

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |since| since.as_secs_f64())
}

/// What each view holds now, by its id.
pub type Contents = BTreeMap<String, Content>;
