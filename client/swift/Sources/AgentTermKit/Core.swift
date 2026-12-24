import AgentTermCore
import Foundation

public typealias SessionID = UInt32

public enum Key: Int32, Sendable {
    case escape = 0
    case tab, enter, backspace, delete, up, down, left, right, home, end, pageUp, pageDown, insert
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
}

public struct Modifiers: OptionSet, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }

    public static let shift = Self(rawValue: ATShift.rawValue)
    public static let control = Self(rawValue: ATControl.rawValue)
    public static let alt = Self(rawValue: ATAlt.rawValue)
}

public enum MouseAction: Int32, Sendable { case press = 0, release, move }
public enum MouseButton: Int32, Sendable { case none = 0, left, right, middle }

/// From the first cell's corner, in the unit of the cells' size.
public struct Place: Sendable {
    public var point: CGPoint
    public var cell: CGSize

    public init(point: CGPoint, cell: CGSize) {
        (self.point, self.cell) = (point, cell)
    }

    var given: ATPlace {
        ATPlace(x: point.x, y: point.y, cell_width: cell.width, cell_height: cell.height)
    }
}

/// Said by the core's threads, read by the main one. One call waits however much comes in: a flood
/// of output is drawn at the screen's pace.
private final class Signal: @unchecked Sendable {
    private let lock = NSLock()
    private var hasState = false
    private var hasScreen = false
    private var isWaiting = false
    let changed: @MainActor (_ state: Bool, _ screen: Bool) -> Void

    init(changed: @escaping @MainActor (Bool, Bool) -> Void) {
        self.changed = changed
    }

    func say(_ change: ATChange) {
        lock.lock()
        if change == ATChangeState { hasState = true } else { hasScreen = true }
        let isFirst = !isWaiting
        isWaiting = true
        lock.unlock()
        if isFirst {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.tell() } }
        }
    }

    @MainActor private func tell() {
        lock.lock()
        let (state, screen) = (hasState, hasScreen)
        // Before reading: what changes from here on is said anew.
        (hasState, hasScreen, isWaiting) = (false, false, false)
        lock.unlock()
        changed(state, screen)
    }
}

/// Not a closure in `Core`, which would be the main actor's: the core calls this on any thread.
private func heard(_ context: UnsafeMutableRawPointer?, _ change: ATChange) {
    guard let context else { return }
    Unmanaged<Signal>.fromOpaque(context).takeUnretainedValue().say(change)
}

/// The Rust core. Each window has one, which is there until the program ends.
@MainActor
public final class Core {
    package let app: OpaquePointer
    private var halves: [Side: Core] = [:]

