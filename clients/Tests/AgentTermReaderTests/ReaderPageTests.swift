import XCTest

@testable import AgentTermReader

/// The page a file of the computer's is read in (FILE-6).
final class ReaderPageTests: XCTestCase {
    func testMarkdownAsGitHubShowsIt() {
        let body = ReaderPage.body(of: "# The plan\n\n| a | b |\n|---|---|\n| 1 | ~~2~~ |\n\n- [x] done\n\nSee https://example.com and `code`.\n\n```swift\nlet a = 1 < 2\n```\n")
        for part in [
            #"<h1 id="the-plan">The plan</h1>"#, "<th>a</th>", "<td>1</td>", "<del>2</del>", "checkbox", #"<a href="https://example.com">"#, "<code>code</code>",
            "let a = 1 &lt; 2",
        ] { XCTAssertTrue(body.contains(part), "\(part) is not in \(body)") }
    }

    /// Nothing of a file runs, and nothing is asked of the web.
    func testNothingRunsAndNothingIsAskedOfTheWeb() {
        let text =
            "<script>alert(1)</script>\n\n[a](javascript:alert(1))\n\n<img src=\"https://t.example/p.png\" onerror=\"x()\">\n\n[![CI](https://ci.example/b.svg)](https://ci.example)\n\n![x](//t.example/q.png)\n\n<iframe src=\"https://t.example\"></iframe>"
        let page = ReaderPage.markdown(text)
        for part in ["<script", "javascript:", "onerror", "<iframe", "<img"] { XCTAssertFalse(page.contains(part), "\(part) is in the page") }
        XCTAssertTrue(page.contains("default-src 'none'; img-src agentterm-file:;"))
        XCTAssertTrue(page.contains(#"<a href="https://ci.example"><span class="web">CI</span></a>"#), ReaderPage.body(of: text))
    }

    /// Tags that never end, on a line as long as a file may be.
    func testALineOfUnclosedTagsIsMadeAtOnce() {
        let began = Date()
        _ = ReaderPage.markdown(String(repeating: "<a><b><h1>", count: 200_000))
        _ = ReaderPage.markdown(String(repeating: "<a><b><h1> x\n", count: 100_000))
        XCTAssertLessThan(Date().timeIntervalSince(began), 20)
    }

    func testPicturesBesideTheFile() {
        XCTAssertTrue(ReaderPage.body(of: "![A shot](shots/a.png)").contains(#"<img src="shots/a.png" alt="A shot">"#))
        XCTAssertTrue(ReaderPage.body(of: "<img src=\"a.png\" width=\"300\" alt=\"b\">").contains(#"<img src="a.png" alt="b" width="300">"#))
    }

    func testHeadingsAreFoundByTheirLinks() {
        let body = ReaderPage.body(of: "## What's `next`, & why?\n\n## Kế hoạch\n\n## Kế hoạch\n")
        for id in ["whats-next--why", "kế-hoạch", "kế-hoạch-1"] { XCTAssertTrue(body.contains("id=\"\(id)\""), "\(id) is not in \(body)") }
    }

    func testTheFieldsAtTheTopAreNoHeading() {
        let body = ReaderPage.body(of: "---\nname: today\ndescription: a\n---\n\n# Today\n")
        XCTAssertTrue(body.hasPrefix("<pre><code>name: today"), body)
        XCTAssertTrue(body.contains("<h1"))
        XCTAssertTrue(ReaderPage.body(of: "---\n\ntext").hasPrefix("<hr"))
    }

    func testAPathAndItsAddress() {
        for path in ["/Users/me/My docs/kế hoạch #1?.md", "/a%20b.png", "C:/Users/me/plan.md"] {
            XCTAssertEqual(ComputerFileURL.path(of: ComputerFileURL.url(of: path)), path)
        }
        XCTAssertEqual(ComputerFileURL.path(of: ComputerFileURL.url(of: #"C:\Users\me\plan.md"#)), "C:/Users/me/plan.md")
        let beside = URL(string: "../shots/a%20b.png", relativeTo: ComputerFileURL.url(of: "/Users/me/docs/plan.md"))
        XCTAssertEqual(beside.flatMap { ComputerFileURL.path(of: $0.absoluteURL) }, "/Users/me/shots/a b.png")
        XCTAssertNil(ComputerFileURL.path(of: URL(string: "https://example.com/a.md")!))
    }
}
