import XCTest

@testable import AgentTermProtocol

final class LocalWebAddressTests: XCTestCase {
    /// WEB-6: which addresses in a terminal are the computer's own.
    func testTheComputersOwnAddressesAreKnown() {
        for (text, url, port) in [
            ("http://localhost:3000", "http://localhost:3000", 3000), ("http://localhost:5173/a?b=1#c", "http://localhost:5173/a?b=1#c", 5173),
            ("http://0.0.0.0:8000/", "http://localhost:8000/", 8000), ("http://[::1]:5173/", "http://localhost:5173/", 5173), ("http://[::]:80/", "http://localhost:80/", 80),
            ("HTTP://127.0.0.1:8080", "HTTP://127.0.0.1:8080", 8080), ("https://app.localhost:3000/x", "https://app.localhost:3000/x", 3000), ("http://localhost", "http://localhost", 80),
        ] {
            XCTAssertEqual(LocalWebAddress(text)?.url.absoluteString, url, text)
            XCTAssertEqual(LocalWebAddress(text)?.port, port, text)
        }
        for text in [
            "https://example.com", "http://192.168.1.5:3000", "ftp://localhost", "localhost:3000", "http://localhost.example.com:3000", "http://localhost:0", "http://localhost:70000",
            "file:///etc/passwd", "http://127.0.0.1.example.com",
        ] { XCTAssertNil(LocalWebAddress(text), text) }
    }
}
