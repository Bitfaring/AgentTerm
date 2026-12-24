//! What the window works on: the state of the core, and beside it the folder, the views and the tab
//! the user has before them. It decides what follows from a change; the app does what it is told.

use std::{
    collections::{HashMap, HashSet},
    path::Path,
    rc::Rc,
};

use agentterm_model::{App, Computer, Side, State, Status};
use agentterm_protocol::{
    SessionId, SessionInfo,
    ui::{Area, Launcher, Notice, View},
};

use crate::{
    folders,
    halves::{Half, Split},
    settings::Settings,
    words,
};

/// Started as soon as it can be.
#[derive(Clone, Debug, PartialEq)]
enum Wanted {
    New(Program),
    /// The session that is in the folder already, or a shell.
    InFolder,
}

/// What can be started.
#[derive(Clone, Debug, PartialEq)]
pub enum Program {
    /// The shell the computer's owner has chosen.
    Terminal,
    /// Another one, by its name.
    Shell(String),
    /// What a plugin starts.
    Launcher(Launcher),
}

/// Where a window begins.
#[derive(Clone, Debug, PartialEq)]
pub struct Beginning {
    pub computer: String,
    pub folder: String,
}

/// What the app has to do now.
#[derive(Clone, Debug, PartialEq)]
pub enum Next {
    Open(Side, SessionId),
    /// In the folder.
    Create(Side, Program, String),
    /// Nothing starts before there is one.
    ChooseFolder,
    /// This window has a folder already.
    OpenWindow(Beginning),
}

