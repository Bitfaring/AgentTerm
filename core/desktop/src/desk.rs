//! What the window works on: the state of the core, and beside it the folder, the views and the tab
//! the user has before them. It decides what follows from a change; the app does what it is told.

use std::{collections::HashSet, path::Path, rc::Rc};

use agentterm_model::{App, Computer, State, Status};
use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Area, Launcher, Notice, View},
};

use crate::{folders, settings::Settings, words};

/// Started as soon as it can be.
#[derive(Clone, Debug, PartialEq)]
enum Wanted {
    /// What a plugin starts, or a shell.
    New(Option<Launcher>),
    /// The session that is in the folder already, or a shell.
    InFolder,
}

/// What the app has to do now.
#[derive(Clone, Debug, PartialEq)]
pub enum Next {
    Open(SessionId),
    /// What a plugin starts, or a shell, in the folder.
    Create(Option<Launcher>, String),
    /// Nothing starts before there is one.
    ChooseFolder,
}

impl Next {
    /// Does it, but for what only the app can: then it is true, and a folder is to be chosen.
    #[must_use]
    pub fn go_on(self, app: &App) -> bool {
        match self {
            Self::Open(session) => app.open(session),
            Self::Create(launcher, folder) => {
                let command = launcher.as_ref().map(|one| one.command.as_str());
                let title = launcher.as_ref().map(|one| one.title.as_str());
                app.create(command, title, Some(&folder));
            }
            Self::ChooseFolder => return true,
        }
        false
    }
}

/// What came with a new state.
#[derive(Clone, Debug)]
pub struct News {
    pub before: Rc<State>,
    pub next: Option<Next>,
    /// The window is on another computer now.
    pub is_elsewhere: bool,
    /// The user is asked about a plugin.
    pub is_offered: bool,
    /// There may be others on screen.
    pub has_other_views: bool,
}

pub struct Desk {
    pub state: Rc<State>,
    pub settings: Settings,
    /// Where all that is started here starts. None until one is chosen, or a session is shown.
    pub folder: Option<String>,
    /// The views opened in the place of the terminal, and the one that is there now.
    pub opened: Vec<String>,
    pub center: Option<String>,
    /// Whether the window is the one in use.
    pub is_active: bool,
    /// Whether the terminal has the whole screen, without the bars and areas around it.
    pub is_bare: bool,
    /// The notices the user has put away here.
    hidden: HashSet<String>,
    /// What waits for a folder, or for the computer to answer.
    wanted: Option<Wanted>,
    /// The session that was on screen, and where among the tabs.
    last: Option<(SessionId, usize)>,
    /// What the core was told of the window.
    was_in_front: Option<bool>,
}

impl Desk {
    pub fn new(settings: Settings) -> Self {
        Self {
            state: Rc::default(),
            settings,
            folder: None,
            opened: Vec::new(),
            center: None,
            is_active: false,
            is_bare: false,
            hidden: HashSet::new(),
            wanted: None,
            last: None,
            was_in_front: None,
        }
    }

    // What there is

    pub fn is_connected(&self) -> bool {
        self.state.status == Status::Connected
    }

    pub fn is_on_this_computer(&self) -> bool {
        self.computer_id() == App::HERE
    }

    /// Plugins and pairing are the business of the computer the window is on.
    pub fn is_here(&self) -> bool {
        self.is_on_this_computer() && self.is_connected()
    }

    /// Empty while there is none.
    pub fn computer_id(&self) -> &str {
        self.state.current.as_deref().unwrap_or_default()
    }

    pub fn computer(&self) -> Option<&Computer> {
        let mut computers = self.state.computers.iter();
        computers.find(|one| one.id == self.computer_id())
    }

    pub fn session(&self, id: SessionId) -> Option<&SessionInfo> {
        self.state.sessions.iter().find(|one| one.id == id)
    }

    /// The session on screen, or the one that will be.
    pub fn shown(&self) -> Option<SessionId> {
        self.state.opening.or(self.state.open)
    }

    pub fn is_terminal_seen(&self) -> bool {
        self.center.is_none() && self.shown().is_some()
    }

    /// The one whose end has to be asked about: an agent may be at work. A shell is closed as any tab is.
    pub fn careful(&self, id: SessionId) -> Option<&SessionInfo> {
        let is_careful = |one: &&SessionInfo| one.look().is_some_and(|look| look.is_careful);
        self.session(id).filter(is_careful)
    }

    /// Of the window itself.
    pub fn title(&self) -> String {
        match self.state.open.and_then(|open| self.session(open)) {
            Some(session) => format!("{} – {}", session.title, words::APP),
            None => words::APP.into(),
        }
    }

