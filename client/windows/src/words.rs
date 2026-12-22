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

pub const PLUGINS: &str = "Plugins";
pub const MARKET: &str = "Can be installed";
pub const MARKET_WAIT: &str = "Looking…";
pub const MARKET_EMPTY: &str = "Everything there is, is installed.";
pub const INSTALL: &str = "Install";
pub const UPDATE: &str = "Update";
pub const INSTALL_FILE: &str = "Install from a file…";
pub const PLUGIN_FILES: &str = "AgentTerm plugins";
pub const DONE: &str = "Done";
pub const REMOVE: &str = "Remove";
pub const REMOVE_PLUGIN_WARNING: &str = "What it kept stays, for when it is installed again.";
pub const MAY: &str = "It will be able to:";
pub const MAY_NOTHING: &str = "It can only show things here, and keep notes of its own.";
pub const HIDE: &str = "Hide";
pub const MOVE_LEFT: &str = "Move to the left";
pub const MOVE_RIGHT: &str = "Move to the right";
pub const MOVE_TOP: &str = "Move to the top";
pub const MOVE_BOTTOM: &str = "Move to the bottom";
pub const MOVE_CENTER: &str = "Move to the center";

pub fn remove_plugin_question(name: &str) -> String {
    format!("Remove “{name}”?")
}

pub fn install_question(name: &str) -> String {
    format!("Install “{name}”?")
}

pub fn version(version: &str, old: Option<&str>) -> String {
    match old {
        Some(old) => format!("Version {version}, in the place of {old}"),
        None => format!("Version {version}"),
    }
}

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
