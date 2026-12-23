import Foundation

/// Everything the app says, in one place for translation, and in the words the other apps use.
public enum Words {
    public static let app = "AgentTerm"
    public static let tagline = "Your terminals go on when this window is closed."
    public static let sessions = "Sessions"
    public static let panel = "Side panel"
    public static let thisComputer = "This computer"
    public static let addComputer = "Pair with another computer…"
    public static let addTitle = "Pair with another computer"
    public static let addSteps =
        "On the other computer, open AgentTerm and choose “Pair a device”. Copy the link under the code and paste it "
        + "here. This window then shows that computer's sessions, as the phone's app does."
    public static let addNetwork =
        "Both computers have to reach each other: on the same Tailscale network, as for a phone."
    public static let link = "Pairing link"
    public static let adding = "Pairing…"
    public static let add = "Pair"
    public static let openFolder = "Open folder…"
    public static let folderWhy = "Choose the folder to work in. Terminals and agents start there."
    public static let recent = "RECENT"
    public static let forgetFolder = "Take off this list"
    public static let enclosing = "Enclosing folder"
    public static let noFolders = "No folders in here."
    public static let loadingFolders = "Loading the folders…"
    public static let drives = "Drives"
    public static let openThis = "Open this folder"
    public static let terminal = "Terminal"
    public static let newTerminal = "New terminal"
    public static let cancel = "Cancel"
    public static let ok = "OK"
    public static let end = "End session"
    public static let endWarning = "The program in it stops."
    public static let forget = "Forget computer"
    public static let pair = "Pair a device"
    public static let pairSteps =
        "Scan the code with AgentTerm on your phone. Both devices need the same Tailscale network."
    public static let pairWait = "Making a code…"
    public static let pairAgain = "Make another code"
    public static let copyLink = "Copy the link"
    public static let copied = "Copied"
    public static let devices = "Paired devices"
    public static let connected = "Connected"
    public static let connecting = "Connecting…"
    public static let useHere = "Use here"

    public static let options = "Settings"
    public static let general = "GENERAL"
    public static let autostart = "Start when you log in"
    public static let autostartDetail =
        "After a restart your phone reaches this computer without AgentTerm opened. No window shows."
    public static let keepAwake = "Keep the computer awake while there are sessions"
    public static let keepAwakeDetail =
        "So agents go on, and your phone can reach them. The display may turn off, and shutting the lid still puts it "
        + "to sleep."
    public static let bounces = "Bounce the Dock icon when a session needs you"
    public static let bouncesDetail = "Only while this window is not the one in use."
    public static let terminalHeading = "TERMINAL"
    public static let shell = "Shell"
    public static let shellDetail =
        "Of each new terminal, also from your phone. Agents start through the usual one."
    public static let shellThere = "What terminals start with is set on that computer itself."
    public static let startup = "Run when a terminal opens"
    public static let startupDetail =
        "Typed at the prompt with Return: a line a command. Not in what agents run in."
    public static let save = "Save"
    public static let font = "Font"
    public static let usualFont = "Default"
    public static let fontSize = "Size"
    public static let cursor = "Cursor"
    public static let cursorBlock = "Block"
    public static let cursorLine = "Underline"
    public static let cursorBar = "Bar"
    public static let blinks = "Cursor blinks"
    public static let optionIsAlt = "Use Option as Alt"
    public static let optionIsAltDetail =
        "For shortcuts of shells and editors. When off, Option types the other characters of your keyboard."
    public static let about = "ABOUT"
    public static let projectPage = "Project page"
    public static let source = "Source"

    public static let plugins = "Plugins"
    public static let market = "Can be installed"
    public static let marketWait = "Looking…"
    public static let marketEmpty = "Everything there is, is installed."
    public static let install = "Install"
    public static let update = "Update"
    public static let installFile = "Install from a file…"
    public static let done = "Done"
    public static let remove = "Remove"
    public static let removePluginWarning = "What it kept stays, for when it is installed again."
    public static let may = "It will be able to:"
    public static let mayNothing = "It can only show things here, and keep notes of its own."
    public static let hide = "Hide"

    public static func move(to area: Area) -> String {
        switch area {
        case .left: "Move to the left"
        case .right: "Move to the right"
        case .top: "Move to the top"
        case .bottom: "Move to the bottom"
        case .center: "Move to the center"
        }
    }

    /// Whole where it fits a line: where it leads is what the user goes by.
    public static func openLink(_ link: String) -> String {
        link.count > 80 ? "Open \(link.prefix(80))…" : "Open \(link)"
    }
    public static func noBrowser(_ link: String) -> String { "No browser could be opened for \(link)" }
    public static func folder(on name: String) -> String { "Open a folder on \(name)" }
    public static func noFolder(_ path: String) -> String { "There is no folder \(path) any more." }
    public static func removePlugin(_ name: String) -> String { "Remove “\(name)”?" }
    public static func installQuestion(_ name: String) -> String { "Install “\(name)”?" }
    public static func version(_ version: String, replacing old: String?) -> String {
        old.map { "Version \(version), in the place of \($0)" } ?? "Version \(version)"
    }
    public static func endQuestion(_ title: String) -> String { "End “\(title)”?" }
    public static func forgetMenu(_ name: String) -> String { "Forget “\(name)”…" }
    public static func forgetQuestion(_ name: String) -> String { "Forget “\(name)”?" }
    public static func forgetWarning(_ name: String) -> String {
        "Sessions keep running on \(name). To use it from here again you pair with it once more."
    }
    public static func usedBy(_ name: String) -> String { "In use on \(name)" }
    public static func paired(_ name: String) -> String { "\(name) is paired." }
    public static func good(for seconds: Int) -> String {
        "The code is good once, for \(seconds / 60):\(String(format: "%02d", seconds % 60))."
    }
}