    /// Where this build keeps what it has to.
    public static var folder: URL? {
        taken(at_folder()).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Starts this computer's host when none runs. Says why it could not be.
    public nonisolated static func startHost() -> String? { taken(at_start_host()) }

    /// Ends it with its sessions, and starts the one beside this app. Says why it could not be.
    public nonisolated static func restartHost() -> String? { taken(at_restart_host()) }

    public init?(
        folder: URL, device: String, kind: ATDevice, hasHost: Bool,
        changed: @escaping @MainActor (_ state: Bool, _ screen: Bool) -> Void
    ) {
        // Never let go: a thread of the core may tell of a change at any time.
        let context = Unmanaged.passRetained(Signal(changed: changed)).toOpaque()
        guard let started = at_start(folder.path, device, kind, hasHost, context, heard) else { return nil }
        app = started
    }

    private init(half: OpaquePointer) { app = half }

    /// For the session in that half of a split window.
    public func on(_ side: Side) -> Core {
        if let half = halves[side] { return half }
        let half = Core(half: at_half(app, side == .first ? ATSideFirst : ATSideSecond))
        halves[side] = half
        return half
    }

    public func state() throws -> CoreState {
        let json = taken(at_state(app)) ?? "{}"
        return try JSONDecoder().decode(CoreState.self, from: Data(json.utf8))
    }

    public var pairing: Pairing? {
        taken(at_pairing_link(app)).map {
            Pairing(link: $0, ends: Date(timeIntervalSince1970: at_pairing_ends(app)))
        }
    }

    /// The names are in core/model/src/acts.rs.
    public func act(_ name: String, _ value: String? = nil) {
        let isKnown = at_act(app, name, value)
        assert(isKnown, "the core does not know \(name)")
    }

    public func act(_ name: String, json value: some Encodable) {
        guard let json = try? JSONEncoder().encode(value) else { return assertionFailure(name) }
        act(name, String(decoding: json, as: UTF8.self))
    }

    public func create(command: String?, title: String?, folder: String?) {
        at_create(app, command, title, folder)
    }

    public func open(_ session: SessionID) { at_open(app, session) }
    public func end(_ session: SessionID) { at_end(app, session) }

    public func resize(cols: Int, rows: Int) {
        at_resize(app, UInt32(max(cols, 1)), UInt32(max(rows, 1)))
    }

    public func type(_ text: String, _ modifiers: Modifiers = []) {
        at_type(app, text, modifiers.rawValue)
    }

    public func key(_ key: Key, _ modifiers: Modifiers = []) {
        at_key(app, ATKey(rawValue: key.rawValue), modifiers.rawValue)
    }

    public func mouse(
        _ action: MouseAction, _ button: MouseButton, _ place: Place, _ modifiers: Modifiers, at: TimeInterval
    ) {
        at_mouse(
            app, ATMouse(rawValue: action.rawValue), ATButton(rawValue: button.rawValue), place.given,
            modifiers.rawValue, UInt64(max(at, 0) * 1000))
    }

    /// Up for a negative number of lines.
    public func wheel(_ lines: Int, _ place: Place, _ modifiers: Modifiers) {
        at_wheel(app, Int32(clamping: lines), place.given, modifiers.rawValue)
    }

    public var wantsMouse: Bool { at_wants_mouse(app) }
    public func link(at place: Place) -> String? { taken(at_link_at(app, place.given)) }
    public var selectedText: String? { taken(at_selected_text(app)) }

    /// False when nothing changed since it last did.
    public func draw(_ screen: Screen) -> Bool { at_draw(app, screen.handle) }
}

/// What is in view of a terminal, as of the last `Core.draw`.
@MainActor
public final class Screen {
    /// Only `deinit` uses it off the main actor, when nobody else can.
    fileprivate nonisolated(unsafe) let handle: OpaquePointer

    public init?() {
        guard let made = at_screen_new() else { return nil }
        handle = made
    }

    deinit { at_screen_free(handle) }

    public var info: ATScreenInfo { at_screen_info(handle) }
    /// All of a character of several code points.
    public func cluster(_ cell: Int) -> String? { taken(at_screen_cluster(handle, UInt32(cell))) }

    /// What is in view, as text.
    public var text: String {
        let info = info
        guard info.cols > 0, let cells = info.cells else { return "" }
        let cols = Int(info.cols)
        let rows = (0..<(info.count / cols)).map { y in
            var row = ""
            var x = 0
            while x < cols {
                let cell = cells[y * cols + x]
                let one = cell.codepoint == 0 ? " " : Unicode.Scalar(cell.codepoint).map { String(Character($0)) }
                row += cluster(y * cols + x) ?? one ?? " "
                x += cell.flags & UInt32(ATWide) != 0 ? 2 : 1
            }
            return row.replacingOccurrences(of: " +$", with: "", options: .regularExpression)
        }
        return rows.joined(separator: "\n")
    }
}

/// Reads a text the core gave, and gives it back.
package func taken(_ text: UnsafeMutablePointer<CChar>?) -> String? {
    guard let text else { return nil }
    defer { at_text_free(text) }
    return String(cString: text)
}
