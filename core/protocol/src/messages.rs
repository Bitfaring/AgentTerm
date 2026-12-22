use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::{Features, SessionId};

/// What `welcome` says for AgentTerm 0.15.2 and earlier, which compare one number for everything.
/// Frozen: those releases are answered as they always were, and newer ones go by [`Features`].
pub const LEGACY_PROTOCOL: u32 = 45;

/// The size of a terminal in cells.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TermSize {
    pub cols: i64,
    pub rows: i64,
}

impl TermSize {
    pub const DEFAULT: Self = Self { cols: 80, rows: 24 };

    pub fn new(cols: i64, rows: i64) -> Self {
        Self { cols, rows }
    }

    /// Within what every pseudo terminal and emulator can handle.
    pub fn clamped(self) -> Self {
        Self {
            cols: self.cols.clamp(2, 1000),
            rows: self.rows.clamp(2, 1000),
        }
    }
}

/// What a device is. A kind this release does not know is read as [`DeviceKind::Other`], so that a
/// new sort of device never makes a message unreadable.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DeviceKind {
    Mac,
    Iphone,
    Ipad,
    Windows,
    Linux,
    Android,
    #[serde(other)]
    Other,
}

impl DeviceKind {
    /// AgentTerm 0.15.2 cannot read a message that names any other kind.
    pub fn for_legacy(self) -> Option<Self> {
        matches!(self, Self::Mac | Self::Iphone | Self::Ipad).then_some(self)
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SizeDriver {
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<DeviceKind>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionInfo {
    pub id: SessionId,
    pub title: String,
    /// Where it was started, with `/` between folders on every system.
    pub cwd: String,
    pub size: TermSize,
    /// Seconds since 1970, as every date here.
    pub created_at: f64,
    /// Whether ending it stops a program at work; unknown when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub running: Option<bool>,
    /// What plugins say of the session ("agent", "state"...), beside the core's own fields.
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CreateRequest {
    /// Run by the user's shell; a plain shell when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    pub size: TermSize,
    /// Typed into the session once it has started, without Return.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub typed: Option<String>,
    /// The client's number for this launch, given back in `attached` or `error`.
    #[serde(default, rename = "requestID", skip_serializing_if = "Option::is_none")]
    pub request_id: Option<i64>,
    /// What plugins read of the request.
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfo {
    pub id: String,
    pub name: String,
    pub paired_at: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_seen_at: Option<f64>,
    pub is_connected: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<DeviceKind>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DirectoryListing {
    pub path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
    pub folders: Vec<String>,
    pub is_home: bool,
}

/// A request the host does not do, said to clients that know features.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Refusal {
    /// The name of the message that was refused.
    pub message: String,
    pub reason: String,
}

/// The core's messages from a client. In JSON each is an object with one key, its name, holding
/// its values by name; a value without a name is `_0`. That is how Swift's `Codable` writes an
/// enum, which the released apps are built on.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum KnownClientMessage {
    Hello {
        token: String,
        client: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        kind: Option<DeviceKind>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        features: Option<Features>,
    },
    Pair {
        code: String,
        device: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        kind: Option<DeviceKind>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        features: Option<Features>,
    },
    CreatePairingCode {},
    CancelPairingCode {},
    ListDevices {},
    RevokeDevice {
        id: String,
    },
    List {},
    Create {
        #[serde(rename = "_0")]
        request: CreateRequest,
    },
    Attach {
        session: SessionId,
        size: TermSize,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        have: Option<i64>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        history: Option<i64>,
    },
    Detach {
        session: SessionId,
    },
    Resize {
        session: SessionId,
        size: TermSize,
    },
    TakeControl {
        session: SessionId,
        size: TermSize,
    },
    Kill {
        session: SessionId,
    },
    AddFolder {
        path: String,
    },
    RemoveFolder {
        path: String,
    },
    MoveFolder {
        path: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        before: Option<String>,
    },
    ListDirectory {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        path: Option<String>,
    },
}

#[derive(Clone, Debug, PartialEq)]
pub enum ClientMessage {
    Hello {
        token: String,
        client: String,
        kind: Option<DeviceKind>,
        features: Option<Features>,
    },
    Pair {
        code: String,
        device: String,
        kind: Option<DeviceKind>,
        features: Option<Features>,
    },
    CreatePairingCode,
    CancelPairingCode,
    ListDevices,
    RevokeDevice {
        id: String,
    },
    List,
    Create(CreateRequest),
    Attach {
        session: SessionId,
        size: TermSize,
        have: Option<i64>,
        history: Option<i64>,
    },
    Detach {
        session: SessionId,
    },
    Resize {
        session: SessionId,
        size: TermSize,
    },
    TakeControl {
        session: SessionId,
        size: TermSize,
    },
    Kill {
        session: SessionId,
    },
    AddFolder {
        path: String,
    },
    RemoveFolder {
        path: String,
    },
    MoveFolder {
        path: String,
        before: Option<String>,
    },
    ListDirectory {
        path: Option<String>,
    },
    /// Not the core's: a plugin's, or one of another release.
    Other {
        name: String,
        body: Value,
    },
}

/// Why a message could not be read. The name is safe to log; what it held never is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Malformed {
    pub name: Option<String>,
}

const CORE_MESSAGES: [&str; 17] = [
    "hello",
    "pair",
    "createPairingCode",
    "cancelPairingCode",
    "listDevices",
    "revokeDevice",
    "list",
    "create",
    "attach",
    "detach",
    "resize",
    "takeControl",
    "kill",
    "addFolder",
    "removeFolder",
    "moveFolder",
    "listDirectory",
];

impl ClientMessage {
    pub fn decode(json: &[u8]) -> Result<Self, Malformed> {
        let (name, body) = named_object(json)?;
        if !CORE_MESSAGES.contains(&name.as_str()) {
            return Ok(Self::Other { name, body });
        }
        let known = Value::Object(Map::from_iter([(name.clone(), body)]));
        serde_json::from_value::<KnownClientMessage>(known)
            .map(Self::from)
            .map_err(|_| Malformed { name: Some(name) })
    }

    pub fn encode(&self) -> Vec<u8> {
        if let Self::Other { name, body } = self {
            return encode_named(name, body.clone());
        }
        to_json(&KnownClientMessage::from(self.clone()))
    }
}

/// The two enums differ only in `Other`, which serde cannot express with its name kept.
macro_rules! convert_client_messages {
    ($($name:ident { $($field:ident),* }),* $(,)?) => {
        impl From<KnownClientMessage> for ClientMessage {
            fn from(message: KnownClientMessage) -> Self {
                match message {
                    $(KnownClientMessage::$name { $($field),* } => Self::$name { $($field),* },)*
                    KnownClientMessage::Create { request } => Self::Create(request),
                    KnownClientMessage::CreatePairingCode {} => Self::CreatePairingCode,
                    KnownClientMessage::CancelPairingCode {} => Self::CancelPairingCode,
                    KnownClientMessage::ListDevices {} => Self::ListDevices,
                    KnownClientMessage::List {} => Self::List,
                }
            }
        }
        impl From<ClientMessage> for KnownClientMessage {
            fn from(message: ClientMessage) -> Self {
                match message {
                    $(ClientMessage::$name { $($field),* } => Self::$name { $($field),* },)*
                    ClientMessage::Create(request) => Self::Create { request },
                    ClientMessage::CreatePairingCode => Self::CreatePairingCode {},
                    ClientMessage::CancelPairingCode => Self::CancelPairingCode {},
                    ClientMessage::ListDevices => Self::ListDevices {},
                    ClientMessage::List => Self::List {},
                    ClientMessage::Other { .. } => unreachable!("encoded by itself"),
                }
            }
        }
    };
}

convert_client_messages! {
    Hello { token, client, kind, features },
    Pair { code, device, kind, features },
    RevokeDevice { id },
    Attach { session, size, have, history },
    Detach { session },
    Resize { session, size },
    TakeControl { session, size },
    Kill { session },
    AddFolder { path },
    RemoveFolder { path },
    MoveFolder { path, before },
    ListDirectory { path },
}

/// The core's messages from the host, in the same shape.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ServerMessage {
    Welcome {
        version: u32,
        host: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        release: Option<String>,
        /// What this host and its plugins can do.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        features: Option<Features>,
    },
    Sessions {
        #[serde(rename = "_0")]
        sessions: Vec<SessionInfo>,
    },
    Folders {
        #[serde(rename = "_0")]
        folders: Vec<String>,
    },
    Attached {
        #[serde(rename = "_0")]
        session: SessionInfo,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        request: Option<i64>,
    },
    /// Where in the session's output what follows starts, and how many lines are kept above it.
    Replaying {
        session: SessionId,
        from: i64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        above: Option<i64>,
    },
    Replayed {
        session: SessionId,
    },
    Resized {
        session: SessionId,
        size: TermSize,
        driver: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        by: Option<SizeDriver>,
    },
    Exited {
        session: SessionId,
        status: i32,
    },
    Error {
        #[serde(rename = "_0")]
        text: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        request: Option<i64>,
    },
    Paired {
        device: String,
        token: String,
    },
    #[serde(rename_all = "camelCase")]
    PairingCode {
        code: String,
        expires_at: f64,
    },
    Devices {
        #[serde(rename = "_0")]
        devices: Vec<DeviceInfo>,
    },
    Directory {
        #[serde(rename = "_0")]
        listing: DirectoryListing,
    },
    /// Only to a client that knows features.
    Refused {
        #[serde(rename = "_0")]
        refusal: Refusal,
    },
}

/// What a client reads from a host.
#[derive(Clone, Debug, PartialEq)]
pub enum HostMessage {
    Core(ServerMessage),
    Other { name: String, body: Value },
}

/// A message of a plugin's, in the shape of the core's.
pub fn encode_named(name: &str, body: Value) -> Vec<u8> {
    to_json(&Map::from_iter([(name.to_owned(), body)]))
}

impl ServerMessage {
    pub fn encode(&self) -> Vec<u8> {
        to_json(self)
    }

    /// A message that is not the core's is a plugin's, or one of another release: not an error.
    pub fn decode(json: &[u8]) -> Result<HostMessage, Malformed> {
        const KNOWN: [&str; 14] = [
            "welcome",
            "sessions",
            "folders",
            "attached",
            "replaying",
            "replayed",
            "resized",
            "exited",
            "error",
            "paired",
            "pairingCode",
            "devices",
            "directory",
            "refused",
        ];
        let (name, body) = named_object(json)?;
        if !KNOWN.contains(&name.as_str()) {
            return Ok(HostMessage::Other { name, body });
        }
        let known = Value::Object(Map::from_iter([(name.clone(), body)]));
        serde_json::from_value(known)
            .map(HostMessage::Core)
            .map_err(|_| Malformed { name: Some(name) })
    }
}

fn named_object(json: &[u8]) -> Result<(String, Value), Malformed> {
    let object: Map<String, Value> = serde_json::from_slice(json).map_err(|_| Malformed { name: None })?;
    let mut entries = object.into_iter();
    match (entries.next(), entries.next()) {
        (Some(entry), None) => Ok(entry),
        _ => Err(Malformed { name: None }),
    }
}

fn to_json(value: &impl Serialize) -> Vec<u8> {
    serde_json::to_vec(value).expect("plain values with text keys always encode")
}
