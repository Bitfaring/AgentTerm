//! The sync protocol between a host and its remote clients (DESIGN section 9).
//!
//! Binary WebSocket messages: a type byte, then fields as varints and length-prefixed UTF-8. No
//! I/O here, and decoding borrows from the message instead of allocating: a frame's lines are read
//! through an iterator.
//!
//! Only the host emulates (D3): a client is sent the screen as lines of styled runs, with each
//! run's cell width decided by the host, and sends keys by their W3C name and text as UTF-8.

use std::fmt;

/// The protocol's number. It starts at 100 so that a v1 app and a v2 app never take each other for
/// their own (DESIGN section 9).
pub const PROTOCOL: u32 = 101;

/// What kind of device a client is, for the host's list of devices.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum DeviceKind {
    Other = 0,
    IPhone = 1,
    IPad = 2,
    Android = 3,
    Browser = 4,
    Mac = 5,
    Windows = 6,
    Linux = 7,
}

impl DeviceKind {
    fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::IPhone,
            2 => Self::IPad,
            3 => Self::Android,
            4 => Self::Browser,
            5 => Self::Mac,
            6 => Self::Windows,
            7 => Self::Linux,
            _ => Self::Other,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Other => "other",
            Self::IPhone => "iphone",
            Self::IPad => "ipad",
            Self::Android => "android",
            Self::Browser => "browser",
            Self::Mac => "mac",
            Self::Windows => "windows",
            Self::Linux => "linux",
        }
    }

    pub fn from_name(name: &str) -> Self {
        match name {
            "iphone" => Self::IPhone,
            "ipad" => Self::IPad,
            "android" => Self::Android,
            "browser" => Self::Browser,
            "mac" => Self::Mac,
            "windows" => Self::Windows,
            "linux" => Self::Linux,
            _ => Self::Other,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Device<'a> {
    pub name: &'a str,
    pub kind: DeviceKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum KeyAction {
    Release = 0,
    Press = 1,
    Repeat = 2,
}

/// Modifier bits of `Key`, the same as the core's `MODS_*`.
pub const MOD_SHIFT: u16 = 1;
pub const MOD_CTRL: u16 = 2;
pub const MOD_ALT: u16 = 4;
pub const MOD_SUPER: u16 = 8;

/// A message from a client.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ClientMessage<'a> {
    /// First message of a device that is not paired yet: the code the host shows.
    Pair {
        code: &'a str,
        device: Device<'a>,
    },
    /// First message of a paired device.
    Hello {
        protocol: u32,
        token: &'a str,
        device: Device<'a>,
    },
    /// Asks for the tabs; they are sent again whenever they change.
    List,
    /// A new tab; the host answers with `Opened` and the same `request`. `cwd` is the folder its
    /// shell starts in, empty for the home folder.
    Open {
        cols: u16,
        rows: u16,
        request: u64,
        cwd: &'a str,
    },
    Close {
        session: u64,
    },
    /// Starts viewing a session; `cols` x `rows` is the grid that fits the client.
    Attach {
        session: u64,
        cols: u16,
        rows: u16,
    },
    Detach {
        session: u64,
    },
    /// The client has drawn the frame of that generation: the host may send the next.
    Ack {
        session: u64,
        generation: u64,
    },
    /// A key, by its W3C code name ("Enter", "ArrowUp", "KeyC"); `text` is what it types.
    Key {
        session: u64,
        key: &'a str,
        mods: u16,
        action: KeyAction,
        text: &'a str,
    },
    /// Typed or composed text, or pasted text when `paste`.
    Text {
        session: u64,
        text: &'a str,
        paste: bool,
    },
    /// A message from the compose field: typed, then Return (DESIGN section 11).
    Submit {
        session: u64,
        text: &'a str,
    },
    /// The grid that fits this client now.
    Resize {
        session: u64,
        cols: u16,
        rows: u16,
    },
    /// This client is being used: the session takes its grid.
    TakeControl {
        session: u64,
        cols: u16,
        rows: u16,
    },
    /// Moves the session's view into the scrollback, in rows; negative is up.
    Scroll {
        session: u64,
        rows: i32,
    },
    /// The messages below are taken only from the app on the host's own machine, which reaches
    /// the service through its local socket (DESIGN section 2, "Processes").
    ///
    /// Asks for `Service` and `Devices`; both are sent again whenever they change.
    Watch,
    /// Lets devices on the tailnet in, or stops them.
    SetRemote {
        on: bool,
    },
    /// Opens pairing with a new code (in `Service`), good once, for five minutes.
    StartPairing,
    StopPairing,
    /// Forgets a device, by its id from `Devices`, and closes its connections.
    RemoveDevice {
        id: &'a str,
    },
}

/// Whether the host lets devices in, as `Service` says.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(u8)]
pub enum Remote {
    #[default]
    Off = 0,
    On = 1,
    /// Turned on, and it could not listen: `Service::words` says why.
    Failed = 2,
}

/// The service's state, for the app on its machine.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Service<'a> {
    pub remote: Remote,
    /// Where devices reach it while on: the Tailscale address and port.
    pub address: &'a str,
    /// Why it is off or failed, when it says.
    pub words: &'a str,
    /// Remote clients connected now (the local app is not counted).
    pub clients: u32,
    /// The pairing code while pairing is open, otherwise empty.
    pub pairing_code: &'a str,
    /// Seconds the pairing code has left.
    pub pairing_left: u32,
}

