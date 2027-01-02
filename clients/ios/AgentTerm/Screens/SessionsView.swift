import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

/// Where the app opens: the agents that wait for the user, whichever computer
/// they run on, then each computer with its sessions.
struct SessionsView: View {
    /// The store's pictures are taken of a development build, which names
    /// itself as one under the list.
    #if DEBUG
    private static let isPictured = ProcessInfo.processInfo.environment["AGENTTERM_PICTURED"] != nil
    #else
    private static let isPictured = false
    #endif

    @EnvironmentObject private var model: PhoneModel

    private struct Waiting: Identifiable {
        let link: MacLink
        let session: SessionInfo
        var id: String { "\(link.id)/\(session.id)" }
    }

    private var waiting: [Waiting] {
        model.shown.filter(\.showsSessions).flatMap { link in
            link.ordered.filter { $0.state?.isWaiting == true }.map { Waiting(link: link, session: $0) }
        }
    }

    /// The computer to offer a start on when nothing runs on any that is
    /// reached: the one a session was last started on.
    private var idle: MacLink? {
        let reached = model.shown.filter { $0.status == .connected }
        guard !reached.isEmpty, reached.allSatisfy(\.isIdle) else { return nil }
        return reached.first { $0.id == model.starts.mac } ?? reached.first
    }

    /// With nothing running, one with nothing on it has nothing to list,
    /// unless there is something to say of it. Picked here and not in the
    /// list's own rows, which are not made again for a change of a computer's.
    private func listed(besides idle: MacLink?) -> [MacLink] {
        model.shown.filter { idle == nil || !$0.isIdle || $0.hostMatch != .same }
    }

    var body: some View {
        NavigationStack(path: $model.path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if model.links.count > 1 { ComputerFilter() }
                    if let pairing = model.pairing { PairingCard(name: pairing.name) }
                    let waiting = waiting
                    if !waiting.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            WaitingHeader(count: waiting.count)
                            ForEach(waiting) { WaitingCard(link: $0.link, session: $0.session, namesComputer: model.links.count > 1) }
                        }
                    }
                    let idle = idle
                    if let idle { NothingRuns(link: idle) }
                    ForEach(listed(besides: idle)) { ComputerSection(link: $0) }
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
            .navigationTitle("Sessions")
            .toolbar {
                // Bought or not: the one place of Pro, where a plan is
                // bought, changed and managed.
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        ProStore.shared.open()
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .accessibilityLabel(ProPlan.name)
                    .accessibilityIdentifier("pro-header")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.showsNewSession = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New Session")
                    .accessibilityIdentifier("new-session")
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .session(let mac, let id):
                    // Its own for each session: one opened in the place of
                    // another is not that one changed.
                    if let link = model.link(mac) { TerminalScreen(session: id).environmentObject(link).id(route) }
                case .computer(let mac):
                    if let link = model.link(mac) { ComputerScreen(link: link) }
                }
            }
        }
    }
}

/// All the computers, or one of them.
private struct ComputerFilter: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(name: "All", id: nil)
                ForEach(model.links) { ComputerChip(link: $0) }
            }
        }
        // To the screen's edges, where a long row of them is cut.
        .scrollClipDisabled()
    }
}

private struct ComputerChip: View {
    @ObservedObject var link: MacLink

    var body: some View { FilterChip(name: link.name, id: link.id, isReached: link.status == .connected) }
}

private struct FilterChip: View {
    @EnvironmentObject private var model: PhoneModel
    let name: String
    /// A computer's; nil for all of them.
    let id: String?
    var isReached: Bool?

    var body: some View {
        let isPicked = model.filter == id
        Button {
            model.filter = id
        } label: {
            HStack(spacing: 7) {
                if let isReached { ReachedDot(isReached: isReached) }
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            .foregroundStyle(isPicked ? Palette.canvas : .primary)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(Capsule().fill(isPicked ? Color.white.opacity(0.92) : Palette.raised))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier(id == nil ? "filter-all" : "filter-computer")
    }
}

/// Whether a computer is connected. Its row says so in words too.
struct ReachedDot: View {
    let isReached: Bool

    var body: some View {
        Circle()
            .fill(isReached ? Palette.added : Color.secondary.opacity(0.7))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

/// A link from elsewhere pairs with no screen of its own.
private struct PairingCard: View {
    let name: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Pairing with \(name)…").font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.panel))
    }
}

private struct WaitingHeader: View {
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Text("Needs you").font(.headline).foregroundStyle(.orange)
            Text("\(count)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Palette.canvas)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(.orange))
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("needs-you")
    }
}

/// An agent that waits: what it asks, and for a command that can be read
/// whole, Allow and Deny. Everything else of it opens the session.
private struct WaitingCard: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var link: MacLink
    let session: SessionInfo
    let namesComputer: Bool
    /// The question answered from here, until the agent asks another.
    @State private var answered: AgentState?

    /// Offered only where the host knows the agent's list, and all of the
    /// command is on show.
    private var choices: [PermissionChoice] {
        guard case .waitingForPermission(let question) = session.state, question.choices == PermissionChoice.allCases.map(\.rawValue) else { return [] }
        return [.deny, .allow]
    }

    private var heading: String? { ComposeSend.question(of: session.state)?.heading }
    private var words: String? { ComposeSend.question(of: session.state ?? .done(said: nil))?.text }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: Route.session(mac: link.id, session.id)) { opens }
                .buttonStyle(.plain)
                .accessibilityIdentifier("waiting-\(session.id)")
            if !choices.isEmpty {
                HStack(spacing: 10) {
                    ForEach(choices, id: \.self) { choice in
                        Button {
                            guard let state = session.state else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            answered = state
                            link.answer(session: session.id, to: state, text: choice.rawValue)
                        } label: {
                            Text(choice.rawValue)
                                .font(.headline)
                                .foregroundStyle(choice == .allow ? Palette.canvas : .primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(choice == .allow ? Color.orange : Palette.raised))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("waiting-\(choice.rawValue.lowercased())-\(session.id)")
                    }
                }
                // Not to a computer out of reach, nor twice to one question.
                .disabled(link.status != .connected || answered == session.state)
                .opacity(link.status == .connected && answered != session.state ? 1 : 0.45)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.panel))
        // Refused, and said: it can be answered again.
        .onChange(of: model.message) { _, said in if said != nil { answered = nil } }
    }

