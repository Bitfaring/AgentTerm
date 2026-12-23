//! What an AgentTerm host and its clients say to each other: JSON messages in WebSocket text
//! frames, and terminal bytes in binary ones.
//!
//! The core knows terminals and remote access only. Everything else (Git, files, agents...) is a
//! plugin's, which says what it shows in the words of [`ui`].
//!
//! Both sides keep working when they are of different releases, by three rules (docs/ARCHITECTURE.md):
//! what is not known is ignored, what exists is never changed, and what is new is a named feature
//! that is used only when the other side says it has it ([`Features`]).

mod features;
mod frame;
mod messages;
mod pairing;
pub mod ui;

pub use features::{Features, TERMINAL};
pub use frame::{Frame, FrameKind, HEADER_LEN, Joiner, MAX_FRAME, SessionId, split_message};
pub use messages::{
    ClientMessage, CreateRequest, DeviceInfo, DeviceKind, HostMessage, HostSettings, Listing, Malformed,
    Refusal, ServerMessage, SessionInfo, SettingsChange, SizeDriver, TermSize, encode_named,
};
pub use pairing::{Channel, PairingLink};
