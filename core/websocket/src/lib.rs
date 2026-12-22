//! The part of WebSocket (RFC 6455) AgentTerm uses, over any blocking stream.
//!
//! Reading and writing are apart, so that a connection can be read on one thread and written on
//! another without a lock. No extension is offered or taken.

mod stream;

use std::io::{self, ErrorKind, Read, Write};

use base64::{Engine, engine::general_purpose::STANDARD};
use sha1::{Digest, Sha1};

pub use stream::Stream;

const ACCEPT_SUFFIX: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const MAX_HEAD: usize = 8 * 1024;
const MAX_CONTROL: usize = 125;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    Server,
    Client,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Message {
    Text(Vec<u8>),
    Binary(Vec<u8>),
    Ping(Vec<u8>),
    Pong(Vec<u8>),
    Close,
}

/// Answers a client's request to open a connection.
pub fn accept(stream: &mut (impl Read + Write)) -> io::Result<()> {
    let head = read_head(stream)?;
    let mut lines = head.split("\r\n");
    let request = lines.next().unwrap_or_default();
    let header = headers(lines);
    let asks = |name: &str, wanted: &str| {
        header(name).is_some_and(|v| v.split(',').any(|item| item.trim().eq_ignore_ascii_case(wanted)))
    };
    let key = header("sec-websocket-key").filter(|key| STANDARD.decode(key).is_ok_and(|k| k.len() == 16));
    let valid = request.starts_with("GET ")
        && asks("upgrade", "websocket")
        && asks("connection", "upgrade")
        && header("sec-websocket-version") == Some("13");
    let Some(key) = key.filter(|_| valid) else {
        stream.write_all(b"HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n")?;
        return Err(invalid("not a WebSocket request"));
    };
    let response = format!(
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\
         Sec-WebSocket-Accept: {}\r\n\r\n",
        accept_key(key)
    );
    stream.write_all(response.as_bytes())?;
    stream.flush()
}

/// Opens a connection to a server.
pub fn connect(stream: &mut (impl Read + Write), host: &str) -> io::Result<()> {
    let key = STANDARD.encode(random::<16>()?);
    write!(
        stream,
        "GET / HTTP/1.1\r\nHost: {host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\
         Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
    )?;
    stream.flush()?;
    let head = read_head(stream)?;
    let mut lines = head.split("\r\n");
    let switched = lines
        .next()
        .is_some_and(|status| status.starts_with("HTTP/1.1 101"));
    if !switched || headers(lines)("sec-websocket-accept") != Some(accept_key(&key).as_str()) {
        return Err(invalid("the server does not speak WebSocket"));
    }
    Ok(())
}

fn accept_key(key: &str) -> String {
    STANDARD.encode(
        Sha1::new()
            .chain_update(key)
            .chain_update(ACCEPT_SUFFIX)
            .finalize(),
    )
}

/// One byte at a time: what follows the head belongs to the frames. It is read once per connection.
fn read_head(stream: &mut impl Read) -> io::Result<String> {
    let mut head = Vec::new();
    let mut byte = [0];
    while !head.ends_with(b"\r\n\r\n") {
        if head.len() == MAX_HEAD {
            return Err(invalid("the request is too long"));
        }
        stream.read_exact(&mut byte)?;
        head.push(byte[0]);
    }
    String::from_utf8(head).map_err(|_| invalid("the request is not text"))
}

fn headers<'a>(lines: impl Iterator<Item = &'a str>) -> impl Fn(&str) -> Option<&'a str> {
    let headers: Vec<(&str, &str)> = lines.filter_map(|line| line.split_once(':')).collect();
    move |wanted| {
        headers
            .iter()
            .find(|(name, _)| name.eq_ignore_ascii_case(wanted))
            .map(|(_, v)| v.trim())
    }
}

pub struct Reader<R> {
    stream: R,
    role: Role,
    limit: usize,
    /// The message whose first frames came: its opcode, and its bytes so far.
    partial: Option<(u8, Vec<u8>)>,
}

impl<R: Read> Reader<R> {
    /// A message longer than `limit` ends the connection.
    pub fn new(stream: R, role: Role, limit: usize) -> Self {
        Self {
            stream,
            role,
            limit,
            partial: None,
        }
    }

    /// The next whole message. A ping is the caller's to answer.
    pub fn read(&mut self) -> io::Result<Message> {
        loop {
            let mut head = [0; 2];
            self.stream.read_exact(&mut head)?;
            let last = head[0] & 0x80 != 0;
            let opcode = head[0] & 0x0F;
            if head[0] & 0x70 != 0 {
                return Err(invalid("an extension nobody agreed on"));
            }
            let masked = head[1] & 0x80 != 0;
            if masked != (self.role == Role::Server) {
                return Err(invalid("wrong masking"));
            }
            let length = match head[1] & 0x7F {
                126 => u64::from(u16::from_be_bytes(self.array()?)),
                127 => u64::from_be_bytes(self.array()?),
                short => u64::from(short),
            };
            let is_control = opcode & 0x8 != 0;
            if is_control && (!last || length > MAX_CONTROL as u64) {
                return Err(invalid("a control frame too long or in pieces"));
            }
            let before = if is_control {
                0
            } else {
                self.partial.as_ref().map_or(0, |(_, bytes)| bytes.len())
            };
            if length > (self.limit.max(MAX_CONTROL) - before) as u64 {
                return Err(invalid("a message too long"));
            }
            let mask = if masked { self.array()? } else { [0; 4] };
            let mut payload = vec![0; length as usize];
            self.stream.read_exact(&mut payload)?;
            apply_mask(&mut payload, mask);
            match opcode {
                0x0 => {
                    let Some((_, bytes)) = &mut self.partial else {
                        return Err(invalid("a piece of nothing"));
                    };
                    bytes.extend_from_slice(&payload);
                }
                0x1 | 0x2 if self.partial.is_none() => self.partial = Some((opcode, payload)),
                0x8 => return Ok(Message::Close),
                0x9 => return Ok(Message::Ping(payload)),
                0xA => return Ok(Message::Pong(payload)),
                _ => return Err(invalid("an unexpected frame")),
            }
            if last {
                return Ok(match self.partial.take() {
                    Some((0x1, bytes)) => Message::Text(bytes),
                    Some((_, bytes)) => Message::Binary(bytes),
                    None => unreachable!("set just above"),
                });
            }
        }
    }

