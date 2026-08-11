import Foundation
import XCTest
@testable import CommandWorkspace

@MainActor
final class TerminalSessionRegistryTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("CommandWorkspaceSessionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryRoot {
            try? FileManager.default.removeItem(at: temporaryRoot)
        }
    }

    func testStartsWithOneSelectedLocalSession() {
        let registry = makeRegistry()

        XCTAssertEqual(registry.sessions.map(\.title), ["Local"])
        XCTAssertEqual(registry.selectedSession.id, registry.sessions[0].id)
        XCTAssertFalse(registry.canClose(registry.selectedSession.id))
    }

    func testCreatingAndSwitchingSessionsPreservesIndependentDrafts() {
        let registry = makeRegistry()
        let first = registry.selectedSession
        first.store.setCommandText("draft in first")

        let secondID = registry.createSession()
        registry.selectedSession.store.setCommandText("draft in second")

        XCTAssertEqual(registry.sessions.map(\.title), ["Local", "Local 2"])
        XCTAssertEqual(registry.selectedSession.id, secondID)
        XCTAssertEqual(registry.selectedSession.store.commandText, "draft in second")

        registry.select(first.id)

        XCTAssertEqual(registry.selectedSession.store.commandText, "draft in first")
        XCTAssertEqual(registry.session(withID: secondID)?.store.commandText, "draft in second")
    }

    func testSwitchingAwayDoesNotInterruptRunningSession() async throws {
        let registry = makeRegistry(runtimeFactory: { _ in SuspendedSessionRuntime() })
        let first = registry.selectedSession
        first.store.setCommandText("sleep forever")
        first.store.submit()

        let secondID = registry.createSession()

        XCTAssertEqual(registry.selectedSession.id, secondID)
        XCTAssertTrue(first.store.isRunning)
        XCTAssertFalse(registry.canClose(first.id))

        registry.select(first.id)
        XCTAssertTrue(registry.selectedSession.store.isRunning)
    }

    func testRenameCloseAndSelectionSurviveRegistryReload() {
        let registry = makeRegistry()
        let firstID = registry.selectedSession.id
        let secondID = registry.createSession()

        XCTAssertTrue(registry.rename(secondID, to: "Downloads"))
        registry.select(firstID)
        XCTAssertTrue(registry.close(secondID))

        let reloaded = makeRegistry()

        XCTAssertEqual(reloaded.sessions.map(\.title), ["Local"])
        XCTAssertEqual(reloaded.selectedSession.id, firstID)
        XCTAssertNil(reloaded.session(withID: secondID))
    }

    func testRestoresMultipleSessionsAndSelectedSession() {
        let registry = makeRegistry()
        let firstID = registry.selectedSession.id
        let secondID = registry.createSession()
        XCTAssertTrue(registry.rename(secondID, to: "Server logs"))
        registry.select(firstID)

        let reloaded = makeRegistry()

        XCTAssertEqual(reloaded.sessions.map(\.id), [firstID, secondID])
        XCTAssertEqual(reloaded.sessions.map(\.title), ["Local", "Server logs"])
        XCTAssertEqual(reloaded.selectedSession.id, firstID)
    }

    func testMigratesLegacyJournalIntoFirstSessionWithoutDeletingSource() throws {
        let legacyJournal = try TerminalJournal(root: temporaryRoot)
        let run = TerminalRun(
            id: RunID(),
            command: "printf legacy-session",
            path: "~",
            status: .succeeded(0)
        )
        try legacyJournal.save(TerminalSnapshot(currentPath: .home, runs: [run]))

        let registry = makeRegistry()

        XCTAssertEqual(registry.selectedSession.store.runs.map(\.command), ["printf legacy-session"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyJournal.fileURL.path))
        XCTAssertNotEqual(registry.selectedSession.store.journal?.fileURL, legacyJournal.fileURL)
    }

    private func makeRegistry(
        runtimeFactory: @escaping @MainActor (TerminalSessionID) -> any TerminalRuntime = { _ in PreviewRuntime() }
    ) -> TerminalSessionRegistry {
        TerminalSessionRegistry(
            location: nil,
            storageRoot: temporaryRoot,
            storeFactory: { id, journal in
                TerminalStore(
                    sessionID: id,
                    location: nil,
                    journal: journal,
                    runtime: runtimeFactory(id),
                    commandContinuation: NoopCommandContinuation()
                )
            }
        )
    }
}

private final class SuspendedSessionRuntime: TerminalRuntime, @unchecked Sendable {
    let descriptor = RuntimeDescriptor(
        name: "suspended test runtime",
        detail: "keeps a command active",
        runtimeABI: "session-test-v1",
        supportsPackageManager: false,
        supportsPythonTools: false
    )

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        AsyncStream { _ in }
    }

    func sendInput(_ input: Data) {}
    func interrupt() {}
}