    pub fn recent(&self) -> &[String] {
        self.settings.recent_on(self.computer_id())
    }

    /// Where choosing a folder begins.
    pub fn first_folder(&self) -> Option<&str> {
        self.folder.as_ref().or(self.recent().first()).map(String::as_str)
    }

    pub fn view(&self, id: &str) -> Option<&View> {
        self.state.views.iter().find(|view| view.id == id)
    }

    pub fn views_in(&self, area: Area) -> Vec<&View> {
        self.settings.views(area, &self.state)
    }

    pub fn shown_in(&self, area: Area) -> Option<&View> {
        self.settings.view(area, &self.state)
    }

    pub fn opened_views(&self) -> impl Iterator<Item = &View> {
        self.opened.iter().filter_map(|id| self.view(id))
    }

    /// The views without a place of their own in the window's bars, and whether each is shown.
    pub fn loose_views(&self) -> Vec<(&View, bool)> {
        let is_shown = |view: &View| match self.settings.area(view) {
            Area::Left | Area::Right => None,
            Area::Center if self.is_opened_by_another(view) => None,
            Area::Center => Some(self.center.as_ref() == Some(&view.id)),
            area => Some(self.settings.shown.get(&area) == Some(&view.id)),
        };
        let views = self.state.views.iter();
        views.filter_map(|view| Some((view, is_shown(view)?))).collect()
    }

    /// The plugin's other views open it, with something in it.
    fn is_opened_by_another(&self, view: &View) -> bool {
        let plugin = |view: &View| view.id.split('/').next().map(str::to_owned);
        let mut others = self.state.views.iter().filter(|other| other.area != Area::Center);
        view.area == Area::Center && others.any(|other| plugin(other) == plugin(view))
    }

    /// What is for the user in the session.
    pub fn notice_of(&self, session: SessionId) -> Option<&Notice> {
        let mut notices = self.state.notices.iter();
        notices.find(|notice| notice.session == Some(session))
    }

    /// What waits for the user in sessions that are not on screen.
    pub fn cards(&self) -> impl Iterator<Item = &Notice> {
        let seen = self.state.open.filter(|_| self.is_in_front());
        let is_card = move |notice: &&Notice| {
            let is_elsewhere = notice.session.is_none() || notice.session != seen;
            let is_told_by_its_tab = !notice.is_question && notice.session.is_some();
            is_elsewhere && !is_told_by_its_tab && !self.hidden.contains(&notice.id)
        };
        self.state.notices.iter().filter(is_card)
    }

    /// The session on screen is seen only when no view is in its place.
    fn is_in_front(&self) -> bool {
        self.is_active && self.center.is_none()
    }

    // What the core says, and is told

    pub fn follow(&mut self, state: State) -> News {
        let now = Rc::new(state);
        let before = std::mem::replace(&mut self.state, now.clone());
        let is_elsewhere = now.current != before.current;
        if is_elsewhere {
            (self.folder, self.wanted, self.last) = (None, None, None);
        }
        let next = self.start_wanted().or_else(|| self.after_the_end());
        self.remember_tab();
        if self.is_connected() {
            let settings = &self.settings;
            let there = settings.views(Area::Center, &now);
            self.opened.retain(|id| there.iter().any(|view| view.id == *id));
        }
        if self.center.as_ref().is_some_and(|id| !self.opened.contains(id)) {
            self.center = None;
        }
        let revealed = now.revealed.as_ref().filter(|_| now.revealed != before.revealed);
        if let Some((_, view)) = revealed {
            self.show_view(view);
        }
        News {
            next,
            is_elsewhere,
            is_offered: now.offered.is_some() && now.offered != before.offered,
            has_other_views: is_elsewhere || revealed.is_some() || now.views != before.views,
            before,
        }
    }

    /// The one that takes the place of a session that ended on screen.
    fn after_the_end(&mut self) -> Option<Next> {
        let (session, place) = self.last.filter(|_| self.shown().is_none())?;
        if self.session(session).is_some() {
            return None;
        }
        self.last = None;
        let sessions = &self.state.sessions;
        let next = sessions.get(place).or(sessions.last())?;
        Some(Next::Open(next.id))
    }

    fn remember_tab(&mut self) {
        let mut sessions = self.state.sessions.iter();
        if let Some(open) = self.state.open
            && let Some(place) = sessions.position(|one| one.id == open)
        {
            self.last = Some((open, place));
        }
    }

