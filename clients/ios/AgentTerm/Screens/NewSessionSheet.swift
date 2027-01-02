import AgentTermProtocol
import SwiftUI

/// Starts a session: on which computer, in which folder, and what. It begins
/// with what was started last, so that the same again is one touch.
struct NewSessionSheet: View {
    @EnvironmentObject private var model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var mac: String?

    /// The one picked; until then the one last started on, when it is
    /// reached and not filtered out.
    private var link: MacLink? {
        if let picked = mac.flatMap(model.link) { return picked }
        let reached = model.shown.filter { $0.status == .connected }
        return reached.first { $0.id == model.starts.mac } ?? reached.first ?? model.shown.first
    }

    var body: some View {
        NavigationStack {
            Group {
                if let link { NewSessionForm(link: link, pick: { mac = $0 }).id(link.id) }
            }
            .background(Palette.canvas.ignoresSafeArea())
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .tellsMessages()
        }
    }
}

private struct NewSessionForm: View {
    @EnvironmentObject private var model: PhoneModel
    @ObservedObject var link: MacLink
    let pick: (String) -> Void
    /// Nil until one is picked: the last one, then.
    @State private var folder: String?
    @State private var program: String?
    @State private var isBrowsing = false
    @State private var isStarting = false

    private var isReached: Bool { link.status == .connected }
    private var startFolder: String? { folder ?? link.folderToStartIn }

    /// The listed folders, and the one picked when it is not among them.
    private var folders: [String] {
        guard let startFolder, !link.folders.contains(startFolder) else { return link.folders }
        return [startFolder] + link.folders
    }

    /// The agent to start; nil for a shell.
    private var agent: AgentInfo? {
        let agents = link.installedAgents
        let wanted = program ?? model.starts.program
        return wanted == LastStarts.shell ? nil : agents.first { $0.id == wanted } ?? agents.first
    }

    var body: some View {
        List {
            if model.links.count > 1 {
                Section("Computer") {
                    ForEach(model.links) { ComputerChoice(link: $0, isPicked: $0 === link, pick: pick) }
                }
                .listRowBackground(Palette.panel)
            }
            Section("Folder") {
                if folders.isEmpty {
                    choice("Home", detail: link.name, isPicked: true) {}
                }
                ForEach(folders, id: \.self) { path in
                    choice(HostPath.name(path), detail: path, isPicked: path == startFolder) { folder = path }
                        .contextMenu { FolderMenu(link: link, path: path) }
                }
                Button {
                    isBrowsing = true
                } label: {
                    Label("Another Folder…", systemImage: "folder.badge.plus")
                }
                .disabled(!isReached)
                .accessibilityIdentifier("another-folder")
            }
            .listRowBackground(Palette.panel)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { start }
        .sheet(isPresented: $isBrowsing) {
            BrowseSheet(link: link) { folder = $0 }
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Palette.tint)
        }
        // What was asked for did not start, and why is said.
        .onChange(of: model.message) { _, said in if said != nil { isStarting = false } }
        .onChange(of: link.status) { _, _ in isStarting = false }
    }

    private func choice(_ name: String, detail: String, isPicked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isPicked ? "folder.fill" : "folder").foregroundStyle(isPicked ? Palette.tint : .secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).lineLimit(1).accessibilityIdentifier("folder-name")
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 8)
                if isPicked { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Palette.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    /// What to start and the button that does, always in view: the folders
    /// can be many.
    private var start: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 4) {
                ForEach(link.installedAgents) { tile($0.name, short: Self.shortName($0), id: $0.id) }
                tile("Shell", short: "Shell", id: LastStarts.shell)
            }
            Button {
                isStarting = true
                link.launch(agent, in: startFolder)
            } label: {
                Text("Start \(agent?.name ?? "Shell")")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!isReached || isStarting)
            .accessibilityIdentifier("new-start")
            if !isReached { Text("Not connected to \(link.name).").font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .background(Palette.panel.ignoresSafeArea())
        .overlay(alignment: .top) { Palette.hairline.frame(height: 1) }
    }

    private func tile(_ name: String, short: String, id: String) -> some View {
        let isPicked = id == agent?.id ?? LastStarts.shell
        return Button {
            program = id
        } label: {
            VStack(spacing: 6) {
                AgentTile(id: id, side: 40)
                Text(short).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(isPicked ? Palette.tint.opacity(0.18) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(isPicked ? Palette.tint : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("new-\(id)")
    }

    /// The first word of an agent's name, which is what fits under its tile:
    /// "Claude", "Codex", "Antigravity", "Copilot".
    private static func shortName(_ agent: AgentInfo) -> String { agent.name.split(separator: " ").first.map(String.init) ?? agent.name }
}

private struct ComputerChoice: View {
    @ObservedObject var link: MacLink
    let isPicked: Bool
    let pick: (String) -> Void

    var body: some View {
        Button {
            pick(link.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer").foregroundStyle(isPicked ? Palette.tint : .secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.name).lineLimit(1)
                    Text(link.reached).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if isPicked { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Palette.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(link.status != .connected)
        .opacity(link.status == .connected ? 1 : 0.5)
        .accessibilityLabel(link.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .accessibilityIdentifier("new-computer")
    }
}

/// A listed folder moved a place up or down, or taken off the list, which
/// the computer keeps and its window shows too.
private struct FolderMenu: View {
    @ObservedObject var link: MacLink
    let path: String

    var body: some View {
        if link.folders.contains(path) {
            Button {
                link.moveFolder(path, by: -1)
            } label: {
                Label("Move Up", systemImage: "arrow.up")
            }
            .disabled(!link.canMoveFolder(path, by: -1))
            Button {
                link.moveFolder(path, by: 1)
            } label: {
                Label("Move Down", systemImage: "arrow.down")
            }
            .disabled(!link.canMoveFolder(path, by: 1))
            Button(role: .destructive) {
                link.removeFolder(path)
            } label: {
                Label("Remove from List", systemImage: "minus.circle")
            }
        }
    }
}
