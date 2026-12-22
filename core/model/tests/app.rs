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
use agentterm_host::{Config, Host, Shell};
use agentterm_model::{App, Key, Modifiers, Screen, State, Status};
use agentterm_plugin_agents::Agents;
use agentterm_protocol::{
    ClientMessage, DeviceKind, Features, HostMessage, PairingLink, ServerMessage, TERMINAL,
};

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
        Host::start(config, vec![Box::new(Agents::default())], vec![]).unwrap()
    }

    fn app(&self) -> App {
        App::new(
            self.folder.join("phone"),
            "Pixel".into(),
            DeviceKind::Android,
            |_| {},
        )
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
