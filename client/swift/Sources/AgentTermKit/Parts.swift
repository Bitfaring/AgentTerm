import SwiftUI

/// Text in the terminal's font, line by line: a file, or what was changed in it.
public struct CodeView: View {
    let lines: [Part.Line]

    public init(lines: [Part.Line]) { self.lines = lines }

    public var body: some View {
        let last = lines.compactMap(\.number).max()
        let gutter = last.map { CGFloat(String($0).count) * 7.6 + 10 }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 12) {
                    if let gutter {
                        Text(line.number.map(String.init) ?? "").foregroundStyle(Theme.faint)
                            .frame(width: gutter, alignment: .trailing)
                    }
                    Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                        .foregroundStyle(line.kind == .heading ? Theme.blue : Theme.text.opacity(0.88))
                        .lineLimit(1)
                }
                .padding(.leading, gutter == nil ? 10 : 0)
                .frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18, alignment: .leading)
                .background(back(of: line))
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }

    private func back(of line: Part.Line) -> Color {
        switch line.kind {
        case .added: Theme.green.opacity(0.16)
        case .removed: Theme.red.opacity(0.16)
        default: .clear
        }
    }
}

/// Side by side, and on a line below when they do not fit.
public struct Flow: Layout {
    private static let gap: CGFloat = 8

    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .unspecified)
        }
    }

    private func places(_ subviews: Subviews, _ room: CGFloat) -> [CGRect] {
        var (x, y, height) = (CGFloat(0), CGFloat(0), CGFloat(0))
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > room { (x, y, height) = (0, y + height + Self.gap, 0) }
            defer { (x, height) = (x + size.width + Self.gap, max(height, size.height)) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// What the user has written in the fields of views, by view and then by field. It is theirs,
/// whatever else in the view changes; a new number from the plugin replaces it.
public struct Written: Equatable {
    private struct Field: Equatable {
        var text: String
        var revision: Int
    }
    private var fields: [String: [String: Field]] = [:]

    public init() {}

    public mutating func follow(_ contents: [String: [Part]]) {
        for (view, parts) in contents {
            for case .input(let input) in parts where fields[view]?[input.id]?.revision != input.revision {
                fields[view, default: [:]][input.id] = Field(text: input.value, revision: input.revision)
            }
        }
    }

    public func text(_ field: String, of view: String) -> String? { fields[view]?[field]?.text }
    public mutating func write(_ text: String, in field: String, of view: String) { fields[view]?[field]?.text = text }
    public func all(of view: String) -> [String: String] { (fields[view] ?? [:]).mapValues(\.text) }
}

/// What the user did in a view: "inView" of the core.
public struct InView: Encodable {
    let view: String
    let action: String
    let isOn: Bool?
    let inputs: [String: String]

    public init(view: String, action: String, isOn: Bool? = nil, inputs: [String: String]) {
        (self.view, self.action, self.isOn, self.inputs) = (view, action, isOn, inputs)
    }
}
