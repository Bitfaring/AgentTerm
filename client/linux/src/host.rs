//! This computer's own host, which is started when none runs.

use std::io;

use agentterm_client::start;
use agentterm_protocol::Channel;

pub const CHANNEL: Channel = if cfg!(feature = "release-channel") {
    Channel::Release
} else {
    Channel::Dev
};

/// By which the desktop knows the app: the name of its `.desktop` file.
pub const ID: &str = match CHANNEL {
    Channel::Release => "com.manhpham.agentterm",
    Channel::Dev => "com.manhpham.agentterm.dev",
};

/// Its address and the owner's secret, once it answers.
pub fn reach() -> io::Result<(String, String)> {
    start::reach(CHANNEL)
}
