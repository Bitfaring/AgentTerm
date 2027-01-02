import AgentTermClient
import AgentTermProtocol
import XCTest

@testable import AgentTermHost

/// Pictures a device sends for an agent, and files of the computer it reads
/// (FILE-1 to FILE-4), with a real host over a real connection.
final class ComputerFilesTests: XCTestCase {
    private var folder: ReviewCore.Folder!
    private var server: HostServer!
    private var client: ReviewCore.Client!
    private var pictures: URL!

    override func setUpWithError() throws {
        folder = try ReviewCore.Folder("files")
        var configuration = folder.configuration()
        pictures = folder.root.appendingPathComponent("pictures")
        configuration.picturesDirectory = pictures
        server = HostServer(configuration: configuration)
        client = ReviewCore.Client(port: try server.start(), name: "phone", kind: .iphone)
    }

    override func tearDown() {
        client?.connection.close()
        server?.stop()
        folder?.remove()
    }

    private func startShell() throws -> SessionID {
        client.messages = []
        client.connection.send(.create(CreateRequest(command: "cd sub 2>/dev/null; exec cat", cwd: folder.root.path)))
        XCTAssertTrue(ReviewCore.spin { client.attached != nil })
        return try XCTUnwrap(client.attached?.id)
    }

    private func saved(_ id: Int) -> (path: String?, problem: String?)? {
        ReviewCore.spin { client.messages.contains { if case .pictureSaved(id, _, _) = $0 { return true } else { return false } } }
        return client.messages.lazy.compactMap { if case .pictureSaved(id, let path, let problem) = $0 { return (path, problem) } else { return nil } }.first
    }

    private func read(_ path: String, in session: SessionID) -> FileRead? {
        client.messages = []
        client.connection.send(.readFile(id: 5, session: session, path: path))
        ReviewCore.spin { !client.messages.isEmpty && client.messages.contains { if case .fileRead = $0 { return true } else { return false } } }
        return client.messages.lazy.compactMap { if case .fileRead(5, let file) = $0 { return file } else { return nil } }.first
    }

