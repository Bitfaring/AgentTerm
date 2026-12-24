import Foundation

/// What another device scans to be paired. It is good once.
public struct Pairing: Equatable, Sendable {
    public let link: String
    public let ends: Date
}

/// Everything a window shows but the terminal: `State` of core/model.
public struct CoreState: Decodable, Equatable, Sendable {
    public var computers: [Computer] = []
    public var current: String?
    public var status = Status.idle
    public var message: String?
    public var sessions: [Session] = []
    public var launchers: [Launcher] = []
    public var views: [PluginView] = []
    public var contents: [String: [Part]] = [:]
    public var revealed: Revealed?
    public var notices: [Notice] = []
    public var plugins: [Plugin] = []
    public var market: Market?
    public var offered: Plugin?
    public var open: SessionID?
    public var opening: SessionID?
    public var isOurs = false
    public var usedBy: String?
    public var devices: [Device] = []
    public var unreachable: String?
    public var paired: String?
    public var adding: Adding?
    public var settings: HostSettings?
    public var listing: Listing?

    public init() {}

    public var computer: Computer? { computers.first { $0.id == current } }
    public var isConnected: Bool { status == .connected }
    /// Plugins and pairing are the business of the computer the window is on.
    public var isHere: Bool { current == Computer.here && isConnected }
    public var shown: SessionID? { opening ?? open }

    public func session(_ id: SessionID?) -> Session? { sessions.first { $0.id == id } }
    public func notice(of session: SessionID) -> Notice? { notices.first { $0.session == session } }
}

/// One of the two halves a window can have.
public enum Side: String, Codable, CaseIterable, Sendable {
    case first, second
    public var other: Self { self == .first ? .second : .first }
}

/// What the terminal of a half shows.
public struct OnScreen: Decodable, Equatable, Sendable {
    public var open: SessionID?
    public var opening: SessionID?
    public var isOurs = false
    public var usedBy: String?

    public init() {}

    public var shown: SessionID? { opening ?? open }
}

public enum Status: String, Decodable, Sendable { case idle, connecting, connected }

public struct Computer: Decodable, Equatable, Identifiable, Sendable {
    public static let here = "here"
    public let id: String
    public let name: String
    public let isHere: Bool
}

public struct Session: Decodable, Equatable, Identifiable, Sendable {
    public let id: SessionID
    public let title: String
    public let cwd: String
    /// How a plugin has it shown; nothing for a plain shell.
    public let look: Look?
}

public struct Look: Decodable, Equatable, Sendable {
    public let icon: String
    public let color: Tint
    public let isBusy: Bool
    /// Ending it is asked about first.
    public let isCareful: Bool
}

public enum Tint: String, Decodable, Sendable { case red, orange, yellow, green, blue, purple, dim }

public struct Launcher: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let icon: String
    public let color: Tint
    public let command: String
}

public enum Area: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case left, right, top, bottom, center
}

public struct PluginView: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let icon: String
    public let area: Area
}

/// The view a plugin wants seen, and which time that is.
public struct Revealed: Decodable, Equatable, Sendable {
    public let count: Int
    public let view: String

    public init(from decoder: any Decoder) throws {
        var both = try decoder.unkeyedContainer()
        count = try both.decode(Int.self)
        view = try both.decode(String.self)
    }
}

public struct Notice: Decodable, Equatable, Identifiable, Sendable {
    public struct Button: Decodable, Equatable, Sendable {
        public let title: String
        public let action: String
    }

    public let id: String
    public let session: SessionID?
    public let title: String
    public let text: String
    public let isQuestion: Bool
    public let buttons: [Button]
    /// It takes a text as well. This is what is said where that is written.
    public let input: String?
    /// In seconds since 1970.
    public let since: Double
}

public struct Plugin: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let description: String
    public let may: [String]
    public let isOn: Bool
    public let problem: String?
    public let replaces: String?
}

public struct Market: Decodable, Equatable, Sendable {
    public let plugins: [Plugin]
    public let problem: String?
}

public struct Device: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isConnected: Bool
}

/// Pairing with another computer: under way, or why it failed.
public struct Adding: Decodable, Equatable, Sendable {
    public let problem: String?
}

public struct HostSettings: Decodable, Equatable, Sendable {
    public let shell: String
    public let shells: [String]
    public let startup: String
    public let keepAwake: Bool?
}

public struct SettingsChange: Encodable, Sendable {
    public var shell: String?
    public var startup: String?
    public var keepAwake: Bool?

    public init(shell: String? = nil, startup: String? = nil, keepAwake: Bool? = nil) {
        (self.shell, self.startup, self.keepAwake) = (shell, startup, keepAwake)
    }
}

public struct Listing: Decodable, Equatable, Sendable {
    public let path: String
    public let parent: String?
    public let folders: [String]
}

/// A part of what a view holds: `Part` of core/protocol.
public enum Part: Decodable, Equatable, Sendable {
    case heading(String)
    case text(String, Tint?)
    case row(Row)
    case buttons([Button])
    case input(Input)
    case toggle(Toggle)
    case code([Line])

    public struct Button: Decodable, Equatable, Sendable {
        public let title: String
        public let action: String
        public let icon: String?
        public let isMain: Bool
        /// Asked before it is done.
        public let ask: String?
    }

    public struct Row: Decodable, Equatable, Sendable {
        public let title: String
        public let detail: String?
        public let icon: String?
        public let color: Tint?
        public let badge: String?
        public let depth: Int
        public let isOpen: Bool?
        public let isChosen: Bool
        public let action: String?
        public let buttons: [Button]?
    }

    public struct Input: Decodable, Equatable, Sendable {
        public let id: String
        public let value: String
        public let revision: Int
        public let hint: String
        public let lines: Int
    }

    public struct Toggle: Decodable, Equatable, Sendable {
        public let action: String
        public let title: String
        public let detail: String
        public let isOn: Bool
    }

    public struct Line: Decodable, Equatable, Sendable {
        public enum Kind: String, Decodable, Sendable { case added, removed, heading, plain }
        public let text: String
        public let kind: Kind?
        public let number: Int?
    }

    private enum Name: String, CodingKey {
        case heading, text, row, buttons, input, toggle = "switch", code
    }
    private struct Text: Decodable {
        let text: String
        let color: Tint?
    }
    private struct Buttons: Decodable { let buttons: [Button] }
    private struct Code: Decodable { let lines: [Line] }

    public init(from decoder: any Decoder) throws {
        let part = try decoder.container(keyedBy: Name.self)
        switch part.allKeys.first {
        case .heading: self = .heading(try part.decode(Text.self, forKey: .heading).text)
        case .text:
            let said = try part.decode(Text.self, forKey: .text)
            self = .text(said.text, said.color)
        case .row: self = .row(try part.decode(Row.self, forKey: .row))
        case .buttons: self = .buttons(try part.decode(Buttons.self, forKey: .buttons).buttons)
        case .input: self = .input(try part.decode(Input.self, forKey: .input))
        case .toggle: self = .toggle(try part.decode(Toggle.self, forKey: .toggle))
        case .code: self = .code(try part.decode(Code.self, forKey: .code).lines)
        case nil:
            let place = DecodingError.Context(codingPath: part.codingPath, debugDescription: "an unknown part")
            throw DecodingError.dataCorrupted(place)
        }
    }
}
