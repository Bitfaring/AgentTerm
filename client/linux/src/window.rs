//! What the window does with what the core says and the user asks for: the same as the Windows app,
//! in client/windows/src/window.rs. How it looks is in `layout.rs`.

use std::{
    cell::{Cell, OnceCell, Ref, RefCell},
    collections::{BTreeMap, HashSet},
    path::Path,
    rc::Rc,
    sync::atomic::{AtomicU8, Ordering},
};

use agentterm_client::local;
use agentterm_model::{App, Change, State, Status};
use agentterm_protocol::{
    DeviceKind, SessionId, SessionInfo,
    ui::{self, Area, Launcher, Notice, Part},
};
use gtk::{gdk, gio, glib, prelude::*};
use serde_json::{Map, Value};

use crate::{
    app, folders, host,
    keys::{self, Shortcut},
    layout::Layout,
    menu::{self, Item},
    settings::{self, Settings},
    terminal::Terminal,
    words,
};

/// Started as soon as it can be.
#[derive(Clone, Debug, PartialEq)]
pub enum Wanted {
    /// What a plugin starts, or a shell.
    New(Option<Launcher>),
    /// The session that is in the folder already, or a shell.
    InFolder,
}

/// A dialog over the window.
#[derive(Clone, Debug, PartialEq)]
pub enum Popup {
    Pair,
    /// With the link that was opened or copied.
    AddComputer(String),
    Folders,
    Options,
    Plugins,
    Offer,
}

/// Asked before something is done that cannot be undone.
#[derive(Clone)]
pub struct Question {
    pub title: String,
    pub text: String,
    pub yes: String,
    act: Rc<dyn Fn()>,
}

/// What the user has written in the fields of views, by view and then by field. It is theirs,
/// whatever else in the view changes; a new number from the plugin replaces it.
#[derive(Default)]
pub struct Written(BTreeMap<String, BTreeMap<String, (u32, String)>>);

impl Written {
    fn follow(&mut self, state: &State) {
        for (view, content) in &state.contents {
            for part in &content.0 {
                let Part::Input(input) = part else { continue };
                let fields = self.0.entry(view.clone()).or_default();
                if fields.get(&input.id).map(|(revision, _)| *revision) != Some(input.revision) {
                    fields.insert(input.id.clone(), (input.revision, input.value.clone()));
                }
            }
        }
    }

    fn write(&mut self, view: &str, field: &str, text: &str) {
        if let Some((_, written)) = self.0.get_mut(view).and_then(|fields| fields.get_mut(field)) {
            *written = text.into();
        }
    }

    fn all(&self, view: &str) -> Map<String, Value> {
        let fields = self.0.get(view).into_iter().flatten();
        fields
            .map(|(id, (_, text))| (id.clone(), text.as_str().into()))
            .collect()
    }
}

pub struct Data {
    pub state: Rc<State>,
    pub settings: Settings,
    pub popup: Option<Popup>,
    pub question: Option<Question>,
    /// Where all that is started here starts. None until one is chosen, or a session is shown.
    pub folder: Option<String>,
    /// The views opened in the place of the terminal, and the one that is there now.
    pub opened: Vec<String>,
    pub center: Option<String>,
    /// The notices the user has put away here.
    hidden: HashSet<String>,
    written: Written,
    /// Whether the window is the one in use.
    is_active: bool,
    /// Of the session on screen.
    pub grid_size: Option<(usize, usize)>,
    /// What waits for a folder, or for the computer to answer.
    wanted: Option<Wanted>,
    /// The session that was on screen, and where among the tabs.
    last: Option<(SessionId, usize)>,
}

impl Data {
    pub fn is_connected(&self) -> bool {
        self.state.status == Status::Connected
    }

    pub fn is_on_this_computer(&self) -> bool {
        self.state.current.as_deref() == Some(App::HERE)
    }

    /// Plugins and pairing are the business of the computer the window is on.
    pub fn is_here(&self) -> bool {
        self.is_on_this_computer() && self.is_connected()
    }

