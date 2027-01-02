import SwiftUI

/// Which of the two lists is shown.
enum PromptKind: String, CaseIterable, Identifiable {
    case saved, recent
    var id: String { rawValue }
    var title: String { self == .saved ? PromptWords.saved : PromptWords.recent }
}

/// The saved prompts and the recent ones: over a terminal, to put one in the
/// message field, and in Settings, to keep them.
struct PromptsScreen: View {
    @ObservedObject var prompts: Prompts
    @State private var kind: PromptKind
    /// Puts a prompt in the message field; nil in Settings, where there is none.
    private let pick: ((String) -> Void)?
    @State private var editMode = EditMode.inactive
    /// The prompt being written, new or not.
    @State private var written: SavedPrompt?
    @State private var asksToDeleteAll = false
    @Environment(\.dismiss) private var dismiss

    init(prompts: Prompts, kind: PromptKind, pick: ((String) -> Void)? = nil) {
        self.prompts = prompts
        _kind = State(initialValue: kind)
        self.pick = pick
    }

    private var isEmpty: Bool { kind == .saved ? prompts.saved.isEmpty : prompts.recent.isEmpty }
    private var isEditing: Bool { editMode.isEditing }

    var body: some View {
        VStack(spacing: 0) {
            Picker(PromptWords.title, selection: $kind) {
                ForEach(PromptKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .accessibilityIdentifier("prompts-kind")
            list
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom) { if kind == .saved { newButton } }
        .navigationTitle(PromptWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if pick != nil, !isEditing {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            ToolbarItem(placement: .primaryAction) {
                if isEditing || !isEmpty {
                    Button(isEditing ? "Done" : "Edit") { withAnimation { editMode = isEditing ? .inactive : .active } }
                        .fontWeight(isEditing ? .semibold : .regular)
                        .accessibilityIdentifier("prompts-edit")
                }
            }
        }
        .onChange(of: kind) { _, _ in editMode = .inactive }
        .onChange(of: isEmpty) { _, now in if now { editMode = .inactive } }
        .sheet(item: $written) { prompt in
            PromptEditor(prompts: prompts, prompt: prompt)
                .preferredColorScheme(.dark)
                .tint(Palette.tint)
        }
        .confirmationDialog(PromptWords.deleteAllQuestion, isPresented: $asksToDeleteAll, titleVisibility: .visible) {
            Button(PromptWords.deleteAll, role: .destructive) { prompts.forgetAll() }
        } message: {
            Text(PromptWords.deleteAllMessage)
        }
    }

    private var list: some View {
        List {
            if !isEmpty {
                Section {
                    if kind == .saved { savedRows } else { recentRows }
                } footer: {
                    Text(footer)
                }
                if kind == .recent, isEditing {
                    Section { Button(PromptWords.deleteAll, role: .destructive) { asksToDeleteAll = true }.accessibilityIdentifier("prompts-delete-all") }
                }
            }
        }
        .environment(\.editMode, $editMode)
        .contentMargins(.top, 8, for: .scrollContent)
        // The screen's own color behind it, or an empty list is a band of
        // another one in a sheet.
        .scrollContentBackground(.hidden)
        .overlay {
            if isEmpty {
                ContentUnavailableView(
                    kind == .saved ? PromptWords.noneSaved : PromptWords.noneRecent, systemImage: kind == .saved ? "bookmark" : "clock",
                    description: Text(kind == .saved ? PromptWords.noneSavedDetail : PromptWords.noneRecentDetail))
            }
        }
    }

    private var footer: String {
        if kind == .saved { return isEditing ? PromptWords.change : pick == nil ? PromptWords.changeSaved : PromptWords.pickSaved }
        return pick == nil || isEditing ? PromptWords.changeRecent : PromptWords.pickRecent
    }

    private var savedRows: some View {
        ForEach(prompts.saved) { prompt in
            Button {
                if isEditing || pick == nil { written = prompt } else { use(prompt.text) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(prompt.title).font(.body.weight(.semibold)).lineLimit(1)
                    if let detail = prompt.detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("saved-prompt")
        }
        .onDelete { places in for id in places.map({ prompts.saved[$0].id }) { prompts.delete(id) } }
        .onMove { prompts.move(from: $0, to: $1) }
    }

    private var recentRows: some View {
        ForEach(prompts.recent, id: \.self) { text in
            Button {
                if isEditing || pick == nil { save(text) } else { use(text) }
            } label: {
                Text(text).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    save(text)
                } label: {
                    Label(PromptWords.save, systemImage: "bookmark")
                }
                Button(role: .destructive) {
                    prompts.forget(text)
                } label: {
                    Label(PromptWords.delete, systemImage: "trash")
                }
            }
            .accessibilityIdentifier("recent-prompt")
        }
        .onDelete { places in for text in places.map({ prompts.recent[$0] }) { prompts.forget(text) } }
    }

    private var newButton: some View {
        Button {
            save("")
        } label: {
            Label(PromptWords.new, systemImage: "plus")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.raised))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("new-prompt")
    }

    private func save(_ text: String) { written = SavedPrompt(name: "", text: text) }

    private func use(_ text: String) {
        pick?(text)
        dismiss()
    }
}

/// A saved prompt written or changed.
private struct PromptEditor: View {
    @ObservedObject var prompts: Prompts
    /// As it was when it was opened.
    let prompt: SavedPrompt
    @State private var name: String
    @State private var text: String
    @State private var asksToDelete = false
    @FocusState private var isWriting: Bool
    @Environment(\.dismiss) private var dismiss

    init(prompts: Prompts, prompt: SavedPrompt) {
        self.prompts = prompts
        self.prompt = prompt
        _name = State(initialValue: prompt.name)
        _text = State(initialValue: prompt.text)
    }

    private var isNew: Bool { !prompts.saved.contains { $0.id == prompt.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section(PromptWords.name) {
                    TextField(PromptWords.noName, text: $name).accessibilityIdentifier("prompt-name")
                }
                Section {
                    TextField(PromptWords.prompt, text: $text, axis: .vertical)
                        .lineLimit(5...14)
                        .focused($isWriting)
                        .accessibilityIdentifier("prompt-text")
                } header: {
                    Text(PromptWords.prompt)
                } footer: {
                    Text(PromptWords.kept(on: ThisDevice.name))
                }
                if !isNew {
                    Section {
                        Button(PromptWords.delete, role: .destructive) { asksToDelete = true }
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("prompt-delete")
                    }
                }
            }
            .navigationTitle(isNew ? PromptWords.new : PromptWords.edit)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        prompts.save(SavedPrompt(id: prompt.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), text: text))
                        dismiss()
                    }
                    .disabled(Prompts.firstLine(of: text).isEmpty)
                    .accessibilityIdentifier("prompt-save")
                }
            }
            .confirmationDialog(PromptWords.deleteQuestion, isPresented: $asksToDelete, titleVisibility: .visible) {
                Button(PromptWords.delete, role: .destructive) {
                    prompts.delete(prompt.id)
                    dismiss()
                }
            }
        }
        // What was written is not lost to a swipe.
        .interactiveDismissDisabled(name != prompt.name || text != prompt.text)
        .onAppear { isWriting = prompt.text.isEmpty }
    }
}
