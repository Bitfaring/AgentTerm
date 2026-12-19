//! A host with no window, for trying clients by hand:
//!
//!     cargo run -p at-host --example serve -- <address:port> <folder>
//!
//! Serves one `/bin/sh` session (and any tab a client opens) and prints a pairing code, which
//! stays open for five minutes. Stop it with Ctrl-C.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use at_host::{Config, Desktop, Host, Listen};
use at_pty::Command;
use at_session::{Options, Session};
use at_vt::GridSize;

#[derive(Default)]
struct Tabs {
    host: Mutex<Option<Arc<Host>>>,
    sessions: Mutex<Vec<Session>>,
}

struct Shells(Arc<Tabs>);

fn shell(size: GridSize) -> Session {
    let command = Command::new("/bin/sh", &["-i"]).expect("a shell");
    Session::spawn(
        Options {
            size,
            command,
            scrollback_lines: 10_000,
            scrollback_bytes: 0,
        },
        Box::new(|_| {}),
    )
    .expect("the shell starts")
}

impl Desktop for Shells {
    fn open_tab(&self, cols: u16, rows: u16) {
        let session = shell(GridSize { cols, rows });
        let mut sessions = self.0.sessions.lock().unwrap();
        let id = sessions.len() as u64 + 1;
        if let Some(host) = self.0.host.lock().unwrap().as_ref() {
            host.add_session(id, session.handle());
        }
        sessions.push(session);
        println!("opened tab {id}");
    }
    fn close_tab(&self, session: u64) {
        println!("asked to close tab {session}");
    }
    fn devices_changed(&self) {}
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [address, folder] = &args[..] else {
        eprintln!("usage: serve <address:port> <folder>");
        std::process::exit(2);
    };
    let address: SocketAddr = address.parse().expect("an address:port");
    let tabs = Arc::new(Tabs::default());
    let host = Arc::new(
        Host::start(
            Config {
                folder: folder.into(),
                host_name: "serve example".into(),
                port: address.port(),
                listen: Listen::Address(address.ip()),
            },
            Box::new(Shells(tabs.clone())),
        )
        .expect("the host starts"),
    );
    *tabs.host.lock().unwrap() = Some(host.clone());
    Shells(tabs.clone()).open_tab(80, 24);
    println!(
        "listening on {}, pairing code {}",
        host.address(),
        host.start_pairing().unwrap()
    );
    loop {
        std::thread::park();
    }
}