    /// FILE-1: a picture larger than a frame comes whole into a file only the
    /// user reads, whose path has no space, and goes with its session.
    func testAPictureIsKeptWhileItsSessionRuns() throws {
        let first = try startShell(), second = try startShell()
        let picture = Data([0xFF, 0xD8, 0xFF]) + Data((0..<900_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        client.connection.send(.savePicture(id: 1, session: first, data: picture))
        client.connection.send(.savePicture(id: 2, session: second, data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1])))
        let path = try XCTUnwrap(saved(1)?.path), other = try XCTUnwrap(saved(2)?.path)
        XCTAssertEqual(FileManager.default.contents(atPath: path), picture)
        XCTAssertTrue(path.hasSuffix(".jpg") && other.hasSuffix(".png"), "\(path) \(other)")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: pictures.path)[.posixPermissions] as? Int, 0o700)
        // Not the host's own, whatever it is doing there.
        let strange = pictures.appendingPathComponent("notes.jpg")
        try Data().write(to: strange)
        client.connection.send(.kill(session: first))
        XCTAssertTrue(ReviewCore.spin { !FileManager.default.fileExists(atPath: path) }, "it stays after its session")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other), "another session's went with it")
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: other), "it stays after the host")
        XCTAssertTrue(FileManager.default.fileExists(atPath: strange.path))
        XCTAssertFalse(HostServer.Configuration(token: "t").picturesDirectory.path.contains(" "), "Codex does not take a path with a space for a picture")
    }

    /// FILE-2: what is not kept says why.
    func testAPictureThatIsNotKeptSaysWhy() throws {
        let session = try startShell()
        client.connection.send(.savePicture(id: 1, session: session, data: Data("#!/bin/sh".utf8)))
        XCTAssertEqual(saved(1)?.problem, FileWords.notAPicture)
        client.connection.send(.savePicture(id: 2, session: session, data: Data([0xFF, 0xD8, 0xFF]) + Data(count: SentPicture.most)))
        XCTAssertEqual(saved(2)?.problem, FileWords.pictureTooLarge(SentPicture.most + 3))
        client.connection.send(.savePicture(id: 3, session: 99, data: Data([0xFF, 0xD8, 0xFF])))
        XCTAssertNotNil(saved(3)?.problem)
        try Data().write(to: pictures)
        client.connection.send(.savePicture(id: 4, session: session, data: Data([0xFF, 0xD8, 0xFF])))
        XCTAssertNotNil(saved(4)?.problem, "a folder that cannot be made")
        XCTAssertNil(saved(4)?.path)
    }

    /// FILE-3: a path as a terminal shows it finds its file: from the folder
    /// the program is in now, else the session's, from home, or whole.
    func testAPathFindsItsFile() throws {
        let root = folder.root.path
        try FileManager.default.createDirectory(atPath: root + "/sub/docs", withIntermediateDirectories: true)
        try Data("# In sub".utf8).write(to: URL(fileURLWithPath: root + "/sub/docs/plan.md"))
        try Data("# In the folder".utf8).write(to: URL(fileURLWithPath: root + "/top.md"))
        let session = try startShell()
        ReviewCore.spin(1) { false }
        XCTAssertEqual(read("docs/plan.md", in: session)?.data, Data("# In sub".utf8))
        XCTAssertEqual(read("./docs/../docs/plan.md", in: session)?.path.hasSuffix("/sub/docs/plan.md"), true)
        XCTAssertEqual(read("top.md", in: session)?.data, Data("# In the folder".utf8))
        XCTAssertEqual(read("~/top.md", in: session)?.data, Data("# In the folder".utf8))
        XCTAssertEqual(read(root + "/top.md", in: session)?.data, Data("# In the folder".utf8))
        XCTAssertNotNil(read("top.md", in: session)?.modifiedAt)
    }

    /// FILE-4: what is not shown says why, and nothing of it is sent.
    func testAFileThatIsNotShownSaysWhy() throws {
        let root = folder.root.path
        try FileManager.default.createDirectory(atPath: root + "/folder.md", withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: URL(fileURLWithPath: root + "/key.pem"))
        try FileManager.default.createSymbolicLink(atPath: root + "/link.md", withDestinationPath: root + "/key.pem")
        try Data(count: ReadableFile.markdown.most + 1).write(to: URL(fileURLWithPath: root + "/large.md"))
        try Data("x".utf8).write(to: URL(fileURLWithPath: root + "/closed.md"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root + "/closed.md")
        mkfifo(root + "/pipe.md", 0o600)
        let session = try startShell()
        for (path, problem) in [
            ("none.md", FileWords.notFound), ("folder.md", FileWords.isFolder), ("key.pem", FileWords.otherKind), ("link.md", FileWords.otherKind),
            ("large.md", FileWords.tooLarge(ReadableFile.markdown.most + 1, most: ReadableFile.markdown.most)), ("closed.md", FileWords.notReadable),
            ("pipe.md", FileWords.otherKind),
        ] {
            let file = read(path, in: session)
            XCTAssertEqual(file?.problem, problem, path)
            XCTAssertNil(file?.data, path)
        }
    }

    /// FILE-7: a device that asks for many at once has a few, and is told.
    func testManyFilesAtOnceAreNotAllRead() throws {
        let session = try startShell()
        let large = folder.root.appendingPathComponent("large.png")
        try Data(count: 5 * 1024 * 1024).write(to: large)
        client.messages = []
        for id in 1...30 { client.connection.send(.readFile(id: id, session: session, path: large.path)) }
        func answers() -> [FileRead] { client.messages.compactMap { if case .fileRead(_, let file) = $0 { return file } else { return nil } } }
        ReviewCore.spin(30) { answers().count == 30 }
        XCTAssertEqual(answers().count, 30)
        XCTAssertTrue(answers().contains { $0.data != nil })
        XCTAssertTrue(answers().contains { $0.problem == FileWords.tooManyAtOnce })
        client.messages = []
        client.connection.send(.readFile(id: 31, session: session, path: large.path))
        ReviewCore.spin(20) { answers().count == 1 }
        XCTAssertNotNil(answers().first?.data, "it does not go on after")
    }
}
