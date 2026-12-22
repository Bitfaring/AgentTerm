//! The model against a whole host.
#![cfg(windows)]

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

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_host::{Config, Door, Host, Network, Reach, Shell};
use agentterm_model::{Action, App, Button, Key, Modifiers, Place, Reply, Screen, State, Status, Wants};
use agentterm_plugin_agents::Agents;
use agentterm_protocol::{
    ClientMessage, DeviceKind, Features, HostMessage, PairingLink, ServerMessage, TERMINAL,
};
use serde_json::{Value, json};

const PATIENCE: Duration = Duration::from_secs(20);

struct Test {
    folder: PathBuf,
    port: u16,
}

impl Test {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let number = NEXT.fetch_add(1, Ordering::Relaxed);
        let folder = std::env::temp_dir().join(format!("agentterm-model-{}-{number}", std::process::id()));
        let port = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        Self { folder, port }
    }

    fn host(&self) -> Host {
        self.host_on(vec![])
    }

    fn host_on(&self, networks: Vec<Box<dyn Network>>) -> Host {
        let shell = Shell {
            program: "C:\\Windows\\System32\\cmd.exe".into(),
            interactive: vec!["/k".into(), "prompt $G".into()],
            command: vec!["/c".into()],
        };
        let config = Config {
            folder: self.folder.join("host"),
            port: self.port,
            name: "Test PC".into(),
            release: "9.9".into(),
            home: "C:\\Windows".into(),
            shell,
        };
        Host::start(config, vec![Box::new(Agents::default())], networks).unwrap()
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
        state.status == Status::Connected && !state.agents.is_empty()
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

    // A second start of the app knows the computer, and finds the session as it was left.
    let session = app.state().open.unwrap();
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
    fn say(test: &Test, session: u32, event: Value) -> Self {
        let token = fs::read_to_string(test.folder.join("host/token")).unwrap();
        let identity = Identity {
            name: "agent".into(),
            kind: DeviceKind::Other,
            features: Features::new([""; 0]),
        };
        let (mut connection, events) =
            Connection::open(&test.url(), Credential::Token(token), identity).unwrap();
        connection.send(&ClientMessage::Other {
            name: "agentEvent".into(),
            body: json!({ "session": session, "event": event }),
        });
        let mut hook = Self {
            _connection: connection,
            events,
        };
        hook.wait("agentEvent");
        hook
    }

    fn asks(test: &Test, session: u32, subject: &str) -> Self {
        let state = json!({ "waiting": { "since": 5.123, "for": "permission", "text": subject } });
        Self::say(
            test,
            session,
            json!({ "asks": { "state": state, "subject": subject } }),
        )
    }

    fn wait(&mut self, wanted: &str) -> Value {
        loop {
            match self.events.recv_timeout(PATIENCE).unwrap() {
                Event::Message(HostMessage::Other { name, body }) if name == wanted => return body,
                Event::Closed => panic!("{wanted} never came"),
                _ => {}
            }
        }
    }
}

#[test]
fn an_agent_is_answered_from_afar() {
    let test = Test::new();
    let _host = test.host();
    let app = test.app();
    app.pair(&test.link());
    wait(&app, "the connection", |state| state.status == Status::Connected);
    app.create(None, None, None);
    let session = wait(&app, "the session", |state| state.open.is_some())
        .open
        .unwrap();

    // Two tools ask at once: one question after the other, each with its own answer.
    let mut first = Hook::asks(&test, session, "rm a");
    let mut second = Hook::asks(&test, session, "rm b");
    let state = wait(&app, "the question", |state| !state.attention.is_empty());
    let asked = &state.attention[0];
    assert_eq!(
        (asked.wants, asked.text.as_str(), asked.can_allow),
        (Wants::Permission, "rm a", true)
    );
    assert!(app.reply(session, asked.since, &Reply::Allow(true)));
    assert_eq!(first.wait("agentAnswer"), json!({ "reply": { "allow": true } }));
    let state = wait(&app, "the next question", |state| {
        state.attention.first().is_some_and(|asked| asked.text == "rm b")
    });

    // An answer that comes late reaches nobody.
    app.reply(session, 5.123, &Reply::Allow(true));
    let refused = wait(&app, "the refusal", |state| state.message.is_some());
    assert!(refused.message.unwrap().contains("does not wait"));
    assert_eq!(refused.attention, state.attention);

    // Another tool's end does not answer it, and its own does, as when the user answered there.
    Hook::say(&test, session, json!({ "works": { "after": "rm a" } }));
    assert_eq!(app.state().attention.len(), 1);
    Hook::say(&test, session, json!({ "works": { "after": "rm b" } }));
    assert_eq!(second.wait("agentAnswer"), json!({}));
    wait(&app, "the work", |state| state.attention.is_empty());

    // Typing in the session answers too.
    let mut third = Hook::asks(&test, session, "rm c");
    wait(&app, "the third question", |state| !state.attention.is_empty());
    app.key(Key::Enter, Modifiers::default());
    assert_eq!(third.wait("agentAnswer"), json!({}));
    wait(&app, "the work", |state| state.attention.is_empty());
}

