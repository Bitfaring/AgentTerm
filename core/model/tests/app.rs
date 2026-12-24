//! The model against a whole host.

#[path = "../../host/tests/system/mod.rs"]
mod system;

use std::{
    fs,
    net::{Ipv4Addr, Shutdown, TcpListener, TcpStream},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU32, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

use agentterm_agent_kit::{Agent, AgentPlugin, Event as Said, Reply, Start, State as Doing, Wants};
use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_host::{Config, Host, Included};
use agentterm_model::{Action, App, Button, Key, Modifiers, Place, Screen, Side, State, Status};
use agentterm_plugin::{Event as Told, Plugin, ui};
use agentterm_protocol::{
    ClientMessage, DeviceKind, Features, HostMessage, PairingLink, ServerMessage, SettingsChange, TERMINAL,
};
use serde_json::{Value, json};

const PATIENCE: Duration = Duration::from_secs(20);

/// An agent that is a shell, whose hooks say what the test wants.
struct Pretender;

#[cfg(windows)]
const PRETENDER: &str = r#"{
    "id": "pretender", "name": "Pretender", "version": "1", "needs": { "commands": ["cmd"], "run": ["cmd"] }
}"#;
#[cfg(unix)]
const PRETENDER: &str = r#"{
    "id": "pretender", "name": "Pretender", "version": "1", "needs": { "commands": ["sh"], "run": ["sh"] }
}"#;
const PRETEND: &str = if cfg!(windows) {
    "cmd /k prompt $G"
} else {
    "sh -i"
};

impl Agent for Pretender {
    const COMMAND: &'static str = if cfg!(windows) { "cmd" } else { "sh" };
    const NAME: &'static str = "Pretender";
    const COLOR: ui::Color = ui::Color::Green;
    const ANSWERS: bool = true;

    fn arguments(_start: &Start) -> Result<Vec<String>, String> {
        Ok(Vec::new())
    }

    fn read(now: f64, input: &Value) -> Option<Said> {
        if let Some(asked) = input["asks"].as_str() {
            return Some(Said::Asks {
                state: Doing::waiting(now, Wants::Permission, asked, Vec::new()),
                subject: asked.into(),
            });
        }
        if let Some(age) = input["done"].as_f64() {
            return Some(Said::Is(Doing::done(now - age, Some("Done."))));
        }
        let after = input["works"].as_str().map(Into::into);
        Some(Said::Works { after })
    }

    fn answer(input: &Value, reply: &Reply) -> Option<Value> {
        Some(json!(format!("{} {reply:?}", input["asks"])))
    }
}

/// Says beside which session it is shown, and what is written in it.
struct Beside(agentterm_plugin::Host);

const BESIDE: &str = r#"{
    "id": "beside", "name": "Beside", "version": "1",
    "views": [{ "id": "it", "title": "Beside", "area": "right" }]
}"#;

impl Plugin for Beside {
    fn start(host: agentterm_plugin::Host) -> Self {
        Self(host)
    }
    fn on_event(&mut self, event: Told) {
        let (pane, text) = match event {
            Told::Shown(shown) => (
                shown.pane,
                format!("{:?}", shown.session.map(|session| session.id)),
            ),
            Told::Action(action) => (action.pane, action.input("text").to_owned()),
            _ => return,
        };
        self.0
            .show(pane, ui::Content(vec![ui::Part::Text { text, color: None }]));
    }
}

/// A program that is being started on Unix has, until it runs, all that is open here: also a port that
/// another test lets go of and takes again. So there they go one after another.
#[cfg(unix)]
static ALONE: std::sync::Mutex<()> = std::sync::Mutex::new(());

struct Test {
    folder: PathBuf,
    port: u16,
    #[cfg(unix)]
    _alone: std::sync::MutexGuard<'static, ()>,
}

