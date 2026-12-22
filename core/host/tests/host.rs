//! A whole host with real programs, on a port and in a folder of its own.
#![cfg(windows)]

use std::{
    fs,
    io::Write,
    net::{Ipv4Addr, SocketAddr, TcpListener, TcpStream},
    path::PathBuf,
    sync::{
        atomic::{AtomicU32, Ordering},
        mpsc::Receiver,
    },
    time::{Duration, Instant},
};

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_host::{Area, ClientId, Config, Core, Door, Host, Network, Plugin, Reach, Shell, View};
use agentterm_protocol::{
    ClientMessage, CreateRequest, DeviceKind, Features, Frame, FrameKind, HostMessage, ServerMessage,
    SessionId, TERMINAL, TermSize,
};
use agentterm_websocket::{self as websocket, Message, Reader, Role};
use serde_json::{Map, Value, json};

const PATIENCE: Duration = Duration::from_secs(30);
const WINDOW: TermSize = TermSize { cols: 100, rows: 30 };
const PHONE: TermSize = TermSize { cols: 50, rows: 20 };

struct TestHost {
    folder: PathBuf,
    port: u16,
    /// Where a tunnel lets devices in.
    tunnel: SocketAddr,
    host: Option<Host>,
}

/// Lets devices in on another port of this computer, as a tunnel's program does.
struct Tunnel(SocketAddr);

impl Network for Tunnel {
    fn name(&self) -> &str {
        "tunnel"
    }
    fn run(self: Box<Self>, door: Door) {
        let reach = match door.listen(self.0) {
            Ok(_) => Reach::Ready {
                url: "wss://pc.example.com".into(),
            },
            Err(error) => Reach::Unavailable {
                reason: error.to_string(),
            },
        };
        _ = door.report(reach);
    }
}

/// Says what it is sent, and marks the sessions it sees start.
struct Echo;

impl Plugin for Echo {
    fn features(&self) -> Vec<String> {
        vec!["echo".into()]
    }
    fn messages(&self) -> Vec<String> {
        vec!["echo".into()]
    }
    fn views(&self) -> Vec<View> {
        vec![View {
            id: "echo.list".into(),
            title: "Echo".into(),
            area: Area::Left,
        }]
    }
    fn on_message(&mut self, core: &mut Core, client: ClientId, name: &str, body: Value) {
        let name = name.to_owned();
        core.background(
            move || body,
            move |core, body| core.send_named(client, &name, body),
        );
    }
    fn on_session_start(&mut self, core: &mut Core, session: SessionId) {
        core.describe(session, "echo", Some(json!("seen")));
    }
}

impl TestHost {
    fn start() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let number = NEXT.fetch_add(1, Ordering::Relaxed);
        let folder = std::env::temp_dir().join(format!("agentterm-test-{}-{number}", std::process::id()));
        let tunnel = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
            .unwrap()
            .local_addr()
            .unwrap();
        let config = Config {
            folder: folder.clone(),
            port: 0,
            name: "Test PC".into(),
            release: "9.9".into(),
            home: "C:\\Windows".into(),
            shell: Shell {
                program: "C:\\Windows\\System32\\cmd.exe".into(),
                interactive: vec!["/k".into(), "prompt $G".into()],
                command: vec!["/c".into()],
            },
        };
        let host = Host::start(config, vec![Box::new(Echo)], vec![Box::new(Tunnel(tunnel))]).unwrap();
        Self {
            folder,
            port: host.port(),
            tunnel,
            host: Some(host),
        }
    }

    fn token(&self) -> String {
        fs::read_to_string(self.folder.join("token")).unwrap()
    }

    fn owner(&self) -> Client {
        Client::open(
            &format!("ws://127.0.0.1:{}", self.port),
            Credential::Token(self.token()),
            "Window",
        )
    }

    fn through_tunnel(&self, credential: Credential) -> Client {
        Client::open(&format!("ws://{}", self.tunnel), credential, "Phone")
    }

    fn pair_phone(&self, owner: &mut Client) -> (Client, String, String) {
        owner.connection.send(&ClientMessage::CreatePairingCode);
        let code = owner.wait(|message| match message {
            ServerMessage::PairingCode { code, .. } => Some(code.clone()),
            _ => None,
        });
        let mut phone = self.through_tunnel(Credential::Code(code));
        let (id, token) = phone.wait(|message| match message {
            ServerMessage::Paired { device, token } => Some((device.clone(), token.clone())),
            _ => None,
        });
        (phone, id, token)
    }
}

impl Drop for TestHost {
    fn drop(&mut self) {
        self.host = None;
        _ = fs::remove_dir_all(&self.folder);
    }
}

struct Client {
    connection: Connection,
    events: Receiver<Event>,
    seen: String,
}