    private var opens: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                AgentTile(id: link.agentID(for: session))
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.displayName).font(.body.weight(.semibold)).lineLimit(1)
                    Text(HostPath.name(session.cwd) + (namesComputer ? " · \(link.name)" : ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                StateMark(session: session)
                if choices.isEmpty { Chevron() }
            }
            if let words, !words.isEmpty {
                if case .waitingForPermission = session.state {
                    Text(words)
                        .font(.system(size: 14, design: .monospaced))
                        // With its buttons, never cut: nothing is allowed unread.
                        .lineLimit(choices.isEmpty ? 4 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.45)))
                } else {
                    if let heading { Text(heading).font(.caption.weight(.semibold)).foregroundStyle(.orange) }
                    Text(words).font(.subheadline).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
            }
            if choices.isEmpty {
                Text("Open to answer").font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            }
        }
        .contentShape(Rectangle())
    }
}

/// A computer: how it is reached, what there is to say of it, its sessions.
private struct ComputerSection: View {
    @ObservedObject var link: MacLink

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: Route.computer(link.id)) {
                HStack(spacing: 8) {
                    ReachedDot(isReached: link.status == .connected)
                    Text(link.name).font(.headline).lineLimit(1)
                    Text(link.reached).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Chevron()
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("computer-row")

            if link.status == .connected, link.hostMatch != .same { VersionCard(link: link) }
            if link.showsSessions {
                if !link.listed.isEmpty {
                    SessionRows(link: link).opacity(link.status == .connected ? 1 : 0.6)
                } else if link.sessions.isEmpty {
                    Text("Nothing is running here.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
            } else if link.status == .connected {
                // Connected, and it has not said yet what is on it.
                LoadingView("Loading the sessions…").frame(height: 120)
            } else {
                StatusCard(link: link)
            }
        }
    }
}

/// Nothing runs on any computer that is reached: what can be started, in one
/// touch, where a session was last started.
private struct NothingRuns: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var link: MacLink

    private var folder: String? { link.folderToStartIn }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nothing is running").font(.title2.weight(.bold))
                Text("Start an agent on \(link.name). It keeps working there when you put the \(ThisDevice.name) away.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 6)
            Button {
                model.showsNewSession = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder").foregroundStyle(Palette.tint).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.map(HostPath.name) ?? "Home").font(.body.weight(.semibold)).lineLimit(1)
                        Text(link.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text("Change").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.tint)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.panel))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("start-folder")
            if link.agentsLoaded {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(link.installedAgents) { agent in
                        Button {
                            link.launch(agent, in: folder)
                        } label: {
                            VStack(spacing: 10) {
                                AgentTile(id: agent.id, side: 44)
                                Text(agent.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.panel))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Start \(agent.name)")
                    }
                }
                if link.installedAgents.isEmpty {
                    Text("No agent CLI was found on \(link.name). You can still open a shell.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
            Button {
                link.launch(nil, in: folder)
            } label: {
                Label("Open a Shell", systemImage: "terminal")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.raised))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start Shell")
        }
    }
}

/// Shown when a computer's AgentTerm and this app are of different versions.
struct VersionCard: View {
    @ObservedObject var link: MacLink

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(StateWords.versionTitle(link.hostMatch, mac: link.name))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(StateWords.versionDetail(link.hostMatch, mac: link.name))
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

/// A computer that is not connected: since when, why, and what to do.
struct StatusCard: View {
    @ObservedObject var link: MacLink

    private var title: String {
        guard link.status != .connecting, link.isLost else { return StateWords.connecting(to: link.name) }
        return link.lastSeen.map(Self.seen) ?? StateWords.cantReach(link.name)
    }

    /// "Last seen at 10:24", with the day when it was not today.
    private static func seen(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? "Last seen at \(date.formatted(date: .omitted, time: .shortened))" : "Last seen on \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                if link.isLost, case .offline(let reason) = link.status {
                    // Why, as the connection says it, and what to do.
                    Text([reason, StateWords.reachAdvice(link.name, ways: link.host.waysToReach.map(\.way))].compactMap { $0 }.joined(separator: " "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if link.isLost, link.status != .connecting {
                Button(StateWords.tryAgain) { link.retry() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("try-again")
            } else {
                ProgressView()
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.panel))
    }
}
