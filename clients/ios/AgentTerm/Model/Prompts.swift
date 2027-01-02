import Foundation

/// A prompt the user keeps to send again.
struct SavedPrompt: Codable, Equatable, Identifiable {
    var id = UUID()
    /// What the user calls it; empty for none.
    var name: String
    var text: String

    /// Its name in the list: the first line of it when it was given none.
    var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? Prompts.firstLine(of: text) : name
    }

    /// What its row says under its name: nothing when that is all of it.
    var detail: String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != title else { return nil }
        let first = Prompts.firstLine(of: text)
        return first == title ? Prompts.firstLine(of: String(text.dropFirst(first.count))) : first
    }
}

/// The prompts the user saved, and the ones sent last, for every computer.
/// They stay on this device, in files of the app's own: what is asked of an
/// agent is the user's work, and goes into no report and no log.
@MainActor
final class Prompts: ObservableObject {
    /// In the user's own order.
    @Published private(set) var saved: [SavedPrompt] = Prompts.read(Prompts.savedFile) ?? []
    /// What was sent to agents from the message field, the newest first.
    @Published private(set) var recent: [String] = Prompts.read(Prompts.recentFile) ?? []

    private static let savedFile = "savedPrompts"
    private static let recentFile = "recentPrompts"
    static let mostRecent = 50
    /// A longer one is a paste of something, not a prompt to send again.
    static let longestRecent = 10_000

    private static func read<Kept: Decodable>(_ file: String) -> Kept? { PrivateFiles.read(file).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }
    private func write<Kept: Encodable>(_ kept: Kept, as file: String) {
        if let data = try? JSONEncoder().encode(kept) { PrivateFiles.write(data, as: file) }
    }

    nonisolated static func firstLine(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    // MARK: Saved

    /// A new one goes to the end; one that is there is changed where it is.
    func save(_ prompt: SavedPrompt) {
        guard !Self.firstLine(of: prompt.text).isEmpty else { return }
        if let index = saved.firstIndex(where: { $0.id == prompt.id }) { saved[index] = prompt } else { saved.append(prompt) }
        write(saved, as: Self.savedFile)
    }

    func delete(_ prompt: SavedPrompt.ID) {
        saved.removeAll { $0.id == prompt }
        write(saved, as: Self.savedFile)
    }

    func move(from: IndexSet, to: Int) {
        let moved = from.map { saved[$0] }
        let before = saved[..<to].filter { prompt in !moved.contains { $0.id == prompt.id } }
        let after = saved[to...].filter { prompt in !moved.contains { $0.id == prompt.id } }
        saved = before + moved + after
        write(saved, as: Self.savedFile)
    }

    // MARK: Recent

    /// Sent to an agent: first in the list, and there once.
    func sent(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Self.longestRecent else { return }
        recent = Array(([text] + recent.filter { $0 != text }).prefix(Self.mostRecent))
        write(recent, as: Self.recentFile)
    }

    func forget(_ text: String) {
        recent.removeAll { $0 == text }
        write(recent, as: Self.recentFile)
    }

    func forgetAll() {
        recent = []
        PrivateFiles.remove(Self.recentFile)
    }

    // MARK: Put in the field

    /// What the field holds once a prompt is picked: after what is there,
    /// on a line of its own when either has several.
    nonisolated static func field(_ written: String, adding prompt: String) -> String {
        guard !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return prompt }
        guard written.last?.isWhitespace != true else { return written + prompt }
        return written + ((written + prompt).contains(where: \.isNewline) ? "\n" : " ") + prompt
    }
}

/// The words of the prompts' screens.
enum PromptWords {
    static let title = "Prompts"
    static let settings = "Saved Prompts"
    static let saved = "Saved"
    static let recent = "Recent"
    static let openSaved = "Saved Prompts"
    static let openRecent = "Recent Prompts"
    static let add = "Add to Message"
    static let new = "New Prompt"
    static let edit = "Edit Prompt"
    static let save = "Save Prompt"
    static let delete = "Delete Prompt"
    static let deleteQuestion = "Delete this prompt?"
    static let deleteAll = "Delete All Recent Prompts"
    static let deleteAllQuestion = "Delete all recent prompts?"
    static let deleteAllMessage = "They are deleted from this device. Your saved prompts stay."
    static let name = "Name"
    static let prompt = "Prompt"
    static let noName = "First line of the prompt"
    static let noneSaved = "No Saved Prompts"
    static let noneSavedDetail = "Save a prompt you send often, and put it in the message with two touches."
    static let noneRecent = "No Recent Prompts"
    static let noneRecentDetail = "What you send to an agent from the message field is listed here."
    static let pickSaved = "Touch one to put it in the message field. Nothing is sent until you press Send."
    static let pickRecent = "Touch one to put it in the message field. Hold one to save it."
    static let change = "Touch a prompt to change it. Drag to change the order."
    static let changeSaved = "Touch a prompt to change it."
    static let changeRecent = "Touch one to save it."
    static func kept(on device: String) -> String { "Kept on this \(device), for all your computers." }
}
