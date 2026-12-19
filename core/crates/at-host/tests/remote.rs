//! End to end, no window (DESIGN section 14): a host on loopback, real sessions, and a scripted
//! client over a real WebSocket.

use std::net::{IpAddr, Ipv4Addr, TcpStream};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use at_host::{Config, Desktop, Host, Listen};
use at_proto::{ClientMessage, Device, DeviceKind, HostMessage, PROTOCOL, error};
use at_pty::Command;
use at_session::{Options, Session};
use at_vt::GridSize;
use tungstenite::{Message, WebSocket};

#[derive(Default)]
struct FakeDesktop {
    opened: Mutex<Vec<(u16, u16)>>,
}

impl Desktop for &'static FakeDesktop {
    fn open_tab(&self, cols: u16, rows: u16) {
        self.opened.lock().unwrap().push((cols, rows));
    }
    fn close_tab(&self, _session: u64) {}
    fn devices_changed(&self) {}
}

fn start_host(name: &str) -> (Host, &'static FakeDesktop) {
    let desktop: &'static FakeDesktop = Box::leak(Box::default());
    let folder = std::env::temp_dir().join(format!("at-host-it-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    let host = Host::start(
        Config {
            folder,
            host_name: "test host".into(),
            port: 0,
            listen: Listen::Address(IpAddr::V4(Ipv4Addr::LOCALHOST)),
        },
        Box::new(desktop),
    )
    .expect("host starts");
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

struct Client {
    socket: WebSocket<TcpStream>,
}

const DEVICE: Device<'static> = Device {
    name: "test phone",
    kind: DeviceKind::IPhone,
};

impl Client {
    fn connect(host: &Host) -> Self {
        let stream = TcpStream::connect(host.address()).unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let url = format!("ws://{}/", host.address());
        let (socket, _) = tungstenite::client::client(url.as_str(), stream).expect("handshake");
        Self { socket }
    }

    fn send(&mut self, message: ClientMessage<'_>) {
        let mut bytes = Vec::new();
        message.encode(&mut bytes);
        self.socket.send(Message::Binary(bytes.into())).unwrap();
    }

    /// The next binary message, or None when the connection closed or `wait` passed.
    fn next(&mut self, wait: Duration) -> Option<Vec<u8>> {
        self.socket.get_ref().set_read_timeout(Some(wait)).unwrap();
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
    // Attaching does not take the grid.
    assert_eq!(session.size(), GridSize { cols: 40, rows: 6 });

    phone.send(ClientMessage::Submit {
        session: 1,
        text: "ổn",
    });
    phone.frames_until(1, &mut screen, "got:ổn");
    // Typing does: the session now has the phone's grid.
    assert_eq!(session.size(), GridSize { cols: 30, rows: 8 });
    assert!(host.is_driven_remotely(1));
    host.local_took_control(1);
    assert!(!host.is_driven_remotely(1));

    phone.send(ClientMessage::Open { cols: 30, rows: 8 });
    let deadline = Instant::now() + Duration::from_secs(5);
    while desktop.opened.lock().unwrap().is_empty() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(*desktop.opened.lock().unwrap(), [(30, 8)]);
}

#[test]
fn one_copy_hosts_per_folder_and_keeps_its_id() {
    let folder = std::env::temp_dir().join(format!("at-host-it-{}-lock", std::process::id()));
    let _ = std::fs::remove_dir_all(&folder);
    let config = Config {
        folder,
        host_name: "test host".into(),
        port: 0,
        listen: Listen::Address(IpAddr::V4(Ipv4Addr::LOCALHOST)),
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