    fn array<const N: usize>(&mut self) -> io::Result<[u8; N]> {
        let mut bytes = [0; N];
        self.stream.read_exact(&mut bytes)?;
        Ok(bytes)
    }
}

/// The bytes of a whole message, in one frame.
pub fn encode(message: &Message, role: Role) -> io::Result<Vec<u8>> {
    let (opcode, payload): (u8, &[u8]) = match message {
        Message::Text(bytes) => (0x1, bytes),
        Message::Binary(bytes) => (0x2, bytes),
        Message::Close => (0x8, &[]),
        Message::Ping(bytes) => (0x9, bytes),
        Message::Pong(bytes) => (0xA, bytes),
    };
    let mask_bit = if role == Role::Client { 0x80 } else { 0 };
    let mut frame = Vec::with_capacity(payload.len() + 14);
    frame.push(0x80 | opcode);
    match payload.len() {
        length @ 0..=125 => frame.push(mask_bit | length as u8),
        length @ 126..=0xFFFF => {
            frame.push(mask_bit | 126);
            frame.extend_from_slice(&(length as u16).to_be_bytes());
        }
        length => {
            frame.push(mask_bit | 127);
            frame.extend_from_slice(&(length as u64).to_be_bytes());
        }
    }
    if role == Role::Client {
        let mask = random()?;
        frame.extend_from_slice(&mask);
        let start = frame.len();
        frame.extend_from_slice(payload);
        apply_mask(&mut frame[start..], mask);
    } else {
        frame.extend_from_slice(payload);
    }
    Ok(frame)
}

fn apply_mask(bytes: &mut [u8], mask: [u8; 4]) {
    for (byte, key) in bytes.iter_mut().zip(mask.iter().cycle()) {
        *byte ^= key;
    }
}

fn random<const N: usize>() -> io::Result<[u8; N]> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|error| io::Error::other(error.to_string()))?;
    Ok(bytes)
}

fn invalid(what: &str) -> io::Error {
    io::Error::new(ErrorKind::InvalidData, what)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Duplex {
        input: io::Cursor<Vec<u8>>,
        output: Vec<u8>,
    }

    impl Read for Duplex {
        fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
            self.input.read(buffer)
        }
    }

    impl Write for Duplex {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            self.output.write(bytes)
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    fn accept_request(request: &str) -> (io::Result<()>, String) {
        let mut stream = Duplex {
            input: io::Cursor::new(request.into()),
            output: Vec::new(),
        };
        let result = accept(&mut stream);
        (result, String::from_utf8(stream.output).unwrap())
    }

    #[test]
    fn the_handshake_is_the_one_of_the_rfc() {
        let (result, response) = accept_request(
            "GET / HTTP/1.1\r\nHost: pc:7717\r\nupgrade: WebSocket\r\nConnection: keep-alive, Upgrade\r\n\
             Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
        );
        assert!(result.is_ok());
        assert!(response.contains("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"));
    }

    #[test]
    fn a_plain_http_request_is_refused() {
        let (result, response) = accept_request("GET / HTTP/1.1\r\nHost: pc\r\n\r\n");
        assert!(result.is_err());
        assert!(response.starts_with("HTTP/1.1 400"));
    }

    #[test]
    fn messages_of_every_length_read_back_both_ways() {
        for (writes, reads) in [(Role::Client, Role::Server), (Role::Server, Role::Client)] {
            for length in [0, 1, 125, 126, 65_535, 65_536, 200_000] {
                let message = Message::Binary((0..length).map(|i| i as u8).collect());
                let bytes = encode(&message, writes).unwrap();
                assert_eq!(Reader::new(&bytes[..], reads, 1 << 20).read().unwrap(), message);
            }
        }
    }

    #[test]
    fn a_ping_may_come_between_the_pieces_of_a_message() {
        let bytes = [0x01, 2, b'h', b'e', 0x89, 1, b'!', 0x80, 1, b'y'];
        let mut reader = Reader::new(&bytes[..], Role::Client, 100);
        assert_eq!(reader.read().unwrap(), Message::Ping(b"!".to_vec()));
        assert_eq!(reader.read().unwrap(), Message::Text(b"hey".to_vec()));
    }

    #[test]
    fn a_message_past_the_limit_is_never_read_into_memory() {
        let bytes = [0x82, 127, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];
        let error = Reader::new(&bytes[..], Role::Client, 1000).read().unwrap_err();
        assert_eq!(error.kind(), ErrorKind::InvalidData);
        let pieces = [&[0x02, 100][..], &[0; 100], &[0x80, 100], &[0; 100]].concat();
        assert!(Reader::new(&pieces[..], Role::Client, 150).read().is_err());
    }

    /// Whatever arrives, reading ends with a message or an error.
    #[test]
    fn random_bytes_never_panic() {
        for _ in 0..20_000 {
            let noise: [u8; 48] = random().unwrap();
            for role in [Role::Client, Role::Server] {
                let mut reader = Reader::new(&noise[..], role, 200);
                while reader.read().is_ok() {}
            }
        }
    }
}
