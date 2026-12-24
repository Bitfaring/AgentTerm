//! A whole host with real programs, on a port and in a folder of its own.

mod system;

use std::{
    fs,
    io::Write,
    net::{SocketAddr, TcpStream},
    path::{Path, PathBuf},
    process::Command,
    sync::{
        atomic::{AtomicU32, Ordering},
        mpsc::Receiver,
    },
    time::{Duration, Instant},
};

use agentterm_client::{Connection, Credential, Event, Identity};
use agentterm_host::{Config, Host, Included, Shell};
use agentterm_plugin::{Event as Told, Plugin, Prepare, Prepared, ui};
use agentterm_protocol::{
    ClientMessage, CreateRequest, DeviceKind, Features, Frame, FrameKind, HostMessage, ServerMessage,
    SessionId, SettingsChange, TERMINAL, TermSize,
};
use agentterm_websocket::{self as websocket, Message, Reader, Role};
use serde_json::{Map, Value, json};

const PATIENCE: Duration = Duration::from_secs(30);
const WINDOW: TermSize = TermSize { cols: 100, rows: 30 };
const PHONE: TermSize = TermSize { cols: 50, rows: 20 };

/// Anybody may read it, but a plugin.
#[cfg(windows)]
const READABLE: &str = "C:/Windows/win.ini";
#[cfg(unix)]
const READABLE: &str = "/etc/hosts";

/// Goes on an `echo`, which then says what a plugin put in the environment, and waits.
#[cfg(windows)]
const SAY_AND_WAIT: &str = "%PARROT%& set /p x=";
#[cfg(unix)]
const SAY_AND_WAIT: &str = "$PARROT; read x";

struct TestHost {
    folder: PathBuf,
    port: u16,
    host: Option<Host>,
}

/// Lets devices in on another port of this computer, as a tunnel's program does.
struct Tunnel;

const TUNNEL: &str = r#"{ "id": "tunnel", "name": "Tunnel", "version": "1", "needs": { "network": true } }"#;

impl Plugin for Tunnel {
    fn start(host: agentterm_plugin::Host) -> Self {
        let reach = host.listen("127.0.0.1:0");
        host.set_reach(reach.map(|port| format!("ws://127.0.0.1:{port}")));
        Self
    }
    fn on_event(&mut self, _event: Told) {}
}

/// Does a little of everything, for the tests to see it.
struct Echo {
    host: agentterm_plugin::Host,
    heard: Vec<String>,
}

const ECHO: &str = r#"{
    "id": "echo", "name": "Echo", "version": "1", "hears": ["weather"],
    "needs": { "commands": ["parrot"] },
    "views": [{ "id": "list", "title": "Echo", "icon": "star", "area": "left" }]
}"#;

impl Echo {
    fn text(&self, pane: u64, text: String) {
        self.host
            .show(pane, ui::Content(vec![ui::Part::Text { text, color: None }]));
    }
}

impl Plugin for Echo {
    fn start(host: agentterm_plugin::Host) -> Self {
        host.set_launchers(vec![ui::Launcher {
            id: "parrot".into(),
            title: "Parrot".into(),
            icon: "agent".into(),
            color: ui::Color::Green,
            command: "parrot".into(),
        }]);
        Self {
            host,
            heard: Vec::new(),
        }
    }

    fn on_event(&mut self, event: Told) {
        match event {
            Told::Shown(shown) => {
                let beside = shown
                    .session
                    .map(|session| format!("{} in {}", session.title, session.cwd));
                self.text(shown.pane, format!("{} beside {beside:?}", shown.view));
            }
            Told::Action(action) => match action.action.as_str() {
                // Nothing in its manifest allows these.
                "overstep" => {
                    let run = agentterm_plugin::Run {
                        program: system::SHELL.into(),
                        ..Default::default()
                    };
                    let tried = [
                        self.host.run(run).is_err(),
                        self.host.read_file(READABLE).is_err(),
                        self.host.listen("127.0.0.1:0").is_err(),
                        self.host.type_in(1, "del *\r").is_err(),
                        self.host.keep("../token", Some("mine")).is_err(),
                        self.host
                            .start_session(None, Some("format c:"), None, None)
                            .is_err(),
                    ];
                    self.text(action.pane, format!("{tried:?}"));
                }
                "heard" => self.text(action.pane, self.heard.join(", ")),
                "notify" => self.host.notify(ui::Notice {
                    id: "n".into(),
                    title: "Well?".into(),
                    is_question: true,
                    ..Default::default()
                }),
                other => self.text(action.pane, format!("{other} {}", action.input("name"))),
            },
            Told::Answered { notice, text, .. } => {
                self.host.end_notice(&notice);
                self.heard.push(text.unwrap_or_default());
            }
            Told::Typed { text, .. } => self.heard.push(text),
            Told::Hook(hook) => self
                .host
                .answer_hook(hook.hook, Some(format!("{:?} {}", hook.args, hook.input))),
            _ => {}
        }
    }

