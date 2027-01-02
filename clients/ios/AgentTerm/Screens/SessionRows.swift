import AgentTermProtocol
import AgentTermTerminal
import SwiftUI
import UniformTypeIdentifiers

/// A computer's sessions, in the order of its tabs. Each can be pinned,
/// moved and ended from its menu, and dragged onto another.
struct SessionRows: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var link: MacLink
    /// The session a dragged session is over.
    @State private var dropTarget: String?
    /// Ending a session asks first, as everywhere else.
    @State private var ending: SessionInfo?

    var body: some View {
        let listed = link.listed
        VStack(spacing: 0) {
            ForEach(listed) { session in
                SessionRowLink(link: link, session: session)
                    .overlay(alignment: .top) {
                        // Where a dragged session will land.
                        if dropTarget == session.layoutID { Palette.tint.frame(height: 2.5) }
                    }
                    .onDrag {
                        model.dragged = (link, session.layoutID)
                        return NSItemProvider(object: session.layoutID as NSString)
                    }
                    .onDrop(of: [.text], delegate: SessionDropDelegate(before: session.layoutID, link: link, model: model, dropTarget: $dropTarget))
                    .contextMenu { menu(of: session) }
                if session.id != listed.last?.id { Palette.hairline.frame(height: 1).padding(.leading, 60) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.panel))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .confirmationDialog(
            CloseWords.endQuestion(ending?.title ?? "this session"), isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
            titleVisibility: .visible, presenting: ending
        ) { session in
            Button(CloseWords.endButton, role: .destructive) { link.end(session.id) }
        } message: { _ in
            Text(CloseWords.endMessage)
        }
    }

    @ViewBuilder
    private func menu(of session: SessionInfo) -> some View {
        let id = session.layoutID
        let isPinned = link.sessionLayout.isPinned(id)
        Button {
            withAnimation { link.sessionLayout.setPinned(id, !isPinned) }
        } label: {
            Label(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin")
        }
        Button {
            withAnimation { link.move(session, by: -1) }
        } label: {
            Label("Move Up", systemImage: "arrow.up")
        }
        .disabled(!link.canMove(session, by: -1))
        Button {
            withAnimation { link.move(session, by: 1) }
        } label: {
            Label("Move Down", systemImage: "arrow.down")
        }
        .disabled(!link.canMove(session, by: 1))
        Divider()
        Button(role: .destructive) {
            ending = session
        } label: {
            Label("End Session…", systemImage: "xmark.circle")
        }
    }
}

/// What the agent in a session is doing (#3): working, waiting for
/// permission or an answer, done. Nothing when that is not known.
struct StateMark: View {
    let session: SessionInfo

    var body: some View {
        if let mark = session.mark, let doing = session.doing {
            Image(systemName: mark.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(mark.color)
                .accessibilityLabel(doing)
                .accessibilityIdentifier("state-\(session.id)")
        }
        // A note, when the state is not known, is `NoteMark`'s, beside the
        // row's link rather than in it (`SessionRowLink`).
    }
}

extension AgentCard.Kind {
    fileprivate var color: Color {
        switch self {
        case .working: return .blue
        case .permission, .asking: return .orange
        case .done: return .green
        case .stopped: return .red
        case .interrupted, .unknown: return .secondary
        }
    }
}

/// An agent's symbol in its own color, as both lists and both ways to start
/// one have it.
struct AgentTile: View {
    let id: String
    var side: CGFloat = 36

    var body: some View {
        Image(systemName: AgentStyle.symbol(for: id))
            .font(.system(size: side * 0.42, weight: .semibold))
            .foregroundStyle(AgentStyle.accent(for: id))
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.25, style: .continuous).fill(AgentStyle.accent(for: id).opacity(0.16)))
    }
}

struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// A session's row: a link to its terminal. When a note says why its
/// agent's state is not known, the note's mark stands between two parts of
/// the link, a button of its own: inside the link's label, or laid over the
/// link, touching the mark opened the session (on the iPhone a button
/// inside it, on the iPad also one laid over it; tried 2026-11-15, #87, #88).
private struct SessionRowLink: View {
    @ObservedObject var link: MacLink
    let session: SessionInfo

    private var route: Route { .session(mac: link.id, session.id) }

    var body: some View {
        if let note = session.stateNote, session.state == nil {
            HStack(spacing: 12) {
                NavigationLink(value: route) { SessionRow(link: link, session: session, part: .main) }
                NoteMark(note: note, session: session.id)
                // The same link again, for the rest of the row; said once
                // to assistive tools.
                NavigationLink(value: route) { SessionRow(link: link, session: session, part: .end) }
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route) { SessionRow(link: link, session: session, part: .whole) }
                .buttonStyle(.plain)
        }
    }
}

/// Why an agent's state is not known, read by touching its mark: what the
/// Mac shows when the pointer rests on it, in the same words (#87).
private struct NoteMark: View {
    let note: String
    let session: SessionID
    @State private var shown = false

    var body: some View {
        Button {
            shown = true
        } label: {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note)
        .accessibilityIdentifier("state-note-\(session)")
        .popover(isPresented: $shown) {
            Text(note)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300, alignment: .leading)
                .padding()
                .presentationCompactAdaptation(.popover)
                .accessibilityIdentifier("state-note-text")
        }
    }
}

private struct SessionRow: View {
    @ObservedObject var link: MacLink
    let session: SessionInfo
    /// The whole row, or one of the two parts it has on each side of a
    /// note's mark (`SessionRowLink`).
    let part: Part

    enum Part { case whole, main, end }

    var body: some View {
        HStack(spacing: 12) {
            if part != .end { main }
            if part != .main { Chevron() }
        }
        .padding(.leading, part == .end ? 0 : 12)
        .padding(.trailing, part == .main ? 0 : 14)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }

    /// What the session is, what its agent is doing, and where.
    @ViewBuilder private var main: some View {
        AgentTile(id: link.agentID(for: session))
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if link.sessionLayout.isPinned(session.layoutID) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                }
                // The conversation's title once the agent has saved one, the
                // agent's name until then.
                Text(session.displayName).font(.body).lineLimit(1)
            }
            HStack(spacing: 4) {
                if let mark = session.mark, let doing = session.doing {
                    Text(doing.prefix(1).uppercased() + doing.dropFirst())
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .foregroundStyle(mark.color)
                        .accessibilityLabel(doing)
                        .accessibilityIdentifier("state-\(session.id)")
                    Text("·").accessibilityHidden(true)
                }
                Text(HostPath.name(session.cwd)).lineLimit(1).accessibilityIdentifier("session-folder")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
    }
}

/// A session dragged in the list is dropped on another of the same computer,
/// to go before it and take on its place, pinned or not.
private struct SessionDropDelegate: DropDelegate {
    let before: String
    let link: MacLink
    let model: PhoneModel
    @Binding var dropTarget: String?

    /// The one dragged, when it is this computer's.
    private var dragged: String? { model.dragged.flatMap { $0.link === link ? $0.session : nil } }

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func dropEntered(info: DropInfo) {
        if before != dragged { dropTarget = before }
    }

    func dropExited(info: DropInfo) {
        if dropTarget == before { dropTarget = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let id = dragged else { return false }
        model.dragged = nil
        withAnimation { link.sessionLayout.move(id, before: before) }
        return true
    }
}
