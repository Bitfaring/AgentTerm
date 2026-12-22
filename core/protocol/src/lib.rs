//! What an AgentTerm host and its clients say to each other: JSON messages in WebSocket text
//! frames, and terminal bytes in binary ones.
//!
//! The core knows terminals and remote access only. Every other message (Git, files, agents...)
//! belongs to a plugin and passes through here unread, as [`ClientMessage::Other`].
//!
//! Both sides keep working when they are of different releases, by three rules (docs/CORE.md):
//! what is not known is ignored, what exists is never changed, and what is new is a named feature
//! that is used only when the other side says it has it ([`Features`]).

mod features;
mod frame;
mod messages;
mod pairing;

pub use features::{Features, TERMINAL};
pub use frame::{Frame, FrameKind, HEADER_LEN, Joiner, MAX_FRAME, SessionId, split_message};
pub use messages::{
    ClientMessage, CreateRequest, DeviceInfo, DeviceKind, DirectoryListing, HostMessage, LEGACY_PROTOCOL,
    Malformed, Refusal, ServerMessage, SessionInfo, SizeDriver, TermSize, encode_named,
};
pub use pairing::{Channel, PairingLink};
