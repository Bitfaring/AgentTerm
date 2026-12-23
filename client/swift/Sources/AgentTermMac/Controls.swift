import AgentTermKit
import SwiftUI

/// An icon that can be clicked, lit while the pointer is on it.
struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 26
    var font: CGFloat = 12
    var tint = Theme.dim
    let action: () -> Void
    @State private var isUnder = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: font, weight: .medium))
                .foregroundStyle(isUnder ? Theme.text : tint)
                .frame(width: size, height: size)
                .background(isUnder ? Theme.hover : .clear, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isUnder = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// How a button of the tool bar looks.
struct Pill: View {
    let symbol: String
    let label: String
    var tint = Theme.text
    /// What it is filled with, when it is more than one more button.
    var back: Color?
    var hasMenu = false
    var isLabelled = true
    @State private var isUnder = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
            if isLabelled { Text(label).font(.system(size: 12.5, weight: .semibold)).lineLimit(1) }
            if hasMenu { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.7) }
        }
        .foregroundStyle(back == nil ? Theme.text : .white)
        .padding(.horizontal, 10)
        .frame(height: 27)
        .background(back ?? Theme.raised, in: .rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).fill(isUnder ? Theme.hover : .clear) }
        .overlay { if back == nil { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.edge) } }
        .contentShape(.rect)
        .onHover { isUnder = $0 }
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// A line of the window's own that resizes what is beside it.
struct Edge: View {
    let isUpright: Bool
    /// How far it was dragged since it was last asked, in points.
    let moved: (CGFloat) -> Void
    @State private var before: CGFloat = 0

    var body: some View {
        Theme.edge
            .frame(width: isUpright ? 1 : nil, height: isUpright ? nil : 1)
            .overlay {
                Color.clear
                    .frame(width: isUpright ? 8 : nil, height: isUpright ? nil : 8)
                    .contentShape(.rect)
                    .onHover { isIn in
                        if isIn { (isUpright ? NSCursor.resizeLeftRight : .resizeUpDown).push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let now = isUpright ? drag.translation.width : drag.translation.height
                                moved(now - before)
                                before = now
                            }
                            .onEnded { _ in before = 0 })
            }
            .zIndex(1)
    }
}

/// Moves the window, as a title bar does.
struct Grip: NSViewRepresentable {
    final class View: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) }
        }
    }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}

struct Dot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

extension Notice {
    var tint: Color { isQuestion ? Theme.yellow : Theme.green }
}

extension Session {
    var symbol: String { look.map { Symbols.named($0.icon) } ?? "terminal" }
    var tint: Color { look?.color.color ?? Theme.dim }
}

extension Computer {
    var label: String { isHere ? Words.thisComputer : name }
}

extension View {
    /// All of it is a button, which may have others in it. It is there on the press.
    func pressed(_ traits: AccessibilityTraits = .isButton, perform action: @escaping () -> Void) -> some View {
        contentShape(.rect)
            .onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(traits)
            .accessibilityAction(.default, action)
    }
}
