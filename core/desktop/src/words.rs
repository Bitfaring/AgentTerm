//! Everything the window says, in one place for translation, and in the words the other apps use.
//! What is said of one system only is with its app.

pub const APP: &str = "AgentTerm";
pub const TAGLINE: &str = "Your terminals go on when this window is closed.";
pub const SESSIONS: &str = "Sessions";
pub const PANEL: &str = "Side panel";
pub const PANEL_EMPTY: &str = "No plugin shows anything here.";
pub const THIS_COMPUTER: &str = "This computer";
pub const ADD_COMPUTER: &str = "Pair with another computer…";
pub const ADD_TITLE: &str = "Pair with another computer";
pub const ADD_STEPS: &str = "On the other computer, open AgentTerm and choose “Pair a device”. Copy the link under \
     the code and paste it here. This window then shows that computer's sessions, as the phone's app does.";
pub const ADD_NETWORK: &str =
    "Both computers have to reach each other: on the same Tailscale network, as for a phone.";
pub const ADDING: &str = "Pairing…";
pub const ADD: &str = "Pair";
pub const OPEN_FOLDER: &str = "Open folder…";
pub const FOLDER_WHY: &str = "Choose the folder to work in. Terminals and agents start there.";
pub const NEW_WINDOW: &str = "New window";
pub const NEW_WINDOW_KEYS: &str = "Ctrl+Shift+N";
pub const SPLIT_RIGHT: &str = "Split right";
pub const SPLIT_RIGHT_KEYS: &str = "Ctrl+Shift+D";
pub const SPLIT_DOWN: &str = "Split down";
pub const SPLIT_DOWN_KEYS: &str = "Ctrl+Shift+E";
/// Over the button of the way the window is split already.
pub const JOIN: &str = "Join the halves";
pub const RECENT: &str = "RECENT";
pub const HOME: &str = "Home";
pub const FORGET_FOLDER: &str = "Take off this list";
pub const ENCLOSING: &str = "Enclosing folder";
pub const NO_FOLDERS: &str = "No folders in here.";
pub const LOADING_FOLDERS: &str = "Loading the folders…";
pub const DRIVES: &str = "Drives";
pub const OPEN_THIS: &str = "Open this folder";
pub const START: &str = "Start";
pub const TERMINAL: &str = "Terminal";
pub const CANCEL: &str = "Cancel";
pub const OK: &str = "OK";
pub const END: &str = "End session";
pub const END_WARNING: &str = "The program in it stops.";
pub const FORGET: &str = "Forget computer";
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

pub const OPTIONS: &str = "Settings";
pub const OPTIONS_KEYS: &str = "Settings (Ctrl+,)";
pub const GENERAL: &str = "GENERAL";
pub const AUTOSTART_DETAIL: &str =
    "So that your phone reaches this computer after a restart. No window shows.";
pub const KEEP_AWAKE: &str = "Stay awake while there are sessions";
pub const KEEP_AWAKE_DETAIL: &str =
    "The display may turn off, and shutting the lid still puts the computer to sleep.";
pub const HOST: &str = "Background program (agenttermd)";
pub const HOST_DETAIL: &str = "It runs your terminals and answers your phone, also while no window is open. \
     After an update the one from before goes on until it is restarted.";
pub const RESTART: &str = "Restart";
pub const RESTART_QUESTION: &str = "Restart agenttermd?";
pub const RESTART_WARNING: &str =
    "Every session on this computer ends, with the program in it. Paired devices stay paired.";
pub const TERMINAL_HEADING: &str = "TERMINAL";
pub const SHELL: &str = "Shell";
pub const SHELL_DETAIL: &str =
    "Of each new terminal, also from your phone. The + beside the tabs has the others.";
pub const SHELL_THERE: &str = "What terminals start with is set on that computer itself.";
pub const STARTUP: &str = "Run when a terminal opens";
pub const STARTUP_DETAIL: &str = "Typed in each new terminal, a line a command. Not where agents run.";
pub const FONT: &str = "Font";
pub const USUAL_FONT: &str = "Default";
pub const FONT_SIZE: &str = "Size";
pub const CURSOR: &str = "Cursor";
pub const CURSOR_BLOCK: &str = "Block";
pub const CURSOR_LINE: &str = "Underline";
pub const CURSOR_BAR: &str = "Bar";
pub const BLINKS: &str = "Cursor blinks";
pub const PROJECT_PAGE: &str = "Project page";
pub const SOURCE: &str = "Source";
pub const PLUGINS: &str = "Plugins";
pub const MARKET: &str = "Can be installed";
pub const MARKET_WAIT: &str = "Looking…";
pub const MARKET_EMPTY: &str = "Everything there is, is installed.";
pub const INSTALL: &str = "Install";
pub const UPDATE: &str = "Update";
pub const INSTALL_FILE: &str = "Install from a file…";
pub const PLUGIN_FILES: &str = "AgentTerm plugins";
pub const DONE: &str = "Done";
pub const CLOSE: &str = "Close";
pub const COPY: &str = "Copy";
pub const PASTE: &str = "Paste";
pub const SELECT_ALL: &str = "Select all";
pub const LINK: &str = "Pairing link";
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

pub fn about(version: &str) -> String {
    format!("{APP} {version}")
}

/// Whole where it fits a line: where it leads is what the user goes by.
pub fn open_link(link: &str) -> String {
    const MOST: usize = 80;
    match link.char_indices().nth(MOST) {
        Some((end, _)) => format!("Open {}…", &link[..end]),
        None => format!("Open {link}"),
    }
}

pub fn no_browser(link: &str) -> String {
    format!("No browser could be opened for {link}")
}

pub fn folder_on(name: &str) -> String {
    format!("Open a folder on {name}")
}

pub fn no_window(why: &std::io::Error) -> String {
    format!("No other window could be opened: {why}")
}

pub fn no_folder(path: &str) -> String {
    format!("There is no folder {path} any more.")
}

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

pub fn forget(name: &str) -> String {
    format!("Forget “{name}”…")
}

pub fn forget_question(name: &str) -> String {
    format!("Forget “{name}”?")
}

pub fn forget_warning(name: &str) -> String {
    format!("Sessions keep running on {name}. To use it from here again you pair with it once more.")
}

pub fn used_by(name: &str) -> String {
    format!("In use on {name}")
}

pub fn paired(name: &str) -> String {
    format!("{name} is paired.")
}

pub fn good_for(seconds: u64) -> String {
    format!("{PAIR_ONCE}, for {}:{:02}.", seconds / 60, seconds % 60)
}
