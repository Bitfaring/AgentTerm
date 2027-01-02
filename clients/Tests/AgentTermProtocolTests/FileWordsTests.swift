import AgentTermProtocol
import XCTest

final class FileWordsTests: XCTestCase {
    /// The same words from every host (`ComputerFilesTests.cpp` has the same
    /// sizes), whatever language the computer is in.
    func testSizes() {
        for (bytes, words) in [
            (0, "0 KB"), (1, "1 KB"), (1_025, "2 KB"), (1_048_575, "1024 KB"), (1_048_576, "1 MB"), (1_048_577, "1.1 MB"), (2_097_152, "2 MB"), (2_097_153, "2.1 MB"),
            (20_971_520, "20 MB"), (12_345_678_901, "11773.8 MB"),
        ] { XCTAssertEqual(FileWords.size(bytes), words) }
        XCTAssertEqual(FileWords.tooLarge(2_097_153, most: ReadableFile.markdown.most), "The file is 2.1 MB. Up to 2 MB is shown here.")
        XCTAssertEqual(FileWords.pictureTooLarge(SentPicture.most + 3), "The picture is 10.1 MB. Up to 10 MB can be sent.")
    }
}