impl Next {
    /// Does it, or gives back what only the app can do.
    #[must_use]
    pub fn go_on(self, app: &App) -> Option<Self> {
        match self {
            Self::Open(side, session) => app.on(side).open(session),
            Self::Create(side, program, folder) => {
                let (app, folder) = (app.on(side), Some(folder.as_str()));
                match program {
                    Program::Terminal => app.create(None, None, folder),
                    Program::Shell(name) => app.create_shell(&name, folder),
                    Program::Launcher(one) => app.create(Some(&one.command), Some(&one.title), folder),
                }
            }
            Self::ChooseFolder | Self::OpenWindow(_) => return Some(self),
        }
        None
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
    /// The sessions with a tab here: those opened in this window, and those of its folder. The others
    /// are another window's, or nobody's, and are in the list of sessions. Each is in one half.
    pub(crate) own: HashMap<SessionId, Side>,
    /// The half in use, which is all there is while the window is not split.
    pub(crate) side: Side,
    pub(crate) split: Option<Split>,
    pub(crate) halves: [Half; 2],
    /// Whether the window is the one in use.
    pub is_active: bool,
    /// Whether the terminal has the whole screen, without the bars and areas around it.
    pub is_bare: bool,
    /// The notices the user has put away here.
    hidden: HashSet<String>,
    /// What waits for a folder, or for the computer to answer.
    wanted: Option<Wanted>,
    /// Until the window is on that computer.
    beginning: Option<Beginning>,
}

impl Desk {
    pub fn new(settings: Settings) -> Self {
        Self {
            state: Rc::default(),
            settings,
            folder: None,
            own: HashMap::new(),
            side: Side::First,
            split: None,
            halves: Default::default(),
            is_active: false,
            is_bare: false,
            hidden: HashSet::new(),
            wanted: None,
            beginning: None,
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

    /// The sessions that have a tab in this window.
    pub fn tabs(&self) -> impl Iterator<Item = &SessionInfo> {
        let sessions = self.state.sessions.iter();
        sessions.filter(|one| self.own.contains_key(&one.id))
    }

    pub fn tabs_on(&self, side: Side) -> impl Iterator<Item = &SessionInfo> {
        self.tabs()
            .filter(move |one| self.own.get(&one.id) == Some(&side))
    }

    /// The session on screen in the half in use, or the one that will be.
    pub fn shown(&self) -> Option<SessionId> {
        self.state.on(self.side).shown()
    }

    /// The view in the place of the terminal there.
    pub fn center(&self) -> Option<&String> {
        self.halves[self.side as usize].center.as_ref()
    }

    pub fn is_terminal_seen(&self) -> bool {
        self.is_terminal_seen_on(self.side)
    }

    pub fn is_terminal_seen_on(&self, side: Side) -> bool {
        self.halves[side as usize].center.is_none() && self.state.on(side).shown().is_some()
    }

    /// The one whose end has to be asked about: an agent may be at work. A shell is closed as any tab is.
    pub fn careful(&self, id: SessionId) -> Option<&SessionInfo> {
        let is_careful = |one: &&SessionInfo| one.look().is_some_and(|look| look.is_careful);
        self.session(id).filter(is_careful)
    }

    /// Of the window itself.
    pub fn title(&self) -> String {
        match self.state.on(self.side).open.and_then(|open| self.session(open)) {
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

    pub fn opened_views_on(&self, side: Side) -> impl Iterator<Item = &View> {
        let opened = self.halves[side as usize].opened.iter();
        opened.filter_map(|id| self.view(id))
    }

    /// The views without a place of their own in the window's bars, and whether each is shown.
    pub fn loose_views(&self) -> Vec<(&View, bool)> {
        let is_shown = |view: &View| match self.settings.area(view) {
            Area::Left | Area::Right => None,
            Area::Center if self.is_opened_by_another(view) => None,
            Area::Center => Some(
                self.halves
                    .iter()
                    .any(|half| half.center.as_ref() == Some(&view.id)),
            ),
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
        let sides = self.sides().iter().filter(|side| self.is_in_front(**side));
        let seen: Vec<SessionId> = sides.filter_map(|side| self.state.on(*side).open).collect();
        let is_card = move |notice: &&Notice| {
            let is_elsewhere = notice.session.is_none_or(|session| !seen.contains(&session));
            let is_told_by_its_tab = !notice.is_question && notice.session.is_some();
            is_elsewhere && !is_told_by_its_tab && !self.hidden.contains(&notice.id)
        };
        self.state.notices.iter().filter(is_card)
    }

    /// The session on screen is seen only when no view is in its place.
    fn is_in_front(&self, side: Side) -> bool {
        self.is_active && self.is_there(side) && self.halves[side as usize].center.is_none()
    }

    // What the core says, and is told

    pub fn follow(&mut self, state: State) -> News {
        let now = Rc::new(state);
        let before = std::mem::replace(&mut self.state, now.clone());
        let is_elsewhere = now.current != before.current;
        if is_elsewhere {
            (self.folder, self.wanted, self.split) = (None, None, None);
            (self.side, self.halves) = (Side::First, Default::default());
            self.own.clear();
            let is_there = |begin: &mut Beginning| now.current.as_ref() == Some(&begin.computer);
            if let Some(begin) = self.beginning.take_if(is_there) {
                self.go_to(begin.folder);
                self.wanted = Some(Wanted::InFolder);
            }
        }
        for side in Side::BOTH {
            let there = if self.is_there(side) { side } else { self.side };
            let on_screen = now.on(side);
            let shown = on_screen.open.iter().chain(&on_screen.opening);
            self.own.extend(shown.map(|session| (*session, there)));
        }
        let is_new = |one: &&SessionInfo| !before.sessions.iter().any(|known| known.id == one.id);
        self.take_those_of_the_folder(now.sessions.iter().filter(is_new));
        let next = self.start_wanted().or_else(|| self.after_the_end());
        self.remember_tabs();
        if self.is_connected() {
            let there = self.settings.views(Area::Center, &now);
            for half in &mut self.halves {
                half.opened.retain(|id| there.iter().any(|view| view.id == *id));
            }
        }
        for half in &mut self.halves {
            half.center.take_if(|id| !half.opened.contains(id));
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

    fn take_those_of_the_folder<'a>(&mut self, sessions: impl Iterator<Item = &'a SessionInfo>) {
        let Some(folder) = &self.folder else { return };
        let there = sessions.filter(|one| folders::is_same(&one.cwd, folder));
        for one in there {
            self.own.entry(one.id).or_insert(self.side);
        }
    }

    /// The window goes on there, with the tabs it has.
    fn go_to(&mut self, folder: String) {
        self.folder = Some(folder);
        let now = self.state.clone();
        self.take_those_of_the_folder(now.sessions.iter());
        self.remember_tabs();
    }

    /// The one that takes the place of a session that ended on screen. A half that has none left goes.
    fn after_the_end(&mut self) -> Option<Next> {
        for side in Side::BOTH {
            let last = self.halves[side as usize].last;
            let Some((session, place)) = last.filter(|_| self.state.on(side).shown().is_none()) else {
                continue;
            };
            if self.session(session).is_some() {
                continue;
            }
            self.halves[side as usize].last = None;
            let tabs: Vec<SessionId> = self.tabs_on(side).map(|one| one.id).collect();
            let next = tabs.get(place).or(tabs.last()).copied();
            if let Some(next) = next {
                return Some(Next::Open(side, next));
            }
            self.leave_if_empty(side);
        }
        None
    }

    fn remember_tabs(&mut self) {
        for side in Side::BOTH {
            let Some(open) = self.state.on(side).open else {
                continue;
            };
            let place = self.tabs_on(side).position(|one| one.id == open);
            if let Some(place) = place {
                self.halves[side as usize].last = Some((open, place));
            }
        }
    }

    /// Says which views the window has room for, and whether the terminal is seen. To be called after
    /// whatever may have changed that.
    pub fn tell(&mut self, app: &App) {
        app.show_views(&self.seen());
        app.turn_to(self.side);
        for side in Side::BOTH {
            let is_in_front = self.is_in_front(side);
            let was = self.halves[side as usize].was_in_front.replace(is_in_front);
            if was != Some(is_in_front) {
                app.on(side).set_in_front(is_in_front);
            }
            if !self.is_there(side) && self.state.on(side).shown().is_some() {
                app.on(side).close();
            }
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
        let centers = self.halves.iter().filter_map(|half| half.center.clone());
        shown.chain(centers).collect()
    }

    // Sessions

    /// All there is to start: what plugins do, and the computer's shells with the chosen one first.
    /// Only their owner is told of these.
    pub fn programs(&self) -> Vec<Program> {
        let launchers = self.state.launchers.iter().cloned().map(Program::Launcher);
        let others = self.other_shells().cloned().map(Program::Shell);
        launchers.chain([Program::Terminal]).chain(others).collect()
    }

    /// Those a terminal does not start with.
    pub fn other_shells(&self) -> impl Iterator<Item = &String> {
        let settings = self.state.settings.iter();
        settings.flat_map(|settings| settings.shells.iter().filter(|name| **name != settings.shell))
    }

    /// The name of what a terminal starts with, when there are others too.
    pub fn terminal_name(&self) -> &str {
        let settings = self.state.settings.as_ref();
        let chosen = settings.filter(|settings| settings.shells.len() > 1);
        chosen.map_or(words::TERMINAL, |settings| &settings.shell)
    }

    pub fn start(&mut self, program: Program) -> Option<Next> {
        self.half().center = None;
        self.start_as(Wanted::New(program))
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
            Wanted::New(program) => Some(Next::Create(self.side, program, folder)),
            Wanted::InFolder => {
                let mut sessions = self.state.sessions.iter().rev();
                let there = sessions.find(|one| folders::is_same(&one.cwd, &folder));
                match there.map(|one| one.id) {
                    Some(session) => self.open(session),
                    None => Some(Next::Create(self.side, Program::Terminal, folder)),
                }
            }
        }
    }

    /// In the half that has its tab.
    pub fn open(&mut self, session: SessionId) -> Option<Next> {
        if let Some(side) = self.own.get(&session) {
            self.turn_to(*side);
        }
        self.half().center = None;
        if self.folder.is_none()
            && let Some(folder) = self.session(session).map(|one| one.cwd.clone())
        {
            self.go_to(folder);
        }
        (self.shown() != Some(session)).then_some(Next::Open(self.side, session))
    }

    /// The session so many tabs after the one on screen, around the end.
    pub fn tab_after(&self, step: isize) -> Option<SessionId> {
        let now = self
            .tabs_on(self.side)
            .position(|one| Some(one.id) == self.shown());
        let count = self.tabs_on(self.side).count() as isize;
        let next = (now.unwrap_or(0) as isize + step).checked_rem_euclid(count)?;
        self.tab_at(next as usize)
    }

    pub fn tab_at(&self, place: usize) -> Option<SessionId> {
        self.tabs_on(self.side).nth(place).map(|one| one.id)
    }

    // Folders

    /// For a window that is made for a folder, before anything is connected to.
    pub fn begin_in(&mut self, beginning: Beginning) {
        self.beginning = Some(Beginning {
            folder: folders::written(&beginning.folder),
            ..beginning
        });
    }

    /// Here when nothing is open in the window, or else in a window of its own. The error says why not,
    /// in words.
    pub fn open_folder(&mut self, chosen: &str) -> Result<Option<Next>, String> {
        let chosen = folders::written(chosen);
        if self.is_on_this_computer() && !Path::new(&chosen).is_dir() {
            self.forget_folder(&chosen);
            self.choose_none();
            return Err(words::no_folder(&chosen));
        }
        let computer = self.computer_id().to_owned();
        self.settings.opened_folder(&computer, &chosen);
        let is_another = |now: &String| !folders::is_same(now, &chosen);
        let is_in_use = Side::BOTH.into_iter().any(|side| !self.is_empty(side));
        if is_in_use && self.folder.as_ref().is_some_and(is_another) {
            self.choose_none();
            return Ok(Some(Next::OpenWindow(Beginning {
                computer,
                folder: chosen,
            })));
        }
        self.go_to(chosen);
        self.half().center = None;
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
            let has_it = |side: &Side| {
                self.halves[*side as usize]
                    .opened
                    .iter()
                    .any(|opened| opened == id)
            };
            match Side::BOTH.into_iter().find(has_it) {
                Some(side) => self.turn_to(side),
                None => self.half().opened.push(id.into()),
            }
            self.half().center = Some(id.into());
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
        for side in Side::BOTH {
            let half = &mut self.halves[side as usize];
            let count = half.opened.len();
            half.opened.retain(|opened| opened != id);
            half.center.take_if(|center| center == id);
            if half.opened.len() < count {
                self.leave_if_empty(side);
            }
        }
    }

    pub fn move_view(&mut self, id: &str, area: Area) {
        // The panel stays for the others that are in it.
        let is_panel_open = self.settings.is_panel_open;
        self.hide_view(id);
        self.settings.places.insert(id.into(), area);
        self.settings.is_panel_open = is_panel_open && !self.views_in(Area::Right).is_empty();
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
    use agentterm_model::OnScreen;
    use agentterm_protocol::HostSettings;
    use serde_json::json;

    use super::*;
    use crate::{Axis, rect::Rect};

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

    fn on(open: Option<SessionId>) -> OnScreen {
        OnScreen {
            open,
            ..OnScreen::default()
        }
    }

    /// Of a computer that is not this one, so that its folders need not be here.
    fn connected(sessions: Vec<SessionInfo>) -> State {
        State {
            current: Some("there".into()),
            status: Status::Connected,
            on_screen: on(sessions.first().map(|one| one.id)),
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
        assert_eq!(desk.start(Program::Terminal), Some(Next::ChooseFolder));
        assert_eq!(desk.open_folder("/work/"), Ok(None));
        let create = Some(Next::Create(Side::First, Program::Terminal, "/work".into()));
        assert_eq!(desk.follow(connected(Vec::new())).next, create);
        // Once only.
        assert_eq!(desk.follow(connected(Vec::new())).next, None);
        assert_eq!(desk.start(Program::Terminal), create);
        assert_eq!(desk.recent(), ["/work"]);
    }

    #[test]
    fn a_terminal_can_be_of_another_shell() {
        let shells = ["Git Bash", "PowerShell"].map(str::to_owned).to_vec();
        let settings = HostSettings {
            shell: "PowerShell".into(),
            shells,
            ..HostSettings::default()
        };
        let mut desk = desk(State {
            settings: Some(settings),
            ..connected(Vec::new())
        });
        let other = Program::Shell("Git Bash".into());
        assert_eq!(desk.programs(), [Program::Terminal, other.clone()]);
        assert_eq!(desk.terminal_name(), "PowerShell");
        desk.open_folder("/a").unwrap();
        let create = Next::Create(Side::First, other.clone(), "/a".into());
        assert_eq!(desk.start(other), Some(create));
    }

    #[test]
    fn nothing_starts_when_no_folder_is_chosen() {
        let mut desk = desk(connected(Vec::new()));
        assert_eq!(desk.start(Program::Terminal), Some(Next::ChooseFolder));
        desk.choose_none();
        assert_eq!(desk.follow(connected(Vec::new())).next, None);
    }

    #[test]
    fn a_folder_opens_the_session_that_is_in_it() {
        let sessions = || vec![session(1, "/a", false), session(2, "/b", false)];
        let begin_in = |folder: &str| desk(connected(sessions())).open_folder(folder);
        assert_eq!(begin_in("/b"), Ok(Some(Next::Open(Side::First, 2))));
        // It is on screen.
        assert_eq!(begin_in("/a"), Ok(None));
        let create = Next::Create(Side::First, Program::Terminal, "/c".into());
        assert_eq!(begin_in("/c"), Ok(Some(create.clone())));
        // With nothing open the window goes on in another folder itself.
        let mut empty = desk(connected(Vec::new()));
        empty.open_folder("/a").unwrap();
        assert_eq!(empty.open_folder("/c"), Ok(Some(create)));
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
    fn each_half_has_its_own_tabs() {
        let both = |first, second| State {
            on_screen: on(second),
            side: Side::Second,
            beside: on(first),
            ..connected([1, 2, 3].map(|number| session(number, "/a", false)).to_vec())
        };
        let tabs = |desk: &Desk, side| desk.tabs_on(side).map(|tab| tab.id).collect::<Vec<_>>();
        let mut desk = desk(connected(vec![session(1, "/a", false), session(2, "/a", false)]));
        assert!(!desk.can_split());
        desk.open_folder("/a").unwrap();
        // With a terminal of its own at once.
        let create = Next::Create(Side::Second, Program::Terminal, "/a".into());
        assert_eq!(desk.split_by(Axis::SideBySide), Some(create));
        assert_eq!(desk.sides(), [Side::First, Side::Second]);
        assert_eq!(desk.follow(both(Some(1), Some(3))).next, None);
        assert_eq!(
            (tabs(&desk, Side::First), tabs(&desk, Side::Second)),
            (vec![1, 2], vec![3])
        );
        assert_eq!((desk.shown(), desk.tab_after(1)), (Some(3), Some(3)));
        // The other way, with all that is in them.
        assert_eq!(desk.split_by(Axis::Stacked), None);
        let places = desk.places(Rect::new(0.0, 0.0, 100.0, 101.0), 1.0);
        let (above, below) = (
            Rect::new(0.0, 0.0, 100.0, 50.0),
            Rect::new(0.0, 51.0, 100.0, 50.0),
        );
        assert_eq!(places, [(Side::First, above), (Side::Second, below)]);
        // A tab is opened where it is.
        assert_eq!(desk.open(2), Some(Next::Open(Side::First, 2)));
        assert_eq!(desk.side(), Side::First);
        desk.show_view("web/page");
        desk.turn_to(Side::Second);
        assert!(desk.is_terminal_seen() && !desk.is_terminal_seen_on(Side::First));
        // The last one that ends in a half leaves the window to the other.
        let mut left = both(Some(1), None);
        left.sessions.pop();
        assert_eq!(desk.follow(left).next, None);
        assert_eq!((desk.split(), desk.sides()), (None, &[Side::First][..]));
        assert_eq!(desk.center().map(String::as_str), Some("web/page"));
    }

    #[test]
    fn a_window_that_is_one_again_has_the_tabs_of_both() {
        let sessions = || vec![session(1, "/a", false), session(2, "/a", false)];
        let mut desk = desk(connected(vec![session(1, "/a", false)]));
        desk.open_folder("/a").unwrap();
        desk.split_by(Axis::Stacked);
        let now = State {
            on_screen: on(Some(2)),
            side: Side::Second,
            beside: on(Some(1)),
            ..connected(sessions())
        };
        desk.follow(now.clone());
        assert_eq!(desk.split_by(Axis::Stacked), None);
        assert_eq!((desk.shown(), desk.tabs_on(Side::Second).count()), (Some(2), 2));
        // The core may still show the other one's.
        assert_eq!(desk.follow(now).next, None);
        assert_eq!(desk.tabs_on(Side::Second).count(), 2);
        // Split again, the new one is after it.
        let create = Next::Create(Side::First, Program::Terminal, "/a".into());
        assert_eq!(desk.split_by(Axis::SideBySide), Some(create));
        assert_eq!(desk.sides(), [Side::Second, Side::First]);
    }

    #[test]
    fn the_next_tab_takes_the_place_of_one_that_ended() {
        let all = || [1, 2, 3].map(|number| session(number, "/a", false)).to_vec();
        let mut desk = desk(State {
            on_screen: on(Some(2)),
            ..connected(all())
        });
        desk.open_folder("/a").unwrap();
        let mut left = all();
        left.remove(1);
        let ended = State {
            on_screen: on(None),
            ..connected(left)
        };
        assert_eq!(desk.follow(ended).next, Some(Next::Open(Side::First, 3)));
        // The last one has none after it.
        desk.follow(State {
            on_screen: on(Some(3)),
            ..connected(all())
        });
        let ended = State {
            on_screen: on(None),
            ..connected(all()[..2].to_vec())
        };
        assert_eq!(desk.follow(ended).next, Some(Next::Open(Side::First, 2)));
    }

    #[test]
    fn a_window_has_the_tabs_of_its_folder_and_those_opened_in_it() {
        let tabs = |desk: &Desk| desk.tabs().map(|one| one.id).collect::<Vec<_>>();
        let all = || {
            vec![
                session(1, "/a", false),
                session(2, "/b", false),
                session(3, "/c", false),
            ]
        };
        let mut desk = desk(State {
            on_screen: on(None),
            ..connected(all())
        });
        assert!(tabs(&desk).is_empty(), "no folder is chosen yet");
        assert_eq!(desk.open_folder("/a"), Ok(Some(Next::Open(Side::First, 1))));
        assert_eq!(tabs(&desk), [1]);
        // From the list of sessions.
        assert_eq!(desk.open(2), Some(Next::Open(Side::First, 2)));
        let mut sessions = all();
        // The first went to another folder; two came, one of them in this window's.
        sessions[0].cwd = "/elsewhere".into();
        sessions.extend([session(4, "/a", false), session(5, "/c", false)]);
        let now = State {
            on_screen: on(Some(2)),
            ..connected(sessions.clone())
        };
        desk.follow(now);
        assert_eq!(tabs(&desk), [1, 2, 4]);
        // Another folder has a window of its own.
        let beginning = Beginning {
            computer: "there".into(),
            folder: "/c".into(),
        };
        assert_eq!(
            desk.open_folder("/c/"),
            Ok(Some(Next::OpenWindow(beginning.clone())))
        );
        assert_eq!((tabs(&desk), desk.folder.as_deref()), (vec![1, 2, 4], Some("/a")));
        let mut made = Desk::new(Settings::default());
        made.begin_in(beginning);
        let connecting = State {
            current: Some("there".into()),
            ..State::default()
        };
        assert_eq!(made.follow(connecting).next, None);
        let there = State {
            on_screen: on(None),
            ..connected(sessions.clone())
        };
        assert_eq!(made.follow(there).next, Some(Next::Open(Side::First, 5)));
        assert_eq!(tabs(&made), [3, 5]);
        // The last tab here has none after it, whatever runs elsewhere.
        let mut other = Desk::new(Settings::default());
        other.follow(State {
            on_screen: on(Some(1)),
            ..connected(sessions.clone())
        });
        sessions.remove(0);
        let ended = State {
            on_screen: on(None),
            ..connected(sessions)
        };
        let next = other.follow(ended).next;
        assert_eq!((next, tabs(&other)), (None, vec![]));
    }

    #[test]
    fn tabs_go_around() {
        let sessions = [1, 2, 3].map(|number| session(number, "/a", false));
        let mut desk = desk(connected(sessions.to_vec()));
        desk.open_folder("/a").unwrap();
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
        assert_eq!(desk.half().center.as_deref(), Some("web/page"));
        assert!(!desk.is_terminal_seen());
        assert_eq!(desk.open(1), None);
        assert!(desk.is_terminal_seen());
        assert_eq!(desk.half().opened, ["web/page"], "its tab stays");
        // Its plugin is gone.
        desk.show_view("web/page");
        desk.follow(State {
            views: Vec::new(),
            ..connected(vec![session(1, "/a", false)])
        });
        assert!(desk.half().opened.is_empty() && desk.half().center.is_none());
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
        assert!(desk.settings.is_panel_open);
        assert_eq!(
            desk.loose_views().len(),
            2,
            "that, and the page nothing else opens"
        );
        desk.move_view("git/log", Area::Bottom);
        assert!(!desk.settings.is_panel_open, "nothing is left in it");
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
