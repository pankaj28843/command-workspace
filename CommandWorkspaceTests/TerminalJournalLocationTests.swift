import XCTest
@testable import CommandWorkspace

final class TerminalJournalLocationTests: XCTestCase {
    func testValidUITestSessionGetsAnIsolatedJournalDirectory() {
        let root = URL(fileURLWithPath: "/workspace", isDirectory: true)
        let sessionID = "CB84C8CF-334B-4A60-AD1C-20414EBE2E73"

        let resolved = TerminalJournalLocation.resolve(
            workspaceRoot: root,
            environment: [TerminalJournalLocation.uiTestSessionEnvironmentKey: sessionID]
        )

        XCTAssertEqual(
            resolved.path,
            "/workspace/UITestSessions/CB84C8CF-334B-4A60-AD1C-20414EBE2E73"
        )
    }

    func testInvalidUITestSessionCannotEscapeTheWorkspace() {
        let root = URL(fileURLWithPath: "/workspace", isDirectory: true)

        let resolved = TerminalJournalLocation.resolve(
            workspaceRoot: root,
            environment: [TerminalJournalLocation.uiTestSessionEnvironmentKey: "../../outside"]
        )

        XCTAssertEqual(resolved, root)
    }
}