/// A paired device as `Devices` lists it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PairedDevice<'a> {
    /// Its id for `RemoveDevice`: the hash of its token.
    pub id: &'a str,
    pub name: &'a str,
    pub kind: DeviceKind,
    /// Unix seconds.
    pub paired_at: u64,
    /// Unix seconds; 0 for never.
    pub last_seen: u64,
    /// Connected now.
    pub connected: bool,
    /// How many tabs it shows now.
    pub viewing: u32,
    /// A tab whose grid it sets now (it is using it); 0 for none.
    pub driving: u64,
}

/// A tab as the host lists it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Tab<'a> {
    pub session: u64,
    pub title: &'a str,
    pub cols: u16,
    pub rows: u16,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Cursor {
    pub col: u16,
    pub row: u16,
    pub visible: bool,
    /// 0 block, 1 bar, 2 underline, 3 hollow block, as the core numbers them.
    pub shape: u8,
}

/// A colour: the theme's default, or RGB (0xRRGGBB). Defaults stay symbolic so each client can
/// use its own theme.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Color {
    #[default]
    Default,
    Rgb(u32),
}

/// Cells of one style. `wide` cells take two columns each.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Run<'a> {
    pub foreground: Color,
    pub background: Color,
    /// The core's `CELL_*` flags, without the width ones.
    pub flags: u16,
    pub wide: bool,
    /// The whole text is one cell (a grapheme cluster: an emoji sequence, a letter with combining
    /// marks). Otherwise every code point is a cell. The host decides; clients need no Unicode
    /// tables (DESIGN section 9).
    pub cluster: bool,
    /// The cells' text; blank cells are spaces.
    pub text: &'a str,
}

/// Bits of a run's shape byte.
const RUN_WIDE: u8 = 1;
const RUN_CLUSTER: u8 = 2;

/// A frame's header; its lines follow, read with `FrameLines`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FrameHeader {
    pub session: u64,
    pub epoch: u32,
    pub generation: u64,
    pub cols: u16,
    pub rows: u16,
    pub cursor: Cursor,
}

/// A message from the host.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HostMessage<'a> {
    Welcome {
        protocol: u32,
        /// The machine's name, to show.
        host: &'a str,
        /// The machine's id: the same across addresses and restarts.
        host_id: &'a str,
    },
    /// The answer to `Pair`: the device's token, which it keeps and sends in `Hello`.
    Paired {
        token: &'a str,
    },
    Tabs(Tabs<'a>),
    /// The lines that changed since the generation the client acknowledged.
    Frame(FrameHeader, FrameLines<'a>),
    /// The session's grid, whether this client is the one driving it, and who is: a device's name
    /// and kind, or the host's own name for its app; an empty name for nobody.
    Resized {
        session: u64,
        cols: u16,
        rows: u16,
        driving: bool,
        driver: Device<'a>,
    },
    Ended {
        session: u64,
        code: i32,
    },
    Bell {
        session: u64,
    },
    Error {
        code: u16,
        words: &'a str,
    },
    /// The answer to `Open`: the tab it made.
    Opened {
        request: u64,
        session: u64,
    },
    /// Local app only: the service's state.
    Service(Service<'a>),
    /// Local app only: the paired devices.
    Devices(PairedDevices<'a>),
}

/// Error codes of `HostMessage::Error`.
pub mod error {
    pub const UNKNOWN_DEVICE: u16 = 1;
    pub const WRONG_CODE: u16 = 2;
    pub const PROTOCOL: u16 = 3;
    pub const NO_SUCH_SESSION: u16 = 4;
    pub const TOO_SLOW: u16 = 5;
    /// A message only the local app may send came from a device.
    pub const NOT_LOCAL: u16 = 6;
    /// The service could not do what was asked; the words say why.
    pub const FAILED: u16 = 7;
}

mod tag {
    pub const PAIR: u8 = 1;
    pub const HELLO: u8 = 2;
    pub const LIST: u8 = 3;
    pub const OPEN: u8 = 4;
    pub const CLOSE: u8 = 5;
    pub const ATTACH: u8 = 6;
    pub const DETACH: u8 = 7;
    pub const ACK: u8 = 8;
    pub const KEY: u8 = 9;
    pub const TEXT: u8 = 10;
    pub const SUBMIT: u8 = 11;
    pub const RESIZE: u8 = 12;
    pub const TAKE_CONTROL: u8 = 13;
    pub const SCROLL: u8 = 14;
    pub const WATCH: u8 = 15;
    pub const SET_REMOTE: u8 = 16;
    pub const START_PAIRING: u8 = 17;
    pub const STOP_PAIRING: u8 = 18;
    pub const REMOVE_DEVICE: u8 = 19;

    pub const WELCOME: u8 = 128;
    pub const PAIRED: u8 = 129;
    pub const TABS: u8 = 130;
    pub const FRAME: u8 = 131;
    pub const RESIZED: u8 = 132;
    pub const ENDED: u8 = 133;
    pub const BELL: u8 = 134;
    pub const ERROR: u8 = 135;
    pub const OPENED: u8 = 136;
    pub const SERVICE: u8 = 137;
    pub const DEVICES: u8 = 138;
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DecodeError {
    Truncated,
    UnknownType(u8),
    NotUtf8,
    TooLarge,
}

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Truncated => f.write_str("the message ends too soon"),
            Self::UnknownType(tag) => write!(f, "unknown message type {tag}"),
            Self::NotUtf8 => f.write_str("text that is not UTF-8"),
            Self::TooLarge => f.write_str("a number too large for its field"),
        }
    }
}

impl std::error::Error for DecodeError {}

// ---------------------------------------------------------------------------------------------
// Writing

/// Appends fields to a message.
pub struct Writer<'a> {
    out: &'a mut Vec<u8>,
}

