//! One client's connection: a thread that reads and one that writes, so that a client that is
//! slow, or gone without a word, holds up nobody else.

use std::{
    io::{self, BufReader, Write},
    net::TcpListener,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, Sender},
    },
    thread::{self, JoinHandle},
    time::Duration,
};

use agentterm_websocket::{self as websocket, Message, Reader, Role, Stream};

use crate::{ClientId, hub::Event};

/// Someone who has not signed in is given this long, and one message.
const SIGN_IN: Duration = Duration::from_secs(10);
const PING_EVERY: Duration = Duration::from_secs(30);
/// Longer than two pings: a client that answers neither is gone.
const SILENCE: Duration = Duration::from_secs(75);
const LARGEST_FIRST_MESSAGE: usize = 16 * 1024;
/// The largest the released apps send.
const LARGEST_MESSAGE: usize = 4 * 1024 * 1024;
const MOST_CONNECTIONS: usize = 128;

/// A client is sent no more output once this much waits to go to it, and is caught up once less
/// than `CAUGHT_UP` does.
pub const MOST_UNSENT: usize = 8 * 1024 * 1024;
const CAUGHT_UP: usize = 1024 * 1024;

pub enum Outgoing {
    Message(Message),
    /// After what was sent before it.
    Close,
}

/// The host's end of a connection.
pub struct Line {
    out: Sender<Outgoing>,
    unsent: Arc<AtomicUsize>,
    stream: Box<dyn Stream>,
    /// Tells the reader that the client has signed in, and it may go on. The reader stops when
    /// this is dropped unused.
    admitted: Option<Sender<()>>,
    /// The writer ends the connection, once it has written what is left.
    is_closing: bool,
}

impl Line {
    pub fn send(&mut self, message: Message) {
        let (Message::Text(bytes) | Message::Binary(bytes) | Message::Ping(bytes) | Message::Pong(bytes)) =
            &message
        else {
            return self.close();
        };
        self.unsent.fetch_add(bytes.len(), Ordering::Relaxed);
        _ = self.out.send(Outgoing::Message(message));
    }

    pub fn unsent(&self) -> usize {
        self.unsent.load(Ordering::Relaxed)
    }

    pub fn admit(&mut self) {
        if let Some(admitted) = self.admitted.take() {
            _ = admitted.send(());
        }
    }

    /// Closes once everything sent has gone.
    pub fn close(&mut self) {
        self.is_closing = true;
        self.admitted = None;
        _ = self.out.send(Outgoing::Close);
    }
}

impl Drop for Line {
    fn drop(&mut self) {
        // The threads hold the socket too; this ends what they wait for.
        if !self.is_closing {
            self.stream.shutdown();
        }
    }
}

static OPEN: AtomicUsize = AtomicUsize::new(0);
static NEXT: AtomicU64 = AtomicU64::new(1);

/// The host has stopped.
pub struct Stopped;

/// Takes the connections that come to `listener`, until `is_over` or the host stops. Whoever comes
/// in through a network is another device, wherever the bytes come from: a tunnel's come from this
/// computer itself, and must not count as its owner's.
pub fn listen(
    listener: TcpListener,
    network: Option<String>,
    is_over: Arc<AtomicBool>,
    events: Sender<Event>,
) -> io::Result<JoinHandle<()>> {
    thread::Builder::new().name("listener".into()).spawn(move || {
        while let Ok((stream, _)) = listener.accept() {
            // Keys and their echo are small, and each is wanted at once.
            _ = stream.set_nodelay(true);
            if is_over.load(Ordering::Acquire)
                || open(Box::new(stream), network.clone(), events.clone()).is_err()
            {
                break;
            }
        }
    })
}

fn open(stream: Box<dyn Stream>, network: Option<String>, events: Sender<Event>) -> Result<(), Stopped> {
    if OPEN.fetch_add(1, Ordering::Relaxed) >= MOST_CONNECTIONS {
        OPEN.fetch_sub(1, Ordering::Relaxed);
        return Ok(());
    }
    // Asks whether the host is there; one that is gone has dropped the other end.
    events.send(Event::Tick).map_err(|_| Stopped)?;
    _ = thread::Builder::new()
        .name("client reader".into())
        .spawn(move || {
            let client = NEXT.fetch_add(1, Ordering::Relaxed);
            _ = serve(stream, client, network, &events);
            _ = events.send(Event::Closed(client));
            OPEN.fetch_sub(1, Ordering::Relaxed);
        });
    Ok(())
}

fn serve(
    mut stream: Box<dyn Stream>,
    client: ClientId,
    network: Option<String>,
    events: &Sender<Event>,
) -> io::Result<()> {
    stream.set_read_timeout(Some(SIGN_IN))?;
    stream.set_write_timeout(Some(SILENCE))?;
    websocket::accept(&mut stream)?;

    let (out, to_write) = mpsc::channel();
    let unsent = Arc::new(AtomicUsize::new(0));
    let (admit, admitted) = mpsc::channel();
    let line = Line {
        out: out.clone(),
        unsent: unsent.clone(),
        stream: stream.try_clone()?,
        admitted: Some(admit),
        is_closing: false,
    };
    let gone = || io::Error::from(io::ErrorKind::BrokenPipe);
    events
        .send(Event::Opened {
            client,
            line,
            network,
        })
        .map_err(|_| gone())?;

    let writer = stream.try_clone()?;
    let writer_events = events.clone();
    thread::Builder::new()
        .name("client writer".into())
        .spawn(move || {
            write_all(writer, to_write, &unsent, || {
                _ = writer_events.send(Event::CaughtUp(client))
            });
        })?;

    let first = Reader::new(&mut stream, Role::Server, LARGEST_FIRST_MESSAGE).read()?;
    events.send(Event::Received(client, first)).map_err(|_| gone())?;
    admitted.recv().map_err(|_| gone())?;

    stream.set_read_timeout(Some(SILENCE))?;
    let mut reader = Reader::new(
        BufReader::with_capacity(16 * 1024, stream),
        Role::Server,
        LARGEST_MESSAGE,
    );
    loop {
        match reader.read()? {
            Message::Ping(payload) => _ = out.send(Outgoing::Message(Message::Pong(payload))),
            Message::Pong(_) => {}
            Message::Close => return Ok(()),
            message => events
                .send(Event::Received(client, message))
                .map_err(|_| gone())?,
        }
    }
}

fn write_all(
    mut stream: Box<dyn Stream>,
    to_write: Receiver<Outgoing>,
    unsent: &AtomicUsize,
    caught_up: impl Fn(),
) {
    loop {
        let message = match to_write.recv_timeout(PING_EVERY) {
            Ok(Outgoing::Message(message)) => message,
            Err(RecvTimeoutError::Timeout) => Message::Ping(Vec::new()),
            Ok(Outgoing::Close) | Err(RecvTimeoutError::Disconnected) => break,
        };
        let length = match &message {
            Message::Text(bytes) | Message::Binary(bytes) => bytes.len(),
            _ => 0,
        };
        let sent = websocket::encode(&message, Role::Server).and_then(|bytes| stream.write_all(&bytes));
        if sent.is_err() {
            break;
        }
        let before = unsent.fetch_sub(length, Ordering::Relaxed);
        if before >= CAUGHT_UP && before - length < CAUGHT_UP {
            caught_up();
        }
    }
    _ = websocket::encode(&Message::Close, Role::Server).and_then(|bytes| stream.write_all(&bytes));
    stream.shutdown();
}
