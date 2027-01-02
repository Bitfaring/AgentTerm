#if os(macOS)
import AgentTermProtocol
import Foundation

/// Pictures a device gives an agent, and files it reads.
extension HostServer {
    // MARK: Pictures

    /// Keeps a picture in a file whose path an agent takes for one. Only the
    /// user can read it, and it goes when its session ends.
    func savePicture(_ data: Data, id: Int, of session: SessionID, for client: Client) {
        let refuse = { (why: String) in self.send(.pictureSaved(id: id, path: nil, problem: why), to: client) }
        guard sessions[session] != nil else { return refuse("no such session") }
        guard data.count <= SentPicture.most else { return refuse(FileWords.pictureTooLarge(data.count)) }
        guard let ending = SentPicture.fileExtension(of: data) else { return refuse(FileWords.notAPicture) }
        let folder = configuration.picturesDirectory
        let file = folder.appendingPathComponent("\(session)-\(UUID().uuidString.prefix(8)).\(ending)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Made by another user of this Mac before, it is not ours to trust.
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            guard attributes[.ownerAccountID] as? UInt32 == getuid(), attributes[.type] as? FileAttributeType == .typeDirectory else {
                return refuse(FileWords.notKept("its folder is another user's."))
            }
            guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            send(.pictureSaved(id: id, path: file.path, problem: nil), to: client)
        } catch {
            refuse(FileWords.notKept(error.localizedDescription))
        }
    }

    /// Those of a session that ended; of every one (nil) when the host
    /// starts or stops. Nothing else in the folder is touched.
    func removePictures(of session: SessionID?) {
        let folder = configuration.picturesDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let parts = name.split(separator: "-")
            guard parts.count == 2, let owner = SessionID(parts[0]), ["jpg", "png"].contains((name as NSString).pathExtension), session == nil || session == owner
            else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        // Gone with the last of them.
        if session == nil { rmdir(folder.path) }
    }

    // MARK: Files

    private static let mostFilesAtOnce = 4
    private static let mostFilesUnsent = 2 * ReadableFile.picture.most

    /// A file the user touched in a session's terminal.
    func readFile(_ path: String, id: Int, of session: SessionID, for client: Client) {
        guard let session = sessions[session] else { return send(.fileRead(id: id, file: FileRead(path: path, problem: "no such session")), to: client) }
        // Each is megabytes that wait here while a slow network takes them.
        guard client.filesBeingRead < Self.mostFilesAtOnce, client.unsent < Self.mostFilesUnsent else {
            return send(.fileRead(id: id, file: FileRead(path: path, problem: FileWords.tooManyAtOnce)), to: client)
        }
        client.filesBeingRead += 1
        let folders = [session.process.foregroundFolder, session.info.cwd].compactMap { $0 }, home = configuration.home
        work(for: client, { Self.read(path, in: folders, home: home) }) { server, client, file in
            client.filesBeingRead -= 1
            server.send(.fileRead(id: id, file: file), to: client)
        }
    }

    /// The first there is, looked for in each folder. What is read is what
    /// the user of this Mac could read, as all a device does is theirs.
    static func read(_ written: String, in folders: [String], home: String) -> FileRead {
        let places: [String]
        if written == "~" || written.hasPrefix("~/") {
            places = [home + written.dropFirst()]
        } else if written.hasPrefix("/") {
            places = [written]
        } else {
            places = folders.map { ($0 as NSString).appendingPathComponent(written) }
        }
        let paths = places.map { ($0 as NSString).standardizingPath }
        guard let path = paths.first(where: FileManager.default.fileExists) else { return FileRead(path: paths.first ?? written, problem: FileWords.notFound) }
        // The file itself, where it is a link to one.
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else {
            return FileRead(path: path, problem: FileWords.notReadable)
        }
        if values.isDirectory == true { return FileRead(path: path, problem: FileWords.isFolder) }
        guard let kind = ReadableFile(path: url.path), values.isRegularFile == true else { return FileRead(path: path, problem: FileWords.otherKind) }
        let size = values.fileSize ?? 0
        guard size <= kind.most else { return FileRead(path: path, problem: FileWords.tooLarge(size, most: kind.most)) }
        guard let data = try? Data(contentsOf: url), data.count <= kind.most else { return FileRead(path: path, problem: FileWords.notReadable) }
        return FileRead(path: path, data: data, modifiedAt: values.contentModificationDate)
    }
}
#endif
