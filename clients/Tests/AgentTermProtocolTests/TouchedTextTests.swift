import XCTest

@testable import AgentTermProtocol

/// What a finger on a terminal is on (FILE-5, WEB-7).
final class TouchedTextTests: XCTestCase {
    /// Rows of a terminal this wide, each character in a column of its own; a
    /// row that begins with "↪" goes on with the line above it.
    private func rows(_ text: [String], width: Int) -> [TouchedText.Row] {
        text.map { line in
            let isWrapped = line.hasPrefix("↪")
            let cells = (isWrapped ? line.dropFirst() : line[...]).map(String.init)
            return .init(cells: cells + Array(repeating: "\u{0}", count: max(0, width - cells.count)), isWrapped: isWrapped)
        }
    }

    /// The finger on the last "x" of `mark`, a row in which "x" says where.
    private func touched(_ text: [String], width: Int = 48, row: Int = 0, on part: String) -> TouchedText? {
        let all = rows(text, width: width)
        let line = text[row].hasPrefix("↪") ? String(text[row].dropFirst()) : text[row]
        guard let range = line.range(of: part) else { return nil }
        return TouchedText.at(row: row, column: line.distance(from: line.startIndex, to: range.lowerBound) + part.count / 2, in: all)
    }

    func testPathsAsAgentsWriteThem() {
        for (line, part, path) in [
            ("⏺ Write(docs/plan.md)", "plan", "docs/plan.md"), ("  ⎿  Wrote 42 lines to docs/plan.md", "docs", "docs/plan.md"),
            ("I put it in README.md.", "README", "README.md"), ("See `~/notes/a-b_c.markdown`, then go on", "notes", "~/notes/a-b_c.markdown"),
            ("• Edited /Users/me/app/shot 2.png", "app", nil), ("/Users/me/app/shot.PNG:", "app", "/Users/me/app/shot.PNG"),
            ("plan.md:12:3 heading", "plan", "plan.md"), ("docs/plan.md#L12-L20", "plan", "docs/plan.md"), ("> @docs/plan.md explain", "docs", "docs/plan.md"),
            ("**plan.md** is done", "plan", "plan.md"), ("│ docs/plan.md │", "plan", "docs/plan.md"), ("docs/a.md docs/b.md", "b.md", "docs/b.md"),
            ("kế-hoạch/tuần.md", "tuần", "kế-hoạch/tuần.md"), ("src/main.swift", "main", nil), ("what.md? yes", "what", "what.md"), (".md", ".md", nil),
            ("file:///Users/me/a%20b.md", "Users", "/Users/me/a b.md"),
        ] as [(String, String, String?)] {
            XCTAssertEqual(touched([line], on: part), path.map(TouchedText.file), line)
        }
    }

    func testAddresses() {
        for (line, part, url) in [
            ("  ➜  Local:   http://localhost:5173/", "localhost", "http://localhost:5173/"), ("- Local: http://localhost:3000.", "3000", "http://localhost:3000"),
            ("(https://example.com/a?b=1)", "example", "https://example.com/a?b=1"), ("running on localhost:8080", "8080", "http://localhost:8080"),
            ("Serving on 0.0.0.0:8000/docs", "8000", "http://0.0.0.0:8000/docs"), ("localhost of this", "localhost", nil), ("http://", "http", nil),
            ("https://example.com/README.md", "README", "https://example.com/README.md"),
        ] as [(String, String, String?)] {
            XCTAssertEqual(touched([line], on: part), url.flatMap(URL.init(string:)).map(TouchedText.web), line)
        }
    }

    /// Near is enough for a finger; next to it is not.
    func testAFingerMayMissByAColumnOrTwo() {
        let all = rows(["    plan.md    "], width: 20)
        XCTAssertEqual(TouchedText.at(row: 0, column: 2, in: all), .file("plan.md"))
        XCTAssertEqual(TouchedText.at(row: 0, column: 12, in: all), .file("plan.md"))
        XCTAssertNil(TouchedText.at(row: 0, column: 1, in: all))
        XCTAssertNil(TouchedText.at(row: 1, column: 5, in: all))
        XCTAssertNil(TouchedText.at(row: 0, column: 30, in: all))
    }

    /// A path over several rows: the terminal's own, and broken by an agent.
    func testAPathOverSeveralRows() {
        let wrapped = ["see /Users/me/projec", "↪t/docs/plan.md now"]
        XCTAssertEqual(touched(wrapped, width: 20, row: 0, on: "Users"), .file("/Users/me/project/docs/plan.md"))
        XCTAssertEqual(touched(wrapped, width: 20, row: 1, on: "plan"), .file("/Users/me/project/docs/plan.md"))
        let broken = ["⏺ Write(/Users/me/", "        project/docs/", "        plan.md)", "  done"]
        XCTAssertEqual(touched(broken, width: 21, row: 0, on: "Users"), .file("/Users/me/project/docs/plan.md"))
        XCTAssertEqual(touched(broken, width: 21, row: 1, on: "docs"), .file("/Users/me/project/docs/plan.md"))
        XCTAssertEqual(touched(broken, width: 21, row: 2, on: "plan"), .file("/Users/me/project/docs/plan.md"))
        // A PC's, of an agent there.
        let ofWindows = [#"● C:\Users\me\project\"#, #"  documentation\notes\"#, "  plan.md"]
        for (row, part) in [(0, "Users"), (1, "notes"), (2, "plan")] {
            XCTAssertEqual(touched(ofWindows, width: 23, row: row, on: part), .file(#"C:\Users\me\project\documentation\notes\plan.md"#), part)
        }
        // A file under a word that is no path, or under another file, is one by itself.
        XCTAssertEqual(touched(["I wrote it all down", "plan.md"], width: 20, row: 1, on: "plan"), .file("plan.md"))
        XCTAssertEqual(touched(["made docs/a.md", "plan.md"], width: 15, row: 1, on: "plan"), .file("plan.md"))
        // The word at the end of a row that stops short of the edge ends there.
        XCTAssertNil(touched(["the folder docs/", "plan.md"], width: 30, row: 0, on: "docs"))
        // A wide character has two columns.
        var wide = rows(["xx 図.md"], width: 12)
        wide[0].cells.insert("", at: 4)
        XCTAssertEqual(TouchedText.at(row: 0, column: 6, in: wide), .file("図.md"))
    }
}