#[test]
fn what_an_agent_said_last_is_news_until_it_is_seen() {
    let test = Test::new();
    let _host = test.host();
    let app = test.app();
    app.pair(&test.link());
    wait(&app, "the connection", |state| state.status == Status::Connected);
    app.create(None, None, None);
    let session = wait(&app, "the session", |state| state.open.is_some())
        .open
        .unwrap();
    let now = || {
        let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
        since.unwrap().as_secs_f64()
    };
    let done = |since: f64| json!({ "is": { "done": { "since": since, "said": "Done." } } });

    Hook::say(&test, session, done(now()));
    let state = wait(&app, "the end", |state| !state.attention.is_empty());
    assert_eq!(state.attention[0].wants, Wants::Nothing);
    app.set_in_front(true);
    assert_eq!(app.state().attention, []);
    app.set_in_front(false);
    assert_eq!(app.state().attention, []);

    // It is answered with a text, which is typed and sent.
    Hook::say(&test, session, done(now()));
    let since = wait(&app, "the next end", |state| !state.attention.is_empty()).attention[0].since;
    app.reply(session, since, &Reply::Text("echo from^ afar".into()));
    let mut screen = Screen::new().unwrap();
    wait_shown(&app, &mut screen, "from afar");
    wait(&app, "the work", |state| state.attention.is_empty());

    Hook::say(&test, session, done(now() - 3600.0));
    let is_told = |state: &State| {
        let session = state.sessions.iter().find(|known| known.id == session);
        session.is_some_and(|session| session.extra["agentState"]["done"].is_object())
    };
    assert_eq!(wait(&app, "the old end", is_told).attention, []);
}

/// Only the computer's own programs speak for its agents.
#[test]
fn a_paired_device_cannot_speak_for_an_agent() {
    let test = Test::new();
    let _host = test.host();
    let link = PairingLink::parse(&test.link()).unwrap();
    let identity = Identity {
        name: "Phone".into(),
        kind: DeviceKind::Android,
        features: Features::new([TERMINAL]),
    };
    let app = test.app_here();
    wait(&app, "the connection", |state| state.status == Status::Connected);
    app.create(None, None, None);
    let session = wait(&app, "the session", |state| state.open.is_some())
        .open
        .unwrap();
    let (mut phone, events) = Connection::open(&link.url, Credential::Code(link.code), identity).unwrap();
    let state = json!({ "waiting": { "since": 1.0, "for": "permission", "text": "x" } });
    phone.send(&ClientMessage::Other {
        name: "agentEvent".into(),
        body: json!({ "session": session, "event": { "asks": { "state": state, "subject": "x" } } }),
    });
    // What it asks next is answered, so the first was taken by then.
    phone.send(&ClientMessage::ListDirectory { path: None });
    events.iter().find(|event| {
        matches!(
            event,
            Event::Message(HostMessage::Core(ServerMessage::Directory { .. }))
        )
    });
    // Of what was changed for all, the window hears before of what it asks for itself.
    app.list_directory(None);
    assert_eq!(
        wait(&app, "the folder", |state| state.directory.is_some()).attention,
        []
    );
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
    app.pair("https://example.com");
    assert_eq!(
        app.state().message.as_deref(),
        Some("That is not an AgentTerm pairing link.")
    );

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
    let state = wait(&second, "the refusal", |state| state.message.is_some());
    assert_eq!(state.message.as_deref(), Some("invalid pairing code"));
    let state = wait(&second, "the end", |state| state.status == Status::Idle);
    assert!(state.computers.is_empty());

    app.forget(&app.state().computers[0].id);
    assert!(test.app().state().computers.is_empty());
}

/// Says the host is reached where it is anyway.
struct Loopback;

impl Network for Loopback {
    fn name(&self) -> &str {
        "loopback"
    }

    fn run(self: Box<Self>, door: Door) {
        let url = format!("ws://127.0.0.1:{}", door.port());
        _ = door.report(Reach::Ready { url });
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
    let _host = test.host_on(vec![Box::new(Loopback)]);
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
