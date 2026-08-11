import XCTest
@testable import CommandWorkspace

final class ShellStartupParserTests: XCTestCase {
    func testReadyMarkerCanBeSplitAcrossOutputChunks() {
        var parser = ShellStartupParser(marker: ShellStartupHandshake.marker)

        XCTAssertNil(parser.consume("boot noise\n__CW_REA"))
        XCTAssertEqual(parser.consume("DY__\r\n"), "boot noise\n")
    }

    func testOutputAfterReadyMarkerIsReturnedToTheCommandParser() {
        var parser = ShellStartupParser(marker: ShellStartupHandshake.marker)

        XCTAssertEqual(
            parser.consume("__CW_READY__\ncommand output\n"),
            "command output\n"
        )
    }
}