impl Test {
    fn new() -> Self {
        // One that failed is no reason for the others to.
        #[cfg(unix)]
        let alone = ALONE.lock().unwrap_or_else(|failed| failed.into_inner());
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let number = NEXT.fetch_add(1, Ordering::Relaxed);
        let folder = std::env::temp_dir().join(format!("agentterm-model-{}-{number}", std::process::id()));
        let port = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        Self {
            folder,
            port,
            #[cfg(unix)]
            _alone: alone,
        }
    }

    fn host(&self) -> Host {
        self.host_on(Vec::new())
    }

    fn host_on(&self, mut plugins: Vec<Included>) -> Host {
        plugins.push(Included::native::<AgentPlugin<Pretender>>(PRETENDER));
        plugins.push(Included::native::<Beside>(BESIDE));
        let config = Config {
            folder: self.folder.join("host"),
            port: self.port,
            name: "Test PC".into(),
            release: "9.9".into(),
            home: system::HOME.into(),
            shells: vec![system::shell()],
            plugins,
            market: None,
            hook: None,
        };
        Host::start(config).unwrap()
    }

    fn app(&self) -> App {
        App::new(
            self.folder.join("phone"),
            "Pixel".into(),
            DeviceKind::Android,
            |_| {},
        )
    }

    /// The app of the computer the host is on.
    fn app_here(&self) -> App {
        let (url, token) = (self.url(), self.folder.join("host/token"));
        let here = move || Ok((url.clone(), fs::read_to_string(&token)?));
        let folder = self.folder.join("window");
        let app = App::on_a_host(
            folder,
            "Test PC".into(),
            DeviceKind::Windows,
            Some(Box::new(here)),
            |_| {},
        );
        app.connect(App::HERE);
        app
    }

    fn url(&self) -> String {
        format!("ws://127.0.0.1:{}", self.port)
    }

    fn link(&self) -> String {
        let token = fs::read_to_string(self.folder.join("host/token")).unwrap();
        let identity = Identity {
            name: "PC".into(),
            kind: DeviceKind::Windows,
            features: Features::new([TERMINAL]),
        };
        let (mut owner, events) = Connection::open(&self.url(), Credential::Token(token), identity).unwrap();
        owner.send(&ClientMessage::CreatePairingCode);
        let code = events.iter().find_map(|event| match event {
            Event::Message(HostMessage::Core(ServerMessage::PairingCode { code, .. })) => Some(code),
            _ => None,
        });
        PairingLink {
            url: self.url(),
            code: code.unwrap(),
            name: "Test PC".into(),
        }
        .to_url(agentterm_protocol::Channel::Dev)
    }
}

impl Drop for Test {
    fn drop(&mut self) {
        _ = fs::remove_dir_all(&self.folder);
    }
}

fn wait(app: &App, what: &str, wanted: impl Fn(&State) -> bool) -> State {
    let deadline = Instant::now() + PATIENCE;
    loop {
        let state = app.state();
        if wanted(&state) {
            return state;
        }
        assert!(Instant::now() < deadline, "{what} never came: {state:?}");
        thread::sleep(Duration::from_millis(5));
    }
}

