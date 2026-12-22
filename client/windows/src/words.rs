//! Everything the window says, in one place for translation, and in the words the phone's app uses.

pub const APP: &str = "AgentTerm";
pub const TAGLINE: &str = "Your terminals go on when this window is closed.";
pub const COMPUTERS: &str = "Computers";
pub const ADD_COMPUTER: &str = "Add a computer";
pub const START: &str = "Start";
pub const TERMINAL: &str = "Terminal";
pub const FOLDERS: &str = "Folders";
pub const ADD_FOLDER: &str = "Add a folder";
pub const HOME: &str = "Home";
pub const USE_FOLDER: &str = "Use this folder";
pub const PARENT: &str = "Up one folder";
pub const NO_FOLDERS: &str = "No folders in here.";
pub const CANCEL: &str = "Cancel";
pub const OK: &str = "OK";
pub const END: &str = "End session";
pub const END_WARNING: &str = "The program in it stops.";
pub const FORGET: &str = "Forget computer";
pub const REMOVE_FOLDER: &str = "Remove from this list";
pub const PAIR: &str = "Pair a device";
pub const PAIR_STEPS: &str =
    "Scan the code with AgentTerm on your phone. Both devices need the same Tailscale network.";
pub const PAIR_ONCE: &str = "The code is good once";
pub const PAIR_WAIT: &str = "Making a code…";
pub const PAIR_AGAIN: &str = "Make another code";
pub const COPY_LINK: &str = "Copy the link";
pub const COPIED: &str = "Copied";
pub const DEVICES: &str = "Paired devices";
pub const CONNECTED: &str = "Connected";
pub const CONNECTING: &str = "Connecting…";
pub const USE_HERE: &str = "Use here";
pub const NEW_TERMINAL_KEYS: &str = "Ctrl+Shift+T";
pub const NO_LINK: &str =
    "Copy a pairing link on the other computer first: “Pair a device” there, then “Copy the link”.";

pub fn end_question(title: &str) -> String {
    format!("End “{title}”?")
}

pub fn forget_question(name: &str) -> String {
    format!("Forget “{name}”?")
}

pub const FORGET_WARNING: &str = "It has to be paired again to be used.";

pub fn used_by(name: &str) -> String {
    format!("In use on {name}")
}

pub fn paired(name: &str) -> String {
    format!("{name} is paired.")
}

pub fn good_for(seconds: u64) -> String {
    format!("{PAIR_ONCE}, for {}:{:02}.", seconds / 60, seconds % 60)
}
