import AgentTermProtocol
import AgentTermTerminal
import SwiftUI
import UniformTypeIdentifiers

/// The paired Mac's folders and the sessions running in them.
struct SessionsView: View {
    /// The store's pictures are taken of a development build, which names
    /// itself as one under the list.
    #if DEBUG
    private static let isPictured = ProcessInfo.processInfo.environment["AGENTTERM_PICTURED"] != nil
    #else
    private static let isPictured = false
    #endif

    @EnvironmentObject private var model: PhoneModel
    @ObservedObject private var pro = ProStore.shared

    var body: some View {
        NavigationStack(path: $model.path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if model.status != .connected {
                        StatusCard()
                    } else if model.hostMatch != .same {
                        VersionCard(match: model.hostMatch)
                    }
                    if model.status == .connected && !model.sessionsKnown {
                        // Connected, and the Mac has not said yet what is on it.
                        LoadingView("Loading the sessions…").frame(height: 120)
                    }
                    ForEach(model.groups) { group in
                        FolderSection(group: group)
                    }
                    if model.status == .connected {
                        // Any folder on the Mac, not only the listed ones.
                        Button {
                            model.showsFolderPicker = true
                        } label: {
                            Label("Open Another Folder…", systemImage: "folder.badge.plus")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline))
                        }
                    }
                    if model.status == .connected && model.folders.isEmpty {
                        Text("Add project folders in AgentTerm on your Mac and they show up here.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                    if model.status == .connected && model.agentsLoaded && model.installedAgents.isEmpty {
                        Text("No agent CLI was found on the Mac. You can still open a shell.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                    Text("\(AppVersion.label) · protocol \(agenttermProtocolVersion)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                        .accessibilityIdentifier("app-version")
                        .opacity(Self.isPictured ? 0 : 1)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .readableWidth()
            .background(Palette.canvas.ignoresSafeArea())
            .navigationTitle(model.pairing?.name ?? "AgentTerm")
            .toolbar {
                // Across from the Macs, until it is bought; Settings keeps
                // it too, with the subscription to manage.
                if !pro.isPro {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            pro.offer(from: .header)
                        } label: {
                            Image(systemName: "sparkles")
                        }
                        .accessibilityLabel(ProPlan.name)
                        .accessibilityIdentifier("pro-header")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // Back to the list of Macs, to look at another one.
                    Button {
                        model.showMacs()
                    } label: {
                        Image(systemName: "desktopcomputer")
                    }
                    .accessibilityLabel("Macs")
                    .accessibilityIdentifier("mac-menu")
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .session(let id):
                    TerminalScreen(session: id)
                case .companion(let agent, let shell):
                    TerminalScreen(session: agent, initialShell: shell)
                }
            }
            .sheet(isPresented: $model.showsFolderPicker) {
                BrowseSheet()
                    .environmentObject(model)
                    .preferredColorScheme(.dark)
            }
        }
    }
}

/// Shown when the Mac's AgentTerm and this app are of different versions.
private struct VersionCard: View {
    @EnvironmentObject private var model: PhoneModel
    let match: ProtocolMatch

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                let mac = model.pairing?.name ?? "the Mac"
                Text(StateWords.versionTitle(match, mac: mac))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(StateWords.versionDetail(match, mac: mac))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.yellow.opacity(0.12)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("version-card")
    }
}