impl<'a> Writer<'a> {
    pub fn new(out: &'a mut Vec<u8>) -> Self {
        Self { out }
    }

    pub fn u8(&mut self, value: u8) -> &mut Self {
        self.out.push(value);
        self
    }

    pub fn varint(&mut self, mut value: u64) -> &mut Self {
        while value >= 0x80 {
            self.out.push(value as u8 | 0x80);
            value >>= 7;
        }
        self.out.push(value as u8);
        self
    }

    /// A signed number, zigzag encoded so small negative numbers stay short.
    pub fn signed(&mut self, value: i64) -> &mut Self {
        self.varint(((value << 1) ^ (value >> 63)) as u64)
    }

    pub fn str(&mut self, value: &str) -> &mut Self {
        self.varint(value.len() as u64);
        self.out.extend_from_slice(value.as_bytes());
        self
    }

    pub fn bool(&mut self, value: bool) -> &mut Self {
        self.u8(value as u8)
    }

    fn color(&mut self, color: Color) -> &mut Self {
        match color {
            Color::Default => self.varint(0),
            Color::Rgb(rgb) => self.varint(u64::from(rgb & 0xFF_FFFF) + 1),
        }
    }

    fn device(&mut self, device: Device<'_>) -> &mut Self {
        self.str(device.name).u8(device.kind as u8)
    }
}

