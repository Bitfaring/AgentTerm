//! With the real core, and a real host of its own: `scripts/test-linux.sh` gives both a folder, a
//! home and a port that nothing else has.

use std::{
    env, fs,
    path::{Path, PathBuf},
    thread,
    time::{Duration, Instant},
};

use agentterm_client::local;
use agentterm_desktop::{Axis, Beginning, Program, settings::CursorShape};
use agentterm_model::{App, Button, Modifiers, Side};
use agentterm_protocol::{
    SettingsChange,
    ui::{Area, Part},
};
use gtk::{gdk, glib, prelude::*};

use crate::{
    app, host,
    window::{Data, Popup, Window},
    words,
};

const PATIENCE: Duration = Duration::from_secs(20);
const NONE: Modifiers = Modifiers {
    shift: false,
    alt: false,
    control: false,
};
const CONTROL: Modifiers = Modifiers {
    control: true,
    ..NONE
};
const BOTH: Modifiers = Modifiers {
    shift: true,
    ..CONTROL
};

type Scene = (&'static str, fn(&Trial));

struct Trial {
    window: Window,
    home: String,
}

impl Trial {
    /// What GTK has to do, for a while.
    fn go_on(&self, during: Duration) {
        let end = Instant::now() + during;
        while Instant::now() < end {
            while glib::MainContext::default().iteration(false) {}
            thread::sleep(Duration::from_millis(5));
        }
    }

    #[track_caller]
    fn wait(&self, what: &str, is_so: impl Fn(&Data) -> bool) {
        self.wait_for(what, || self.window.with(&is_so));
    }

    #[track_caller]
    fn wait_for(&self, what: &str, is_so: impl Fn() -> bool) {
        let end = Instant::now() + PATIENCE;
        while !is_so() {
            if Instant::now() > end {
                self.picture("failed");
                let message = self.window.with(|data| data.desk.state.message.clone());
                let text = self.window.terminal().text();
                panic!("it did not happen: {what}. Said: {message:?}. On screen: {text}");
            }
            self.go_on(Duration::from_millis(10));
        }
    }

    #[track_caller]
    fn wait_text(&self, what: &str, is_so: impl Fn(&str) -> bool) {
        self.wait_for(what, || is_so(&self.window.terminal().text()));
    }

    fn press(&self, key: gdk::Key, held: Modifiers) {
        // As the window does it: what is not its own is the terminal's.
        if !self.window.pressed(key, held) {
            self.window.terminal().press(key, 0, held);
        }
    }

    fn enter(&self, line: &str) {
        self.window.terminal().commit(line);
        self.press(gdk::Key::Return, NONE);
    }

    /// Of the window, when SHOTS says where to.
    fn picture(&self, name: &str) {
        let Some(shots) = env::var_os("SHOTS") else { return };
        self.go_on(Duration::from_millis(400));
        let root = self.window.layout().root();
        let (width, height) = (root.width(), root.height());
        let snapshot = gtk::Snapshot::new();
        let whole = self.window.win();
        gtk::WidgetPaintable::new(Some(whole)).snapshot(
            &snapshot,
            whole.width().into(),
            whole.height().into(),
        );
        let Some(node) = snapshot.to_node() else {
            panic!("nothing is drawn of {width} x {height}")
        };
        let renderer = whole.renderer().expect("the window is on screen");
        let file = PathBuf::from(shots).join(format!("{name}.png"));
        renderer.render_texture(&node, None).save_to_png(file).unwrap();
    }

    /// The first widget that has these words.
    fn find(&self, said: &str) -> Option<gtk::Widget> {
        fn within(widget: &gtk::Widget, said: &str) -> Option<gtk::Widget> {
            let own = widget.downcast_ref::<gtk::Label>();
            if own.is_some_and(|label| label.is_mapped() && label.label() == said) {
                return Some(widget.clone());
            }
            let mut child = widget.first_child();
            while let Some(one) = child {
                if let Some(found) = within(&one, said) {
                    return Some(found);
                }
                child = one.next_sibling();
            }
            None
        }
        within(self.window.win().upcast_ref(), said)
    }

    /// The button with these words, once it is there.
    #[track_caller]
    fn click(&self, said: &str) {
        let button = || {
            self.find(said)
                .and_then(|label| label.ancestor(gtk::Button::static_type()))
                .and_downcast::<gtk::Button>()
        };
        self.wait_for(&format!("there is a button “{said}”"), || button().is_some());
        button().unwrap().emit_clicked();
        self.go_on(Duration::from_millis(50));
    }

    /// With a session of its own on screen, and no other.
    fn begin(&self) {
        self.wait("the host answers", |data| data.desk.is_here());
        for session in self.window.with(|data| data.desk.state.clone()).sessions.iter() {
            self.window.app().end(session.id);
        }
        self.wait("those of before are gone", |data| {
            data.desk.state.sessions.is_empty()
        });
        self.window.open_folder(&self.home);
        self.wait("a session is on screen", |data| data.desk.state.open.is_some());
        // There is no desktop here to say that the window has the keys.
        self.window.terminal().focus_changed();
        self.wait_text("the shell is ready", |text| !text.trim().is_empty());
    }

    fn a_folder_opens_a_terminal_that_is_typed_in(&self) {
        self.wait("the host answers", |data| data.desk.is_here());
        assert!(!self.window.is_terminal_seen());
        self.wait_for("the first page says what to do", || {
            self.find(words::FOLDER_WHY).is_some()
        });
        self.picture("start");
        let folder = Path::new(&self.home).join("a folder");
        fs::create_dir_all(&folder).unwrap();
        self.window.open_folder(&folder.to_string_lossy());
        self.wait("a session is on screen", |data| data.desk.state.open.is_some());
        self.enter("echo $((40+2))-$(basename \"$PWD\")");
        self.wait_text("it answers, in the folder", |text| text.contains("42-a folder"));

        // Vietnamese, as an input method composes it, and then Return.
        self.enter("clear");
        self.window.terminal().compose("việ");
        self.go_on(Duration::from_millis(50));
        self.enter("echo tiếng việt");
        self.wait_text("it is typed whole", |text| text.contains("\ntiếng việt\n"));

        // Control is the program's.
        self.enter("sleep 100");
        self.go_on(Duration::from_millis(300));
        self.press(gdk::Key::c, CONTROL);
        self.enter("echo aft\"\"er");
        self.wait_text("Ctrl+C stopped it", |text| text.contains("\nafter"));

        let size = self.window.with(|data| data.grid_size());
        assert!(
            size.is_some_and(|(cols, rows)| cols > 80 && rows > 20),
            "it is {size:?}"
        );
        self.enter("printf '\\033[1;31mred \\033[4;32mgreen\\033[0m ├──┤ █▓▒░ 漢字 😀 é\\n'");
        self.wait_text("colors", |text| text.contains("red green ├──┤ █▓▒░"));
        self.picture("terminal");
    }

    fn tabs_are_opened_and_closed(&self) {
        self.begin();
        let first = self.window.with(|data| data.desk.state.open);
        self.press(gdk::Key::T, BOTH);
        self.wait("a second one is on screen", |data| {
            data.desk.state.sessions.len() == 2
                && data.desk.state.open.is_some()
                && data.desk.state.open != first
        });
        self.press(gdk::Key::Tab, CONTROL);
        self.wait("the first is back", |data| data.desk.state.open == first);
        self.press(gdk::Key::W, BOTH);
        self.wait("the other takes its place", |data| {
            data.desk.state.sessions.len() == 1
                && data.desk.state.open.is_some()
                && data.desk.state.open != first
        });
        self.press(gdk::Key::W, BOTH);
        self.wait("none is left", |data| {
            data.desk.state.sessions.is_empty() && data.desk.state.open.is_none()
        });
        assert!(!self.window.is_terminal_seen());
        self.wait_for("what can be started is shown", || {
            self.find(words::TAGLINE).is_some()
        });
    }

    fn each_half_has_its_own_terminal(&self) {
        self.begin();
        let first = self.window.with(|data| data.desk.state.open).unwrap();
        self.enter("clear; echo in-the-first");
        self.wait_text("it is written", |text| {
            text.contains("\nin-the-first") || text.starts_with("in-the-first")
        });
        let whole = self.window.terminal().width();
        self.press(gdk::Key::D, BOTH);
        self.wait("the other half has a terminal", |data| {
            data.desk.split().is_some() && data.desk.state.open.is_some_and(|open| open != first)
        });
        let side = self.window.with(|data| data.desk.side());
        assert_eq!(side, Side::Second);
        self.wait_text("its shell is ready", |text| !text.trim().is_empty());
        self.enter("clear; echo in-the-second");
        self.wait_text("it is typed there", |text| text.contains("in-the-second"));
        let other = self.window.terminal_on(side.other());
        assert!(other.text().contains("in-the-first") && !other.text().contains("in-the-second"));
        let widths = || Side::BOTH.map(|side| self.window.terminal_on(side).width());
        let [left, right] = widths();
        assert!(
            left < whole && (left - right).abs() <= 1,
            "{left} and {right} of {whole}"
        );
        self.picture("split");
        self.window.move_split(-100.0);
        self.wait_for("the line is moved", || {
            widths()[0] < left - 90 && widths()[1] > right + 90
        });
        self.press(gdk::Key::J, BOTH);
        assert_eq!(self.window.with(|data| data.desk.shown()), Some(first));
        self.window.split_by(Axis::Stacked);
        self.wait_for("they are above each other", || {
            widths()[0] == whole && widths()[1] == whole
        });
        self.picture("split down");
        self.press(gdk::Key::J, BOTH);
        self.press(gdk::Key::W, BOTH);
        self.wait("the window is one again", |data| {
            data.desk.split().is_none() && data.desk.shown() == Some(first)
        });
        self.wait_text("with what was there", |text| text.contains("in-the-first"));
    }

    fn what_is_dragged_over_is_copied(&self) {
        self.begin();
        self.enter("clear; echo alpha beta; seq 200 | tail -3");
        self.wait_text("it is written", |text| text.starts_with("alpha beta"));
        let terminal = self.window.terminal();
        let (wide, high) = terminal.cell();
        let at = |x: f32| (10.0 + wide * x, 8.0 + high * 0.5);
        terminal.press_button(Button::Left, at(0.1), NONE);
        terminal.move_pointer(at(4.9), NONE);
        terminal.release_button(NONE);
        assert_eq!(self.window.app().selected_text().as_deref(), Some("alpha"));
        self.press(gdk::Key::C, BOTH);
        self.press(gdk::Key::V, BOTH);
        self.wait_text("it is pasted", |text| text.trim_end().ends_with("alpha"));
        self.press(gdk::Key::c, CONTROL);
        // Two clicks take a word.
        for _ in 0..2 {
            terminal.press_button(Button::Left, at(7.5), NONE);
            terminal.release_button(NONE);
        }
        assert_eq!(self.window.app().selected_text().as_deref(), Some("beta"));
    }

    fn a_link_in_the_terminal_is_found(&self) {
        self.begin();
        self.enter("clear; echo https://example.com/a");
        self.wait_text("it is written", |text| text.starts_with("https://example.com/a"));
        let terminal = self.window.terminal();
        let (wide, high) = terminal.cell();
        let at = (10.0 + wide * 3.5, 8.0 + high * 0.5);
        terminal.move_pointer(at, NONE);
        assert_eq!(terminal.tooltip_text(), None);
        terminal.move_pointer(at, CONTROL);
        let said = words::open_link("https://example.com/a");
        assert_eq!(terminal.tooltip_text().as_deref(), Some(&said[..]));
        terminal.move_pointer(at, NONE);
    }

    fn a_plugin_from_a_file_shows_its_views(&self) {
        self.begin();
        let market = env::var("MARKET").unwrap();
        let mut files = fs::read_dir(market).unwrap().map(|file| file.unwrap().path());
        let is_files = |path: &PathBuf| {
            let name = path.file_name().unwrap_or_default().to_string_lossy();
            name.starts_with("files-")
        };
        let file = files.find(is_files).expect("scripts/test-linux.sh builds it");
        self.window
            .app()
            .look_at_plugin(Some(&file.to_string_lossy()), None);
        self.wait("it is asked about", |data| data.popup == Some(Popup::Offer));
        assert!(self.window.with(|data| data.desk.state.views.is_empty()));
        self.window.change_settings(|own| own.is_panel_open = true);
        self.wait_for("an empty panel says so", || {
            self.find(words::PANEL_EMPTY).is_some()
        });
        self.window.change_settings(|own| own.is_panel_open = false);
        self.picture("offer");
        self.click(words::INSTALL);
        self.wait("it has a view", |data| !data.desk.state.views.is_empty());
        self.wait("the plugins are shown", |data| data.popup == Some(Popup::Plugins));
        self.picture("plugins");
        self.click(words::DONE);
        let view = self.window.with(|data| {
            let mut views = data.desk.state.views.iter();
            views.find(|view| view.area == Area::Left).cloned().unwrap()
        });
        self.window.show_view(&view.id);
        let has_row = |data: &Data| {
            let content = data.desk.state.contents.get(&view.id);
            content.is_some_and(|content| content.0.iter().any(|part| matches!(part, Part::Row(_))))
        };
        self.wait("the view has something in it", has_row);
        self.wait_for("it is on screen", || self.find("a folder").is_some());
        self.picture("plugin");
        let list = self.window.with(|data| data.desk.settings.list_width);
        let row = self.find("a folder").unwrap();
        assert!(
            row.width() < list as i32,
            "the list is no wider than it was dragged"
        );
        self.window.show_sessions();
        self.wait_for("the sessions are there again", || self.find("SESSIONS").is_some());
        self.picture("sessions");
        self.window.show_view(&view.id);
        // What it held went while it was not seen.
        self.wait("the view has something in it again", has_row);
        // A file is read in the terminal's place.
        let action = self.window.with(|data| {
            let mut parts = data.desk.state.contents[&view.id].0.iter();
            parts.find_map(|part| match part {
                Part::Row(row) if row.title == ".zshrc" => row.action.clone(),
                _ => None,
            })
        });
        self.window
            .act(&view.id, &action.expect("a file can be read"), None);
        self.wait("it is in the terminal's place", |data| {
            data.desk.center().is_some()
        });
        self.wait("it has something in it", |data| {
            let content = data
                .desk
                .center()
                .and_then(|view| data.desk.state.contents.get(view));
            content.is_some_and(|content| !content.0.is_empty())
        });
        self.go_on(Duration::from_millis(100));
        let top = |said: &str| {
            let (button, window) = (self.find(said).expect(said), self.window.win());
            button.compute_bounds(window).unwrap().y()
        };
        assert_eq!(top("Edit"), top("Read again"), "they are side by side");
        self.picture("file");
        self.press(gdk::Key::W, BOTH);
        // Elsewhere, and in the terminal's place.
        self.window.move_view(&view.id, Area::Right);
        self.go_on(Duration::from_millis(100));
        // Words of the tool bar go where there is no room.
        self.window.win().set_default_size(620, 500);
        self.picture("narrow");
        assert!(self.find(words::TERMINAL).is_none());
        self.window.win().set_default_size(1180, 760);
        self.wait_for("they are back", || self.find(words::TERMINAL).is_some());
        assert!(self.window.with(|data| data.desk.settings.is_panel_open));
        self.window.move_view(&view.id, Area::Center);
        assert!(!self.window.is_terminal_seen());
        self.go_on(Duration::from_millis(100));
        self.press(gdk::Key::W, BOTH);
        assert!(self.window.is_terminal_seen());
    }

    fn an_agent_is_answered_from_another_tab(&self) {
        self.begin();
        let shell = self.window.with(|data| data.desk.state.open).unwrap();
        let claude = |data: &Data| {
            let mut all = data.desk.state.launchers.iter();
            all.find(|one| one.id == "claude/claude").cloned()
        };
        // Found by the computer's shell, which takes its time on a busy one.
        self.wait("Claude Code can be started", |data| claude(data).is_some());
        let launcher = self.window.with(claude).unwrap();
        self.window.start(Program::Launcher(launcher));
        self.wait("it has its own tab", |data| {
            data.desk.state.open.is_some_and(|open| open != shell)
        });
        let agent = self.window.with(|data| data.desk.state.open).unwrap();
        self.window.open(shell);
        self.wait("it asks", |data| {
            let mut cards = data.desk.cards();
            cards.any(|card| card.session == Some(agent) && card.is_question)
        });
        self.wait("the shell is back", |data| data.desk.state.open == Some(shell));
        self.picture("question");
        let question = self.window.with(|data| data.desk.cards().next().unwrap().clone());
        assert!(question.text.contains("rm -r build"));
        self.click(&question.buttons[0].title);
        self.wait("the question is gone, and news of it is on its tab", |data| {
            let mut notices = data.desk.state.notices.iter();
            let news = notices.find(|one| one.session == Some(agent));
            data.desk.cards().next().is_none() && news.is_some_and(|news| !news.is_question)
        });
        self.window.open(agent);
        self.wait_text("it heard the answer", |text| text.contains("heard: allow"));
        self.picture("agent");
        // It may be at work, which is asked about.
        self.press(gdk::Key::W, BOTH);
        assert!(self.window.with(|data| data.question.is_some()));
        self.picture("end");
        self.press(gdk::Key::Escape, NONE);
        assert!(
            self.window
                .with(|data| data.question.is_none() && data.desk.session(agent).is_some())
        );
        self.press(gdk::Key::W, BOTH);
        self.click(words::END);
        self.wait("it is gone", |data| data.desk.session(agent).is_none());
    }

    fn another_window_has_tabs_of_its_own(&self) {
        self.begin();
        let first = self.window.with(|data| data.desk.state.open).unwrap();
        let folder = Path::new(&self.home).join("another");
        fs::create_dir_all(&folder).unwrap();
        let beginning = Beginning {
            computer: App::HERE.into(),
            folder: folder.to_string_lossy().into(),
        };
        let second = Self {
            window: Window::open_in(&local::folder(host::CHANNEL).unwrap(), Some(beginning)),
            home: self.home.clone(),
        };
        second.window.win().present();
        second.wait("it has a session", |data| data.desk.state.open.is_some());
        second.picture("another window");
        let own = second.window.with(|data| data.desk.state.open).unwrap();
        self.wait("the first sees it too", |data| data.desk.session(own).is_some());
        let tabs =
            |window: &Window| window.with(|data| data.desk.tabs().map(|tab| tab.id).collect::<Vec<_>>());
        assert_eq!(
            (tabs(&self.window), tabs(&second.window)),
            (vec![first], vec![own])
        );
        second.window.win().close();
        assert_eq!(Window::all().len(), 1);
        self.go_on(Duration::from_millis(100));
        assert!(
            self.window.with(|data| data.desk.session(own).is_some()),
            "it goes on"
        );
        self.window.app().end(own);
    }

    fn a_folder_that_is_gone_is_said(&self) {
        self.wait("the host answers", |data| data.desk.is_here());
        self.window.open_folder("/no such folder");
        let said = words::no_folder("/no such folder");
        self.wait("it is said", |data| {
            data.desk.state.message.as_ref() == Some(&said)
        });
        self.wait_for("it is on screen", || self.find(&said).is_some());
        self.window.app().dismiss_message();
    }

    fn settings_are_changed_and_kept(&self) {
        self.begin();
        self.press(gdk::Key::comma, CONTROL);
        self.wait("they are heard of", |data| data.desk.state.settings.is_some());
        self.picture("options");
        let programs = self.window.with(|data| data.desk.programs());
        assert!(programs.contains(&Program::Terminal));
        self.window.write_startup("echo typed-first".into());
        let before = self.window.with(|data| data.grid_size());
        self.click(words::CURSOR_BAR);
        self.window.change_settings(|own| own.set_font_size(20.0));
        self.press(gdk::Key::Escape, NONE);
        assert!(self.window.with(|data| data.popup.is_none()));
        let startup = |data: &Data| data.desk.state.settings.as_ref().map(|host| host.startup.clone());
        self.wait("what was written is saved", |data| {
            startup(data).as_deref() == Some("echo typed-first")
        });
        self.window.app().change_settings(SettingsChange {
            startup: Some(String::new()),
            ..SettingsChange::default()
        });
        self.wait("larger characters are fewer", |data| data.grid_size() < before);
        let kept = fs::read_to_string(local::folder(host::CHANNEL).unwrap().join("window.json")).unwrap();
        assert!(kept.contains(r#""fontSize": 20.0"#) && kept.contains(r#""cursor": "bar""#));
        assert!(
            self.window
                .with(|data| data.desk.settings.cursor == CursorShape::Bar)
        );
        self.press(gdk::Key::_0, CONTROL);
        self.wait("the usual size is back", |data| data.grid_size() == before);
    }

    fn pairing_says_why_it_cannot_be(&self) {
        self.wait("the host answers", |data| data.desk.is_here());
        self.window.pair_device();
        // The computers that run this have no Tailscale; with it there is a code.
        self.wait("there is a code, or a reason", |data| {
            data.desk.state.pairing.is_some() || data.desk.state.unreachable.is_some()
        });
        if self.window.with(|data| data.desk.state.pairing.is_none()) {
            self.picture("pair");
        }
        self.click(words::OK);
        self.window.add_computer_from("agentterm-dev://pair?nonsense");
        self.wait_for("it is asked first", || self.find(words::ADD_TITLE).is_some());
        assert!(self.window.with(|data| data.desk.state.adding.is_none()));
        self.click(words::ADD);
        self.wait("it is said that this is no link", |data| {
            data.desk
                .state
                .adding
                .as_ref()
                .is_some_and(|adding| adding.problem.is_some())
        });
        self.picture("add");
        self.click(words::CANCEL);
        assert!(self.window.with(|data| data.popup.is_none()));
    }
}

/// One after another: GTK is of one thread, and the host is one.
#[test]
#[ignore = "scripts/test-linux.sh runs it, with a host and a display of its own"]
fn the_window() {
    gtk::init().unwrap();
    app::use_style();
    let folder = local::folder(host::CHANNEL).unwrap();
    assert!(
        env::var_os("AGENTTERM_STATE_DIR").is_some(),
        "not with the user's own"
    );
    let trial = Trial {
        window: Window::open_in(&folder, None),
        home: env::var("TRIAL_HOME").unwrap(),
    };
    trial.window.win().present();
    trial.window.set_active(true);
    let scenes: [Scene; 12] = [
        (
            "a folder opens a terminal",
            Trial::a_folder_opens_a_terminal_that_is_typed_in,
        ),
        ("tabs", Trial::tabs_are_opened_and_closed),
        ("two halves", Trial::each_half_has_its_own_terminal),
        ("copying", Trial::what_is_dragged_over_is_copied),
        ("links", Trial::a_link_in_the_terminal_is_found),
        ("a plugin", Trial::a_plugin_from_a_file_shows_its_views),
        ("an agent", Trial::an_agent_is_answered_from_another_tab),
        ("another window", Trial::another_window_has_tabs_of_its_own),
        ("a folder that is gone", Trial::a_folder_that_is_gone_is_said),
        ("settings", Trial::settings_are_changed_and_kept),
        ("pairing", Trial::pairing_says_why_it_cannot_be),
        ("tabs again", Trial::tabs_are_opened_and_closed),
    ];
    for (name, scene) in scenes {
        eprintln!("- {name}");
        scene(&trial);
    }
    trial.window.win().close();
}
