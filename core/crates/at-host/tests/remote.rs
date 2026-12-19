//! End to end, no window (DESIGN section 14): a host on loopback, real sessions, and a scripted
//! client over a real WebSocket.

use std::io::{Read, Write};
use std::net::{IpAddr, Ipv4Addr, TcpStream};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use at_host::{Config, Desktop, Host, Listen};
use at_proto::{ClientMessage, Device, DeviceKind, HostMessage, PROTOCOL, error};
use at_pty::Command;
use at_session::{Options, Session, SessionHandle};
use at_vt::GridSize;
use tungstenite::{Message, WebSocket};

/// Owns the sessions the host opens, as the service does.
#[derive(Default)]
struct FakeDesktop {
    opened: Mutex<Vec<(u16, u16, String)>>,
    sessions: Mutex<Vec<(u64, Session)>>,
    closed: Mutex<Vec<u64>>,
}

/// Sessions the desktop opens are numbered from here, away from those a test adds itself.
const FIRST_OPENED: u64 = 100;

impl Desktop for &'static FakeDesktop {
    fn open_tab(&self, cols: u16, rows: u16, cwd: &str) -> Option<(u64, SessionHandle)> {
        self.opened
            .lock()
            .unwrap()
            .push((cols, rows, cwd.to_owned()));
        let session = session_running("echo opened; sleep 30");
        let handle = session.handle();
        let mut sessions = self.sessions.lock().unwrap();
        let id = FIRST_OPENED + sessions.len() as u64;
        sessions.push((id, session));
        Some((id, handle))
    }
    fn close_tab(&self, session: u64) {
        self.closed.lock().unwrap().push(session);
        self.sessions
            .lock()
            .unwrap()
            .retain(|(id, _)| *id != session);
    }
}

