import CAtFFI

/// Who is using a remote tab (sets its grid) when it is not this view: shown over the terminal,
/// so a tab drawn at another device's size says why (DESIGN section 9).
struct TabDriver: Equatable {
    let name: String
    let kind: String

    /// The driver of `view`'s session, or nil when this view drives it or nobody does.
    static func of(_ view: OpaquePointer) -> TabDriver? {
        guard !at_remote_view_is_driving(view) else { return nil }
        var name = AtString()
        var kind = AtString()
        at_remote_view_driver(view, &name, &kind)
        let driver = TabDriver(name: takeClientString(name), kind: takeClientString(kind))
        return driver.name.isEmpty ? nil : driver
    }

    /// An SF Symbol for the kind of device.
    var symbol: String { Self.symbol(kind: kind) }

    static func symbol(kind: String) -> String {
        switch kind {
        case "iphone": "iphone"
        case "ipad": "ipad"
        case "android": "smartphone"
        case "browser": "globe"
        case "mac": "laptopcomputer"
        case "windows", "linux": "desktopcomputer"
        default: "display"
        }
    }
}
