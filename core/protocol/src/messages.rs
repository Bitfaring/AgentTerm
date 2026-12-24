use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::{
    Features, SessionId,
    ui::{LOOK, Look},
};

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
    /// The folder its shell is in, or where it was started when the shell does not say. With `/`
    /// between folders on every system.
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

impl SessionInfo {
    /// `None` for one that is no plugin's.
    pub fn look(&self) -> Option<Look> {
        serde_json::from_value(self.extra.get(LOOK)?.clone()).ok()
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CreateRequest {
    /// Run by the user's shell; a plain shell when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    /// The one to type in, by its name in [`HostSettings::shells`]. The chosen one when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shell: Option<String>,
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

/// A request the host does not do, said to clients that know features.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Refusal {
    /// The name of the message that was refused.
    pub message: String,
    pub reason: String,
}

/// The folders in a folder, for a client to choose one of a computer it is not on.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Listing {
    /// Empty for what is above all folders: the drives of a Windows computer.
    pub path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
    /// By name, in order.
    pub folders: Vec<String>,
}

impl Listing {
    /// Where one of its folders is.
    pub fn path_of(&self, folder: &str) -> String {
        if self.path.is_empty() || self.path.ends_with('/') {
            format!("{}{folder}", self.path)
        } else {
            format!("{}/{folder}", self.path)
        }
    }
}

/// How the computer's owner has its sessions start, and what the host does by itself.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct HostSettings {
    /// The shell that is typed in, one of `shells`.
    pub shell: String,
    pub shells: Vec<String>,
    /// Typed in each new shell, a line a command.
    pub startup: String,
    /// Whether the computer stays awake while there are sessions. Absent where it cannot be kept.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub keep_awake: Option<bool>,
}

/// Those that are to be other than they are. A release that knows more of them loses none.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SettingsChange {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shell: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub startup: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub keep_awake: Option<bool>,
}

/// The core's messages from a client. In JSON each is an object with one key, its name, holding
/// its values by name, so that a value can be added to any of them.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum KnownClientMessage {
    Hello {
        token: String,
        client: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        kind: Option<DeviceKind>,
        #[serde(default)]
        features: Features,
    },
    Pair {
        code: String,
        device: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        kind: Option<DeviceKind>,
        #[serde(default)]
        features: Features,
    },
    CreatePairingCode {},
    CancelPairingCode {},
    ListDevices {},
    RevokeDevice {
        id: String,
    },
    List {},
    Create {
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
    ChangeSettings {
        change: SettingsChange,
    },
    ListFolders {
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
        features: Features,
    },
    Pair {
        code: String,
        device: String,
        kind: Option<DeviceKind>,
        features: Features,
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
    /// Only the owner's.
    ChangeSettings {
        change: SettingsChange,
    },
    /// The user's own folder without a path.
    ListFolders {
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

const CORE_MESSAGES: [&str; 15] = [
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
    "changeSettings",
    "listFolders",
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
    ChangeSettings { change },
    ListFolders { path },
}

/// The core's messages from the host, in the same shape.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ServerMessage {
    Welcome {
        host: String,
        release: String,
        /// What this host and its plugins can do.
        #[serde(default)]
        features: Features,
    },
    Sessions {
        sessions: Vec<SessionInfo>,
    },
    Attached {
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
        devices: Vec<DeviceInfo>,
    },
    /// Only to the computer's owner.
    Settings {
        settings: HostSettings,
    },
    Folders {
        listing: Listing,
    },
    /// Only to a client that knows features.
    Refused {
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
            "attached",
            "replaying",
            "replayed",
            "resized",
            "exited",
            "error",
            "paired",
            "pairingCode",
            "devices",
            "settings",
            "folders",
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