fn folder(name: &str) -> PathBuf {
    let folder = std::env::temp_dir().join(format!("at-host-it-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    folder
}

fn config(name: &str) -> Config {
    Config {
        folder: folder(name),
        host_name: "test host".into(),
        port: 0,
        listen: Listen::Address(IpAddr::V4(Ipv4Addr::LOCALHOST)),
        remote: Some(true),
        local_socket: None,
    }
}

fn start_host(name: &str) -> (Host, &'static FakeDesktop) {
    let desktop: &'static FakeDesktop = Box::leak(Box::default());
    let host = Host::start(config(name), Box::new(desktop)).expect("host starts");
    (host, desktop)
}

fn session_running(script: &str) -> Session {
    Session::spawn(
        Options {
            size: GridSize { cols: 40, rows: 6 },
            command: Command::new("/bin/sh", &["-c", script]).unwrap(),
            scrollback_lines: 1000,
            scrollback_bytes: usize::MAX,
        },
        Box::new(|_| {}),
    )
    .expect("session starts")
}

/// A stream a test client reads with a deadline.
trait TestStream: Read + Write {
    fn set_wait(&self, wait: Duration);
}

impl TestStream for TcpStream {
    fn set_wait(&self, wait: Duration) {
        self.set_read_timeout(Some(wait)).unwrap();
    }
}

impl TestStream for UnixStream {
    fn set_wait(&self, wait: Duration) {
        self.set_read_timeout(Some(wait)).unwrap();
    }
}

struct Client<S: TestStream = TcpStream> {
    socket: WebSocket<S>,
}

const DEVICE: Device<'static> = Device {
    name: "test phone",
    kind: DeviceKind::IPhone,
};

impl Client {
    fn connect(host: &Host) -> Self {
        let address = host.address().expect("devices are let in");
        let stream = TcpStream::connect(address).unwrap();
        stream.set_wait(Duration::from_secs(5));
        let url = format!("ws://{address}/");
        let (socket, _) = tungstenite::client::client(url.as_str(), stream).expect("handshake");
        Self { socket }
    }
}

impl Client<UnixStream> {
    fn connect_local(path: &std::path::Path) -> Self {
        let stream = UnixStream::connect(path).unwrap();
        stream.set_wait(Duration::from_secs(5));
        let (socket, _) =
            tungstenite::client::client("ws://localhost/", stream).expect("handshake");
        Self { socket }
    }
}

impl<S: TestStream> Client<S> {
    fn send(&mut self, message: ClientMessage<'_>) {
        let mut bytes = Vec::new();
        message.encode(&mut bytes);
        self.socket.send(Message::Binary(bytes.into())).unwrap();
    }

    /// The next binary message, or None when the connection closed or `wait` passed.
    fn next(&mut self, wait: Duration) -> Option<Vec<u8>> {
        self.socket.get_ref().set_wait(wait);
        loop {
            match self.socket.read() {
                Ok(Message::Binary(bytes)) => return Some(bytes.to_vec()),
                Ok(Message::Close(_)) => return None,
                Ok(_) => continue,
                Err(_) => return None,
            }
        }
    }

    fn expect(&mut self) -> Vec<u8> {
        self.next(Duration::from_secs(5))
            .expect("a message within 5 s")
    }

    fn sign_in(&mut self, token: &str) {
        self.send(ClientMessage::Hello {
            protocol: PROTOCOL,
            token,
            device: DEVICE,
        });
        let welcome = self.expect();
        assert!(
            matches!(
                HostMessage::decode(&welcome),
                Ok(HostMessage::Welcome {
                    protocol: PROTOCOL,
                    ..
                })
            ),
            "expected welcome"
        );
    }

    /// Reads frames, acknowledging each, until the screen text holds `needle`; returns the number
    /// of frames read.
    fn frames_until(&mut self, session: u64, screen: &mut Vec<String>, needle: &str) -> usize {
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut frames = 0;
        while Instant::now() < deadline {
            let Some(bytes) = self.next(Duration::from_secs(5)) else {
                break;
            };
            if let Ok(HostMessage::Frame(header, lines)) = HostMessage::decode(&bytes) {
                frames += 1;
                screen.resize(header.rows as usize, String::new());
                for line in lines {
                    let (row, runs) = line.unwrap();
                    screen[row as usize] = runs.map(|run| run.unwrap().text).collect();
                }
                self.send(ClientMessage::Ack {
                    session,
                    generation: header.generation,
                });
                if screen.iter().any(|line| line.contains(needle)) {
                    return frames;
                }
            }
        }
        panic!("{needle:?} never reached the client; screen: {screen:?}");
    }
}

fn pair(host: &Host) -> String {
    let code = host.start_pairing().unwrap();
    let mut client = Client::connect(host);
    client.send(ClientMessage::Pair {
        code: &code,
        device: DEVICE,
    });
    let paired = client.expect();
    let Ok(HostMessage::Paired { token }) = HostMessage::decode(&paired) else {
        panic!("expected paired");
    };
    token.to_owned()
}

#[test]
fn pairing_takes_the_right_code_once() {
    let (host, _) = start_host("pairing");

    let mut stranger = Client::connect(&host);
    stranger.send(ClientMessage::Hello {
        protocol: PROTOCOL,
        token: "made up",
        device: DEVICE,
    });
    let refusal = stranger.expect();
    assert!(matches!(
        HostMessage::decode(&refusal),
        Ok(HostMessage::Error {
            code: error::UNKNOWN_DEVICE,
            ..
        })
    ));

    let code = host.start_pairing().unwrap();
    let mut guesser = Client::connect(&host);
    guesser.send(ClientMessage::Pair {
        code: "000000x",
        device: DEVICE,
    });
    assert!(matches!(
        HostMessage::decode(&guesser.expect()),
        Ok(HostMessage::Error {
            code: error::WRONG_CODE,
            ..
        })
    ));

    let mut phone = Client::connect(&host);
    phone.send(ClientMessage::Pair {
        code: &code,
        device: DEVICE,
    });
    let paired = phone.expect();
    let Ok(HostMessage::Paired { token }) = HostMessage::decode(&paired) else {
        panic!("expected paired");
    };
    let token = token.to_owned();
    assert!(matches!(
        HostMessage::decode(&phone.expect()),
        Ok(HostMessage::Welcome { .. })
    ));

    let mut again = Client::connect(&host);
    again.send(ClientMessage::Pair {
        code: &code,
        device: DEVICE,
    });
    assert!(
        matches!(
            HostMessage::decode(&again.expect()),
            Ok(HostMessage::Error {
                code: error::WRONG_CODE,
                ..
            })
        ),
        "a code works once"
    );

    let mut later = Client::connect(&host);
    later.sign_in(&token);
    assert_eq!(host.devices().len(), 1);
    assert_eq!(host.devices()[0].name, "test phone");

    // Removing the device closes its connection.
    assert!(host.remove_device(&host.devices()[0].token_hash).unwrap());
    assert_eq!(later.next(Duration::from_secs(5)), None);
}

#[test]
fn a_client_sees_the_screen_and_types() {
    let (host, desktop) = start_host("screen");
    let session = session_running("printf 'xin chào\\n'; read line; echo \"got:$line\"; sleep 30");
    host.add_session(1, session.handle());
    let token = pair(&host);

    let mut phone = Client::connect(&host);
    phone.sign_in(&token);
    phone.send(ClientMessage::List);
    let tabs = loop {
        if let Ok(HostMessage::Tabs(tabs)) = HostMessage::decode(&phone.expect()) {
            break tabs.map(|tab| tab.unwrap().session).collect::<Vec<_>>();
        }
    };
    assert_eq!(tabs, [1]);

    phone.send(ClientMessage::Attach {
        session: 1,
        cols: 30,
        rows: 8,
    });
    let mut screen = Vec::new();
    phone.frames_until(1, &mut screen, "xin chào");
    // The only viewer takes the grid when it attaches.
    assert_eq!(session.size(), GridSize { cols: 30, rows: 8 });

    phone.send(ClientMessage::Submit {
        session: 1,
        text: "ổn",
    });
    phone.frames_until(1, &mut screen, "got:ổn");
    // Typing keeps it: the session has the phone's grid.
    assert_eq!(session.size(), GridSize { cols: 30, rows: 8 });
    assert!(host.is_driven_remotely(1));
    host.local_took_control(1);
    assert!(!host.is_driven_remotely(1));

    phone.send(ClientMessage::Open {
        cols: 30,
        rows: 8,
        request: 5,
        cwd: "",
    });
    let opened = loop {
        if let Ok(HostMessage::Opened { request, session }) = HostMessage::decode(&phone.expect()) {
            break (request, session);
        }
    };
    assert_eq!(opened, (5, FIRST_OPENED));
    assert_eq!(*desktop.opened.lock().unwrap(), [(30, 8, String::new())]);
}

/// Waits for the session's grid to become `size`, which a connection's thread sets.
fn wait_for_size(session: &Session, size: GridSize) {
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    while session.size() != size {
        assert!(
            std::time::Instant::now() < deadline,
            "the grid stayed {:?}, not {size:?}",
            session.size()
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn the_client_being_used_sets_the_grid_for_all() {
    let (host, _) = start_host("driver");
    let session = session_running("sleep 30");
    host.add_session(1, session.handle());
    let token = pair(&host);
    let phone_grid = GridSize { cols: 30, rows: 8 };
    let mac_grid = GridSize { cols: 50, rows: 12 };

    let mut phone = Client::connect(&host);
    phone.sign_in(&token);
    phone.send(ClientMessage::Attach {
        session: 1,
        cols: phone_grid.cols,
        rows: phone_grid.rows,
    });
    wait_for_size(&session, phone_grid);

    // A second viewer attaching leaves the grid to the one being used.
    let mut mac = Client::connect(&host);
    mac.sign_in(&token);
    mac.send(ClientMessage::Attach {
        session: 1,
        cols: mac_grid.cols,
        rows: mac_grid.rows,
    });
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(session.size(), phone_grid);

    // Typing there makes it the one: every viewer now shows its grid.
    mac.send(ClientMessage::Text {
        session: 1,
        text: "x",
        paste: false,
    });
    wait_for_size(&session, mac_grid);
    // The phone is told it no longer drives, and who does.
    let driver = loop {
        if let Ok(HostMessage::Resized {
            driving: false,
            driver,
            ..
        }) = HostMessage::decode(&phone.expect())
        {
            break (driver.name.to_owned(), driver.kind);
        }
    };
    assert_eq!(driver, (DEVICE.name.to_owned(), DEVICE.kind));

    // Taking control, as a click or opening the tab on a phone does, takes it back.
    phone.send(ClientMessage::TakeControl {
        session: 1,
        cols: phone_grid.cols,
        rows: phone_grid.rows,
    });
    wait_for_size(&session, phone_grid);

    // The one in use leaving gives the grid to the other at once.
    phone.send(ClientMessage::Detach { session: 1 });
    wait_for_size(&session, mac_grid);
}

#[test]
fn one_copy_hosts_per_folder_and_keeps_its_id() {
    let folder = std::env::temp_dir().join(format!("at-host-it-{}-lock", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    let config = Config {
        folder,
        ..config("lock")
    };
    let desktop: &'static FakeDesktop = Box::leak(Box::default());
    let first = Host::start(config.clone(), Box::new(desktop)).unwrap();
    let id = first.host_id().to_owned();
    assert_eq!(id.len(), 32);
    let second = Host::start(config.clone(), Box::new(desktop));
    assert_eq!(
        second.err().map(|error| error.kind()),
        Some(std::io::ErrorKind::ResourceBusy)
    );
    drop(first);
    let again = Host::start(config, Box::new(desktop)).expect("the lock goes with the host");
    assert_eq!(again.host_id(), id);
}

#[test]
fn a_flood_sends_one_frame_until_it_is_acknowledged() {
    let (host, _) = start_host("flood");
    let session = session_running("while :; do echo flood flood flood; done");
    host.add_session(1, session.handle());
    let token = pair(&host);
    let mut phone = Client::connect(&host);
    phone.sign_in(&token);
    phone.send(ClientMessage::Attach {
        session: 1,
        cols: 40,
        rows: 6,
    });

    let mut frames = Vec::new();
    let deadline = Instant::now() + Duration::from_millis(500);
    while Instant::now() < deadline {
        if let Some(bytes) = phone.next(Duration::from_millis(100))
            && let Ok(HostMessage::Frame(header, _)) = HostMessage::decode(&bytes)
        {
            frames.push(header.generation);
        }
    }
    assert_eq!(
        frames.len(),
        1,
        "unacknowledged, the host holds the next frame back"
    );

    phone.send(ClientMessage::Ack {
        session: 1,
        generation: frames[0],
    });
    let next = loop {
        if let Ok(HostMessage::Frame(header, _)) = HostMessage::decode(&phone.expect()) {
            break header.generation;
        }
    };
    assert!(
        next > frames[0],
        "the next frame is the screen as it is now"
    );
}

/// The app on the host's machine: through the local socket, with no pairing, it is told the
/// service's state, turns devices away and back, opens and closes tabs, and sees a tab whose
/// program ended go.
#[test]
fn the_local_app_drives_the_service() {
    let desktop: &'static FakeDesktop = Box::leak(Box::default());
    let mut config = config("local");
    std::fs::create_dir_all(&config.folder).unwrap();
    let socket = config.folder.join("service.sock");
    config.local_socket = Some(socket.clone());
    config.remote = Some(false);
    let host = Host::start(config, Box::new(desktop)).expect("host starts");
    assert_eq!(host.address(), None);
    let mode = std::fs::metadata(&socket).unwrap();
    assert_eq!(
        std::os::unix::fs::PermissionsExt::mode(&mode.permissions()) & 0o777,
        0o600
    );

    let mut app = Client::connect_local(&socket);
    app.sign_in("");
    app.send(ClientMessage::Watch);
    let service = |app: &mut Client<UnixStream>| loop {
        if let Ok(HostMessage::Service(service)) = HostMessage::decode(&app.expect()) {
            return (
                service.remote,
                service.address.to_owned(),
                service.pairing_code.to_owned(),
            );
        }
    };
    assert_eq!(service(&mut app).0, at_proto::Remote::Off);

    app.send(ClientMessage::SetRemote { on: true });
    let (remote, address, _) = service(&mut app);
    assert_eq!(remote, at_proto::Remote::On);
    assert_eq!(Some(address), host.address().map(|a| a.to_string()));

    app.send(ClientMessage::StartPairing);
    let (_, _, code) = service(&mut app);
    assert_eq!(code.len(), 6);
    let mut phone = Client::connect(&host);
    phone.send(ClientMessage::Pair {
        code: &code,
        device: DEVICE,
    });
    assert!(matches!(
        HostMessage::decode(&phone.expect()),
        Ok(HostMessage::Paired { .. })
    ));
    let devices = loop {
        if let Ok(HostMessage::Devices(devices)) = HostMessage::decode(&app.expect()) {
            let devices: Vec<String> = devices.map(|d| d.unwrap().id.to_owned()).collect();
            if !devices.is_empty() {
                break devices;
            }
        }
    };
    assert!(matches!(
        HostMessage::decode(&phone.expect()),
        Ok(HostMessage::Welcome { .. })
    ));
    app.send(ClientMessage::RemoveDevice { id: &devices[0] });
    assert_eq!(
        phone.next(Duration::from_secs(5)),
        None,
        "the removed device is let go"
    );
    assert!(host.devices().is_empty());

    app.send(ClientMessage::SetRemote { on: false });
    // Updates sent before it (the devices changed) may come first.
    while service(&mut app).0 != at_proto::Remote::Off {}
    assert_eq!(host.address(), None);

    app.send(ClientMessage::Open {
        cols: 50,
        rows: 10,
        request: 1,
        cwd: "/tmp",
    });
    let session = loop {
        if let Ok(HostMessage::Opened {
            request: 1,
            session,
        }) = HostMessage::decode(&app.expect())
        {
            break session;
        }
    };
    app.send(ClientMessage::Close { session });
    let deadline = Instant::now() + Duration::from_secs(5);
    while desktop.closed.lock().unwrap().is_empty() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(*desktop.closed.lock().unwrap(), [session]);

    // A session whose program ends leaves the list, and its viewer is told how it ended.
    let short = session_running("exit 3");
    host.add_session(7, short.handle());
    app.send(ClientMessage::Attach {
        session: 7,
        cols: 40,
        rows: 6,
    });
    let code = loop {
        match HostMessage::decode(&app.expect()) {
            Ok(HostMessage::Ended { session: 7, code }) => break code,
            Ok(HostMessage::Frame(header, _)) => app.send(ClientMessage::Ack {
                session: 7,
                generation: header.generation,
            }),
            _ => {}
        }
    };
    assert_eq!(code, 3);
    let deadline = Instant::now() + Duration::from_secs(5);
    while !desktop.closed.lock().unwrap().contains(&7) && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(10));
    }
    assert!(desktop.closed.lock().unwrap().contains(&7));
    drop(host);
    assert!(!socket.exists(), "the socket goes with the host");
}

#[test]
fn a_device_may_not_drive_the_service() {
    let (host, _) = start_host("not-local");
    let token = pair(&host);
    let mut phone = Client::connect(&host);
    phone.sign_in(&token);
    phone.send(ClientMessage::SetRemote { on: false });
    assert!(matches!(
        HostMessage::decode(&phone.expect()),
        Ok(HostMessage::Error {
            code: error::NOT_LOCAL,
            ..
        })
    ));
    assert!(host.address().is_some());
}