    /// Says which views the window has room for, and whether the terminal is seen. To be called after
    /// whatever may have changed that.
    pub fn tell(&mut self, app: &App) {
        app.show_views(&self.seen());
        let is_in_front = self.is_in_front();
        if self.was_in_front.replace(is_in_front) != Some(is_in_front) {
            app.set_in_front(is_in_front);
        }
    }

    fn seen(&self) -> Vec<String> {
        let areas: &[Area] = if self.is_bare {
            &[]
        } else {
            &[Area::Top, Area::Right, Area::Bottom, Area::Left]
        };
        let shown = areas.iter().filter_map(|area| self.shown_in(*area));
        let shown = shown.map(|view| view.id.clone());
        shown.chain(self.center.clone()).collect()
    }

    // Sessions

    /// What a plugin starts, or a shell.
    pub fn start(&mut self, launcher: Option<Launcher>) -> Option<Next> {
        self.center = None;
        self.start_as(Wanted::New(launcher))
    }

    /// Now when there is a folder and the computer answers, and once there is otherwise.
    fn start_as(&mut self, wanted: Wanted) -> Option<Next> {
        self.wanted = Some(wanted);
        if self.folder.is_none() {
            return Some(Next::ChooseFolder);
        }
        self.start_wanted()
    }

    fn start_wanted(&mut self) -> Option<Next> {
        let folder = self.folder.clone().filter(|_| self.is_connected())?;
        match self.wanted.take()? {
            Wanted::New(launcher) => Some(Next::Create(launcher, folder)),
            Wanted::InFolder => {
                let mut sessions = self.state.sessions.iter().rev();
                let there = sessions.find(|one| folders::is_same(&one.cwd, &folder));
                match there.map(|one| one.id) {
                    Some(session) => self.open(session),
                    None => Some(Next::Create(None, folder)),
                }
            }
        }
    }

    pub fn open(&mut self, session: SessionId) -> Option<Next> {
        self.center = None;
        if self.folder.is_none() {
            self.folder = self.session(session).map(|one| one.cwd.clone());
        }
        (self.shown() != Some(session)).then_some(Next::Open(session))
    }

    /// The session so many tabs after the one on screen, around the end.
    pub fn tab_after(&self, step: isize) -> Option<SessionId> {
        let sessions = &self.state.sessions;
        let now = sessions.iter().position(|one| Some(one.id) == self.shown());
        let next = (now.unwrap_or(0) as isize + step).checked_rem_euclid(sessions.len() as isize)?;
        self.tab_at(next as usize)
    }

    pub fn tab_at(&self, place: usize) -> Option<SessionId> {
        self.state.sessions.get(place).map(|one| one.id)
    }

    // Folders

    /// The error says why not, in words.
    pub fn open_folder(&mut self, chosen: &str) -> Result<Option<Next>, String> {
        let chosen = folders::written(chosen);
        if self.is_on_this_computer() && !Path::new(&chosen).is_dir() {
            self.forget_folder(&chosen);
            self.choose_none();
            return Err(words::no_folder(&chosen));
        }
        let computer = self.computer_id().to_owned();
        self.settings.opened_folder(&computer, &chosen);
        self.folder = Some(chosen);
        self.center = None;
        let wanted = self.wanted.take().unwrap_or(Wanted::InFolder);
        Ok(self.start_as(wanted))
    }

    /// The user is not to open one after all: nothing waits for it.
    pub fn choose_none(&mut self) {
        self.wanted = None;
    }

    pub fn forget_folder(&mut self, folder: &str) {
        let computer = self.computer_id().to_owned();
        self.settings.forget_folder(&computer, folder);
    }

    // Views

    /// Where it is, and nothing else in an area that has room for one.
    pub fn show_view(&mut self, id: &str) {
        let Some(area) = self.view(id).map(|view| self.settings.area(view)) else {
            return;
        };
        if area == Area::Center {
            if !self.opened.iter().any(|opened| opened == id) {
                self.opened.push(id.into());
            }
            self.center = Some(id.into());
            return;
        }
        self.settings.shown.insert(area, id.into());
        match area {
            Area::Left => self.settings.is_list_open = true,
            Area::Right => self.settings.is_panel_open = true,
            _ => {}
        }
    }

    pub fn hide_view(&mut self, id: &str) {
        let is_in = |area| self.shown_in(area).is_some_and(|view| view.id == id);
        // They remember what they showed, for when they are opened again.
        let (is_in_list, is_in_panel) = (is_in(Area::Left), is_in(Area::Right));
        self.settings.is_list_open &= !is_in_list;
        self.settings.is_panel_open &= !is_in_panel;
        self.settings
            .shown
            .retain(|area, shown| matches!(area, Area::Left | Area::Right) || shown != id);
        self.opened.retain(|opened| opened != id);
        if self.center.as_deref() == Some(id) {
            self.center = None;
        }
    }