    fn computer(&self) -> &str {
        self.state.current.as_deref().unwrap_or_default()
    }

    pub fn computer_name(&self) -> String {
        let computers = &self.state.computers;
        let current = computers.iter().find(|one| one.id == self.computer());
        current.map(|one| one.name.clone()).unwrap_or_default()
    }

    pub fn session(&self, id: Option<SessionId>) -> Option<&SessionInfo> {
        self.state.sessions.iter().find(|one| Some(one.id) == id)
    }

    pub fn shown(&self) -> Option<SessionId> {
        self.state.opening.or(self.state.open)
    }

    /// What is in a field of a view.
    pub fn written(&self, view: &str, field: &str) -> Option<&str> {
        let fields = self.written.0.get(view)?;
        fields.get(field).map(|(_, text)| text.as_str())
    }

    pub fn is_terminal_seen(&self) -> bool {
        self.center.is_none() && self.shown().is_some()
    }

    pub fn recent(&self) -> &[String] {
        self.settings.recent_on(self.computer())
    }

    /// What waits for the user in sessions that are not on screen.
    pub fn cards(&self) -> Vec<Notice> {
        let is_seen = self.is_active && self.center.is_none();
        let seen = self.state.open.filter(|_| is_seen);
        let is_card = |notice: &&Notice| {
            let is_elsewhere = notice.session.is_none() || notice.session != seen;
            let is_told_by_its_tab = !notice.is_question && notice.session.is_some();
            is_elsewhere && !is_told_by_its_tab && !self.hidden.contains(&notice.id)
        };
        self.state.notices.iter().filter(is_card).cloned().collect()
    }
}

pub struct Inner {
    app: App,
    pub win: gtk::Window,
    pub terminal: Terminal,
    layout: OnceCell<Layout>,
    data: RefCell<Data>,
    /// It is to be drawn anew once what goes on now is done.
    is_stale: Cell<bool>,
}

#[derive(Clone)]
pub struct Window(Rc<Inner>);

thread_local! {
    /// The one there is, for what the core says on threads of its own.
    static WINDOW: RefCell<Option<Window>> = const { RefCell::new(None) };
}

const STATE: u8 = 1;
const SCREEN: u8 = 2;
/// What the core said since the window last listened.
static SAID: AtomicU8 = AtomicU8::new(0);

fn say_to_window(change: Change) {
    let what = match change {
        Change::State => STATE,
        Change::Screen => SCREEN,
    };
    if SAID.fetch_or(what, Ordering::AcqRel) != 0 {
        return;
    }
    glib::idle_add_full(glib::Priority::DEFAULT, || {
        let said = SAID.swap(0, Ordering::AcqRel);
        // Not held meanwhile: it may be asked for again.
        if let Some(window) = WINDOW.with(|window| window.borrow().clone()) {
            if said & STATE != 0 {
                window.changed();
            }
            window.terminal().changed();
        }
        glib::ControlFlow::Break
    });
}

impl Window {
    /// The core keeps what it has to in `folder`.
    pub fn open_in(folder: &Path) -> Self {
        let settings = Settings::load(folder.join("window.json"));
        let app = App::on_a_host(
            folder.join("app"),
            local::computer_name(),
            DeviceKind::Linux,
            Some(Box::new(host::reach)),
            say_to_window,
        );
        app.set_cursor(settings.cursor.style());
        let win = gtk::Window::builder()
            .title(words::APP)
            .icon_name(host::ID)
            .default_width(settings.size[0])
            .default_height(settings.size[1])
            .build();
        if settings.is_maximized {
            win.maximize();
        }
        let data = Data {
            state: Rc::default(),
            settings,
            popup: None,
            question: None,
            folder: None,
            opened: Vec::new(),
            center: None,
            hidden: HashSet::new(),
            written: Written::default(),
            is_active: false,
            grid_size: None,
            wanted: None,
            last: None,
        };
        let window = Self(Rc::new(Inner {
            app,
            win,
            terminal: Terminal::new(),
            layout: OnceCell::new(),
            data: RefCell::new(data),
            is_stale: Cell::new(false),
        }));
        window.terminal().set_owner(&window);
        _ = window.0.layout.set(Layout::new(&window));
        window.listen();
        WINDOW.with(|only| only.replace(Some(window.clone())));
        window.app().connect(App::HERE);
        window.changed();
        window
    }