    fn prepare(&mut self, prepare: Prepare) -> Option<Prepared> {
        Some(Prepared {
            command: Some(format!("echo {} {SAY_AND_WAIT}", prepare.command)),
            env: vec![("PARROT".into(), "pretty bird".into())],
            look: ui::Look {
                icon: "agent".into(),
                ..Default::default()
            },
        })
    }
}

impl TestHost {
    fn start() -> Self {
        Self::with(vec![
            Included::native::<Echo>(ECHO),
            Included::native::<Tunnel>(TUNNEL),
        ])
    }

    fn with(plugins: Vec<Included>) -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let number = NEXT.fetch_add(1, Ordering::Relaxed);
        let folder = std::env::temp_dir().join(format!("agentterm-test-{}-{number}", std::process::id()));
        Self::in_folder(folder, plugins)
    }

    fn in_folder(folder: PathBuf, plugins: Vec<Included>) -> Self {
        Self::with_shells(folder, plugins, vec![system::shell()])
    }

    fn with_shells(folder: PathBuf, plugins: Vec<Included>, shells: Vec<Shell>) -> Self {
        let config = Config {
            folder: folder.clone(),
            port: 0,
            name: "Test PC".into(),
            release: "9.9".into(),
            home: system::HOME.into(),
            shells,
            plugins,
            market: Some(folder.join("market.json").to_str().unwrap().into()),
            hook: None,
        };
        let host = Host::start(config).unwrap();
        Self {
            folder,
            port: host.port(),
            host: Some(host),
        }
    }

    /// Where the tunnel lets devices in.
    fn tunnel(&self) -> SocketAddr {
        let mut window = self.owner();
        loop {
            let networks = window.wait_named("networks");
            if let Some(url) = networks["networks"]["tunnel"]["ready"]["url"].as_str() {
                return url.trim_start_matches("ws://").parse().unwrap();
            }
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
        Client::open(&format!("ws://{}", self.tunnel()), credential, "Phone")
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
        let features = Features::new([TERMINAL, ui::PLUGINS]);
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

    fn say(&mut self, message: ui::FromClient) {
        let (name, body) = message.into_named();
        self.connection.send(&ClientMessage::Other { name, body });
    }

    /// Waits for a message of the plugins' feature that `wanted` finds something in.
    fn hear<T>(&mut self, wanted: impl Fn(ui::FromHost) -> Option<T>) -> T {
        let deadline = Instant::now() + PATIENCE;
        loop {
            match self.next(deadline) {
                Some(HostMessage::Other { name, body }) => {
                    if let Some(found) = ui::FromHost::read(&name, body).and_then(&wanted) {
                        return found;
                    }
                }
                Some(HostMessage::Core(ServerMessage::Error { text, .. })) => panic!("{text}"),
                _ => {}
            }
        }
    }

    fn wait_error(&mut self) -> String {
        self.wait(|message| match message {
            ServerMessage::Error { text, .. } => Some(text.clone()),
            _ => None,
        })
    }

    fn open_view(&mut self, pane: u32, view: &str, session: Option<SessionId>) -> String {
        self.say(ui::FromClient::ViewOpen {
            pane,
            view: view.into(),
            session,
        });
        self.view_text(pane)
    }

    fn act(&mut self, pane: u32, action: &str) {
        self.say(ui::FromClient::ViewAction {
            pane,
            action: action.into(),
            is_on: None,
            inputs: Map::from_iter([("name".into(), json!("Polly"))]),
        });
    }

    fn view_text(&mut self, wanted: u32) -> String {
        self.hear(|message| match message {
            ui::FromHost::ViewContent { pane, content } if pane == wanted => {
                content.0.into_iter().find_map(|part| match part {
                    ui::Part::Text { text, .. } => Some(text),
                    _ => None,
                })
            }
            _ => None,
        })
    }

    fn plugins(&mut self) -> Vec<ui::PluginInfo> {
        self.hear(|message| match message {
            ui::FromHost::Plugins { plugins } => Some(plugins),
            _ => None,
        })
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

    fn wait_folder(&mut self, wanted: &str) {
        self.wait(|message| match message {
            ServerMessage::Sessions { sessions } => sessions.iter().any(|s| s.cwd == wanted).then_some(()),
            _ => None,
        });
    }

    fn wait_size(&mut self, wanted: TermSize, drives: bool) {
        self.wait(|message| match message {
            ServerMessage::Resized { size, driver, .. } if *size == wanted && *driver == drives => Some(()),
            _ => None,
        });
    }

    fn create(&mut self, command: Option<&str>, typed: Option<&str>) -> SessionId {
        self.create_in(None, command, typed)
    }

    fn create_in(&mut self, shell: Option<&str>, command: Option<&str>, typed: Option<&str>) -> SessionId {
        self.connection.send(&ClientMessage::Create(CreateRequest {
            command: command.map(Into::into),
            shell: shell.map(Into::into),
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
    // What it prints is not what it says, or it could not be told whether it ran.
    let (typed, printed) = if cfg!(windows) {
        ("echo not%OS%run", "notWindows_NTrun")
    } else {
        ("echo not$((40 + 2))run", "not42run")
    };
    let session = window.create(None, Some(&format!("{typed}\r\n")));
    window.wait_text(typed);
    assert!(!window.seen.contains(printed));
    window.connection.input(session, b"\r");
    window.wait_text(printed);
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
    phone.wait(|message| matches!(message, ServerMessage::Sessions { .. }).then_some(()));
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
fn a_plugin_shows_starts_asks_and_is_answered() {
    let host = TestHost::start();
    let mut window = host.owner();
    let view = window.hear(|message| match message {
        ui::FromHost::Views { views } => views.into_iter().next(),
        _ => None,
    });
    assert_eq!((view.id.as_str(), view.area), ("echo/list", ui::Area::Left));
    let command = window.hear(|message| match message {
        ui::FromHost::Launchers { launchers } => Some(launchers.into_iter().next()?.command),
        _ => None,
    });

    // Its own session starts as it says, and what is typed there it sees.
    let session = window.create(Some(&command), None);
    window.wait_text("parrot pretty bird");
    window.connection.input(session, b"hi");
    assert_eq!(
        window.open_view(1, "echo/list", Some(session)),
        format!("list beside Some(\"parrot in {}\")", system::HOME)
    );
    window.act(1, "greet");
    assert_eq!(window.view_text(1), "greet Polly");

    // A notice goes to every device, and one of them answers.
    let mut phone = host.owner();
    window.act(1, "notify");
    let notice = |message| match message {
        ui::FromHost::Notices { notices } => notices.into_iter().next(),
        _ => None,
    };
    let asked = phone.hear(notice);
    assert_eq!((asked.id.as_str(), asked.title.as_str()), ("echo/n", "Well?"));
    phone.say(ui::FromClient::NoticeAnswer {
        notice: asked.id,
        action: None,
        text: Some("fine".into()),
    });
    window.hear(|message| match message {
        ui::FromHost::Notices { notices } if notices.is_empty() => Some(()),
        _ => None,
    });
    window.act(1, "heard");
    assert_eq!(window.view_text(1), "hi, fine");

    window.connection.send(&ClientMessage::Other {
        name: "teleport".into(),
        body: json!({}),
    });
    let refused = window.wait(|message| match message {
        ServerMessage::Refused { refusal } => Some(refusal.message.clone()),
        _ => None,
    });
    assert_eq!(refused, "teleport");
}

#[test]
fn a_plugin_does_only_what_its_manifest_asks_for() {
    let host = TestHost::start();
    let mut window = host.owner();
    window.create(None, None);
    window.open_view(1, "echo/list", None);
    window.act(1, "overstep");
    assert_eq!(window.view_text(1), format!("{:?}", [true; 6]));
}

#[test]
fn a_hook_is_answered_and_only_the_owners_programs_run_one() {
    let host = TestHost::start();
    let hook = ui::FromClient::PluginHook {
        plugin: "echo".into(),
        session: None,
        args: vec!["asks".into()],
        input: "{}".into(),
    };
    let mut window = host.owner();
    window.say(hook.clone());
    let answer = window.hear(|message| match message {
        ui::FromHost::HookAnswer { output } => output,
        _ => None,
    });
    assert_eq!(answer, r#"["asks"] {}"#);

    let (mut phone, ..) = host.pair_phone(&mut window);
    let forbidden = [
        hook,
        ui::FromClient::PluginRemove { id: "echo".into() },
        ui::FromClient::PluginLook {
            file: Some("C:/x.wasm".into()),
            id: None,
        },
    ];
    for message in forbidden {
        phone.say(message);
        assert_eq!(phone.wait_error(), "Plugins are changed on the computer itself.");
    }
}

/// The devices it let in are let go, and none comes in after that.
#[test]
fn removing_a_network_closes_it_until_it_is_put_back() {
    let host = TestHost::start();
    let mut window = host.owner();
    let tunnel = host.tunnel();
    let (mut phone, _, token) = host.pair_phone(&mut window);
    window.say(ui::FromClient::PluginRemove { id: "tunnel".into() });
    phone.wait_closed();
    loop {
        let known = window.plugins();
        if !known.iter().any(|plugin| plugin.id == "tunnel") {
            break;
        }
    }
    let deadline = Instant::now() + PATIENCE;
    while TcpStream::connect_timeout(&tunnel, Duration::from_millis(200)).is_ok() {
        assert!(Instant::now() < deadline, "it still lets devices in");
    }

    window.say(ui::FromClient::PluginMarket {});
    let removed = window.hear(|message| match message {
        ui::FromHost::PluginMarket { plugins, .. } => plugins.into_iter().find(|one| one.is_included),
        _ => None,
    });
    assert_eq!(removed.id, "tunnel");
    let sha256 = look_at(&mut window, None, Some("tunnel")).sha256;
    window.say(ui::FromClient::PluginInstall { sha256 });
    host.through_tunnel(Credential::Token(token))
        .wait(|message| matches!(message, ServerMessage::Welcome { .. }).then_some(()));
}

fn look_at(window: &mut Client, file: Option<&Path>, id: Option<&str>) -> ui::PluginInfo {
    window.say(ui::FromClient::PluginLook {
        file: file.map(|file| file.to_str().unwrap().into()),
        id: id.map(Into::into),
    });
    window.hear(|message| match message {
        ui::FromHost::PluginLook { plugin } => Some(plugin),
        _ => None,
    })
}

/// The example as its author would build it.
fn example() -> PathBuf {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let target = root.join("target/plugins");
    let built = Command::new(env!("CARGO"))
        .args([
            "build",
            "--package=agentterm-example",
            "--profile=plugin",
            "--target=wasm32-unknown-unknown",
        ])
        .arg("--target-dir")
        .arg(&target)
        .current_dir(&root)
        .status()
        .unwrap();
    assert!(
        built.success(),
        "is the target there? `rustup target add wasm32-unknown-unknown`"
    );
    target.join("wasm32-unknown-unknown/plugin/agentterm_example.wasm")
}

#[test]
fn a_plugin_is_installed_from_a_file_and_from_the_market() {
    let file = example();
    let host = TestHost::with(Vec::new());
    let mut window = host.owner();
    assert_eq!(window.plugins(), []);

    // Nothing is installed that nobody was asked about.
    window.say(ui::FromClient::PluginInstall { sha256: "abc".into() });
    assert_eq!(window.wait_error(), "Nobody was asked about this plugin.");
    let offered = look_at(&mut window, Some(&file), None);
    assert_eq!((offered.name.as_str(), offered.replaces), ("Example", None));
    assert!(offered.may[0].contains("example"), "{:?}", offered.may);
    window.say(ui::FromClient::PluginInstall {
        sha256: offered.sha256.clone(),
    });
    assert_eq!(window.plugins()[0].id, "example");
    assert_eq!(window.open_view(1, "example/counter", None), "Pressed 0 times.");
    window.act(1, "press");
    assert_eq!(window.view_text(1), "Pressed 1 times.");
    window.create(Some("example"), None);
    window.wait_text("counted 1");

    // One that breaks is stopped, with what went wrong, and holds up nobody.
    window.act(1, "break");
    let broken = window.plugins().remove(0);
    let problem = broken.problem.clone().unwrap_or_default();
    assert!(
        problem.starts_with("the example was broken on purpose"),
        "{broken:?}"
    );
    window.create(None, Some("still here"));
    window.wait_text("still here");
    for is_on in [false, true] {
        let id = "example".into();
        window.say(ui::FromClient::PluginSwitch { id, is_on });
        let known = window.plugins().remove(0);
        assert_eq!((known.is_on, known.problem), (is_on, None));
    }
    // It kept its count.
    assert_eq!(window.open_view(1, "example/counter", None), "Pressed 1 times.");
    window.say(ui::FromClient::PluginRemove { id: "example".into() });
    assert_eq!(window.plugins(), []);

    fs::copy(&file, host.folder.join("example.wasm")).unwrap();
    let market = |sha256: &str| {
        let one = json!({
            "id": "example", "name": "Example", "version": "0.1.0", "file": "example.wasm", "sha256": sha256,
        });
        let list = json!({ "plugins": [one, { "of": "another release" }] });
        fs::write(host.folder.join("market.json"), list.to_string()).unwrap();
    };
    market("0000");
    window.say(ui::FromClient::PluginMarket {});
    let listed = window.hear(|message| match message {
        ui::FromHost::PluginMarket { plugins, .. } => Some(plugins),
        _ => None,
    });
    assert_eq!(listed.len(), 1);
    window.say(ui::FromClient::PluginLook {
        file: None,
        id: Some("example".into()),
    });
    assert!(window.wait_error().contains("not what the market lists"));
    market(&offered.sha256);
    let offered = look_at(&mut window, None, Some("example"));
    window.say(ui::FromClient::PluginInstall {
        sha256: offered.sha256,
    });
    assert_eq!(window.plugins()[0].id, "example");
}

/// A client that reads only when it is told to.
struct Stalled {
    stream: TcpStream,
}

impl Stalled {
    fn open(host: &TestHost) -> Self {
        let mut stream = TcpStream::connect(("127.0.0.1", host.port)).unwrap();
        stream.set_read_timeout(Some(PATIENCE)).unwrap();
        websocket::connect(&mut stream, "127.0.0.1").unwrap();
        let mut client = Self { stream };
        client.say(
            json!({ "hello": { "token": host.token(), "client": "Stalled", "features": ["terminal"] } }),
        );
        client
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
    let mut stalled = Stalled::open(&host);
    stalled.say(json!({ "attach": { "session": session, "size": { "cols": 50, "rows": 20 } } }));
    loop {
        if stalled.next_message().get("resized").is_some() {
            break;
        }
    }
    let started = Instant::now();
    window.connection.input(
        session,
        format!("{} \"{}\"\r", system::PRINT, file.display()).as_bytes(),
    );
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

#[cfg(unix)]
#[test]
fn no_program_outlives_the_host() {
    let mut test = TestHost::start();
    let mut owner = test.owner();
    let file = test.folder.join("programs");
    for _ in 0..4 {
        let session = owner.create(None, None);
        let say = format!("echo $$ >> \"{}\"\r", file.display());
        owner.connection.input(session, say.as_bytes());
    }
    let started = Instant::now();
    let programs: Vec<i32> = loop {
        let said = fs::read_to_string(&file).unwrap_or_default();
        if said.ends_with('\n') && said.lines().count() == 4 {
            break said.lines().map(|line| line.parse().unwrap()).collect();
        }
        assert!(started.elapsed() < PATIENCE, "only {said:?}");
        std::thread::sleep(Duration::from_millis(10));
    };
    // SAFETY: only asks whether it is there.
    let runs = |program: &i32| unsafe { libc::kill(*program, 0) } == 0;
    assert!(programs.iter().all(runs));
    drop(test.host.take());
    // One that ended is there until its host has heard of it.
    let stopped = Instant::now();
    while programs.iter().any(runs) {
        assert!(stopped.elapsed() < Duration::from_secs(1), "one still runs");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[cfg(windows)]
#[test]
fn no_program_outlives_the_host() {
    let mut test = TestHost::start();
    let mut owner = test.owner();
    let folders: Vec<PathBuf> = (0..4)
        .map(|number| test.folder.join(format!("work-{number}")))
        .collect();
    for folder in &folders {
        fs::create_dir(folder).unwrap();
        owner.seen.clear();
        owner.connection.send(&ClientMessage::Create(CreateRequest {
            command: None,
            shell: None,
            cwd: Some(folder.to_str().unwrap().into()),
            title: None,
            size: WINDOW,
            typed: None,
            request_id: None,
            extra: Map::new(),
        }));
        owner.wait(|message| matches!(message, ServerMessage::Attached { .. }).then_some(()));
        // It is in its folder once it runs, which is later than it was started.
        owner.wait_text(">");
    }
    assert!(
        fs::remove_dir(&folders[0]).is_err(),
        "a folder a shell is in can be removed"
    );
    drop(test.host.take());
    for folder in &folders {
        fs::remove_dir(folder).expect("a shell is still in its folder");
    }
}

#[test]
fn a_session_and_the_views_beside_it_follow_its_shell() {
    let host = TestHost::start();
    let mut window = host.owner();
    let session = window.create(None, None);
    window.wait_text(">");
    assert_eq!(
        window.open_view(1, "echo/list", Some(session)),
        format!("list beside Some(\"{} in {}\")", system::SHELL, system::HOME)
    );
    let go_in = format!("cd {}\r", system::INNER);
    window.connection.input(session, go_in.as_bytes());
    window.wait_folder(&system::inner());
    assert_eq!(
        window.view_text(1),
        format!("list beside Some(\"{} in {}\")", system::SHELL, system::inner())
    );

    // What is only printed moves nothing: it does not know the shell's mark.
    let printed = host.folder.join("printed.txt");
    let elsewhere = format!("\x1b]7703;<mark>;{}\x07 printed", system::HOME);
    fs::write(&printed, elsewhere).unwrap();
    let (print, inmost) = (system::PRINT, system::INMOST);
    let line = format!("{print} \"{}\"\rcd {inmost}\r", printed.display());
    window.connection.input(session, line.as_bytes());
    // The next folder that is told, which may come before the text that was printed.
    let next = window.wait(|message| match message {
        ServerMessage::Sessions { sessions } => Some(sessions[0].cwd.clone()),
        _ => None,
    });
    assert_eq!(next, system::inmost());
    window.wait_text(" printed");
}

/// Its own files are read as if it were started without us, and what it runs hears nothing of it.
#[cfg(unix)]
#[test]
fn zsh_says_its_folder_and_keeps_the_users_own_files() {
    let folder = std::env::temp_dir().join(format!("agentterm-test-{}-zsh", std::process::id()));
    let mut shells = Shell::of_the_user(&folder).into_iter();
    let Some(mut shell) = shells.find(|shell| shell.name == "zsh") else {
        eprintln!("not tried: there is no zsh here");
        return;
    };
    let own = folder.join("own");
    fs::create_dir_all(&own).unwrap();
    fs::write(own.join(".zshenv"), "FROM_ZSHENV=read\n").unwrap();
    fs::write(own.join(".zshrc"), "PS1='own %? > '\n").unwrap();
    shell.env.retain(|(name, _)| name != "AGENTTERM_ZDOTDIR");
    let own = own.to_str().unwrap().to_owned();
    shell.env.push(("AGENTTERM_ZDOTDIR".into(), own.clone()));
    let host = TestHost::with_shells(folder, Vec::new(), vec![shell]);
    let mut window = host.owner();
    let session = window.create(None, None);
    window.wait_text("own 0 > ");
    window.connection.input(session, b"false\r");
    window.wait_text("own 1 > ");
    let ask = b"echo \"<$FROM_ZSHENV $ZDOTDIR $(env | grep -c AGENTTERM_MARK)>\"\r";
    window.connection.input(session, ask);
    window.wait_text(&format!("<read {own} 0>"));
    window.connection.input(session, b"cd share\r");
    window.wait_folder("/usr/share");
}

#[cfg(windows)]
#[test]
fn powershell_says_its_folder_and_keeps_the_users_own_prompt() {
    let mut shell = Shell::of_the_user(Path::new("")).remove(0);
    let script = shell.interactive.pop().unwrap().into_string().unwrap();
    // As a profile would, before it: one that shows how the last command went.
    let own = "function prompt { 'own ' + $? + ' ' + $LASTEXITCODE + '> ' }";
    shell.interactive.insert(0, "-NoProfile".into());
    shell.interactive.push(format!("{own}; {script}").into());
    let folder = std::env::temp_dir().join(format!("agentterm-test-{}-powershell", std::process::id()));
    let host = TestHost::with_shells(folder, Vec::new(), vec![shell]);
    let mut window = host.owner();
    let session = window.create(None, None);
    window.wait_text("own True");
    window.connection.input(session, b"cmd /c exit 3\r");
    window.wait_text("own False 3> ");
    window.connection.input(session, b"cd System32\r");
    window.wait_folder("C:/Windows/System32");
    window.wait_text("own True 3> ");
    window.connection.input(session, b"cd HKLM:\\\r");
    window.wait_text("own True 3> ");
}

#[test]
fn every_shell_says_its_folder_and_is_typed_what_the_owner_wants_first() {
    let folder = std::env::temp_dir().join(format!("agentterm-test-{}-shells", std::process::id()));
    let host = TestHost::with_shells(folder.clone(), Vec::new(), Shell::of_the_user(&folder));
    let mut window = host.owner();
    let change = |change| ClientMessage::ChangeSettings { change };
    let settings = |message: &ServerMessage| match message {
        ServerMessage::Settings { settings } => Some(settings.clone()),
        _ => None,
    };
    window.connection.send(&change(SettingsChange {
        startup: Some(format!("cd {}\n\ncd {}\n", system::INNER, system::INMOST)),
        ..Default::default()
    }));
    let shells = window.wait(settings).shells;
    assert!(shells.len() >= if cfg!(windows) { 2 } else { 1 }, "{shells:?}");
    let first = shells[0].clone();
    for shell in shells {
        window.connection.send(&change(SettingsChange {
            shell: Some(shell.clone()),
            ..Default::default()
        }));
        assert_eq!(window.wait(settings).shell, shell);
        window.seen.clear();
        let session = window.create(None, None);
        window.wait_folder(&system::inmost());
        window.connection.send(&ClientMessage::Kill { session });
        window.wait(|message| matches!(message, ServerMessage::Exited { .. }).then_some(()));
    }

    // One can be asked for by its name, whichever is chosen: the last one is.
    window.seen.clear();
    let session = window.create_in(Some(&first), None, None);
    let title = window.wait(|message| match message {
        ServerMessage::Sessions { sessions } => {
            let started = sessions.iter().find(|one| one.id == session)?;
            Some(started.title.clone())
        }
        _ => None,
    });
    assert_eq!(title, Shell::of_the_user(&folder)[0].title());
    window.connection.send(&ClientMessage::Kill { session });

    // A command is not typed into, and has the usual shell.
    window.seen.clear();
    // Not as it is written, which a shell would show too if it were typed.
    let command = if cfg!(windows) {
        "echo rea`dy"
    } else {
        "echo rea''dy"
    };
    window.create(Some(command), None);
    window.wait_text("ready");
    window.connection.send(&change(SettingsChange {
        shell: Some("no such".into()),
        ..Default::default()
    }));
    let refused = window.wait(|message| match message {
        ServerMessage::Error { text, .. } => Some(text.clone()),
        _ => None,
    });
    assert!(refused.contains("no shell called “no such”"), "{refused}");
    let kept = fs::read_to_string(folder.join("settings.json")).unwrap();
    assert!(kept.contains(&format!("cd {}", system::INNER)), "{kept}");
}
