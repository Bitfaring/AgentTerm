//! The window: what the core says and the user asks for, taken to the [`Desk`] that decides what
//! follows. How it looks is in `layout.rs`.

use std::{
    cell::{Cell, OnceCell, Ref, RefCell},
    collections::BTreeMap,
    path::Path,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicU8, AtomicUsize, Ordering},
    },
};

use agentterm_client::local;
use agentterm_desktop::{
    Axis, Beginning, Desk, Next, Program,
    settings::{self, Settings},
};
use agentterm_model::{App, Change, Side, State};
use agentterm_protocol::{
    DeviceKind, SessionId, SettingsChange,
    ui::{self, Area, Part},
};
use gtk::{gdk, gio, glib, prelude::*};
use serde_json::{Map, Value};

use crate::{
    app, host,
    keys::{self, Shortcut},
    layout::Layout,
    menu::{self, Item},
    terminal::Terminal,
    words,
};

/// Wide and high, until the user has it otherwise.
const USUAL_SIZE: (i32, i32) = (1180, 760);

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
    pub desk: Desk,
    pub popup: Option<Popup>,
    pub question: Option<Question>,
    written: Written,
    /// Of the session in each half.
    grid_sizes: [Option<(usize, usize)>; 2],
    /// What is written in the settings' field, saved when they are closed.
    startup: Option<String>,
}

impl Data {
    /// What is in a field of a view.
    pub fn written(&self, view: &str, field: &str) -> Option<&str> {
        let fields = self.written.0.get(view)?;
        fields.get(field).map(|(_, text)| text.as_str())
    }

    /// Of the session in the half in use.
    pub fn grid_size(&self) -> Option<(usize, usize)> {
        self.grid_sizes[self.desk.side() as usize]
    }

    /// No dialog is over the window.
    pub fn is_free(&self) -> bool {
        self.popup.is_none() && self.question.is_none()
    }
}

pub struct Inner {
    app: App,
    pub win: gtk::Window,
    /// One for each half.
    terminals: [Terminal; 2],
    layout: OnceCell<Layout>,
    data: RefCell<Data>,
    /// It is to be drawn anew once what goes on now is done.
    is_stale: Cell<bool>,
    /// What the core tells of is this one's.
    number: usize,
}

#[derive(Clone)]
pub struct Window(Rc<Inner>);

thread_local! {
    /// Those that are open, the one used last at the end. What a core says on threads of its own
    /// finds its window here.
    static WINDOWS: RefCell<Vec<Window>> = const { RefCell::new(Vec::new()) };
}

const STATE: u8 = 1;
const SCREEN: u8 = 2;
/// Of the windows there were.
static COUNT: AtomicUsize = AtomicUsize::new(0);

/// `said` is what the core said since the window last listened.
fn say_to_window(number: usize, said: &Arc<AtomicU8>, change: Change) {
    let what = match change {
        Change::State => STATE,
        Change::Screen => SCREEN,
    };
    if said.fetch_or(what, Ordering::AcqRel) != 0 {
        return;
    }
    let said = said.clone();
    glib::idle_add_full(glib::Priority::DEFAULT, move || {
        let said = said.swap(0, Ordering::AcqRel);
        if let Some(window) = Window::all().into_iter().find(|one| one.0.number == number) {
            if said & STATE != 0 {
                window.changed();
            }
            window.terminals().iter().for_each(Terminal::changed);
        }
        glib::ControlFlow::Break
    });
}

impl Window {
    /// A copy: they may be asked for again meanwhile.
    pub fn all() -> Vec<Self> {
        WINDOWS.with_borrow(Clone::clone)
    }

