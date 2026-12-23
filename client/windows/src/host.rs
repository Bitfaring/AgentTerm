//! This computer's own host, which is started when none runs.

use std::io;

use agentterm_client::start;
use agentterm_protocol::Channel;

pub const CHANNEL: Channel = if cfg!(feature = "release-channel") {
    Channel::Release
} else {
    Channel::Dev
};

/// Its address and the owner's secret, once it answers.
pub fn reach() -> io::Result<(String, String)> {
    start::reach(CHANNEL)
}