impl Client {
    fn open(url: &str, credential: Credential, name: &str) -> Self {
        let features = Features::new([TERMINAL, "echo"]);
        let identity = Identity {
            name: name.into(),
            kind: DeviceKind::Windows,
            features,
        };
        let (connection, events) = Connection::open(url, credential, identity).unwrap();
        Self {
            connection,
            events,
            seen: String::new(),
        }
    }

    fn next(&mut self, deadline: Instant) -> Option<HostMessage> {
        match self
            .events
            .recv_timeout(deadline.saturating_duration_since(Instant::now()))
        {
            Ok(Event::Message(message)) => Some(message),
            Ok(Event::Output { bytes, .. }) => {
                self.seen.push_str(&String::from_utf8_lossy(&bytes));
                None
            }
            Ok(Event::Closed) => panic!("the host closed the connection; there was {:?}", self.seen),
            Err(_) => panic!("what was waited for never came; there was {:?}", self.seen),
        }
    }

    fn wait<T>(&mut self, wanted: impl Fn(&ServerMessage) -> Option<T>) -> T {
        let deadline = Instant::now() + PATIENCE;
        loop {
            if let Some(HostMessage::Core(message)) = self.next(deadline)
                && let Some(found) = wanted(&message)
            {
                return found;
            }
        }
    }

    fn wait_named(&mut self, wanted: &str) -> Value {
        let deadline = Instant::now() + PATIENCE;
        loop {
            match self.next(deadline) {
                Some(HostMessage::Other { name, body }) if name == wanted => return body,
                _ => {}
            }
        }
    }

    fn wait_text(&mut self, text: &str) {
        const KEPT: usize = 64 * 1024;
        let deadline = Instant::now() + PATIENCE;
        while !self.seen.contains(text) {
            // Looking through megabytes again for each piece would take longer than sending them.
            if self.seen.len() > 2 * KEPT {
                let cut = self.seen.ceil_char_boundary(self.seen.len() - KEPT);
                self.seen.drain(..cut);
            }
            self.next(deadline);
        }
    }

    fn wait_closed(&mut self) -> Vec<HostMessage> {
        let mut said = Vec::new();
        loop {
            match self.events.recv_timeout(PATIENCE).expect("it is closed") {
                Event::Message(message) => said.push(message),
                Event::Output { .. } => {}
                Event::Closed => return said,
            }
        }
    }

    fn wait_size(&mut self, wanted: TermSize, drives: bool) {
        self.wait(|message| match message {
            ServerMessage::Resized { size, driver, .. } if *size == wanted && *driver == drives => Some(()),
            _ => None,
        });
    }

    fn create(&mut self, command: Option<&str>, typed: Option<&str>) -> SessionId {
        self.connection.send(&ClientMessage::Create(CreateRequest {
            command: command.map(Into::into),
            cwd: None,
            title: None,
            size: WINDOW,
            typed: typed.map(Into::into),
            request_id: Some(5),
            extra: Map::new(),
        }));
        self.wait(|message| match message {
            ServerMessage::Attached {
                session,
                request: Some(5),
            } => Some(session.id),
            _ => None,
        })
    }

    fn attach(&mut self, session: SessionId, have: Option<i64>) -> i64 {
        self.connection.send(&ClientMessage::Attach {
            session,
            size: PHONE,
            have,
            history: None,
        });
        let from = self.wait(|message| match message {
            ServerMessage::Replaying { from, .. } => Some(*from),
            _ => None,
        });
        self.seen.clear();
        self.wait(|message| matches!(message, ServerMessage::Replayed { .. }).then_some(()));
        from
    }
}

#[test]
fn a_session_is_shared_and_the_one_who_types_sets_its_size() {
    let host = TestHost::start();
    let mut window = host.owner();
    let session = window.create(None, None);
    window.wait_text(">");
    window
        .connection
        .input(session, "echo from the window: Tiếng Việt\r".as_bytes());
    window.wait_text("from the window: Tiếng Việt\r\n");

    let (mut phone, ..) = host.pair_phone(&mut window);
    phone.attach(session, None);
    assert!(
        phone.seen.contains("from the window: Tiếng Việt"),
        "{:?}",
        phone.seen
    );
    phone.wait_size(WINDOW, false);

    phone
        .connection
        .send(&ClientMessage::TakeControl { session, size: PHONE });
    phone.wait_size(PHONE, true);
    window.wait_size(PHONE, false);
    phone.connection.input(session, b"echo from the phone\r");
    window.wait_text("from the phone\r\n");

    window.connection.input(session, b"\r");
    window.wait_size(WINDOW, true);
    phone.wait_size(WINDOW, false);

    window.connection.input(session, b"exit 3\r");
    for client in [&mut window, &mut phone] {
        let status = client.wait(|message| match message {
            ServerMessage::Exited { status, .. } => Some(*status),
            _ => None,
        });
        assert_eq!(status, 3);
    }
}