    /// The core keeps what it has to in `folder`.
    pub fn open_in(folder: &Path, beginning: Option<Beginning>) -> Self {
        let settings = Settings::load(folder.join("window.json"));
        let number = COUNT.fetch_add(1, Ordering::Relaxed);
        let said = Arc::new(AtomicU8::new(0));
        let app = App::on_a_host(
            folder.join("app"),
            local::computer_name(),
            DeviceKind::Linux,
            Some(Box::new(host::reach)),
            move |change| say_to_window(number, &said, change),
        );
        app.set_cursor(settings.cursor.style());
        let (width, height) = settings.place.map_or(USUAL_SIZE, |[left, top, right, bottom]| {
            (right - left, bottom - top)
        });
        let win = gtk::Window::builder()
            .title(words::APP)
            .icon_name(host::ID)
            .default_width(width)
            .default_height(height)
            .build();
        if settings.is_maximized {
            win.maximize();
        }
        let computer = beginning
            .as_ref()
            .map_or(App::HERE, |begin| begin.computer.as_str());
        let computer = computer.to_owned();
        let mut desk = Desk::new(settings);
        if let Some(beginning) = beginning {
            desk.begin_in(beginning);
        }
        let data = Data {
            desk,
            popup: None,
            question: None,
            written: Written::default(),
            grid_sizes: [None; 2],
            startup: None,
        };
        let window = Self(Rc::new(Inner {
            app,
            win,
            terminals: Side::BOTH.map(Terminal::new),
            layout: OnceCell::new(),
            data: RefCell::new(data),
            is_stale: Cell::new(false),
            number,
        }));
        for terminal in window.terminals() {
            terminal.set_owner(&window);
        }
        _ = window.0.layout.set(Layout::new(&window));
        window.listen();
        WINDOWS.with_borrow_mut(|all| all.push(window.clone()));
        window.app().connect(&computer);
        window.changed();
        window
    }

    pub fn app(&self) -> &App {
        &self.0.app
    }

    pub fn win(&self) -> &gtk::Window {
        &self.0.win
    }

    fn terminals(&self) -> &[Terminal; 2] {
        &self.0.terminals
    }

    pub fn terminal_on(&self, side: Side) -> &Terminal {
        &self.0.terminals[side as usize]
    }