    pub fn app(&self) -> &App {
        &self.0.app
    }

    pub fn win(&self) -> &gtk::Window {
        &self.0.win
    }

    pub fn terminal(&self) -> &Terminal {
        &self.0.terminal
    }

    /// Reads what the window knows. Nothing that changes it is called meanwhile.
    pub fn with<T>(&self, read: impl FnOnce(&Data) -> T) -> T {
        read(&self.0.data.borrow())
    }

    pub fn data(&self) -> Ref<'_, Data> {
        self.0.data.borrow()
    }

    fn change<T>(&self, change: impl FnOnce(&mut Data) -> T) -> T {
        let result = change(&mut self.0.data.borrow_mut());
        self.show();
        result
    }

    /// Draws what changed, once whatever is being handled is done: that may be a click on what is
    /// about to be drawn anew.
    fn show(&self) {
        if self.0.is_stale.replace(true) {
            return;
        }
        let window = self.clone();
        glib::idle_add_local_full(glib::Priority::HIGH_IDLE, move || {
            window.0.is_stale.set(false);
            if let Some(layout) = window.0.layout.get() {
                layout.show(&window);
            }
            glib::ControlFlow::Break
        });
    }

    fn listen(&self) {
        let keys = gtk::EventControllerKey::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        let window = self.clone();
        keys.connect_key_pressed(move |_, key, code, state| {
            let modifiers = keys::modifiers(state);
            if window.pressed(keys::latin(key, code), modifiers) {
                glib::Propagation::Stop
            } else {
                glib::Propagation::Proceed
            }
        });
        self.win().add_controller(keys);
        let window = self.clone();
        self.win()
            .connect_is_active_notify(move |win| window.set_active(win.is_active()));
        let window = self.clone();
        self.win().connect_close_request(move |_| {
            window.remember();
            glib::Propagation::Proceed
        });
    }

    // The core

    fn changed(&self) {
        let state = Rc::new(self.app().state());
        let before = self.change(|data| std::mem::replace(&mut data.state, state.clone()));
        if state.current != before.current {
            self.change(|data| {
                (data.folder, data.wanted, data.last) = (None, None, None);
                if matches!(data.popup, Some(Popup::AddComputer(_))) {
                    data.popup = None;
                }
            });
        }
        self.follow();
        self.follow_views(&before);
        if state.notices != before.notices {
            self.tell_notices(&before);
        }
        if state.open != before.open || state.opening != before.opening {
            self.terminal()
                .session_changed(state.open, state.opening.is_some());
            if state.open.is_some() && state.open != before.open {
                self.focus_terminal();
            }
        }
        let title = self.with(|data| data.session(state.open).map(|one| one.title.clone()));
        let title = title.map_or_else(|| words::APP.into(), |title| format!("{title} – {}", words::APP));
        self.win().set_title(Some(&title));
    }

    /// Opens what should be on screen after a change.
    fn follow(&self) {
        let is_ready =
            self.with(|data| data.is_connected() && data.folder.is_some() && data.wanted.is_some());
        if is_ready {
            self.start_wanted();
        } else {
            let next = self.change(|data| {
                let (session, place) = data.last.filter(|_| data.shown().is_none())?;
                if data.session(Some(session)).is_some() {
                    return None;
                }
                data.last = None;
                let sessions = &data.state.sessions;
                sessions.get(place).or(sessions.last()).map(|next| next.id)
            });
            if let Some(next) = next {
                self.app().open(next);
            }
        }
        self.change(|data| {
            let mut sessions = data.state.sessions.iter();
            if let Some(open) = data.state.open
                && let Some(place) = sessions.position(|one| one.id == open)
            {
                data.last = Some((open, place));
            }
        });
    }

    fn start_wanted(&self) {
        let (folder, wanted) = self.change(|data| (data.folder.clone(), data.wanted.take()));
        let (Some(folder), Some(wanted)) = (folder, wanted) else {
            return;
        };
        match wanted {
            Wanted::New(launcher) => {
                let command = launcher.as_ref().map(|one| one.command.as_str());
                let title = launcher.as_ref().map(|one| one.title.as_str());
                self.app().create(command, title, Some(&folder));
            }
            Wanted::InFolder => {
                let there = self.with(|data| {
                    let mut sessions = data.state.sessions.iter().rev();
                    sessions
                        .find(|one| folders::is_same(&one.cwd, &folder))
                        .map(|one| one.id)
                });
                match there {
                    Some(session) => self.open(session),
                    None => self.app().create(None, None, Some(&folder)),
                }
            }
        }
    }

    /// Now when there is a folder and the computer answers, and once there is otherwise.
    fn start_what(&self, wanted: Wanted) {
        let (has_folder, is_connected) = self.change(|data| {
            data.wanted = Some(wanted);
            (data.folder.is_some(), data.is_connected())
        });
        if !has_folder {
            self.choose_folder();
        } else if is_connected {
            self.start_wanted();
        }
    }

    /// What a plugin starts, or a shell.
    pub fn start(&self, launcher: Option<Launcher>) {
        self.change(|data| data.center = None);
        self.tell_views();
        self.start_what(Wanted::New(launcher));
    }

    pub fn open(&self, session: SessionId) {
        if self.change(|data| data.center.take()).is_some() {
            self.tell_views();
        }
        if self.with(|data| data.shown() != Some(session)) {
            self.app().open(session);
        }
        self.change(|data| {
            if data.folder.is_none() {
                data.folder = data.session(Some(session)).map(|one| one.cwd.clone());
            }
        });
        self.focus_terminal();
    }

    /// From a notification, which may be older than the session's end.
    pub fn open_if_there(&self, session: SessionId) {
        if self.with(|data| data.session(Some(session)).is_some()) {
            self.open(session);
        }
    }

    /// A shell is closed as any tab is; an agent may be at work.
    pub fn ask_end(&self, id: SessionId) {
        let Some(session) = self.with(|data| data.session(Some(id)).cloned()) else {
            return;
        };
        let app = self.app().clone();
        if !session.look().is_some_and(|look| look.is_careful) {
            return app.end(id);
        }
        let title = words::end_question(&session.title);
        self.ask(title, words::END_WARNING, words::END, move || app.end(id));
    }

    pub fn close_tab(&self) {
        let (center, shown) = self.with(|data| (data.center.clone(), data.shown()));
        match (center, shown) {
            (Some(view), _) => self.hide(&view),
            (None, Some(session)) => self.ask_end(session),
            (None, None) => self.win().close(),
        }
    }

    /// The one after the one on screen, or before it for -1.
    fn step_tab(&self, step: isize) {
        let next = self.with(|data| {
            let sessions = &data.state.sessions;
            let now = sessions.iter().position(|one| Some(one.id) == data.shown());
            let count = sessions.len() as isize;
            let next = (now.unwrap_or(0) as isize + step).checked_rem_euclid(count)?;
            Some(sessions[next as usize].id)
        });
        if let Some(next) = next {
            self.open(next);
        }
    }

    fn open_tab_at(&self, place: usize) {
        let session = self.with(|data| data.state.sessions.get(place).map(|one| one.id));
        if let Some(session) = session {
            self.open(session);
        }
    }

    /// Once more tells of what waits for the user, on the desktop.
    fn tell_notices(&self, before: &State) {
        let Some(desktop) = self.win().application() else {
            return;
        };
        let (now, tells) = self.with(|data| {
            let tells = data.settings.notifies && !data.is_active;
            (data.state.clone(), tells)
        });
        for old in &before.notices {
            if !now.notices.iter().any(|notice| notice.id == old.id) {
                desktop.withdraw_notification(&old.id);
            }
        }
        for notice in now
            .notices
            .iter()
            .filter(|new| tells && !before.notices.contains(new))
        {
            let news = gio::Notification::new(&notice.title);
            news.set_body(Some(notice.text.trim()));
            if notice.is_question {
                news.set_priority(gio::NotificationPriority::High);
            }
            let session = notice.session.map_or_else(String::new, |id| id.to_string());
            news.set_default_action_and_target_value(
                &format!("app.{}", app::SHOW),
                Some(&session.to_variant()),
            );
            desktop.send_notification(Some(&notice.id), &news);
        }
    }

    // Folders

    pub fn choose_folder(&self) {
        let (is_here, first) = self.with(|data| {
            let first = data.folder.as_ref().or(data.recent().first()).cloned();
            (data.is_on_this_computer(), first)
        });
        if !is_here {
            self.change(|data| data.popup = Some(Popup::Folders));
            self.app().end_listing();
            return self.app().list_folders(None);
        }
        let dialog = gtk::FileDialog::builder()
            .title(words::FOLDER_WHY)
            .accept_label(words::OPEN_THIS)
            .build();
        dialog.set_initial_folder(first.map(gio::File::for_path).as_ref());
        let window = self.clone();
        dialog.select_folder(
            Some(self.win()),
            gio::Cancellable::NONE,
            move |answer| match answer.ok().and_then(|folder| folder.path()) {
                Some(path) => window.open_folder(&path.to_string_lossy()),
                None => window.change(|data| data.wanted = None),
            },
        );
    }

    pub fn open_folder(&self, chosen: &str) {
        self.app().end_listing();
        let chosen = folders::written(chosen);
        let is_gone = self.change(|data| {
            data.popup = None;
            let computer = data.computer().to_owned();
            if data.is_on_this_computer() && !Path::new(&chosen).is_dir() {
                data.settings.forget_folder(&computer, &chosen);
                data.wanted = None;
                return true;
            }
            data.settings.opened_folder(&computer, &chosen);
            data.folder = Some(chosen.clone());
            data.center = None;
            false
        });
        if is_gone {
            return self.app().say(&words::no_folder(&chosen));
        }
        self.remember();
        self.tell_views();
        let wanted = self.change(|data| data.wanted.take());
        self.start_what(wanted.unwrap_or(Wanted::InFolder));
    }

    pub fn forget_folder(&self, folder: &str) {
        self.change(|data| {
            let computer = data.computer().to_owned();
            data.settings.forget_folder(&computer, folder);
        });
    }

    // Computers and devices

    pub fn connect(&self, computer: &str) {
        if self.with(|data| data.computer() != computer) {
            self.app().connect(computer);
        }
    }

    pub fn ask_forget(&self, id: &str, name: &str) {
        let (window, id) = (self.clone(), id.to_owned());
        let text = words::forget_warning(name);
        self.ask(words::forget_question(name), &text, words::FORGET, move || {
            let was_current = window.with(|data| data.computer() == id);
            window.app().forget(&id);
            if was_current {
                window.app().connect(App::HERE);
            }
        });
    }

    /// With the link that was copied, if one was. The user still says to pair.
    pub fn add_computer(&self) {
        let is_link = |text: &str| text.starts_with("agentterm") && text.contains("://pair?");
        let window = self.clone();
        let board = self.win().clipboard();
        board.read_text_async(gio::Cancellable::NONE, move |text| {
            let copied = text.ok().flatten().map(|text| text.trim().to_owned());
            let link = copied.filter(|text| is_link(text)).unwrap_or_default();
            window.change(|data| data.popup = Some(Popup::AddComputer(link)));
        });
    }

    /// With a link that was opened outside the window. The user still says to pair.
    pub fn add_computer_from(&self, link: &str) {
        self.change(|data| data.popup = Some(Popup::AddComputer(link.into())));
    }

    pub fn pair_device(&self) {
        self.change(|data| data.popup = Some(Popup::Pair));
        self.app().start_pairing();
    }

    // Dialogs

    pub fn show_popup(&self, popup: Popup) {
        if popup == Popup::Plugins {
            self.app().visit_market();
        }
        self.change(|data| data.popup = Some(popup));
    }

    pub fn close_popup(&self) {
        match self.change(|data| data.popup.take()) {
            Some(Popup::Offer) => {
                self.app().take_offer(false);
                self.show_popup(Popup::Plugins);
            }
            Some(Popup::Pair) => self.app().end_pairing(),
            Some(Popup::Folders) => {
                self.change(|data| data.wanted = None);
                self.app().end_listing();
            }
            Some(Popup::AddComputer(_)) => self.app().cancel_pair(),
            Some(Popup::Options) => self.remember(),
            Some(Popup::Plugins) | None => {}
        }
        self.focus_terminal();
    }

    pub fn take_offer(&self) {
        self.app().take_offer(true);
        self.show_popup(Popup::Plugins);
    }

    pub fn choose_plugin_file(&self) {
        let filter = gtk::FileFilter::new();
        filter.set_name(Some(words::PLUGIN_FILES));
        filter.add_suffix("wasm");
        let filters = gio::ListStore::from_iter([filter]);
        let dialog = gtk::FileDialog::builder().filters(&filters).build();
        let window = self.clone();
        dialog.open(Some(self.win()), gio::Cancellable::NONE, move |answer| {
            if let Some(path) = answer.ok().and_then(|file| file.path()) {
                window.app().look_at_plugin(Some(&path.to_string_lossy()), None);
            }
        });
    }

    pub fn ask_remove_plugin(&self, id: &str, name: &str) {
        let (app, id) = (self.app().clone(), id.to_owned());
        let title = words::remove_plugin_question(name);
        self.ask(title, words::REMOVE_PLUGIN_WARNING, words::REMOVE, move || {
            app.remove_plugin(&id);
            app.visit_market();
        });
    }

    pub fn ask(&self, title: String, text: &str, yes: &str, act: impl Fn() + 'static) {
        let question = Question {
            title,
            text: text.into(),
            yes: yes.into(),
            act: Rc::new(act),
        };
        self.change(|data| data.question = Some(question));
    }

    pub fn answer_question(&self, is_yes: bool) {
        let question = self.change(|data| data.question.take());
        if let Some(question) = question.filter(|_| is_yes) {
            (question.act)();
        }
        self.focus_terminal();
    }

    /// `link` is of the web: the core finds no other.
    pub fn browse(&self, link: &str) {
        let (window, said) = (self.clone(), link.to_owned());
        gtk::UriLauncher::new(link).launch(Some(self.win()), gio::Cancellable::NONE, move |answer| {
            let is_dismissed = |error: &glib::Error| error.matches(gtk::DialogError::Dismissed);
            if answer.is_err_and(|error| !is_dismissed(&error)) {
                window.app().say(&words::no_browser(&said));
            }
        });
    }

    /// At `point` of a widget, or under it.
    pub fn show_menu(&self, at: &impl IsA<gtk::Widget>, point: Option<(f32, f32)>, items: Vec<Item>) {
        if let Some(layout) = self.0.layout.get() {
            let window = self.clone();
            menu::show(layout.root(), at.upcast_ref(), point, items, move || {
                window.focus_terminal();
            });
        }
    }

    // Views

    /// Puts right what the window remembers of views, once there are others.
    fn follow_views(&self, before: &State) {
        let state = self.with(|data| data.state.clone());
        self.change(|data| {
            if state.offered.is_some() && state.offered != before.offered {
                data.popup = Some(Popup::Offer);
            }
            if data.is_connected() {
                let views = data.settings.views(Area::Center, &state);
                let there: Vec<_> = views.iter().map(|view| view.id.clone()).collect();
                data.opened.retain(|id| there.contains(id));
            }
            if data.center.as_ref().is_some_and(|id| !data.opened.contains(id)) {
                data.center = None;
            }
            if state.contents != before.contents {
                data.written.follow(&state);
            }
        });
        if state.revealed != before.revealed
            && let Some((_, view)) = &state.revealed
        {
            self.show_view(view);
        }
        if state.views != before.views || state.current != before.current {
            self.tell_views();
        }
    }

    pub fn write(&self, view: &str, field: &str, text: &str) {
        // What is written is on screen already.
        self.0.data.borrow_mut().written.write(view, field, text);
    }

    pub fn act(&self, view: &str, action: &str, is_on: Option<bool>) {
        let inputs = self.with(|data| data.written.all(view));
        self.app().act(view, action, is_on, inputs);
    }

    pub fn act_button(&self, view: &str, button: &ui::Button) {
        let Some(question) = &button.ask else {
            return self.act(view, &button.action, None);
        };
        let (window, view, action) = (self.clone(), view.to_owned(), button.action.clone());
        self.ask(question.clone(), "", &button.title, move || {
            window.act(&view, &action, None);
        });
    }

    pub fn hide_notice(&self, id: &str) {
        self.change(|data| {
            let there: HashSet<_> = data.state.notices.iter().map(|one| one.id.clone()).collect();
            data.hidden.retain(|id| there.contains(id));
            data.hidden.insert(id.into());
        });
    }

    pub fn show_view(&self, id: &str) {
        self.change(|data| {
            let state = data.state.clone();
            let Some(view) = state.views.iter().find(|view| view.id == id) else {
                return;
            };
            let area = data.settings.area(view);
            if area == Area::Center {
                if !data.opened.iter().any(|opened| opened == id) {
                    data.opened.push(id.into());
                }
                data.center = Some(id.into());
                return;
            }
            data.settings.shown.insert(area, id.into());
            match area {
                Area::Left => data.settings.is_list_open = true,
                Area::Right => data.settings.is_panel_open = true,
                _ => {}
            }
        });
        self.tell_views();
    }

    pub fn hide(&self, id: &str) {
        self.change(|data| {
            let state = data.state.clone();
            let settings = &mut data.settings;
            // They remember what they showed, for when they are opened again.
            if settings
                .view(Area::Left, &state)
                .is_some_and(|view| view.id == id)
            {
                settings.is_list_open = false;
            }
            if settings
                .view(Area::Right, &state)
                .is_some_and(|view| view.id == id)
            {
                settings.is_panel_open = false;
            }
            for area in [Area::Top, Area::Bottom] {
                if settings.shown.get(&area).is_some_and(|shown| shown == id) {
                    settings.shown.remove(&area);
                }
            }
            data.opened.retain(|opened| opened != id);
            if data.center.as_deref() == Some(id) {
                data.center = None;
            }
        });
        self.tell_views();
        self.focus_terminal();
    }

    pub fn move_view(&self, id: &str, area: Area) {
        // The panel stays for the others that are in it.
        let is_panel_open = self.with(|data| data.settings.is_panel_open);
        self.hide(id);
        self.change(|data| {
            data.settings.is_panel_open = is_panel_open;
            data.settings.places.insert(id.into(), area);
        });
        self.show_view(id);
    }

    pub fn show_sessions(&self) {
        self.change(|data| {
            let state = data.state.clone();
            let has_view = data.settings.view(Area::Left, &state).is_some();
            data.settings.shown.remove(&Area::Left);
            data.settings.is_list_open = has_view || !data.settings.is_list_open;
        });
        self.tell_views();
    }

    /// Has the core show what the window has room for.
    fn tell_views(&self) {
        let seen: Vec<String> = self.with(|data| {
            let areas = [Area::Top, Area::Right, Area::Bottom, Area::Left];
            let shown = areas
                .iter()
                .filter_map(|area| data.settings.view(*area, &data.state));
            let shown = shown.map(|view| view.id.clone());
            shown.chain(data.center.clone()).collect()
        });
        self.app().show_views(&seen);
        self.tell_what_is_seen();
    }

    // The window

    /// The session on screen is seen only when no view is in its place.
    fn tell_what_is_seen(&self) {
        let is_seen = self.with(|data| data.is_active && data.center.is_none());
        self.app().set_in_front(is_seen);
    }

    pub fn is_active(&self) -> bool {
        self.with(|data| data.is_active)
    }

    pub fn set_active(&self, is_active: bool) {
        self.change(|data| data.is_active = is_active);
        self.tell_what_is_seen();
        self.terminal().focus_changed();
    }

    pub fn is_terminal_seen(&self) -> bool {
        self.with(Data::is_terminal_seen)
    }

    pub fn focus_terminal(&self) {
        let is_free =
            self.with(|data| data.is_terminal_seen() && data.popup.is_none() && data.question.is_none());
        if is_free {
            self.terminal().grab_focus();
        }
    }

    /// There may be room for more in the bars, or for less.
    pub fn resized(&self) {
        self.show();
    }

    pub fn set_grid_size(&self, size: Option<(usize, usize)>) {
        if self.with(|data| data.grid_size != size) {
            self.change(|data| data.grid_size = size);
        }
    }

    pub fn change_settings(&self, change: impl FnOnce(&mut Settings)) {
        let (before, now) = self.change(|data| {
            let before = data.settings.clone();
            change(&mut data.settings);
            (before, data.settings.clone())
        });
        if before.cursor != now.cursor {
            self.app().set_cursor(now.cursor.style());
        }
        if (before.is_list_open, before.is_panel_open) != (now.is_list_open, now.is_panel_open) {
            self.tell_views();
        }
        self.terminal().fit();
        self.terminal().touch();
    }

    pub fn remember(&self) {
        let is_maximized = self.win().is_maximized();
        let (width, height) = self.win().default_size();
        self.change(|data| {
            data.settings.is_maximized = is_maximized;
            // It stays that of the window that is not maximized.
            if width > 0 && height > 0 {
                data.settings.size = [width, height];
            }
            if let Err(error) = data.settings.save() {
                eprintln!("AgentTerm: the window's settings could not be saved: {error}");
            }
        });
    }

    /// False when the key is for whoever has the keys.
    pub fn pressed(&self, key: gdk::Key, modifiers: agentterm_model::Modifiers) -> bool {
        let (has_question, has_popup) = self.with(|data| (data.question.is_some(), data.popup.is_some()));
        if has_question || has_popup {
            if key != gdk::Key::Escape {
                return false;
            }
            if has_question {
                self.answer_question(false);
            } else {
                self.close_popup();
            }
            return true;
        }
        let Some(shortcut) = keys::shortcut(key, modifiers) else {
            return false;
        };
        let is_in_terminal = self.terminal().is_focus();
        match shortcut {
            Shortcut::NewTerminal => self.start(None),
            Shortcut::OpenFolder => self.choose_folder(),
            Shortcut::CloseTab => self.close_tab(),
            Shortcut::NextTab => self.step_tab(1),
            Shortcut::PreviousTab => self.step_tab(-1),
            Shortcut::Tab(place) => self.open_tab_at(place),
            Shortcut::Copy if is_in_terminal => self.terminal().copy(),
            Shortcut::Paste if is_in_terminal => self.terminal().paste(),
            Shortcut::SelectAll if is_in_terminal => self.app().select_all(),
            // Of a field.
            Shortcut::Copy | Shortcut::Paste | Shortcut::SelectAll => return false,
            Shortcut::Larger => self.change_settings(|own| own.set_font_size(own.font_size + 1.0)),
            Shortcut::Smaller => self.change_settings(|own| own.set_font_size(own.font_size - 1.0)),
            Shortcut::UsualSize => self.change_settings(|own| own.set_font_size(settings::FONT_SIZE)),
            Shortcut::List => self.change_settings(|own| own.is_list_open = !own.is_list_open),
            Shortcut::Panel => self.change_settings(|own| own.is_panel_open = !own.is_panel_open),
            Shortcut::Options => self.show_popup(Popup::Options),
            Shortcut::FullScreen if self.win().is_fullscreen() => self.win().unfullscreen(),
            Shortcut::FullScreen => self.win().fullscreen(),
        }
        true
    }

    #[cfg(test)]
    pub fn layout(&self) -> &Layout {
        self.0.layout.get().expect("it is made with the window")
    }
}
