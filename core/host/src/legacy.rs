//! AgentTerm 0.15.2 and earlier: the clients that name no features.
//!
//! They cannot read a message they do not know, and tell the user when a request is not answered
//! in words they have. What they ask of the Mac's host and no plugin here does is met in this file.

/// What these apps send by themselves, that nobody waits for: not worth a word to the user.
const SENT_UNASKED: [&str; 16] = [
    "agents",
    "sshHosts",
    "deviceInBackground",
    "appInFront",
    "used",
    "noticeSeen",
    "handleNotice",
    "readNotices",
    "dismissFailure",
    "pushRegister",
    "pushUnregister",
    "liveActivity",
    "accountUsage",
    "setDisplaySettings",
    "agentSetupStatus",
    "setTabLayout",
];

pub fn is_sent_unasked(message: &str) -> bool {
    SENT_UNASKED.contains(&message)
}

/// What the user is told of a request that nothing on this computer does.
pub fn not_here(host: &str) -> String {
    format!("AgentTerm on {host} cannot do this yet.")
}