private struct StatusCard: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        HStack(spacing: 12) {
            if model.status == .connecting {
                ProgressView()
            } else {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 2) {
                let mac = model.pairing?.name ?? "the Mac"
                Text(model.status == .connecting ? StateWords.connecting(to: mac) : StateWords.cantReach(mac))
                    .font(.subheadline.weight(.semibold))
                if case .offline(let reason) = model.status {
                    // Why, as the Mac says it, and what to do.
                    Text([reason, StateWords.reachAdvice(mac, way: model.pairing?.way)].compactMap { $0 }.joined(separator: " "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if model.status != .connecting {
                Button(StateWords.tryAgain) { model.retry() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.panel))
    }
}

private struct FolderSection: View {
    @EnvironmentObject private var model: PhoneModel
    let group: FolderGroup
    /// The folder a dragged folder is over.
    @State private var folderDropTarget: String?
    /// The session a dragged session is over.
    @State private var dropTarget: String?
    /// Ending a session asks first, as everywhere else.
    @State private var ending: SessionInfo?

    @ViewBuilder
    private func arrangeMenu(_ session: SessionInfo) -> some View {
        let id = session.layoutID
        let layout = model.sessionLayout
        Button {
            withAnimation { model.sessionLayout.setPinned(id, !layout.isPinned(id)) }
        } label: {
            Label(layout.isPinned(id) ? "Unpin" : "Pin", systemImage: layout.isPinned(id) ? "pin.slash" : "pin")
        }
        Button {
            withAnimation { model.move(session, by: -1, in: group) }
        } label: {
            Label("Move Up", systemImage: "arrow.up")
        }
        .disabled(!model.canMove(session, by: -1, in: group))
        Button {
            withAnimation { model.move(session, by: 1, in: group) }
        } label: {
            Label("Move Down", systemImage: "arrow.down")
        }
        .disabled(!model.canMove(session, by: 1, in: group))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: group.path == nil ? "house.fill" : "folder.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.tint)
                Text(group.name)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityIdentifier("folder-name")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                // Where a dragged folder will land.
                if let path = group.path, folderDropTarget == path { Palette.tint.frame(height: 2.5).offset(y: -6) }
            }
            .modifier(FolderArranging(path: group.path, dropTarget: $folderDropTarget))

            VStack(spacing: 0) {
                ForEach(model.items(for: group)) { item in
                    switch item {
                    case .session(let session):
                        SessionRowLink(session: session)
                            .overlay(alignment: .top) {
                                // Where a dragged session will land.
                                if dropTarget == session.layoutID { Palette.tint.frame(height: 2.5) }
                            }
                            .onDrag {
                                model.draggedFolder = nil
                                model.draggedSession = session.layoutID
                                return NSItemProvider(object: session.layoutID as NSString)
                            }
                            .onDrop(of: [.text], delegate: SessionDropDelegate(before: session.layoutID, model: model, dropTarget: $dropTarget))
                            .contextMenu {
                                arrangeMenu(session)
                                Divider()
                                Button(role: .destructive) {
                                    ending = session
                                } label: {
                                    Label("End Session…", systemImage: "xmark.circle")
                                }
                            }
                        Palette.hairline.frame(height: 1).padding(.leading, 38)
                    case .part(_, let title):
                        // The agent's own shells, under it.
                        Text(title.uppercased())
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 50)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                    case .heading(_, let count):
                        // The user's own shells, under one heading,
                        // as the Mac's strip holds them in one tab (#127).
                        HStack(spacing: 12) {
                            Image(systemName: ShellsTab.symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(ShellsTab.label(count)).font(.body.weight(.medium))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(ShellsTab.spoken(count))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("heading-\(ShellsTab.title)")
                    case .shell(let shell):
                        NavigationLink(value: Route.companion(agent: shell.openedBy ?? shell.id, shell: shell.id)) {
                            SessionRow(session: shell, nested: true)
                        }
                        .buttonStyle(.plain)
                        Palette.hairline.frame(height: 1).padding(.leading, 64)
                    case .userShell(let shell):
                        SessionRowLink(session: shell, nested: true)
                            .contextMenu {
                                Button(role: .destructive) {
                                    ending = shell
                                } label: {
                                    Label("End Session…", systemImage: "xmark.circle")
                                }
                            }
                        Palette.hairline.frame(height: 1).padding(.leading, 64)
                    }
                }
                LaunchGrid(folder: group.path)
                    .padding(.horizontal, 6)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
                    .confirmationDialog(
                        CloseWords.endQuestion(ending?.title ?? "this session"), isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
                        titleVisibility: .visible, presenting: ending
                    ) { session in
                        Button(CloseWords.endButton, role: .destructive) { model.end(session.id) }
                    } message: { session in
                        // An agent's shells end with it (#145).
                        Text(CloseWords.endMessage(shells: model.shells(of: session.id).count))
                    }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.panel))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// What the agent in a session is doing (#3): working, waiting for
/// permission or an answer, done. Nothing when that is not known; when
/// something keeps it from being known, a mark whose label says why.
private struct StateMark: View {
    let session: SessionInfo

    var body: some View {
        if let state = session.state {
            let (symbol, color): (String, Color) = {
                switch state {
                case .working: return ("circle.dotted", .blue)
                case .waitingForPermission: return ("hand.raised.fill", .orange)
                case .waitingForAnswer: return ("questionmark.bubble.fill", .orange)
                case .done: return ("checkmark.circle.fill", .green)
                }
            }()
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .accessibilityLabel(state.name)
                .accessibilityIdentifier("state-\(session.id)")
        }
        // A note, when the state is not known, is `NoteMark`'s, beside the
        // row's link rather than in it (`SessionRowLink`).
    }
}

/// A session's row: a link to its terminal. When a note says why its
/// agent's state is not known, the note's mark stands between two parts of
/// the link, a button of its own: inside the link's label, or laid over the
/// link, touching the mark opened the session (on the iPhone a button
/// inside it, on the iPad also one laid over it; tried 2026-11-15, #87, #88).
private struct SessionRowLink: View {
    let session: SessionInfo
    /// Set in under a heading: a shell of the user's (#127).
    var nested = false

    var body: some View {
        if let note = session.stateNote, session.state == nil {
            HStack(spacing: 12) {
                NavigationLink(value: Route.session(session.id)) { SessionRow(session: session, part: .main, nested: nested) }
                NoteMark(note: note, session: session.id)
                // The same link again, for the rest of the row; said once
                // to assistive tools.
                NavigationLink(value: Route.session(session.id)) { SessionRow(session: session, part: .end, nested: nested) }
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: Route.session(session.id)) { SessionRow(session: session, part: .whole, nested: nested) }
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
    @EnvironmentObject private var model: PhoneModel
    let session: SessionInfo
    /// The whole row, or one of the two parts it has on each side of a
    /// note's mark (`SessionRowLink`).
    var part = Part.whole
    /// Set in under its agent, which it is shown under: it is not named.
    var nested = false

    enum Part { case whole, main, end }

    var body: some View {
        HStack(spacing: 12) {
            if part != .end { main }
            if part != .main { end }
        }
        .padding(.leading, part == .end ? 0 : (nested ? 38 : 12))
        .padding(.trailing, part == .main ? 0 : 12)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    /// The size and the way in.
    @ViewBuilder private var end: some View {
        Text("\(session.size.cols)×\(session.size.rows)")
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.tertiary)
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.tertiary)
    }

    /// What the session is, and what its agent is doing.
    @ViewBuilder private var main: some View {
        Image(systemName: AgentStyle.symbol(for: model.agentID(for: session)))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(AgentStyle.accent(for: model.agentID(for: session)))
            .frame(width: 18)
        if model.sessionLayout.isPinned(session.layoutID) {
            Image(systemName: "pin.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Pinned")
        }
        // The conversation's title once the agent has saved one, the
        // agent's name until then.
        VStack(alignment: .leading, spacing: 1) {
            Text(session.displayName)
                .font(.body)
                .lineLimit(1)
            if !nested, let owner = session.openedByName(among: model.sessions) {
                // A shell an agent opened: whose it is (#61).
                Label(owner, systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel("Opened by \(owner)")
            }
        }
        Spacer(minLength: 8)
        StateMark(session: session)
    }
}

/// A listed folder's heading can be dragged onto another's, to go before
/// it, and has a menu to move it a place up or down or take it off the list.
private struct FolderArranging: ViewModifier {
    @EnvironmentObject private var model: PhoneModel
    let path: String?
    @Binding var dropTarget: String?

    func body(content: Content) -> some View {
        if let path, model.folders.contains(path) {
            content
                .onDrag {
                    model.draggedSession = nil
                    model.draggedFolder = path
                    return NSItemProvider(object: path as NSString)
                }
                .onDrop(of: [.text], delegate: FolderDropDelegate(before: path, model: model, dropTarget: $dropTarget))
                .contextMenu {
                    Button {
                        model.moveFolder(path, by: -1)
                    } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                    .disabled(!model.canMoveFolder(path, by: -1))
                    Button {
                        model.moveFolder(path, by: 1)
                    } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                    .disabled(!model.canMoveFolder(path, by: 1))
                    Button(role: .destructive) {
                        model.removeFolder(path)
                    } label: {
                        Label("Remove from List", systemImage: "minus.circle")
                    }
                }
        } else {
            content
        }
    }
}

private struct FolderDropDelegate: DropDelegate {
    let before: String
    let model: PhoneModel
    @Binding var dropTarget: String?

    func validateDrop(info: DropInfo) -> Bool { model.draggedFolder != nil }

    func dropEntered(info: DropInfo) {
        if model.draggedFolder != before { dropTarget = before }
    }

    func dropExited(info: DropInfo) {
        if dropTarget == before { dropTarget = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let path = model.draggedFolder else { return false }
        model.draggedFolder = nil
        model.moveFolder(path, before: before)
        return true
    }
}

/// An agent's session dragged in the list is dropped on another, to go
/// before it and take on its place, pinned or not.
private struct SessionDropDelegate: DropDelegate {
    let before: String
    let model: PhoneModel
    @Binding var dropTarget: String?

    func validateDrop(info: DropInfo) -> Bool { model.draggedSession != nil }

    func dropEntered(info: DropInfo) {
        if before != model.draggedSession { dropTarget = before }
    }

    func dropExited(info: DropInfo) {
        if dropTarget == before { dropTarget = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let id = model.draggedSession else { return false }
        model.draggedSession = nil
        withAnimation { model.sessionLayout.move(id, before: before) }
        return true
    }
}