fn wait_shown(app: &App, screen: &mut Screen, text: &str) {
    let deadline = Instant::now() + PATIENCE;
    loop {
        app.draw(screen);
        let shown: String = screen
            .cells
            .iter()
            .map(|c| char::from_u32(c.codepoint.max(32)).unwrap())
            .collect();
        if shown.contains(text) {
            return;
        }
        assert!(
            Instant::now() < deadline,
            "{text:?} is not shown: {}",
            shown.trim_end()
        );
        thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn from_pairing_to_a_session_that_outlives_the_connection() {
    let test = Test::new();
    let host = test.host();
    let app = test.app();
    app.resize(60, 20);
    app.pair(&test.link());
    let state = wait(&app, "the connection", |state| {
        state.status == Status::Connected && !state.launchers.is_empty()
    });
    assert_eq!(
        (state.computers.len(), state.computers[0].name.as_str()),
        (1, "Test PC")
    );
    assert_eq!(state.current.as_deref(), Some(state.computers[0].id.as_str()));
    assert!(!serde_json::to_string(&state).unwrap().contains("token"));

    app.create(None, None, None);
    wait(&app, "the session", |state| state.open.is_some() && state.is_ours);
    let mut screen = Screen::new().unwrap();
    wait_shown(&app, &mut screen, ">");
    assert_eq!(screen.cols, 60);
    app.text("echo chào bạn", Modifiers::default());
    app.key(Key::Enter, Modifiers::default());
    wait_shown(&app, &mut screen, "chào bạn");

    // One that is started beside it starts where it is.
    let session = app.state().open.unwrap();
    app.text(&format!("cd {}", system::INNER), Modifiers::default());
    app.key(Key::Enter, Modifiers::default());
    let is_there = |cwd: &str| cwd == system::inner();
    wait(&app, "the other folder", |state| {
        state.sessions.iter().any(|s| is_there(&s.cwd))
    });
    app.create(None, None, None);
    app.resize(70, 25);
    let state = wait(&app, "the session beside it", |state| {
        state.sessions.len() == 2 && state.open != Some(session)
    });
    // The window became another size while it was on its way.
    let deadline = Instant::now() + PATIENCE;
    while screen.cols != 70 {
        assert!(Instant::now() < deadline, "it stays {} wide", screen.cols);
        thread::sleep(Duration::from_millis(20));
        app.draw(&mut screen);
    }
    assert!(state.sessions.iter().all(|s| is_there(&s.cwd)));
    app.end(state.open.unwrap());
    wait(&app, "its end", |state| state.sessions.len() == 1);
    app.open(session);
    wait(&app, "the first", |state| state.open == Some(session));

    // A second start of the app knows the computer, and finds the session as it was left.
    app.disconnect();
    assert_eq!(app.state().status, Status::Idle);
    let app = test.app();
    app.resize(40, 15);
    app.connect(&app.state().computers[0].id);
    wait(&app, "the session of before", |state| {
        state.sessions.iter().any(|s| s.id == session)
    });
    app.open(session);
    wait_shown(&app, &mut screen, "chào bạn");

    app.end(session);
    wait(&app, "its end", |state| {
        state.open.is_none() && state.sessions.is_empty()
    });
    drop(host);
    wait(&app, "the loss", |state| state.status == Status::Connecting);
    let _host = test.host();
    wait(&app, "the way back", |state| state.status == Status::Connected);
}

/// Stands in for the program an agent runs to say what it does.
struct Hook {
    /// Open for as long as it waits.
    _connection: Connection,
    events: std::sync::mpsc::Receiver<Event>,
}

impl Hook {
    fn say(test: &Test, session: u32, input: &Value) -> Self {
        let token = fs::read_to_string(test.folder.join("host/token")).unwrap();
        let identity = Identity {
            name: "hook".into(),
            kind: DeviceKind::Other,
            features: Features::new([ui::PLUGINS]),
        };
        let (mut connection, events) =
            Connection::open(&test.url(), Credential::Token(token), identity).unwrap();
        let (name, body) = ui::FromClient::PluginHook {
            plugin: "pretender".into(),
            session: Some(session),
            args: Vec::new(),
            input: input.to_string(),
        }
        .into_named();
        connection.send(&ClientMessage::Other { name, body });
        Self {
            _connection: connection,
            events,
        }
    }

    fn asks(test: &Test, session: u32, subject: &str) -> Self {
        Self::say(test, session, &json!({ "asks": subject }))
    }

    fn answer(&mut self) -> Option<String> {
        loop {
            if let Event::Message(HostMessage::Other { name, body }) =
                self.events.recv_timeout(PATIENCE).unwrap()
                && let Some(ui::FromHost::HookAnswer { output }) = ui::FromHost::read(&name, body)
            {
                return output;
            }
        }
    }
}

fn pretend(test: &Test) -> (App, u32) {
    let app = test.app();
    app.pair(&test.link());
    wait(&app, "the connection", |state| state.status == Status::Connected);
    app.create(Some(PRETEND), None, None);
    let state = wait(&app, "the session", |state| state.open.is_some());
    assert!(state.sessions[0].look().is_some_and(|look| look.is_careful));
    (app, state.open.unwrap())
}

#[test]
fn an_agent_is_answered_from_afar() {
    let test = Test::new();
    let _host = test.host();
    let (app, session) = pretend(&test);

    // Two tools ask at once: one question after the other, each with its own answer.
    let mut first = Hook::asks(&test, session, "rm a");
    let state = wait(&app, "the question", |state| !state.notices.is_empty());
    let mut second = Hook::asks(&test, session, "rm b");
    let asked = &state.notices[0];
    assert_eq!((asked.is_question, asked.text.as_str()), (true, "rm a"));
    assert_eq!(asked.buttons[0].title, "Allow");
    assert!(app.answer(&asked.id, Some("allow"), None));
    assert_eq!(first.answer().as_deref(), Some(r#""\"rm a\" Allow(true)""#));
    let next = wait(&app, "the next question", |state| {
        state.notices.first().is_some_and(|asked| asked.text == "rm b")
    });

    // An answer that comes late reaches nobody.
    app.answer(&asked.id, Some("allow"), None);
    let refused = wait(&app, "the refusal", |state| state.message.is_some());
    assert!(refused.message.unwrap().contains("does not wait"));
    assert_eq!(refused.notices, next.notices);

    // Another tool's end does not answer it, and its own does, as when the user answered there.
    Hook::say(&test, session, &json!({ "works": "rm a" })).answer();
    assert_eq!(app.state().notices.len(), 1);
    Hook::say(&test, session, &json!({ "works": "rm b" })).answer();
    assert_eq!(second.answer(), None);
    let state = wait(&app, "the work", |state| state.notices.is_empty());
    assert!(state.sessions[0].look().unwrap().is_busy);

    // Typing in the session answers too.
    let mut third = Hook::asks(&test, session, "rm c");
    wait(&app, "the third question", |state| !state.notices.is_empty());
    app.key(Key::Enter, Modifiers::default());
    assert_eq!(third.answer(), None);
    wait(&app, "the work", |state| state.notices.is_empty());

    // More than a notification shows is not agreed to from one.
    let _long = Hook::asks(&test, session, &"rm it; ".repeat(60));
    let state = wait(&app, "the long question", |state| !state.notices.is_empty());
    let titles: Vec<_> = state.notices[0]
        .buttons
        .iter()
        .map(|button| button.title.as_str())
        .collect();
    assert_eq!(titles, ["Deny"]);

    // On screen it is asked there. Who leaves without an answer is still asked.
    app.set_in_front(true);
    let looked_at = app.state();
    assert_eq!(looked_at.notices, []);
    assert_eq!(looked_at.asked, state.notices);
    app.close();
    assert_eq!(app.state().notices, state.notices);
    assert_eq!(app.state().asked, []);
}

#[test]
fn what_an_agent_said_last_is_news_until_it_is_seen() {
    let test = Test::new();
    let _host = test.host();
    let (app, session) = pretend(&test);
    let done = |age: f64| json!({ "done": age });

    Hook::say(&test, session, &done(0.0)).answer();
    let state = wait(&app, "the end", |state| !state.notices.is_empty());
    assert!(!state.notices[0].is_question);
    app.set_in_front(true);
    assert_eq!(app.state().notices, []);
    app.set_in_front(false);
    assert_eq!(app.state().notices, []);

    // It is answered with a text, which is typed and sent.
    Hook::say(&test, session, &done(0.0)).answer();
    let notice = wait(&app, "the next end", |state| !state.notices.is_empty()).notices[0]
        .id
        .clone();
    app.answer(&notice, None, Some("from afar"));
    let mut screen = Screen::new().unwrap();
    wait_shown(&app, &mut screen, "from afar");
    wait(&app, "the work", |state| state.notices.is_empty());

    Hook::say(&test, session, &done(3600.0)).answer();
    let is_told = |state: &State| !state.sessions[0].look().unwrap().is_busy;
    assert_eq!(wait(&app, "the old end", is_told).notices, []);
}

#[test]
fn a_view_follows_the_session_on_screen_and_the_connection() {
    let test = Test::new();
    let host = test.host();
    let app = test.app();
    app.pair(&test.link());
    let says = |text: &str| {
        let part = ui::Part::Text {
            text: text.into(),
            color: None,
        };
        let wanted = ui::Content(vec![part]);
        wait(&app, text, |state| {
            state.contents.get("beside/it") == Some(&wanted)
        });
    };
    app.show_views(&["beside/it".into(), "gone/view".into()]);
    says("None");
    app.create(None, None, None);
    says("Some(1)");
    let written = serde_json::Map::from_iter([("text".into(), json!("hello"))]);
    app.act("beside/it", "say", None, written);
    says("hello");
    app.create(None, None, None);
    says("Some(2)");

    drop(host);
    wait(&app, "the loss", |state| state.status == Status::Connecting);
    let _host = test.host();
    says("None");
    app.show_views(&[]);
    wait(&app, "nothing", |state| state.contents.is_empty());
    assert_eq!(app.state().message, None);
}

/// Stands between the app and the host, and can cut every connection.
struct Relay {
    port: u16,
    /// The app's and the host's side of each connection so far.
    sockets: Arc<Mutex<Vec<(TcpStream, TcpStream)>>>,
}

impl Relay {
    fn to(host: u16) -> Self {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let sockets = Arc::new(Mutex::new(Vec::new()));
        let kept = sockets.clone();
        thread::spawn(move || {
            for from in listener.incoming().flatten() {
                let to = TcpStream::connect((Ipv4Addr::LOCALHOST, host)).unwrap();
                for (mut from, mut to) in [(&from, &to), (&to, &from)]
                    .map(|(a, b)| (a.try_clone().unwrap(), b.try_clone().unwrap()))
                {
                    thread::spawn(move || std::io::copy(&mut from, &mut to));
                }
                kept.lock().unwrap().push((from, to));
            }
        });
        Self { port, sockets }
    }

    /// The app loses its connection. The host learns of it only when `tells_host`.
    fn cut(&self, tells_host: bool) {
        for (app, host) in self.sockets.lock().unwrap().iter() {
            _ = app.shutdown(Shutdown::Both);
            if tells_host {
                _ = host.shutdown(Shutdown::Both);
            }
        }
    }

    fn connections(&self) -> usize {
        self.sockets.lock().unwrap().len()
    }
}

#[test]
fn two_sessions_are_on_screen_at_once() {
    let test = Test::new();
    let host = test.host();
    let app = test.app();
    app.pair(&test.link());
    wait(&app, "the connection", |state| state.status == Status::Connected);
    let halves = Side::BOTH.map(|side| app.on(side));
    let mut screens = [Screen::new().unwrap(), Screen::new().unwrap()];
    for (half, (cols, text)) in halves.iter().zip([(60, "left"), (50, "right")]) {
        half.resize(cols, 20);
        half.create(None, None, None);
        half.set_in_front(true);
        let side = Side::BOTH[usize::from(cols == 50)];
        wait(&app, "its session", |state| {
            state.on(side).open.is_some() && state.on(side).is_ours
        });
        wait_shown(half, &mut screens[side as usize], ">");
        half.text(&format!("echo {text}-{text}"), Modifiers::default());
        half.key(Key::Enter, Modifiers::default());
    }
    for (half, (screen, text)) in halves
        .iter()
        .zip(screens.iter_mut().zip(["left-left", "right-right"]))
    {
        wait_shown(half, screen, text);
    }
    assert_eq!(screens.each_ref().map(|screen| screen.cols), [60, 50]);
    let state = app.state();
    let (first, second) = (state.open.unwrap(), state.beside.open.unwrap());
    app.turn_to(Side::Second);
    let state = app.state();
    assert_eq!((state.open, state.beside.open), (Some(second), Some(first)));

    // Both go on after the connection was lost.
    drop(host);
    wait(&app, "that it is lost", |state| {
        state.status == Status::Connecting
    });
    let _host = test.host();
    wait(&app, "that both are gone with the host", |state| {
        state.status == Status::Connected && state.open.is_none() && state.beside.open.is_none()
    });
}

#[test]
fn the_size_is_ours_again_after_the_connection_was_lost() {
    let test = Test::new();
    let _host = test.host();
    let relay = Relay::to(test.port);
    let app = test.app();
    app.resize(50, 20);
    app.pair(
        &test
            .link()
            .replace(&test.port.to_string(), &relay.port.to_string()),
    );
    wait(&app, "the connection", |state| state.status == Status::Connected);
    app.create(None, None, None);
    wait(&app, "the session", |state| state.is_ours);
    app.text("x", Modifiers::default());
    let mut screen = Screen::new().unwrap();
    wait_shown(&app, &mut screen, ">x");

    for tells_host in [true, false] {
        let before = relay.connections();
        relay.cut(tells_host);
        wait(&app, "another connection", |_| relay.connections() > before);
        wait(&app, "the size", |state| state.is_ours);
    }
    app.resize(90, 12);
    let deadline = Instant::now() + PATIENCE;
    while screen.cols != 90 {
        assert!(Instant::now() < deadline, "still {} columns", screen.cols);
        thread::sleep(Duration::from_millis(5));
        app.draw(&mut screen);
    }

    // Put away and opened again, as nobody else uses it.
    let session = app.state().open.unwrap();
    app.close();
    app.resize(44, 18);
    app.open(session);
    wait(&app, "the size once more", |state| state.is_ours);
}

#[test]
fn what_does_not_work_is_said() {
    let test = Test::new();
    let app = test.app();
    let problem = |state: &State| state.adding.as_ref().and_then(|adding| adding.problem.clone());
    app.pair("https://example.com");
    assert!(problem(&app.state()).unwrap().contains("not a pairing link"));
    app.cancel_pair();
    assert_eq!(app.state().adding, None);

    let _host = test.host();
    let link = test.link();
    app.pair(&link);
    wait(&app, "the connection", |state| state.status == Status::Connected);
    let second = App::new(
        test.folder.join("other"),
        "Other".into(),
        DeviceKind::Android,
        |_| {},
    );
    second.pair(&link);
    let state = wait(&second, "the refusal", |state| problem(state).is_some());
    assert!(problem(&state).unwrap().contains("already used"));
    assert!(state.computers.is_empty() && state.status == Status::Idle);

    // The computer in use stays while another is tried in vain.
    app.pair(&link);
    let state = wait(&app, "the refusal", |state| problem(state).is_some());
    assert_eq!(state.status, Status::Connected);
    assert!(state.current.is_some() && state.computers.len() == 1);
    app.pair(&test.link());
    let current = state.current.clone();
    let state = wait(&app, "the other pairing", |state| state.current != current);
    assert_eq!(state.adding, None);

    app.forget(&app.state().computers[0].id);
    assert!(test.app().state().computers.is_empty());
}

#[test]
fn a_folder_is_looked_for_and_worked_in() {
    let test = Test::new();
    let _host = test.host();
    let owner = test.app_here();
    let state = wait(&owner, "how it starts shells", |state| state.settings.is_some());
    assert_eq!(state.settings.unwrap().shells, [system::SHELL]);

    let app = test.app();
    app.pair(&test.link());
    wait(&app, "the connection", |state| state.status == Status::Connected);
    assert_eq!(app.state().settings, None, "only its owner's");
    app.list_folders(None);
    let state = wait(&app, "the folders", |state| state.listing.is_some());
    let listing = state.listing.unwrap();
    assert_eq!(listing.path, system::HOME);
    let folder = listing.path_of(system::INNER);
    app.create(None, None, Some(&folder));
    let state = wait(&app, "the session", |state| state.open.is_some());
    assert_eq!(state.sessions[0].cwd, folder);
    app.end_listing();
    assert_eq!(app.state().listing, None);

    app.create(None, None, Some(&format!("{}/no such folder", system::HOME)));
    let state = wait(&app, "the refusal", |state| state.message.is_some());
    assert!(state.message.unwrap().contains("There is no folder"));
    assert_eq!(state.sessions.len(), 1);
    app.change_settings(SettingsChange {
        startup: Some("whoami".into()),
        ..Default::default()
    });
    let state = wait(&app, "the other refusal", |state| {
        state.message.as_deref() == Some("not allowed")
    });
    assert_eq!(state.status, Status::Connected);
}

/// Says the host is reached where it is anyway.
struct Loopback;

const LOOPBACK: &str =
    r#"{ "id": "loopback", "name": "Loopback", "version": "1", "needs": { "network": true } }"#;

impl Plugin for Loopback {
    fn start(host: agentterm_plugin::Host) -> Self {
        let port = host.listen("127.0.0.1:0");
        host.set_reach(port.map(|port| format!("ws://127.0.0.1:{port}")));
        Self
    }
}

#[test]
fn the_app_of_the_computer_itself_pairs_another_device() {
    let test = Test::new();
    // The window may be there before its host is.
    let window = test.app_here();
    wait(&window, "word of the missing host", |state| {
        state.message.is_some()
    });
    let _host = test.host_on(vec![Included::native::<Loopback>(LOOPBACK)]);
    let state = wait(&window, "the host", |state| state.status == Status::Connected);
    assert!(state.message.is_none() && state.computers[0].is_here);

    let link = loop {
        window.start_pairing();
        let state = wait(&window, "a code", |state| {
            state.pairing.is_some() || state.unreachable.is_some()
        });
        if let Some(pairing) = state.pairing {
            assert!(!format!("{pairing:?}").contains(&pairing.link.code));
            break pairing.link;
        }
        thread::sleep(Duration::from_millis(20));
    };
    let phone = test.app();
    phone.pair(&link.to_url(agentterm_protocol::Channel::Dev));
    let state = wait(&window, "the phone", |state| state.paired.is_some());
    assert_eq!(state.paired.as_deref(), Some("Pixel"));
    assert!(state.pairing.is_none());

    wait(&phone, "the connection", |state| {
        state.status == Status::Connected
    });
    window.remove_device(&state.devices[0].id);
    wait(&window, "the empty list", |state| state.devices.is_empty());
    wait(&phone, "word of it", |state| {
        state
            .message
            .as_deref()
            .is_some_and(|text| text.contains("Pair it again"))
    });
}

#[test]
fn text_is_selected_until_something_is_typed() {
    let test = Test::new();
    let _host = test.host();
    let app = test.app_here();
    app.resize(60, 20);
    wait(&app, "the host", |state| state.status == Status::Connected);
    app.create(None, None, None);
    let mut screen = Screen::new().unwrap();
    wait_shown(&app, &mut screen, ">");
    app.text("echo one two", Modifiers::default());
    app.key(Key::Enter, Modifiers::default());
    wait_shown(&app, &mut screen, "one two  ");
    let line: String = screen
        .cells
        .iter()
        .map(|c| char::from_u32(c.codepoint.max(32)).unwrap())
        .collect();
    let row = line
        .as_bytes()
        .chunks(60)
        .position(|row| row.starts_with(b"one two"))
        .unwrap();
    let place = |x: f64| Place {
        x: x * 8.0,
        y: (row as f64 + 0.5) * 16.0,
        cell_width: 8.0,
        cell_height: 16.0,
    };
    let at = Duration::from_secs(60);
    let none = Modifiers::default();
    app.mouse(Action::Press, Some(Button::Left), place(0.1), none, at);
    app.mouse(Action::Move, None, place(6.9), none, at);
    app.mouse(Action::Release, Some(Button::Left), place(6.9), none, at);
    app.mouse(Action::Move, None, place(1.0), none, at);
    assert_eq!(app.selected_text().as_deref(), Some("one two"));
    app.text("x", none);
    assert_eq!(app.selected_text(), None);
}