#[test]
fn a_client_that_comes_back_is_sent_only_what_it_missed() {
    let host = TestHost::start();
    let mut window = host.owner();
    let session = window.create(None, None);
    window.wait_text(">");
    let mut other = host.owner();
    other.attach(session, None);
    window.connection.input(session, b"echo first\r");
    window.wait_text("first\r\n");
    let start = other.attach(session, None) + other.seen.len() as i64;
    window.connection.input(session, b"echo second\r");
    window.wait_text("second\r\n");
    assert_eq!(other.attach(session, Some(start)), start);
    assert!(
        other.seen.contains("second") && !other.seen.contains("first"),
        "{:?}",
        other.seen
    );
}

#[test]
fn text_is_typed_for_the_user_but_never_run() {
    let host = TestHost::start();
    let mut window = host.owner();
    let session = window.create(None, Some("echo not%OS%run\r\n"));
    window.wait_text("echo not%OS%run");
    assert!(!window.seen.contains("notWindows_NT"));
    window.connection.input(session, b"\r");
    window.wait_text("notWindows_NTrun");
}

#[test]
fn a_device_has_its_own_token_and_only_the_owner_manages_devices() {
    let host = TestHost::start();
    let mut window = host.owner();
    let (mut phone, id, token) = host.pair_phone(&mut window);
    phone.connection.send(&ClientMessage::CreatePairingCode);
    let refused = phone.wait(|message| match message {
        ServerMessage::Error { text, .. } => Some(text.clone()),
        _ => None,
    });
    assert_eq!(refused, "not allowed");
    assert!(
        !fs::read_to_string(host.folder.join("devices.json"))
            .unwrap()
            .contains(&token)
    );

    drop(phone);
    let mut phone = host.through_tunnel(Credential::Token(token.clone()));
    phone.wait(|message| matches!(message, ServerMessage::Folders { .. }).then_some(()));
    window.connection.send(&ClientMessage::RevokeDevice { id });
    phone.wait_closed();
    assert_eq!(
        said_when_refused(host.through_tunnel(Credential::Token(token))),
        "invalid token"
    );
    assert_eq!(
        said_when_refused(host.through_tunnel(Credential::Code("guess".into()))),
        "invalid pairing code"
    );
}

/// A tunnel's bytes come from this computer. They are still not its owner's.
#[test]
fn the_computers_own_token_is_no_good_through_a_network() {
    let host = TestHost::start();
    host.owner()
        .wait(|message| matches!(message, ServerMessage::Welcome { .. }).then_some(()));
    assert_eq!(
        said_when_refused(host.through_tunnel(Credential::Token(host.token()))),
        "invalid token"
    );
}

fn said_when_refused(mut client: Client) -> String {
    match client.wait_closed().as_slice() {
        [HostMessage::Core(ServerMessage::Error { text, .. })] => text.clone(),
        other => panic!("{other:?}"),
    }
}

#[test]
fn plugins_and_networks_are_told_to_clients_that_know_them() {
    let host = TestHost::start();
    let mut window = host.owner();
    let features = window.wait(|message| match message {
        ServerMessage::Welcome { features, .. } => features.clone(),
        _ => None,
    });
    assert_eq!(features, Features::new([TERMINAL, "echo"]));
    assert_eq!(
        window.wait_named("views")["_0"],
        json!([{ "id": "echo.list", "title": "Echo", "area": "left" }])
    );
    let mut networks = window.wait_named("networks");
    if networks["_0"] == json!({}) {
        networks = window.wait_named("networks");
    }
    assert_eq!(
        networks["_0"],
        json!({ "tunnel": { "ready": { "url": "wss://pc.example.com" } } })
    );

    window.connection.send(&ClientMessage::Other {
        name: "echo".into(),
        body: json!({ "a": 1 }),
    });
    assert_eq!(window.wait_named("echo"), json!({ "a": 1 }));
    window.connection.send(&ClientMessage::Other {
        name: "teleport".into(),
        body: json!({}),
    });
    let refused = window.wait(|message| match message {
        ServerMessage::Refused { refusal } => Some(refusal.message.clone()),
        _ => None,
    });
    assert_eq!(refused, "teleport");
    window.create(None, None);
    window.wait(|message| match message {
        ServerMessage::Sessions { sessions } => {
            (sessions.first()?.extra.get("echo")? == "seen").then_some(())
        }
        _ => None,
    });
}

/// AgentTerm 0.15.2, by its own JSON.
struct Released {
    stream: TcpStream,
}

