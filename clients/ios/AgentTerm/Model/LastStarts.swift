import Foundation

/// What was started last, and where: what the New Session sheet and an empty
/// list begin with. In a file of the app's own, as the names of folders are
/// the user's work.
final class LastStarts {
    private struct Kept: Codable {
        var mac: String?
        /// The last folder of each computer.
        var folders: [String: String] = [:]
        /// An agent's id, or "shell".
        var program: String?
    }

    static let shell = "shell"
    private static let file = "lastStarts"
    private var kept = PrivateFiles.read(LastStarts.file).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()

    var mac: String? { kept.mac }
    var program: String? { kept.program }
    func folder(on mac: String) -> String? { kept.folders[mac] }

    func started(_ program: String, in folder: String?, on mac: String) {
        kept.mac = mac
        kept.folders[mac] = folder
        kept.program = program
        if let data = try? JSONEncoder().encode(kept) { PrivateFiles.write(data, as: Self.file) }
    }
}
