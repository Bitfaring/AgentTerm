//! A client against a real host on loopback (DESIGN section 14): pairing, viewing, typing,
//! opening a tab, and coming back after the host restarts.

use std::net::{IpAddr, Ipv4Addr};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use at_client::{Auth, Client, ClientEvent, Status, Theme, View};
use at_host::{Config, Desktop, Host, Listen};
use at_proto::{Device, DeviceKind};
use at_pty::Command;
use at_session::{Options, Session, SessionHandle};
use at_vt::{Frame, GridSize};

const DEVICE: Device<'static> = Device {
    name: "test mac",
    kind: DeviceKind::Mac,
};
const THEME: Theme = Theme {
    foreground: 0xDDDDDD,
    background: 0x111111,
    cursor: 0xFFFFFF,
};

/// Opens a session when a client asks for a tab, as the service does.
#[derive(Default)]
struct TabMaker {
    sessions: Mutex<Vec<Session>>,
}

struct Maker(Arc<TabMaker>);

impl Desktop for Maker {
    fn open_tab(&self, cols: u16, rows: u16, _cwd: &str) -> Option<(u64, SessionHandle)> {
        let session = session_running("echo new-tab; sleep 30", GridSize { cols, rows });
        let mut sessions = self.0.sessions.lock().unwrap();
        let id = 100 + sessions.len() as u64;
        let handle = session.handle();
        sessions.push(session);
        Some((id, handle))
    }
    fn close_tab(&self, _session: u64) {}
}

fn session_running(script: &str, size: GridSize) -> Session {
    Session::spawn(
        Options {
            size,
            command: Command::new("/bin/sh", &["-c", script]).unwrap(),
            scrollback_lines: 1000,
            scrollback_bytes: usize::MAX,
        },
        Box::new(|_| {}),
    )
    .expect("session starts")
}