impl ClientMessage<'_> {
    pub fn encode(&self, out: &mut Vec<u8>) {
        let mut w = Writer::new(out);
        match *self {
            Self::Pair { code, device } => {
                w.u8(tag::PAIR).str(code).device(device);
            }
            Self::Hello {
                protocol,
                token,
                device,
            } => {
                w.u8(tag::HELLO)
                    .varint(protocol.into())
                    .str(token)
                    .device(device);
            }
            Self::List => {
                w.u8(tag::LIST);
            }
            Self::Open {
                cols,
                rows,
                request,
                cwd,
            } => {
                w.u8(tag::OPEN)
                    .varint(cols.into())
                    .varint(rows.into())
                    .varint(request)
                    .str(cwd);
            }
            Self::Close { session } => {
                w.u8(tag::CLOSE).varint(session);
            }
            Self::Attach {
                session,
                cols,
                rows,
            } => {
                w.u8(tag::ATTACH)
                    .varint(session)
                    .varint(cols.into())
                    .varint(rows.into());
            }
            Self::Detach { session } => {
                w.u8(tag::DETACH).varint(session);
            }
            Self::Ack {
                session,
                generation,
            } => {
                w.u8(tag::ACK).varint(session).varint(generation);
            }
            Self::Key {
                session,
                key,
                mods,
                action,
                text,
            } => {
                w.u8(tag::KEY)
                    .varint(session)
                    .str(key)
                    .varint(mods.into())
                    .u8(action as u8)
                    .str(text);
            }
            Self::Text {
                session,
                text,
                paste,
            } => {
                w.u8(tag::TEXT).varint(session).str(text).bool(paste);
            }
            Self::Submit { session, text } => {
                w.u8(tag::SUBMIT).varint(session).str(text);
            }
            Self::Resize {
                session,
                cols,
                rows,
            } => {
                w.u8(tag::RESIZE)
                    .varint(session)
                    .varint(cols.into())
                    .varint(rows.into());
            }
            Self::TakeControl {
                session,
                cols,
                rows,
            } => {
                w.u8(tag::TAKE_CONTROL)
                    .varint(session)
                    .varint(cols.into())
                    .varint(rows.into());
            }
            Self::Scroll { session, rows } => {
                w.u8(tag::SCROLL).varint(session).signed(rows.into());
            }
            Self::Watch => {
                w.u8(tag::WATCH);
            }
            Self::SetRemote { on } => {
                w.u8(tag::SET_REMOTE).bool(on);
            }
            Self::StartPairing => {
                w.u8(tag::START_PAIRING);
            }
            Self::StopPairing => {
                w.u8(tag::STOP_PAIRING);
            }
            Self::RemoveDevice { id } => {
                w.u8(tag::REMOVE_DEVICE).str(id);
            }
        }
    }

    pub fn decode(bytes: &[u8]) -> Result<ClientMessage<'_>, DecodeError> {
        let mut r = Reader::new(bytes);
        let message = match r.u8()? {
            tag::PAIR => ClientMessage::Pair {
                code: r.str()?,
                device: r.device()?,
            },
            tag::HELLO => ClientMessage::Hello {
                protocol: r.u32()?,
                token: r.str()?,
                device: r.device()?,
            },
            tag::LIST => ClientMessage::List,
            tag::OPEN => ClientMessage::Open {
                cols: r.u16()?,
                rows: r.u16()?,
                request: r.varint()?,
                cwd: r.str()?,
            },
            tag::CLOSE => ClientMessage::Close {
                session: r.varint()?,
            },
            tag::ATTACH => ClientMessage::Attach {
                session: r.varint()?,
                cols: r.u16()?,
                rows: r.u16()?,
            },
            tag::DETACH => ClientMessage::Detach {
                session: r.varint()?,
            },
            tag::ACK => ClientMessage::Ack {
                session: r.varint()?,
                generation: r.varint()?,
            },
            tag::KEY => ClientMessage::Key {
                session: r.varint()?,
                key: r.str()?,
                mods: r.u16()?,
                action: match r.u8()? {
                    0 => KeyAction::Release,
                    2 => KeyAction::Repeat,
                    _ => KeyAction::Press,
                },
                text: r.str()?,
            },
            tag::TEXT => ClientMessage::Text {
                session: r.varint()?,
                text: r.str()?,
                paste: r.bool()?,
            },
            tag::SUBMIT => ClientMessage::Submit {
                session: r.varint()?,
                text: r.str()?,
            },
            tag::RESIZE => ClientMessage::Resize {
                session: r.varint()?,
                cols: r.u16()?,
                rows: r.u16()?,
            },
            tag::TAKE_CONTROL => ClientMessage::TakeControl {
                session: r.varint()?,
                cols: r.u16()?,
                rows: r.u16()?,
            },
            tag::SCROLL => ClientMessage::Scroll {
                session: r.varint()?,
                rows: i32::try_from(r.signed()?).map_err(|_| DecodeError::TooLarge)?,
            },
            tag::WATCH => ClientMessage::Watch,
            tag::SET_REMOTE => ClientMessage::SetRemote { on: r.bool()? },
            tag::START_PAIRING => ClientMessage::StartPairing,
            tag::STOP_PAIRING => ClientMessage::StopPairing,
            tag::REMOVE_DEVICE => ClientMessage::RemoveDevice { id: r.str()? },
            other => return Err(DecodeError::UnknownType(other)),
        };
        Ok(message)
    }
}

/// Writes a `Tabs` message one tab at a time.
pub fn encode_tabs<'t>(out: &mut Vec<u8>, tabs: impl ExactSizeIterator<Item = Tab<'t>>) {
    let mut w = Writer::new(out);
    w.u8(tag::TABS).varint(tabs.len() as u64);
    for tab in tabs {
        w.varint(tab.session)
            .str(tab.title)
            .varint(tab.cols.into())
            .varint(tab.rows.into());
    }
}

/// Writes a `Devices` message one device at a time.
pub fn encode_devices<'d>(
    out: &mut Vec<u8>,
    devices: impl ExactSizeIterator<Item = PairedDevice<'d>>,
) {
    let mut w = Writer::new(out);
    w.u8(tag::DEVICES).varint(devices.len() as u64);
    for device in devices {
        w.str(device.id)
            .str(device.name)
            .u8(device.kind as u8)
            .varint(device.paired_at)
            .varint(device.last_seen)
            .bool(device.connected)
            .varint(device.viewing.into())
            .varint(device.driving);
    }
}

