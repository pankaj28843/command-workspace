import XCTest
@testable import CommandWorkspace

final class EmbeddedPythonRuntimeTests: XCTestCase {
    private struct Result: Sendable {
        let output: String
        let exitCode: Int32?
    }

    func testInterpreterReportsNativeIOSWithoutForkExec() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmbeddedPythonRuntimeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let location = try Self.makeLocation(root: root)
        let runtime = EmbeddedPythonTerminalRuntime(location: location)
        let command = try ShellCommand(
            #"python3 -c "import subprocess,sys; print('python-platform:' + sys.platform + ':' + str(subprocess._can_fork_exec).lower())""#
        )

        let result = try await Self.run(command, using: runtime)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.output.contains("python-platform:ios:false"), result.output)
    }

    func testPipInstallsAndImportsCurrentYTDLP() async throws {
        #if !CW_LIVE_YTDLP_PROOF
        throw XCTSkip("Enable CW_LIVE_YTDLP_PROOF for the network-backed package proof")
        #else
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmbeddedPythonRuntimeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = EmbeddedPythonTerminalRuntime(location: try Self.makeLocation(root: root))
        let install = try await Self.run(
            ShellCommand("python -m pip install -U yt-dlp"),
            using: runtime
        )
        XCTAssertEqual(install.exitCode, 0, install.output)
        XCTAssertTrue(install.output.contains("Successfully installed"), install.output)

        let version = try await Self.run(
            ShellCommand(
                #"python -c "import yt_dlp.version; print('yt-dlp-version:' + yt_dlp.version.__version__)""#
            ),
            using: runtime
        )
        XCTAssertEqual(version.exitCode, 0, version.output)
        XCTAssertTrue(version.output.contains("yt-dlp-version:"), version.output)
        #endif
    }

    func testSecondSessionFailsFastWhileEmbeddedPythonIsBusy() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmbeddedPythonSessionTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let location = try Self.makeLocation(root: root)
        let first = EmbeddedPythonTerminalRuntime(location: location)
        let second = EmbeddedPythonTerminalRuntime(location: location)
        async let firstResult = Self.run(
            ShellCommand(#"python -c "import time; print('first-started'); time.sleep(1); print('first-finished')""#),
            using: first
        )
        try await Task.sleep(for: .milliseconds(150))

        let clock = ContinuousClock()
        let started = clock.now
        let secondResult = try await Self.run(
            ShellCommand(#"python -c "print('must-not-run')""#),
            using: second
        )
        let busyLatency = started.duration(to: clock.now)

        XCTAssertEqual(secondResult.exitCode, 16)
        XCTAssertTrue(secondResult.output.contains("busy in another session"), secondResult.output)
        XCTAssertLessThan(busyLatency, .milliseconds(500))

        let completedFirst = try await firstResult
        XCTAssertEqual(completedFirst.exitCode, 0)
        XCTAssertTrue(completedFirst.output.contains("first-finished"), completedFirst.output)
    }

    private static func run(
        _ command: ShellCommand,
        using runtime: EmbeddedPythonTerminalRuntime
    ) async throws -> Result {
        XCTAssertTrue(runtime.canExecute(command, at: .home))
        let events = try await runtime.execute(command, at: .home)
        var output = ""
        var exitCode: Int32?
        for await event in events {
            switch event {
            case .output(let chunk): output += chunk.text
            case .finished(let code): exitCode = code
            case .workingDirectory, .cancelled, .interrupted: break
            }
        }
        return Result(output: output, exitCode: exitCode)
    }

    private static func makeLocation(root: URL) throws -> WorkspaceLocation {
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let home = documents.appendingPathComponent("Home", isDirectory: true)
        let tools = root.appendingPathComponent("Tools", isDirectory: true)
        let guestRoot = root.appendingPathComponent("GuestRoot", isDirectory: true)
        let legacyGuestHome = guestRoot
            .appendingPathComponent("data/home/workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        return WorkspaceLocation(
            root: root,
            documents: documents,
            home: home,
            tools: tools,
            guestRoot: guestRoot,
            legacyGuestHome: legacyGuestHome
        )
    }
}