fn start_host(folder: &Path, port: u16, maker: &Arc<TabMaker>) -> Arc<Host> {
    Arc::new(
        Host::start(
            Config {
                folder: folder.to_path_buf(),
                host_name: "test host".into(),
                port,
                listen: Listen::Address(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                remote: Some(true),
                local_socket: None,
            },
            Box::new(Maker(maker.clone())),
        )
        .expect("host starts"),
    )
}

fn wait_until(what: &str, mut done: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !done() {
        assert!(
            Instant::now() < deadline,
            "{what} did not happen within 10 s"
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// Draws, as an app would, until the screen holds `needle`.
fn screen_shows(view: &mut View, frame: &mut Frame, seen: &mut u64, needle: &str) {
    wait_until(&format!("{needle:?} on screen"), || {
        view.snapshot(frame, seen, THEME);
        (0..frame.rows).any(|row| frame.row_text(row).contains(needle))
    });
}

#[test]
fn pair_view_type_open_and_come_back() {
    let folder = std::env::temp_dir().join(format!("at-client-it-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    let maker = Arc::new(TabMaker::default());
    let host = start_host(&folder, 0, &maker);
    let port = host.address().unwrap().port();
    let session = session_running(
        "read a; echo \"got $a\"; sleep 30",
        GridSize { cols: 40, rows: 8 },
    );
    host.add_session(1, session.handle());

    let events: Arc<Mutex<Vec<ClientEvent>>> = Arc::default();
    let sink = events.clone();
    let code = host.start_pairing().unwrap();
    let client = Client::connect(
        &format!("127.0.0.1:{port}"),
        Auth::Code(code),
        DEVICE,
        Box::new(move |event| sink.lock().unwrap().push(event)),
    )
    .unwrap();
    wait_until("connected", || client.status() == Status::Connected);
    assert!(
        events
            .lock()
            .unwrap()
            .iter()
            .any(|event| matches!(event, ClientEvent::Paired(token) if token.len() == 64))
    );
    assert_eq!(client.host_name(), "test host");
    assert_eq!(client.host_id(), host.host_id());
    wait_until("the tab list", || {
        client.tabs().iter().any(|tab| tab.session == 1)
    });

    let mut view = client.view(1, 30, 6, Arc::new(|_| {}));
    let mut frame = Frame::default();
    let mut seen = 0;
    view.snapshot(&mut frame, &mut seen, THEME);
    view.submit("tiếng việt");
    screen_shows(&mut view, &mut frame, &mut seen, "got tiếng việt");
    assert_eq!(frame.background, THEME.background);
    // Typing made this client the driver: the session has its grid.
    assert_eq!(session.size(), GridSize { cols: 30, rows: 6 });
    wait_until("driving", || view.is_driving());

    let request = client.open_tab(30, 6, "");
    wait_until("the new tab", || {
        events
            .lock()
            .unwrap()
            .iter()
            .any(|event| matches!(event, ClientEvent::TabOpened { request: r, session: 100 } if *r == request))
    });
    let mut new_view = client.view(100, 30, 6, Arc::new(|_| {}));
    let (mut new_frame, mut new_seen) = (Frame::default(), 0);
    screen_shows(&mut new_view, &mut new_frame, &mut new_seen, "new-tab");
    drop(new_view);

    // The host goes away and comes back on the same port: the client finds it again, signs in
    // with the token it was given, and the view fills again.
    drop(host);
    wait_until("the drop noticed", || client.status() != Status::Connected);
    let host = start_host(&folder, port, &maker);
    let again = session_running("echo back-again; sleep 30", GridSize { cols: 40, rows: 8 });
    host.add_session(1, again.handle());
    wait_until("connected again", || client.status() == Status::Connected);
    screen_shows(&mut view, &mut frame, &mut seen, "back-again");
}

#[test]
fn a_wrong_code_fails_for_good() {
    let folder = std::env::temp_dir().join(format!("at-client-it-{}-wrong", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    let maker = Arc::new(TabMaker::default());
    let host = start_host(&folder, 0, &maker);
    host.start_pairing().unwrap();
    let client = Client::connect(
        &format!("127.0.0.1:{}", host.address().unwrap().port()),
        Auth::Code("000000".into()),
        DEVICE,
        Box::new(|_| {}),
    )
    .unwrap();
    wait_until("refused", || matches!(client.status(), Status::Failed(_)));
}

/// The app on the service's machine: the local socket, no pairing, the service's state.
#[test]
fn the_local_app_sees_the_service() {
    let folder = std::env::temp_dir().join(format!("at-client-local-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder).unwrap();
    let socket = folder.join("service.sock");
    let maker = Arc::new(TabMaker::default());
    let _host = Host::start(
        Config {
            folder: folder.clone(),
            host_name: "test host".into(),
            port: 0,
            listen: Listen::Address(IpAddr::V4(Ipv4Addr::LOCALHOST)),
            remote: Some(false),
            local_socket: Some(socket.clone()),
        },
        Box::new(Maker(maker.clone())),
    )
    .expect("host starts");

    let events = Arc::new(Mutex::new(Vec::new()));
    let sink_events = events.clone();
    let client = Client::connect(
        &format!("unix:{}", socket.display()),
        Auth::Local,
        DEVICE,
        Box::new(move |event| sink_events.lock().unwrap().push(event)),
    )
    .unwrap();
    wait_until("connected", || client.status() == Status::Connected);
    wait_until("the service's state", || {
        events.lock().unwrap().contains(&ClientEvent::Service)
    });
    assert_eq!(client.service().remote, at_proto::Remote::Off);

    client.set_remote(true);
    wait_until("devices let in", || {
        client.service().remote == at_proto::Remote::On
    });
    client.start_pairing();
    wait_until("a pairing code", || {
        client.service().pairing_code.len() == 6
    });
    client.set_remote(false);
    wait_until("devices turned away", || {
        client.service().remote == at_proto::Remote::Off
    });

    let request = client.open_tab(40, 8, "/tmp");
    wait_until("the new tab", || {
        events.lock().unwrap().iter().any(
            |event| matches!(event, ClientEvent::TabOpened { request: r, .. } if *r == request),
        )
    });
    let mut view = client.view(100, 40, 8, Arc::new(|_| {}));
    let (mut frame, mut seen) = (Frame::default(), 0);
    screen_shows(&mut view, &mut frame, &mut seen, "new-tab");
}