/// Writes a `Frame` message: the header, then lines added with `FrameWriter::line`.
pub struct FrameWriter<'a> {
    out: &'a mut Vec<u8>,
    count_at: usize,
    count: u32,
}

/// The most lines a frame can say it holds: its count is written in a fixed 3 bytes, filled in
/// when the frame is done.
const FRAME_COUNT_BYTES: usize = 3;

impl<'a> FrameWriter<'a> {
    pub fn new(out: &'a mut Vec<u8>, header: &FrameHeader) -> Self {
        let mut w = Writer::new(out);
        w.u8(tag::FRAME)
            .varint(header.session)
            .varint(header.epoch.into())
            .varint(header.generation)
            .varint(header.cols.into())
            .varint(header.rows.into())
            .varint(header.cursor.col.into())
            .varint(header.cursor.row.into())
            .bool(header.cursor.visible)
            .u8(header.cursor.shape);
        let count_at = out.len();
        out.extend_from_slice(&[0x80, 0x80, 0x00]);
        Self {
            out,
            count_at,
            count: 0,
        }
    }

    /// One line: its row on the screen, then its runs from column 0. Columns after the last run
    /// are blank, in the default colours.
    pub fn line<'r>(&mut self, row: u16, runs: impl ExactSizeIterator<Item = Run<'r>>) {
        let mut w = Writer::new(self.out);
        w.varint(row.into()).varint(runs.len() as u64);
        for run in runs {
            w.color(run.foreground)
                .color(run.background)
                .varint(run.flags.into())
                .u8(if run.wide { RUN_WIDE } else { 0 } | if run.cluster { RUN_CLUSTER } else { 0 })
                .str(run.text);
        }
        self.count += 1;
    }

    /// Fills in the number of lines.
    pub fn finish(self) {
        // A three-byte varint whatever the value, so the header did not have to move.
        let count = self.count.min((1 << (7 * FRAME_COUNT_BYTES)) - 1);
        let bytes = &mut self.out[self.count_at..self.count_at + FRAME_COUNT_BYTES];
        bytes[0] = (count & 0x7F) as u8 | 0x80;
        bytes[1] = ((count >> 7) & 0x7F) as u8 | 0x80;
        bytes[2] = ((count >> 14) & 0x7F) as u8;
    }
}

impl HostMessage<'_> {
    /// Writes every message but `Tabs` and `Frame`, which have writers of their own.
    pub fn encode(&self, out: &mut Vec<u8>) {
        let mut w = Writer::new(out);
        match *self {
            Self::Welcome {
                protocol,
                host,
                host_id,
            } => {
                w.u8(tag::WELCOME)
                    .varint(protocol.into())
                    .str(host)
                    .str(host_id);
            }
            Self::Paired { token } => {
                w.u8(tag::PAIRED).str(token);
            }
            Self::Tabs(_) | Self::Frame(..) | Self::Devices(_) => {
                panic!("Tabs, Frame and Devices have writers of their own")
            }
            Self::Opened { request, session } => {
                w.u8(tag::OPENED).varint(request).varint(session);
            }
            Self::Service(service) => {
                w.u8(tag::SERVICE)
                    .u8(service.remote as u8)
                    .str(service.address)
                    .str(service.words)
                    .varint(service.clients.into())
                    .str(service.pairing_code)
                    .varint(service.pairing_left.into());
            }
            Self::Resized {
                session,
                cols,
                rows,
                driving,
                driver,
            } => {
                w.u8(tag::RESIZED)
                    .varint(session)
                    .varint(cols.into())
                    .varint(rows.into())
                    .bool(driving)
                    .str(driver.name)
                    .u8(driver.kind as u8);
            }
            Self::Ended { session, code } => {
                w.u8(tag::ENDED).varint(session).signed(code.into());
            }
            Self::Bell { session } => {
                w.u8(tag::BELL).varint(session);
            }
            Self::Error { code, words } => {
                w.u8(tag::ERROR).varint(code.into()).str(words);
            }
        }
    }

    pub fn decode(bytes: &[u8]) -> Result<HostMessage<'_>, DecodeError> {
        let mut r = Reader::new(bytes);
        let message = match r.u8()? {
            tag::WELCOME => HostMessage::Welcome {
                protocol: r.u32()?,
                host: r.str()?,
                host_id: r.str()?,
            },
            tag::PAIRED => HostMessage::Paired { token: r.str()? },
            tag::TABS => {
                let count = r.varint()?;
                HostMessage::Tabs(Tabs {
                    reader: Reader::new(r.rest()),
                    left: count,
                })
            }
            tag::FRAME => {
                let header = FrameHeader {
                    session: r.varint()?,
                    epoch: r.u32()?,
                    generation: r.varint()?,
                    cols: r.u16()?,
                    rows: r.u16()?,
                    cursor: Cursor {
                        col: r.u16()?,
                        row: r.u16()?,
                        visible: r.bool()?,
                        shape: r.u8()?,
                    },
                };
                let count = r.varint()?;
                HostMessage::Frame(
                    header,
                    FrameLines {
                        reader: Reader::new(r.rest()),
                        left: count,
                    },
                )
            }
            tag::RESIZED => HostMessage::Resized {
                session: r.varint()?,
                cols: r.u16()?,
                rows: r.u16()?,
                driving: r.bool()?,
                driver: Device {
                    name: r.str()?,
                    kind: DeviceKind::from_u8(r.u8()?),
                },
            },
            tag::ENDED => HostMessage::Ended {
                session: r.varint()?,
                code: i32::try_from(r.signed()?).map_err(|_| DecodeError::TooLarge)?,
            },
            tag::BELL => HostMessage::Bell {
                session: r.varint()?,
            },
            tag::ERROR => HostMessage::Error {
                code: r.u16()?,
                words: r.str()?,
            },
            tag::OPENED => HostMessage::Opened {
                request: r.varint()?,
                session: r.varint()?,
            },
            tag::SERVICE => HostMessage::Service(Service {
                remote: match r.u8()? {
                    1 => Remote::On,
                    2 => Remote::Failed,
                    _ => Remote::Off,
                },
                address: r.str()?,
                words: r.str()?,
                clients: r.u32()?,
                pairing_code: r.str()?,
                pairing_left: r.u32()?,
            }),
            tag::DEVICES => {
                let count = r.varint()?;
                HostMessage::Devices(PairedDevices {
                    reader: Reader::new(r.rest()),
                    left: count,
                })
            }
            other => return Err(DecodeError::UnknownType(other)),
        };
        Ok(message)
    }
}

