import XCTest
@testable import CommandWorkspace

final class HybridTerminalRuntimeTests: XCTestCase {
    func testSleepIsNotClaimedByNativeCommandLane() throws {
        let location = try WorkspaceLocation.current()
        let runtime = NativeTerminalRuntime(location: location)

        XCTAssertFalse(
            runtime.canExecute(try ShellCommand("sleep 1"), at: .home)
        )
    }

    func testNativeSessionStartsAfterPreviousWorkingDirectoryWasRemoved() throws {
        let location = try WorkspaceLocation.current()
        let abandonedDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: abandonedDirectory,
            withIntermediateDirectories: true
        )
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(abandonedDirectory.path))
        try FileManager.default.removeItem(at: abandonedDirectory)
        defer {
            XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(location.home.path))
        }

        let runtime = NativeTerminalRuntime(location: location)

        XCTAssertTrue(runtime.canExecute(try ShellCommand("pwd"), at: .home))
    }

    func testLongGuestCommandReportsInterruption() async throws {
        let location = try WorkspaceLocation.current()
        let runtime = HybridTerminalRuntime(location: location)
        let stream = try await runtime.execute(
            try ShellCommand("sleep 30"),
            at: .home
        )

        let events = try await withThrowingTaskGroup(of: [RuntimeEvent].self) { group in
            group.addTask {
                var events: [RuntimeEvent] = []
                for await event in stream {
                    events.append(event)
                    if event == .interrupted {
                        return events
                    }
                }
                return events
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(500))
                runtime.interrupt()
                try await Task.sleep(for: .seconds(5))
                throw RuntimeTestError.timedOut
            }

            guard let events = try await group.next() else {
                throw RuntimeTestError.missingResult
            }
            group.cancelAll()
            return events
        }

        XCTAssertTrue(events.contains(.interrupted), "Unexpected events: \(events)")
    }
}

private enum RuntimeTestError: Error {
    case missingResult
    case timedOut
}