    /// That of the half in use.
    pub fn terminal(&self) -> &Terminal {
        self.terminal_on(self.with(|data| data.desk.side()))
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

    /// The same of the desk, and tells the core what is seen after it.
    fn arrange<T>(&self, change: impl FnOnce(&mut Desk) -> T) -> T {
        self.change(|data| {
            let result = change(&mut data.desk);
            data.desk.tell(self.app());
            result
        })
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
            // Its sessions go on, and nobody looks at them from here.
            window.app().disconnect();
            WINDOWS.with_borrow_mut(|all| all.retain(|one| one.0.number != window.0.number));
            glib::Propagation::Proceed
        });
    }

    // The core

    fn changed(&self) {
        let state = self.app().state();
        let used = self.with(|data| data.desk.side());
        let news = self.arrange(|desk| desk.follow(state));
        let (before, now) = (news.before, self.with(|data| data.desk.state.clone()));
        self.change(|data| {
            if news.is_elsewhere && matches!(data.popup, Some(Popup::AddComputer(_))) {
                data.popup = None;
            }
            if news.is_offered {
                data.popup = Some(Popup::Offer);
            }
            if now.contents != before.contents {
                data.written.follow(&now);
            }
        });
        self.go_on(news.next);
        if now.notices != before.notices {
            self.tell_notices(&before);
        }
        for side in Side::BOTH {
            let (is, was) = (now.on(side), before.on(side));
            if is.open != was.open || is.opening != was.opening {
                self.terminal_on(side)
                    .session_changed(is.open, is.opening.is_some());
            }
        }
        // The half in use may have gone with its last session.
        let side = self.with(|data| data.desk.side());
        let open = now.on(side).open;
        if side != used || open.is_some() && open != before.on(side).open {
            self.focus_terminal();
        }
        self.win().set_title(Some(&self.with(|data| data.desk.title())));
    }

    fn go_on(&self, next: Option<Next>) {
        match next.and_then(|next| next.go_on(self.app())) {
            Some(Next::ChooseFolder) => self.choose_folder(),
            Some(Next::OpenWindow(beginning)) => self.open_another(Some(beginning)),
            _ => {}
        }
    }

    pub fn start(&self, program: Program) {
        self.go_on(self.arrange(|desk| desk.start(program)));
    }

    /// Split like that already, it is one again.
    pub fn split_by(&self, axis: Axis) {
        self.go_on(self.arrange(|desk| desk.split_by(axis)));
        self.focus_terminal();
    }

    /// The user goes on in that half.
    pub fn turn_to(&self, side: Side) {
        if self.with(|data| data.desk.split().is_some() && data.desk.side() != side) {
            self.arrange(|desk| desk.turn_to(side));
            self.focus_terminal();
        }
    }

    /// The line between the halves was dragged that far.
    pub fn move_split(&self, by: f32) {
        let Some(layout) = self.0.layout.get() else { return };
        let (width, height) = layout.halves_size();
        self.arrange(|desk| {
            if let Some(split) = desk.split() {
                let room = if split.axis == Axis::SideBySide {
                    width
                } else {
                    height
                };
                desk.set_share(split.share + by / (room as f32).max(1.0));
            }
        });
    }

    pub fn write_startup(&self, text: String) {
        self.0.data.borrow_mut().startup = Some(text);
    }

    pub fn open(&self, session: SessionId) {
        self.go_on(self.arrange(|desk| desk.open(session)));
        self.focus_terminal();
    }

    /// From a notification, which may be older than the session's end.
    pub fn open_if_there(&self, session: SessionId) {
        if self.with(|data| data.desk.session(session).is_some()) {
            self.open(session);
        }
    }

    pub fn ask_end(&self, id: SessionId) {
        let app = self.app().clone();
        let title = self.with(|data| data.desk.careful(id).map(|one| words::end_question(&one.title)));
        match title {
            Some(title) => self.ask(title, words::END_WARNING, words::END, move || app.end(id)),
            None => app.end(id),
        }
    }

    pub fn close_tab(&self) {
        let (center, shown) = self.with(|data| (data.desk.center().cloned(), data.desk.shown()));
        match (center, shown) {
            (Some(view), _) => self.hide(&view),
            (None, Some(session)) => self.ask_end(session),
            (None, None) => self.win().close(),
        }
    }

    fn open_tab(&self, find: impl FnOnce(&Desk) -> Option<SessionId>) {
        if let Some(session) = self.with(|data| find(&data.desk)) {
            self.open(session);
        }
    }

    /// Once more tells of what waits for the user, on the desktop.
    fn tell_notices(&self, before: &State) {
        let Some(desktop) = self.win().application() else {
            return;
        };
        let now = self.with(|data| data.desk.state.clone());
        let (is_in_use, is_told_by) = {
            let all = Self::all();
            let mut there = all
                .iter()
                .filter(|one| one.with(|data| data.desk.state.current == now.current));
            let first = there.next().map(|one| one.0.number);
            (all.iter().any(|one| one.with(|data| data.desk.is_active)), first)
        };
        // Once, however many windows are on that computer.
        let tells =
            self.with(|data| data.desk.settings.notifies) && !is_in_use && is_told_by == Some(self.0.number);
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

    /// For a folder, or to choose one in.
    pub fn open_another(&self, beginning: Option<Beginning>) {
        // It begins as this one is now.
        self.remember();
        if let Some(app) = self.win().application()
            && let Some(window) = app::open(&app, beginning)
        {
            window.win().present();
        }
    }

    // Folders

    pub fn choose_folder(&self) {
        let (is_here, first) = self.with(|data| {
            let first = data.desk.first_folder().map(str::to_owned);
            (data.desk.is_on_this_computer(), first)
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
                None => window.arrange(Desk::choose_none),
            },
        );
    }

    pub fn open_folder(&self, chosen: &str) {
        self.app().end_listing();
        self.change(|data| data.popup = None);
        match self.arrange(|desk| desk.open_folder(chosen)) {
            Ok(next) => {
                self.remember();
                self.go_on(next);
            }
            Err(why) => self.app().say(&why),
        }
    }

    pub fn forget_folder(&self, folder: &str) {
        self.arrange(|desk| desk.forget_folder(folder));
    }

    // Computers and devices

    pub fn connect(&self, computer: &str) {
        if self.with(|data| data.desk.computer_id() != computer) {
            self.app().connect(computer);
        }
    }

    pub fn ask_forget(&self, id: &str, name: &str) {
        let (window, id) = (self.clone(), id.to_owned());
        let text = words::forget_warning(name);
        self.ask(words::forget_question(name), &text, words::FORGET, move || {
            let was_current = window.with(|data| data.desk.computer_id() == id);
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

    /// What was written in the settings' field, when it is another than before.
    fn save_startup(&self) {
        let written = self.0.data.borrow_mut().startup.take();
        let saved = self.with(|data| data.desk.state.settings.as_ref().map(|host| host.startup.clone()));
        if written.is_some() && saved.is_some() && written != saved {
            self.app().change_settings(SettingsChange {
                startup: written,
                ..SettingsChange::default()
            });
        }
    }

    pub fn close_popup(&self) {
        match self.change(|data| data.popup.take()) {
            Some(Popup::Offer) => {
                self.app().take_offer(false);
                self.show_popup(Popup::Plugins);
            }
            Some(Popup::Pair) => self.app().end_pairing(),
            Some(Popup::Folders) => {
                self.arrange(Desk::choose_none);
                self.app().end_listing();
            }
            Some(Popup::AddComputer(_)) => self.app().cancel_pair(),
            Some(Popup::Options) => {
                self.save_startup();
                self.remember();
            }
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

    pub fn ask_restart(&self) {
        let app = self.app().clone();
        let title = words::RESTART_QUESTION.to_owned();
        self.ask(title, words::RESTART_WARNING, words::RESTART, move || {
            host::restart(&app);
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
        self.arrange(|desk| desk.hide_notice(id));
    }

    pub fn show_view(&self, id: &str) {
        self.arrange(|desk| desk.show_view(id));
    }

    pub fn hide(&self, id: &str) {
        self.arrange(|desk| desk.hide_view(id));
        self.focus_terminal();
    }

    pub fn move_view(&self, id: &str, area: Area) {
        self.arrange(|desk| desk.move_view(id, area));
        self.focus_terminal();
    }

    pub fn show_sessions(&self) {
        self.arrange(Desk::show_sessions);
    }

    // The window

    pub fn is_active(&self) -> bool {
        self.with(|data| data.desk.is_active)
    }

    pub fn set_active(&self, is_active: bool) {
        self.arrange(|desk| desk.is_active = is_active);
        if is_active {
            WINDOWS.with_borrow_mut(|all| all.sort_by_key(|one| one.0.number == self.0.number));
        }
        self.terminals().iter().for_each(Terminal::focus_changed);
    }

    pub fn is_terminal_seen(&self) -> bool {
        self.with(|data| data.desk.is_terminal_seen())
    }

    pub fn focus_terminal(&self) {
        if self.with(|data| data.desk.is_terminal_seen() && data.is_free()) {
            self.terminal().grab_focus();
        }
    }

    /// There may be room for more in the bars, or for less.
    pub fn resized(&self) {
        self.show();
    }

    pub fn set_grid_size(&self, side: Side, size: Option<(usize, usize)>) {
        let index = side as usize;
        if self.with(|data| data.grid_sizes[index] != size) {
            self.change(|data| data.grid_sizes[index] = size);
        }
    }

    pub fn change_settings(&self, change: impl FnOnce(&mut Settings)) {
        let cursor = self.arrange(|desk| {
            let before = desk.settings.cursor;
            change(&mut desk.settings);
            Some(desk.settings.cursor).filter(|now| *now != before)
        });
        if let Some(cursor) = cursor {
            self.app().set_cursor(cursor.style());
        }
        for terminal in self.terminals() {
            terminal.fit();
            terminal.touch();
        }
    }

    pub fn remember(&self) {
        let is_maximized = self.win().is_maximized();
        let (width, height) = self.win().default_size();
        self.arrange(|desk| {
            desk.settings.is_maximized = is_maximized;
            // It stays that of the window that is not maximized.
            if width > 0 && height > 0 {
                desk.settings.place = Some([0, 0, width, height]);
            }
            if let Err(error) = desk.settings.save() {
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
            Shortcut::NewTerminal => self.start(Program::Terminal),
            Shortcut::Split(axis) => self.split_by(axis),
            Shortcut::OtherHalf => self.turn_to(self.with(|data| data.desk.side().other())),
            Shortcut::OpenFolder => self.choose_folder(),
            Shortcut::NewWindow => self.open_another(None),
            Shortcut::CloseTab => self.close_tab(),
            Shortcut::NextTab => self.open_tab(|desk| desk.tab_after(1)),
            Shortcut::PreviousTab => self.open_tab(|desk| desk.tab_after(-1)),
            Shortcut::Tab(place) => self.open_tab(|desk| desk.tab_at(place)),
            Shortcut::Copy if is_in_terminal => self.terminal().copy(),
            Shortcut::Paste if is_in_terminal => self.terminal().paste(),
            Shortcut::SelectAll if is_in_terminal => {
                self.app().on(self.with(|data| data.desk.side())).select_all()
            }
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
