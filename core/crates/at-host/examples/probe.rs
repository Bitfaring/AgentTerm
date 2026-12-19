//! A scripted client for trying a running host by hand:
//!
//!     cargo run -p at-host --example probe -- pair <address:port> <code>       prints a token
//!     cargo run -p at-host --example probe -- run <address:port> <token> <text> types the text
//!         and Return into the first tab, and prints its screen once its last word shows twice
//!         (the command and its output, for `echo <word>`)

use std::net::TcpStream;
use std::time::{Duration, Instant};

use at_proto::{ClientMessage, Device, DeviceKind, HostMessage, PROTOCOL};
use tungstenite::{Message, WebSocket};

const DEVICE: Device<'static> = Device {
    name: "probe",
    kind: DeviceKind::Other,
};

fn connect(address: &str) -> WebSocket<TcpStream> {
    let stream = TcpStream::connect(address).expect("connect");
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    let (socket, _) = tungstenite::client::client(format!("ws://{address}/").as_str(), stream)
        .expect("handshake");
    socket
}

fn send(socket: &mut WebSocket<TcpStream>, message: ClientMessage<'_>) {
    let mut bytes = Vec::new();
    message.encode(&mut bytes);
    socket.send(Message::Binary(bytes.into())).unwrap();
}

fn next(socket: &mut WebSocket<TcpStream>) -> Vec<u8> {
    loop {
        match socket.read().expect("a message") {
            Message::Binary(bytes) => return bytes.to_vec(),
            Message::Close(_) => panic!("the host closed the connection"),
            _ => {}
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["pair", address, code] => {
            let mut socket = connect(address);
            send(
                &mut socket,
                ClientMessage::Pair {
                    code,
                    device: DEVICE,
                },
            );
            match HostMessage::decode(&next(&mut socket)) {
                Ok(HostMessage::Paired { token }) => println!("{token}"),
                other => panic!("not paired: {other:?}"),
            }
        }
        ["run", address, token, text] => run(address, token, text),
        _ => eprintln!(
            "usage: probe pair <address:port> <code> | probe run <address:port> <token> <text>"
        ),
    }
}

fn run(address: &str, token: &str, text: &str) {
    let mut socket = connect(address);
    let started = Instant::now();
    send(
        &mut socket,
        ClientMessage::Hello {
            protocol: PROTOCOL,
            token,
            device: DEVICE,
        },
    );
    let welcome = next(&mut socket);
    match HostMessage::decode(&welcome) {
        Ok(HostMessage::Welcome { host, host_id, .. }) => {
            println!("welcome from {host} ({host_id})")
        }
        other => panic!("not welcomed: {other:?}"),
    }
    send(&mut socket, ClientMessage::List);
    let session = loop {
        if let Ok(HostMessage::Tabs(tabs)) = HostMessage::decode(&next(&mut socket)) {
            let tabs: Vec<_> = tabs.map(Result::unwrap).collect();
            for tab in &tabs {
                println!(
                    "tab {}: {:?} {}x{}",
                    tab.session, tab.title, tab.cols, tab.rows
                );
            }
            break tabs.first().expect("a tab").session;
        }
    };
    send(
        &mut socket,
        ClientMessage::Attach {
            session,
            cols: 60,
            rows: 12,
        },
    );
    let mut screen: Vec<String> = Vec::new();
    let mut first_frame = None;
    let mut bytes_in = 0;
    let mut typed = false;
    // The command's line and its output both hold the last word of `echo <word>`.
    let last_word = text.split_whitespace().last().unwrap_or(text);
    let deadline = Instant::now() + Duration::from_secs(10);
    while Instant::now() < deadline {
        let message = next(&mut socket);
        bytes_in += message.len();
        let Ok(HostMessage::Frame(header, lines)) = HostMessage::decode(&message) else {
            continue;
        };
        first_frame.get_or_insert(started.elapsed());
        screen.resize(header.rows as usize, String::new());
        for line in lines {
            let (row, runs) = line.unwrap();
            screen[row as usize] = runs.map(|run| run.unwrap().text).collect();
        }
        send(
            &mut socket,
            ClientMessage::Ack {
                session,
                generation: header.generation,
            },
        );
        if !typed {
            send(&mut socket, ClientMessage::Submit { session, text });
            typed = true;
        } else if screen
            .iter()
            .filter(|line| line.contains(last_word))
            .count()
            >= 2
        {
            break;
        }
    }
    println!(
        "first frame after {:?}, {bytes_in} bytes received\n----",
        first_frame.unwrap_or_default()
    );
    for line in &screen {
        println!("{}", line.trim_end());
    }
}