    pub fn move_view(&mut self, id: &str, area: Area) {
        // The panel stays for the others that are in it.
        let is_panel_open = self.settings.is_panel_open;
        self.hide_view(id);
        self.settings.is_panel_open = is_panel_open;
        self.settings.places.insert(id.into(), area);
        self.show_view(id);
    }

    /// The list of sessions, or nothing in its place when it is there.
    pub fn show_sessions(&mut self) {
        let has_view = self.shown_in(Area::Left).is_some();
        self.settings.shown.remove(&Area::Left);
        self.settings.is_list_open = has_view || !self.settings.is_list_open;
    }

    pub fn hide_notice(&mut self, id: &str) {
        let notices = &self.state.notices;
        self.hidden
            .retain(|hidden| notices.iter().any(|notice| notice.id == *hidden));
        self.hidden.insert(id.into());
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    /// Of this shape as a host says it.
    fn session(number: SessionId, cwd: &str, is_careful: bool) -> SessionInfo {
        serde_json::from_value(json!({
            "id": number, "title": format!("Session {number}"), "cwd": cwd,
            "size": { "cols": 80, "rows": 24 }, "createdAt": 0.0,
            "look": { "isCareful": is_careful },
        }))
        .unwrap()
    }

    fn view(id: &str, area: Area) -> View {
        View {
            id: id.into(),
            title: id.into(),
            icon: String::new(),
            area,
        }
    }

    /// Of a computer that is not this one, so that its folders need not be here.
    fn connected(sessions: Vec<SessionInfo>) -> State {
        State {
            current: Some("there".into()),
            status: Status::Connected,
            open: sessions.first().map(|one| one.id),
            sessions,
            views: vec![
                view("files/tree", Area::Left),
                view("files/file", Area::Center),
                view("git/changes", Area::Right),
                view("git/log", Area::Right),
                view("web/page", Area::Center),
            ],
            ..State::default()
        }
    }

    fn desk(state: State) -> Desk {
        let mut desk = Desk::new(Settings::default());
        assert_eq!(desk.follow(state).next, None);
        desk
    }

    #[test]
    fn what_is_started_waits_for_a_folder_and_for_the_computer() {
        let mut desk = desk(State {
            current: Some("there".into()),
            ..State::default()
        });
        assert_eq!(desk.start(None), Some(Next::ChooseFolder));
        assert_eq!(desk.open_folder("/work/"), Ok(None));
        let create = Some(Next::Create(None, "/work".into()));
        assert_eq!(desk.follow(connected(Vec::new())).next, create);
        // Once only.
        assert_eq!(desk.follow(connected(Vec::new())).next, None);
        assert_eq!(desk.start(None), create);
        assert_eq!(desk.recent(), ["/work"]);
    }

    #[test]
    fn nothing_starts_when_no_folder_is_chosen() {
        let mut desk = desk(connected(Vec::new()));
        assert_eq!(desk.start(None), Some(Next::ChooseFolder));
        desk.choose_none();
        assert_eq!(desk.follow(connected(Vec::new())).next, None);
    }

    #[test]
    fn a_folder_opens_the_session_that_is_in_it() {
        let sessions = vec![session(1, "/a", false), session(2, "/b", false)];
        let mut desk = desk(connected(sessions));
        assert_eq!(desk.open_folder("/b"), Ok(Some(Next::Open(2))));
        // It is on screen.
        assert_eq!(desk.open_folder("/a"), Ok(None));
        let create = Next::Create(None, "/c".into());
        assert_eq!(desk.open_folder("/c"), Ok(Some(create)));
    }

    #[test]
    fn a_folder_that_is_gone_is_said_and_forgotten() {
        let mut desk = desk(State {
            current: Some(App::HERE.into()),
            ..State::default()
        });
        let gone = "/no/such/folder";
        desk.settings.opened_folder(App::HERE, gone);
        assert_eq!(desk.open_folder(gone), Err(words::no_folder(gone)));
        assert!(desk.recent().is_empty() && desk.folder.is_none());
    }

    #[test]
    fn the_next_tab_takes_the_place_of_one_that_ended() {
        let all = || [1, 2, 3].map(|number| session(number, "/a", false)).to_vec();
        let mut desk = desk(State {
            open: Some(2),
            ..connected(all())
        });
        let mut left = all();
        left.remove(1);
        let ended = State {
            open: None,
            ..connected(left)
        };
        assert_eq!(desk.follow(ended).next, Some(Next::Open(3)));
        // The last one has none after it.
        desk.follow(State {
            open: Some(3),
            ..connected(all())
        });
        let ended = State {
            open: None,
            ..connected(all()[..2].to_vec())
        };
        assert_eq!(desk.follow(ended).next, Some(Next::Open(2)));
    }

    #[test]
    fn tabs_go_around() {
        let sessions = [1, 2, 3].map(|number| session(number, "/a", false));
        let mut desk = desk(connected(sessions.to_vec()));
        assert_eq!(desk.tab_after(1), Some(2));
        assert_eq!(desk.tab_after(-1), Some(3));
        assert_eq!(desk.tab_at(3), None);
        desk.follow(connected(Vec::new()));
        assert_eq!(desk.tab_after(1), None);
    }

    #[test]
    fn only_what_may_be_at_work_is_asked_about() {
        let desk = desk(connected(vec![session(1, "/a", false), session(2, "/a", true)]));
        assert!(desk.careful(1).is_none() && desk.careful(2).is_some());
        assert_eq!(desk.title(), "Session 1 – AgentTerm");
    }

    #[test]
    fn a_session_takes_the_place_of_a_view() {
        let mut desk = desk(connected(vec![session(1, "/a", false)]));
        desk.show_view("web/page");
        assert_eq!(desk.center.as_deref(), Some("web/page"));
        assert!(!desk.is_terminal_seen());
        assert_eq!(desk.open(1), None);
        assert!(desk.is_terminal_seen());
        assert_eq!(desk.opened, ["web/page"], "its tab stays");
        // Its plugin is gone.
        desk.show_view("web/page");
        desk.follow(State {
            views: Vec::new(),
            ..connected(vec![session(1, "/a", false)])
        });
        assert!(desk.opened.is_empty() && desk.center.is_none());
    }

    #[test]
    fn a_view_a_plugin_wants_seen_is_shown_once() {
        let mut desk = desk(connected(Vec::new()));
        let revealed = || State {
            revealed: Some((1, "git/log".into())),
            ..connected(Vec::new())
        };
        assert!(desk.follow(revealed()).has_other_views);
        assert_eq!(desk.seen(), ["git/log"]);
        desk.hide_view("git/log");
        assert!(!desk.follow(revealed()).has_other_views);
        assert!(desk.seen().is_empty());
    }

    #[test]
    fn a_moved_view_leaves_the_panel_open_for_the_others() {
        let mut desk = desk(connected(Vec::new()));
        desk.show_view("git/changes");
        desk.move_view("git/changes", Area::Bottom);
        assert_eq!(desk.seen(), ["git/log", "git/changes"]);
        assert_eq!(
            desk.loose_views().len(),
            2,
            "that, and the page nothing else opens"
        );
        desk.is_bare = true;
        assert!(desk.seen().is_empty());
    }

    #[test]
    fn sessions_and_views_share_the_list() {
        let mut desk = desk(connected(Vec::new()));
        desk.show_view("files/tree");
        assert_eq!(desk.seen(), ["files/tree"]);
        desk.show_sessions();
        assert!(desk.settings.is_list_open && desk.seen().is_empty());
        desk.show_sessions();
        assert!(!desk.settings.is_list_open);
    }

    #[test]
    fn a_card_is_for_what_the_user_does_not_see() {
        let notice = |id: &str, session, is_question| Notice {
            id: id.into(),
            session,
            is_question,
            ..Notice::default()
        };
        let mut desk = desk(State {
            notices: vec![
                notice("on screen", Some(1), true),
                notice("elsewhere", Some(2), true),
                notice("done", Some(2), false),
                notice("of none", None, false),
            ],
            ..connected(vec![session(1, "/a", false), session(2, "/a", false)])
        });
        let cards = |desk: &Desk| desk.cards().map(|card| card.id.clone()).collect::<Vec<_>>();
        desk.is_active = true;
        assert_eq!(cards(&desk), ["elsewhere", "of none"]);
        desk.hide_notice("elsewhere");
        assert_eq!(cards(&desk), ["of none"]);
        desk.is_active = false;
        assert_eq!(cards(&desk), ["on screen", "of none"]);
    }

    #[test]
    fn another_computer_has_other_folders() {
        let mut desk = desk(connected(Vec::new()));
        _ = desk.open_folder("/work");
        let news = desk.follow(State {
            current: Some("elsewhere".into()),
            ..connected(Vec::new())
        });
        assert!(news.is_elsewhere && desk.folder.is_none() && desk.recent().is_empty());
    }
}
