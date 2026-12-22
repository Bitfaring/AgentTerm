pub type SessionId = u32;

/// The largest frame sent, header included. A longer message goes in pieces.
pub const MAX_FRAME: usize = 256 * 1024;
pub const HEADER_LEN: usize = 5;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum FrameKind {
    /// Host to client: what the program wrote.
    Output = 0,
    /// Client to host: keystrokes and pasted text.
    Input = 1,
    /// Either way: a piece of a message too long for one frame.
    MessagePart = 2,
    /// The last piece: the message can be read.
    MessageEnd = 3,
}

/// A binary frame: one byte of kind, the session (or the number of a message in pieces) in four
/// bytes, big endian, then the bytes themselves.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Frame<'a> {
    pub kind: FrameKind,
    pub session: SessionId,
    pub payload: &'a [u8],
}

impl<'a> Frame<'a> {
    pub fn encode(&self) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(HEADER_LEN + self.payload.len());
        bytes.push(self.kind as u8);
        bytes.extend_from_slice(&self.session.to_be_bytes());
        bytes.extend_from_slice(self.payload);
        bytes
    }

    /// `None` for a frame too short, or of a kind this release does not know.
    pub fn decode(bytes: &'a [u8]) -> Option<Self> {
        let (header, payload) = bytes.split_at_checked(HEADER_LEN)?;
        let kind = match header[0] {
            0 => FrameKind::Output,
            1 => FrameKind::Input,
            2 => FrameKind::MessagePart,
            3 => FrameKind::MessageEnd,
            _ => return None,
        };
        let session = u32::from_be_bytes(header[1..].try_into().ok()?);
        Some(Self {
            kind,
            session,
            payload,
        })
    }
}

/// The frames that carry a message too long for one, or `None` when it fits in one text frame.
pub fn split_message(message: &[u8], number: u32) -> Option<Vec<Vec<u8>>> {
    if message.len() <= MAX_FRAME {
        return None;
    }
    let pieces: Vec<&[u8]> = message.chunks(MAX_FRAME - HEADER_LEN).collect();
    let last = pieces.len() - 1;
    let frames = pieces.iter().enumerate().map(|(index, payload)| {
        let kind = if index == last {
            FrameKind::MessageEnd
        } else {
            FrameKind::MessagePart
        };
        Frame {
            kind,
            session: number,
            payload,
        }
        .encode()
    });
    Some(frames.collect())
}

/// Joins the pieces of a long message.
#[derive(Debug)]
pub struct Joiner {
    limit: usize,
    number: Option<u32>,
    bytes: Vec<u8>,
    too_long: bool,
}

impl Joiner {
    /// A message longer than `limit` is not kept, and is refused at its end.
    pub fn new(limit: usize) -> Self {
        Self {
            limit,
            number: None,
            bytes: Vec::new(),
            too_long: false,
        }
    }

    /// The whole message once its last piece came. `Some(Err(()))` when it was too long.
    #[allow(clippy::result_unit_err)]
    pub fn add(&mut self, frame: &Frame<'_>) -> Option<Result<Vec<u8>, ()>> {
        if !matches!(frame.kind, FrameKind::MessagePart | FrameKind::MessageEnd) {
            return None;
        }
        // Pieces of another message: what came before will never be whole.
        if self.number != Some(frame.session) {
            self.number = Some(frame.session);
            self.bytes.clear();
            self.too_long = false;
        }
        if self.bytes.len() + frame.payload.len() > self.limit {
            self.too_long = true;
            self.bytes = Vec::new();
        }
        if !self.too_long {
            self.bytes.extend_from_slice(frame.payload);
        }
        if frame.kind != FrameKind::MessageEnd {
            return None;
        }
        self.number = None;
        let whole = std::mem::take(&mut self.bytes);
        Some(if std::mem::take(&mut self.too_long) {
            Err(())
        } else {
            Ok(whole)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_frame_reads_back_as_written() {
        let frame = Frame {
            kind: FrameKind::Input,
            session: 0x0102_0304,
            payload: b"ls\r",
        };
        let bytes = frame.encode();
        assert_eq!(bytes, [1, 1, 2, 3, 4, b'l', b's', b'\r']);
        assert_eq!(Frame::decode(&bytes), Some(frame));
    }

    #[test]
    fn a_short_or_unknown_frame_is_ignored() {
        assert_eq!(Frame::decode(&[0, 0, 0, 0]), None);
        assert_eq!(Frame::decode(&[9, 0, 0, 0, 1, 65]), None);
    }

    #[test]
    fn a_long_message_is_joined_from_its_pieces() {
        let message = vec![7u8; MAX_FRAME * 2 + 3];
        let frames = split_message(&message, 5).expect("too long for one frame");
        assert!(frames.iter().all(|f| f.len() <= MAX_FRAME));
        let mut joiner = Joiner::new(usize::MAX);
        let mut whole = None;
        for bytes in &frames {
            whole = joiner.add(&Frame::decode(bytes).unwrap());
        }
        assert_eq!(whole, Some(Ok(message)));
        assert!(split_message(b"short", 1).is_none());
    }

    #[test]
    fn a_message_past_the_limit_is_refused_and_the_next_one_read() {
        let mut joiner = Joiner::new(4);
        let part = |kind, session, payload| Frame {
            kind,
            session,
            payload,
        };
        assert_eq!(joiner.add(&part(FrameKind::MessagePart, 1, b"abc")), None);
        assert_eq!(joiner.add(&part(FrameKind::MessagePart, 1, b"def")), None);
        assert_eq!(joiner.add(&part(FrameKind::MessageEnd, 1, b"g")), Some(Err(())));
        assert_eq!(
            joiner.add(&part(FrameKind::MessageEnd, 2, b"ok")),
            Some(Ok(b"ok".to_vec()))
        );
    }
}
