import AgentTermProtocol
import AppKit

/// The small marks after a session's name, in the list and on its tab: what
/// its agent is doing (#3), or why that is not known, and the device it is
/// sized for (#157).
struct SessionMarks {
    var symbols: [(name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor)] = []
    /// What each says to the pointer that rests on it.
    var words: [String?] = []

    struct Shown: Equatable {
        let image: NSImage
        var words: String?
    }

    @MainActor
    init(_ session: SessionInfo, model: AppModel, driverSize: CGFloat) {
        if let mark = session.mark {
            symbols.append((mark.symbol, 10, .semibold, Self.color(for: mark)))
            words.append(AgentStateMark.help(for: session))
        } else if let note = session.stateNote {
            symbols.append(("exclamationmark.circle", 10, .regular, .secondaryLabelColor))
            words.append(note)
        }
        // Sized for another device: its own icon, none for a Mac.
        if model.foreignSizes[session.id] != nil, let symbol = SizeDriver.symbol(for: model.sizeDrivers[session.id]) {
            symbols.append((symbol, driverSize, .regular, .secondaryLabelColor))
            words.append("Sized for \(model.sizeDrivers[session.id]?.name ?? "another device")")
        }
    }

    static func color(for mark: AgentCard.Kind) -> NSColor {
        switch mark {
        case .working: return .systemBlue
        case .permission, .asking: return .systemOrange
        case .done: return .systemGreen
        case .stopped: return .systemRed
        case .interrupted, .unknown: return .secondaryLabelColor
        }
    }

    @MainActor
    var shown: [Shown] {
        zip(symbols, words).compactMap { symbol, words in
            Symbols.image(symbol.name, symbol.size, symbol.weight, symbol.color).map { Shown(image: $0, words: words) }
        }
    }
}