// ---------------------------------------------------------------------------------------------
// Reading

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Reader<'a> {
    bytes: &'a [u8],
}

impl<'a> Reader<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self { bytes }
    }

    fn rest(&self) -> &'a [u8] {
        self.bytes
    }

    fn u8(&mut self) -> Result<u8, DecodeError> {
        let (&first, rest) = self.bytes.split_first().ok_or(DecodeError::Truncated)?;
        self.bytes = rest;
        Ok(first)
    }

    fn varint(&mut self) -> Result<u64, DecodeError> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = self.u8()?;
            value |= u64::from(byte & 0x7F) << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
        }
        Err(DecodeError::TooLarge)
    }

    fn signed(&mut self) -> Result<i64, DecodeError> {
        let value = self.varint()?;
        Ok((value >> 1) as i64 ^ -((value & 1) as i64))
    }

    fn u16(&mut self) -> Result<u16, DecodeError> {
        u16::try_from(self.varint()?).map_err(|_| DecodeError::TooLarge)
    }

    fn u32(&mut self) -> Result<u32, DecodeError> {
        u32::try_from(self.varint()?).map_err(|_| DecodeError::TooLarge)
    }

    fn bool(&mut self) -> Result<bool, DecodeError> {
        Ok(self.u8()? != 0)
    }

    fn str(&mut self) -> Result<&'a str, DecodeError> {
        let len = usize::try_from(self.varint()?).map_err(|_| DecodeError::TooLarge)?;
        if len > self.bytes.len() {
            return Err(DecodeError::Truncated);
        }
        let (text, rest) = self.bytes.split_at(len);
        self.bytes = rest;
        std::str::from_utf8(text).map_err(|_| DecodeError::NotUtf8)
    }

    fn color(&mut self) -> Result<Color, DecodeError> {
        Ok(match self.varint()? {
            0 => Color::Default,
            value => Color::Rgb(u32::try_from(value - 1).map_err(|_| DecodeError::TooLarge)?),
        })
    }

    fn device(&mut self) -> Result<Device<'a>, DecodeError> {
        Ok(Device {
            name: self.str()?,
            kind: DeviceKind::from_u8(self.u8()?),
        })
    }
}

/// The tabs of a `Tabs` message, read one at a time.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Tabs<'a> {
    reader: Reader<'a>,
    left: u64,
}

impl<'a> Iterator for Tabs<'a> {
    type Item = Result<Tab<'a>, DecodeError>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.left == 0 {
            return None;
        }
        self.left -= 1;
        let r = &mut self.reader;
        Some((|| {
            Ok(Tab {
                session: r.varint()?,
                title: r.str()?,
                cols: r.u16()?,
                rows: r.u16()?,
            })
        })())
    }
}