impl Released {
    fn open(host: &TestHost) -> Self {
        let mut stream = TcpStream::connect(("127.0.0.1", host.port)).unwrap();
        stream.set_read_timeout(Some(PATIENCE)).unwrap();
        websocket::connect(&mut stream, "127.0.0.1").unwrap();
        let mut released = Self { stream };
        released.say(json!({ "hello": { "token": host.token(), "client": "iPhone", "kind": "iphone" } }));
        released
    }

    fn say(&mut self, message: Value) {
        let text = Message::Text(serde_json::to_vec(&message).unwrap());
        self.stream
            .write_all(&websocket::encode(&text, Role::Client).unwrap())
            .unwrap();
    }

    fn read(&mut self) -> Message {
        Reader::new(&mut self.stream, Role::Client, 1 << 26)
            .read()
            .unwrap()
    }

    fn next_message(&mut self) -> Value {
        loop {
            if let Message::Text(json) = self.read() {
                return serde_json::from_slice(&json).unwrap();
            }
        }
    }
}

#[test]
fn a_released_app_is_sent_nothing_it_does_not_know() {
    let host = TestHost::start();
    // Something of a kind of device it does not know, to be told about.
    let mut window = host.owner();
    let session = window.create(None, None);
    _ = host.pair_phone(&mut window);

    let mut released = Released::open(&host);
    let welcome = released.next_message();
    assert_eq!(
        welcome["welcome"],
        json!({ "version": 45, "host": "Test PC", "release": "9.9" })
    );
    released.say(json!({ "agents": { "refresh": false } }));
    released.say(json!({ "attach": { "session": session, "size": { "cols": 50, "rows": 20 } } }));
    released.say(json!({ "listWorktrees": { "path": "C:/" } }));
    let known = [
        "sessions",
        "folders",
        "devices",
        "attached",
        "replaying",
        "replayed",
        "resized",
        "error",
        "exited",
    ];
    let mut names = Vec::new();
    loop {
        let message = released.next_message();
        let (name, body) = message.as_object().unwrap().iter().next().unwrap();
        assert!(known.contains(&name.as_str()), "{message}");
        assert!(
            !message.to_string().contains("windows"),
            "a kind it cannot read: {message}"
        );
        names.push(name.clone());
        if name == "error" {
            assert_eq!(body["_0"], "AgentTerm on Test PC cannot do this yet.");
            break;
        }
    }
    assert!(
        names.iter().any(|name| name == "resized") && names.iter().any(|name| name == "devices"),
        "{names:?}"
    );
}

#[test]
fn a_client_that_does_not_read_holds_up_nobody_and_catches_up() {
    let host = TestHost::start();
    let file = host.folder.join("much.txt");
    let line = "0123456789 much more than a client that does not read can be sent\r\n";
    fs::write(
        &file,
        line.repeat(12 * 1024 * 1024 / line.len()) + "the very end\r\n",
    )
    .unwrap();
    let mut window = host.owner();
    let session = window.create(None, None);
    window.wait_text(">");
    let mut stalled = Released::open(&host);
    stalled.say(json!({ "attach": { "session": session, "size": { "cols": 50, "rows": 20 } } }));
    loop {
        if stalled.next_message().get("resized").is_some() {
            break;
        }
    }
    let started = Instant::now();
    window
        .connection
        .input(session, format!("type \"{}\"\r", file.display()).as_bytes());
    window.wait_text("the very end");
    println!("12 MB took {:?}", started.elapsed());

    let mut tail = String::new();
    while !tail.contains("the very end") {
        if let Message::Binary(bytes) = stalled.read()
            && let Some(Frame {
                kind: FrameKind::Output,
                payload,
                ..
            }) = Frame::decode(&bytes)
        {
            tail.push_str(&String::from_utf8_lossy(payload));
            let mut cut = tail.len().saturating_sub(200);
            while !tail.is_char_boundary(cut) {
                cut += 1;
            }
            tail.drain(..cut);
        }
    }
}

#[test]
fn folders_are_kept_for_the_next_start() {
    let host = TestHost::start();
    let mut window = host.owner();
    let folders = |message: &ServerMessage| match message {
        ServerMessage::Folders { folders } => Some(folders.clone()),
        _ => None,
    };
    assert_eq!(window.wait(folders), Vec::<String>::new());
    window.connection.send(&ClientMessage::AddFolder {
        path: "C:\\Windows\\System32".into(),
    });
    assert_eq!(window.wait(folders), ["C:/Windows/System32"]);
    let saved = fs::read_to_string(host.folder.join("folders.json")).unwrap();
    assert_eq!(saved, r#"["C:/Windows/System32"]"#);
    window
        .connection
        .send(&ClientMessage::ListDirectory { path: None });
    let home = window.wait(|message| match message {
        ServerMessage::Directory { listing } => Some(listing.clone()),
        _ => None,
    });
    assert!(
        home.is_home && home.path == "C:/Windows" && home.folders.contains(&"System32".into()),
        "{home:?}"
    );
}
