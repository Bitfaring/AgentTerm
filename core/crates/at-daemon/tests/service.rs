//! The service as the app uses it (DESIGN section 2, D4): the real `agenttermd`, the app's client
//! through the local socket, and a shell that outlives the client.

use std::path::PathBuf;
use std::process::{Child, Command};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use at_client::{Auth, Client, ClientEvent, Status, Theme, View};
use at_proto::{Device, DeviceKind};
use at_vt::Frame;

const DEVICE: Device<'static> = Device {
    name: "this mac",
    kind: DeviceKind::Mac,
};
const THEME: Theme = Theme {
    foreground: 0xDDDDDD,
    background: 0x111111,
    cursor: 0xFFFFFF,
};

/// The service, stopped when the test ends.
struct Service {
    child: Child,
    folder: PathBuf,
}

impl Service {
    fn start(name: &str) -> Self {
        // Short: a socket's path is limited to about 100 bytes.
        let folder = PathBuf::from(format!("/tmp/atd-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        std::fs::create_dir_all(&folder).unwrap();
        let child = Command::new(env!("CARGO_BIN_EXE_agenttermd"))
            .args(["--folder", folder.to_str().unwrap(), "--name", "test mac"])
            // A plain shell, not the user's own with its profile.
            .env("SHELL", "/bin/sh")
            .spawn()
            .expect("agenttermd starts");
        let service = Self { child, folder };
        wait_until("the socket", || service.socket().exists());
        service
    }

    fn socket(&self) -> PathBuf {
        self.folder.join("agenttermd.sock")
    }

    fn connect(&self, events: &Arc<Mutex<Vec<ClientEvent>>>) -> Client {
        let events = events.clone();
        let client = Client::connect(
            &format!("unix:{}", self.socket().display()),
            Auth::Local,
            DEVICE,
            Box::new(move |event| events.lock().unwrap().push(event)),
        )
        .unwrap();
        wait_until("connected", || client.status() == Status::Connected);
        client
    }
}

impl Drop for Service {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.folder);
    }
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

fn screen_text(frame: &Frame) -> String {
    let cols = frame.cols as usize;
    frame
        .cells
        .chunks(cols.max(1))
        .map(|row| {
            row.iter()
                .map(|cell| {
                    char::from_u32(cell.codepoint)
                        .filter(|c| *c != '\0')
                        .unwrap_or(' ')
                })
                .collect::<String>()
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn screen_shows(view: &mut View, needle: &str) {
    let (mut frame, mut seen) = (Frame::default(), 0);
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        view.snapshot(&mut frame, &mut seen, THEME);
        if screen_text(&frame).contains(needle) {
            return;
        }
        assert!(
            Instant::now() < deadline,
            "{needle:?} never showed; screen:\n{}",
            screen_text(&frame)
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn opened(events: &Arc<Mutex<Vec<ClientEvent>>>, request: u64) -> u64 {
    let mut session = None;
    wait_until("the tab", || {
        session = events.lock().unwrap().iter().find_map(|event| match event {
            ClientEvent::TabOpened {
                request: r,
                session,
            } if *r == request => Some(*session),
            _ => None,
        });
        session.is_some()
    });
    session.unwrap()
}

#[test]
fn a_shell_outlives_the_app() {
    let service = Service::start("outlive");
    let events = Arc::new(Mutex::new(Vec::new()));
    let app = service.connect(&events);
    let request = app.open_tab(60, 10, "/tmp");
    let session = opened(&events, request);
    let mut view = app.view(session, 60, 10, Arc::new(|_| {}));
    view.text("cd /tmp && KEPT=still-here; echo ready-$KEPT\r", false);
    screen_shows(&mut view, "ready-still-here");
    drop(view);
    drop(app);

    // The app is gone: the shell is not. A new app finds the tab, and the shell remembers.
    let events = Arc::new(Mutex::new(Vec::new()));
    let app = service.connect(&events);
    wait_until("the tab list", || {
        app.tabs().iter().any(|tab| tab.session == session)
    });
    let mut view = app.view(session, 60, 10, Arc::new(|_| {}));
    view.text("echo again-$KEPT-$(pwd)\r", false);
    screen_shows(&mut view, "again-still-here-/tmp");

    // Closing the tab ends its shell, and it leaves the list.
    app.close_tab(session);
    wait_until("the tab to go", || {
        app.tabs().iter().all(|tab| tab.session != session)
    });
}

#[test]
fn a_tab_whose_shell_exits_goes() {
    let service = Service::start("exit");
    let events = Arc::new(Mutex::new(Vec::new()));
    let app = service.connect(&events);
    let request = app.open_tab(40, 6, "");
    let session = opened(&events, request);
    let ended = Arc::new(Mutex::new(false));
    let ended_sink = ended.clone();
    let view = app.view(
        session,
        40,
        6,
        Arc::new(move |event| {
            if event == at_client::ViewEvent::Ended {
                *ended_sink.lock().unwrap() = true;
            }
        }),
    );
    view.text("exit 4\r", false);
    wait_until("the end", || *ended.lock().unwrap());
    assert_eq!(view.ended(), Some(4));
    wait_until("the tab to go", || {
        app.tabs().iter().all(|tab| tab.session != session)
    });
}

#[test]
fn one_service_per_folder() {
    let service = Service::start("one");
    let second = Command::new(env!("CARGO_BIN_EXE_agenttermd"))
        .args(["--folder", service.folder.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(
        second.status.success(),
        "a second one leaves quietly, for launchd"
    );
    assert!(String::from_utf8_lossy(&second.stderr).contains("another service"));
    assert!(service.socket().exists(), "the first one keeps its socket");
}