/// The devices of a `Devices` message, read one at a time.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PairedDevices<'a> {
    reader: Reader<'a>,
    left: u64,
}

impl<'a> Iterator for PairedDevices<'a> {
    type Item = Result<PairedDevice<'a>, DecodeError>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.left == 0 {
            return None;
        }
        self.left -= 1;
        let r = &mut self.reader;
        Some((|| {
            Ok(PairedDevice {
                id: r.str()?,
                name: r.str()?,
                kind: DeviceKind::from_u8(r.u8()?),
                paired_at: r.varint()?,
                last_seen: r.varint()?,
                connected: r.bool()?,
                viewing: r.u32()?,
                driving: r.varint()?,
            })
        })())
    }
}

/// The lines of a `Frame` message, read one at a time; each line's runs are read with `Runs`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct FrameLines<'a> {
    reader: Reader<'a>,
    left: u64,
}

impl<'a> Iterator for FrameLines<'a> {
    type Item = Result<(u16, Runs<'a>), DecodeError>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.left == 0 {
            return None;
        }
        self.left -= 1;
        let r = &mut self.reader;
        Some((|| {
            let row = r.u16()?;
            let count = r.varint()?;
            let start = *r;
            // Skip the runs here, so the next line can be read without reading these.
            for _ in 0..count {
                r.color()?;
                r.color()?;
                r.varint()?;
                r.u8()?;
                r.str()?;
            }
            Ok((
                row,
                Runs {
                    reader: start,
                    left: count,
                },
            ))
        })())
    }
}

/// The runs of one line.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Runs<'a> {
    reader: Reader<'a>,
    left: u64,
}

impl<'a> Iterator for Runs<'a> {
    type Item = Result<Run<'a>, DecodeError>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.left == 0 {
            return None;
        }
        self.left -= 1;
        let r = &mut self.reader;
        Some((|| {
            let foreground = r.color()?;
            let background = r.color()?;
            let flags = u16::try_from(r.varint()?).map_err(|_| DecodeError::TooLarge)?;
            let shape = r.u8()?;
            Ok(Run {
                foreground,
                background,
                flags,
                wide: shape & RUN_WIDE != 0,
                cluster: shape & RUN_CLUSTER != 0,
                text: r.str()?,
            })
        })())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn round_trip(message: ClientMessage<'_>) {
        let mut bytes = Vec::new();
        message.encode(&mut bytes);
        assert_eq!(ClientMessage::decode(&bytes), Ok(message));
    }

    #[test]
    fn client_messages_survive_the_trip() {
        let device = Device {
            name: "iPhone của Mạnh",
            kind: DeviceKind::IPhone,
        };
        round_trip(ClientMessage::Pair {
            code: "482913",
            device,
        });
        round_trip(ClientMessage::Hello {
            protocol: PROTOCOL,
            token: "abc",
            device,
        });
        round_trip(ClientMessage::List);
        round_trip(ClientMessage::Open {
            cols: 50,
            rows: 30,
            request: 7,
            cwd: "/Users/mạnh/dự án",
        });
        round_trip(ClientMessage::Watch);
        round_trip(ClientMessage::SetRemote { on: true });
        round_trip(ClientMessage::StartPairing);
        round_trip(ClientMessage::StopPairing);
        round_trip(ClientMessage::RemoveDevice { id: "ab12" });
        round_trip(ClientMessage::Attach {
            session: 3,
            cols: 45,
            rows: 20,
        });
        round_trip(ClientMessage::Ack {
            session: 3,
            generation: 1 << 40,
        });
        round_trip(ClientMessage::Key {
            session: 3,
            key: "KeyC",
            mods: MOD_CTRL,
            action: KeyAction::Press,
            text: "c",
        });
        round_trip(ClientMessage::Text {
            session: 3,
            text: "việt nam",
            paste: true,
        });
        round_trip(ClientMessage::Submit {
            session: 3,
            text: "xin chào",
        });
        round_trip(ClientMessage::Scroll {
            session: 3,
            rows: -12,
        });
    }

    #[test]
    fn a_frame_reads_back_line_by_line() {
        let header = FrameHeader {
            session: 7,
            epoch: 2,
            generation: 99,
            cols: 80,
            rows: 24,
            cursor: Cursor {
                col: 4,
                row: 1,
                visible: true,
                shape: 0,
            },
        };
        let mut bytes = Vec::new();
        let mut frame = FrameWriter::new(&mut bytes, &header);
        frame.line(
            0,
            [
                Run {
                    foreground: Color::Rgb(0xFF0000),
                    background: Color::Default,
                    flags: 1,
                    wide: false,
                    cluster: false,
                    text: "lỗi: ",
                },
                Run {
                    foreground: Color::Default,
                    background: Color::Default,
                    flags: 0,
                    wide: true,
                    cluster: false,
                    text: "日本",
                },
            ]
            .into_iter(),
        );
        frame.line(5, std::iter::empty());
        frame.finish();

        let HostMessage::Frame(read, lines) = HostMessage::decode(&bytes).unwrap() else {
            panic!("not a frame");
        };
        assert_eq!(read, header);
        let lines: Vec<_> = lines.map(Result::unwrap).collect();
        assert_eq!(lines.len(), 2);
        let (row, runs) = lines[0];
        assert_eq!(row, 0);
        let runs: Vec<_> = runs.map(Result::unwrap).collect();
        assert_eq!(runs[0].text, "lỗi: ");
        assert_eq!(runs[0].foreground, Color::Rgb(0xFF0000));
        assert!(runs[1].wide);
        assert_eq!(runs[1].text, "日本");
        assert_eq!(lines[1].0, 5);
        assert_eq!(lines[1].1.count(), 0);
    }

    #[test]
    fn tabs_read_back() {
        let mut bytes = Vec::new();
        encode_tabs(
            &mut bytes,
            [
                Tab {
                    session: 1,
                    title: "~",
                    cols: 80,
                    rows: 24,
                },
                Tab {
                    session: 2,
                    title: "vim",
                    cols: 120,
                    rows: 40,
                },
            ]
            .into_iter(),
        );
        let HostMessage::Tabs(tabs) = HostMessage::decode(&bytes).unwrap() else {
            panic!("not tabs");
        };
        let tabs: Vec<_> = tabs.map(Result::unwrap).collect();
        assert_eq!(tabs[1].title, "vim");
        assert_eq!(tabs[1].cols, 120);
    }

    #[test]
    fn broken_messages_are_errors_not_panics() {
        assert_eq!(ClientMessage::decode(&[]), Err(DecodeError::Truncated));
        assert_eq!(
            ClientMessage::decode(&[200]),
            Err(DecodeError::UnknownType(200))
        );
        assert_eq!(
            ClientMessage::decode(&[tag::SUBMIT, 1, 5, b'a']),
            Err(DecodeError::Truncated)
        );
        assert_eq!(
            ClientMessage::decode(&[tag::SUBMIT, 1, 1, 0xFF]),
            Err(DecodeError::NotUtf8)
        );
        assert_eq!(
            ClientMessage::decode(&[tag::OPEN, 0xFF, 0xFF, 0x7F, 1]),
            Err(DecodeError::TooLarge)
        );
    }

    #[test]
    fn devices_read_back_one_by_one() {
        let devices = [
            PairedDevice {
                id: "aa",
                name: "iPhone của Mạnh",
                kind: DeviceKind::IPhone,
                paired_at: 1_800_000_000,
                last_seen: 0,
                connected: true,
                viewing: 2,
                driving: 7,
            },
            PairedDevice {
                id: "bb",
                name: "MacBook",
                kind: DeviceKind::Mac,
                paired_at: 1,
                last_seen: 2,
                connected: false,
                viewing: 0,
                driving: 0,
            },
        ];
        let mut bytes = Vec::new();
        encode_devices(&mut bytes, devices.iter().copied());
        let Ok(HostMessage::Devices(read)) = HostMessage::decode(&bytes) else {
            panic!("not a Devices message");
        };
        let read: Vec<PairedDevice> = read.map(Result::unwrap).collect();
        assert_eq!(read, devices);
    }

    #[test]
    fn host_messages_survive_the_trip() {
        for message in [
            HostMessage::Welcome {
                protocol: PROTOCOL,
                host: "macbook",
                host_id: "0123abcd",
            },
            HostMessage::Paired { token: "t0k3n" },
            HostMessage::Resized {
                session: 1,
                cols: 40,
                rows: 20,
                driving: false,
                driver: Device {
                    name: "iPhone của Mạnh",
                    kind: DeviceKind::IPhone,
                },
            },
            HostMessage::Ended {
                session: 1,
                code: -1,
            },
            HostMessage::Error {
                code: error::WRONG_CODE,
                words: "Sai mã",
            },
            HostMessage::Opened {
                request: 9,
                session: 4,
            },
            HostMessage::Service(Service {
                remote: Remote::On,
                address: "100.64.0.1:7720",
                words: "",
                clients: 2,
                pairing_code: "123456",
                pairing_left: 299,
            }),
        ] {
            let mut bytes = Vec::new();
            message.encode(&mut bytes);
            assert_eq!(HostMessage::decode(&bytes), Ok(message));
        }
    }
}
