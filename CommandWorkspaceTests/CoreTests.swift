import XCTest
import UIKit
@testable import CommandWorkspace

final class CoreTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("CommandWorkspaceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryRoot {
            try? FileManager.default.removeItem(at: temporaryRoot)
        }
    }

    func testShellCommandPreservesQuotedArguments() throws {
        let command = try ShellCommand("echo 'hello world' \"from workspace\"")

        XCTAssertEqual(command.arguments, ["echo", "hello world", "from workspace"])
        XCTAssertEqual(command.executable, "echo")
    }

    func testShellCommandRejectsUnterminatedQuote() {
        XCTAssertThrowsError(try ShellCommand("echo 'unfinished")) { error in
            XCTAssertEqual(error as? ShellCommandError, .unterminatedQuote)
        }
    }

    func testCommandHistoryNavigatesAndRestoresTheUncommittedDraft() {
        var history = CommandHistory(commands: ["pwd", "ls"])

        XCTAssertEqual(history.previous(from: "git status"), "ls")
        XCTAssertEqual(history.previous(from: "ls"), "pwd")
        XCTAssertEqual(history.next(), "ls")
        XCTAssertEqual(history.next(), "git status")
        XCTAssertNil(history.next())

        history.record("echo ready")
        XCTAssertEqual(history.previous(from: ""), "echo ready")
    }

    func testShellProfileListsOnlyBundledShells() {
        XCTAssertEqual(ShellProfile.allCases.map(\.path), ["/bin/sh", "/bin/bash", "/bin/zsh"])
        XCTAssertEqual(ShellProfile.bash.displayName, "Bash")
        XCTAssertEqual(ShellProfile.zsh.displayName, "Zsh")
    }

    func testShellInputEncodesTerminalControlsAndLines() {
        XCTAssertEqual(ShellInput.tab, Data([9]))
        XCTAssertEqual(ShellInput.escape, Data([27]))
        XCTAssertEqual(ShellInput.cursorUp, Data("\u{1b}[A".utf8))
        XCTAssertEqual(ShellInput.cursorDown, Data("\u{1b}[B".utf8))
        XCTAssertEqual(ShellInput.line("terminal input"), Data("terminal input\r".utf8))
        XCTAssertEqual(ShellInput.text("pasted input"), Data("pasted input".utf8))
    }

    func testTerminalSnapshotRoundTripsSelectedShell() throws {
        let snapshot = TerminalSnapshot(
            currentPath: .home,
            runs: [],
            shell: .zsh
        )

        let data = try JSONEncoder().encode(snapshot)

        XCTAssertEqual(try JSONDecoder().decode(TerminalSnapshot.self, from: data), snapshot)
    }

    func testTerminalSnapshotDefaultsShellForLegacySession() throws {
        let legacy = Data(#"{"currentPath":{"components":["Notes"]},"runs":[]}"#.utf8)

        let snapshot = try JSONDecoder().decode(TerminalSnapshot.self, from: legacy)

        XCTAssertEqual(snapshot.shell, .sh)
    }

    func testInteractiveShellEnvelopeUsesAStableCompletionRecord() {
        let envelope = ShellCommandEnvelope(command: "printf 'hello\\n'", token: "abc123")

        XCTAssertEqual(envelope.marker, "__CW_DONE_abc123:")
        XCTAssertTrue(envelope.input.contains("printf 'hello\\n'"))
        XCTAssertEqual(envelope.input, "__CW_EXEC_abc123 printf 'hello\\n'\n")
    }

    func testInteractiveShellOutputParserHandlesMarkerSplitAcrossOutputChunks() {
        var parser = ShellOutputParser(marker: "__CW_DONE_abc123:")

        XCTAssertEqual(parser.consume("hello\n__CW_DONE_abc"), [.output("hello\n")])
        XCTAssertEqual(
            parser.consume("123:0\t/home/workspace\n"),
            [
                .finished(0, "/home/workspace")
            ]
        )
    }

    func testInteractiveShellOutputParserStreamsLongOutputBeforeCompletion() {
        var parser = ShellOutputParser(marker: "__CW_DONE_abc123:")

        XCTAssertEqual(
            parser.consume(String(repeating: "x", count: 64)),
            [.output(String(repeating: "x", count: 64))]
        )
        XCTAssertEqual(
            parser.consume("__CW_DONE_abc123:7\t/home/workspace\n"),
            [.finished(7, "/home/workspace")]
        )
    }

    func testInteractiveShellOutputParserAcceptsCRLFCompletionRecords() {
        var parser = ShellOutputParser(marker: "__CW_DONE_abc123:")

        XCTAssertEqual(
            parser.consume("__CW_DONE_abc123:0\t/tmp\r\n"),
            [.finished(0, "/tmp")]
        )
    }

    func testHomePathCannotEscapeTheWorkspace() throws {
        XCTAssertEqual(try HomePath("~/Documents/../Notes").displayValue, "~/Notes")
        XCTAssertThrowsError(try HomePath("../../outside")) { error in
            XCTAssertEqual(error as? HomePathError, .outsideHome)
        }
        XCTAssertThrowsError(try HomePath("/etc/passwd")) { error in
            XCTAssertEqual(error as? HomePathError, .outsideHome)
        }
    }

    func testGuestPathPreservesUnixDirectoriesOutsideHome() throws {
        let temporary = try GuestPath("/tmp/./workspace/../cache")
        let homeChild = try GuestPath("~/Documents/../Notes")

        XCTAssertEqual(temporary.unixValue, "/tmp/cache")
        XCTAssertEqual(temporary.displayValue, "/tmp/cache")
        XCTAssertEqual(homeChild.unixValue, "/home/workspace/Notes")
        XCTAssertEqual(homeChild.displayValue, "~/Notes")
        XCTAssertThrowsError(try GuestPath("tmp/cache")) { error in
            XCTAssertEqual(error as? GuestPathError, .relativePath)
        }
    }

    func testHomeFileStoreListsAndImportsAnExternalFile() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let external = temporaryRoot.appendingPathComponent("download.txt")
        try Data("from Files\n".utf8).write(to: external)

        let store = try HomeFileStore(root: home)
        let imported = try store.importItem(from: external)

        XCTAssertEqual(imported.name, "download.txt")
        XCTAssertFalse(imported.isDirectory)
        XCTAssertEqual(imported.path.displayValue, "~/download.txt")
        XCTAssertEqual(
            try String(contentsOf: store.exportURL(for: imported.path), encoding: .utf8),
            "from Files\n"
        )
        XCTAssertEqual(try store.list().map(\.name), ["download.txt"])
    }

    func testHomeFileStoreImportsDirectoriesWithoutLeavingStagingEntries() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let externalDirectory = temporaryRoot.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true)
        try Data("nested\n".utf8).write(to: externalDirectory.appendingPathComponent("note.txt"))

        let store = try HomeFileStore(root: home)
        let imported = try store.importItem(from: externalDirectory)

        XCTAssertTrue(imported.isDirectory)
        XCTAssertEqual(try store.list().map(\.name), ["bundle"])
        XCTAssertEqual(
            try String(
                contentsOf: home
                    .appendingPathComponent("bundle", isDirectory: true)
                    .appendingPathComponent("note.txt"),
                encoding: .utf8
            ),
            "nested\n"
        )
        XCTAssertThrowsError(try store.exportURL(for: imported.path)) { error in
            XCTAssertEqual(error as? HomeFileError, .directoryExportUnsupported)
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                at: home,
                includingPropertiesForKeys: nil,
                options: []
            ).map(\.lastPathComponent),
            ["bundle"]
        )
    }

    func testHomeFileStoreRejectsImportedDirectoryWithSymbolicLink() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let externalDirectory = temporaryRoot.appendingPathComponent("bundle", isDirectory: true)
        let outside = temporaryRoot.appendingPathComponent("outside.txt")
        try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true)
        try Data("outside\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: externalDirectory.appendingPathComponent("link.txt"),
            withDestinationURL: outside
        )

        let store = try HomeFileStore(root: home)

        XCTAssertThrowsError(try store.importItem(from: externalDirectory)) { error in
            XCTAssertEqual(error as? HomeFileError, .sourceContainsSymbolicLink)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("bundle").path))
    }

    func testHomeFileStoreRejectsSelectedSymbolicLink() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let external = temporaryRoot.appendingPathComponent("source.txt")
        let link = temporaryRoot.appendingPathComponent("source-link.txt")
        try Data("outside\n".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)

        let store = try HomeFileStore(root: home)

        XCTAssertThrowsError(try store.importItem(from: link)) { error in
            XCTAssertEqual(error as? HomeFileError, .sourceContainsSymbolicLink)
        }
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testHomeFileStoreRejectsSymlinkIntroducedDuringStaging() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let source = temporaryRoot.appendingPathComponent("source.txt")
        let outside = temporaryRoot.appendingPathComponent("outside.txt")
        try Data("source\n".utf8).write(to: source)
        try Data("outside\n".utf8).write(to: outside)

        let fileManager = SymlinkInjectingFileManager(target: outside)
        let store = try HomeFileStore(root: home, fileManager: fileManager)

        XCTAssertThrowsError(try store.importItem(from: source)) { error in
            XCTAssertEqual(error as? HomeFileError, .sourceContainsSymbolicLink)
        }
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testHomeFileStoreRejectsExportingSymbolicLink() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let target = home.appendingPathComponent("target.txt")
        let link = home.appendingPathComponent("link.txt")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("target\n".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let store = try HomeFileStore(root: home)

        XCTAssertThrowsError(try store.exportURL(for: try HomePath("~/link.txt"))) { error in
            XCTAssertEqual(error as? HomeFileError, .sourceContainsSymbolicLink)
        }
    }

    func testHomeFileStoreRejectsImportThatWouldOverwriteHomeData() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let external = temporaryRoot.appendingPathComponent("same.txt")
        try Data("new\n".utf8).write(to: external)

        let store = try HomeFileStore(root: home)
        _ = try store.importItem(from: external)

        XCTAssertThrowsError(try store.importItem(from: external)) { error in
            XCTAssertEqual(error as? HomeFileError, .destinationExists)
        }
        XCTAssertEqual(
            try String(contentsOf: store.exportURL(for: try HomePath("~/same.txt")), encoding: .utf8),
            "new\n"
        )
    }

    @MainActor
    func testBackgroundExecutionLeaseReleasesExpiredAndReplacedTasks() async {
        var expirationHandlers: [@Sendable () -> Void] = []
        var nextRawValue: Int = 1
        var ended: [UIBackgroundTaskIdentifier] = []
        var expirationCount = 0
        let firstExpiration = expectation(description: "first lease expired")

        let lease = BackgroundExecutionLease(
            beginTask: { handler in
                expirationHandlers.append(handler)
                defer { nextRawValue += 1 }
                return UIBackgroundTaskIdentifier(rawValue: nextRawValue)
            },
            endTask: { identifier in
                ended.append(identifier)
            }
        )

        lease.begin {
            expirationCount += 1
            firstExpiration.fulfill()
        }
        XCTAssertTrue(lease.isActive)
        expirationHandlers[0]()
        await fulfillment(of: [firstExpiration], timeout: 2)
        XCTAssertFalse(lease.isActive)
        XCTAssertEqual(expirationCount, 1)
        XCTAssertTrue(ended.isEmpty)

        lease.begin { expirationCount += 1 }
        lease.begin { expirationCount += 1 }
        XCTAssertEqual(ended.map(\.rawValue), [2])
        XCTAssertTrue(lease.isActive)

        lease.end()
        XCTAssertEqual(ended.map(\.rawValue), [2, 3])
        XCTAssertFalse(lease.isActive)
    }

    @MainActor
    func testBackgroundExecutionLeaseDeliversExpirationOnMainActor() async {
        let callback = ThreadSafeCallbackBox()
        let delivered = expectation(description: "expiration delivered")
        let lease = BackgroundExecutionLease(
            beginTask: { handler in
                callback.store(handler)
                return UIBackgroundTaskIdentifier(rawValue: 1)
            },
            endTask: { _ in }
        )

        lease.begin {
            XCTAssertTrue(Thread.isMainThread)
            delivered.fulfill()
        }

        DispatchQueue.global(qos: .userInitiated).async {
            callback.invoke()
        }

        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertFalse(lease.isActive)
    }

    func testTerminalJournalTurnsInFlightRunsIntoInterruptedOnLoad() throws {
        let journal = try TerminalJournal(root: temporaryRoot)
        let run = TerminalRun(id: RunID(), command: "sleep 30", path: "~")
        try journal.save(TerminalSnapshot(currentPath: GuestPath.home, runs: [run]))

        let recovered = try journal.load()

        XCTAssertEqual(recovered.currentPath, .home)
        XCTAssertEqual(recovered.runs.count, 1)
        XCTAssertEqual(recovered.runs[0].status, .interrupted)
    }

    func testTerminalJournalMigratesLegacyHomePathSnapshot() throws {
        let journal = try TerminalJournal(root: temporaryRoot)
        let legacy = Data(
            #"{"currentPath":{"components":["Notes"]},"runs":[]}"#.utf8
        )
        try legacy.write(to: journal.fileURL)

        let recovered = try journal.load()

        XCTAssertEqual(recovered.currentPath, try GuestPath("~/Notes"))
    }

    func testTerminalJournalRoundTripsNonHomeCurrentDirectory() throws {
        let journal = try TerminalJournal(root: temporaryRoot)
        let snapshot = TerminalSnapshot(
            currentPath: try GuestPath("/tmp/workspace"),
            runs: []
        )

        try journal.save(snapshot)

        XCTAssertEqual(try journal.load().currentPath, snapshot.currentPath)
    }

    func testTerminalRunReducerPreservesOrderedStreamsAndPartialChunks() {
        var run = TerminalRun(id: RunID(), command: "echo hi", path: "~")

        run.apply(.output(TranscriptChunk(channel: .stdout, text: "hel")))
        run.apply(.output(TranscriptChunk(channel: .stderr, text: "warning\n")))
        run.apply(.output(TranscriptChunk(channel: .stdout, text: "lo\n")))
        run.apply(.finished(0))

        XCTAssertEqual(
            run.transcript,
            [
                TranscriptChunk(channel: .stdout, text: "hel"),
                TranscriptChunk(channel: .stderr, text: "warning\n"),
                TranscriptChunk(channel: .stdout, text: "lo\n")
            ]
        )
        XCTAssertEqual(run.transcript.map(\.text).joined(), "helwarning\nlo\n")
        XCTAssertEqual(run.status, .succeeded(0))
    }

    func testTranscriptWindowKeepsTheBeginningAndEndOfLargeOutput() {
        let chunks = [
            TranscriptChunk(channel: .stdout, text: "beginning\n"),
            TranscriptChunk(channel: .stderr, text: String(repeating: "middle\n", count: 20)),
            TranscriptChunk(channel: .stdout, text: "ending\n")
        ]

        let visible = TranscriptWindow.bounded(chunks, maxCharacters: 40)
        let text = visible.map(\.text).joined()

        XCTAssertTrue(text.contains("beginning"))
        XCTAssertTrue(text.contains("output omitted"))
        XCTAssertTrue(text.contains("ending"))
        XCTAssertLessThanOrEqual(text.count, 40 + 48)
    }

    func testTerminalTranscriptRendersCommandsOutputAndStatusesForCopying() {
        var first = TerminalRun(id: RunID(), command: "printf hello", path: "~")
        first.apply(.output(TranscriptChunk(channel: .stdout, text: "hel")))
        first.apply(.output(TranscriptChunk(channel: .stdout, text: "lo")))
        first.apply(.finished(0))

        var second = TerminalRun(id: RunID(), command: "pwd", path: "~/Notes")
        second.apply(.output(TranscriptChunk(channel: .stdout, text: "~/Notes\n")))
        second.apply(.finished(2))

        XCTAssertEqual(
            TerminalTranscript.plainText(for: [first, second]),
            "~ % printf hello\nhello\nexit 0\n\n"
                + "~/Notes % pwd\n~/Notes\nexit 2"
        )
    }

    func testCommandActivityProgressUsesOnlyRealMonotonicPercentages() {
        var progress = CommandActivityProgress()

        progress.observe(output: "[download]  42.5% of 12.0MiB")
        XCTAssertEqual(progress.completedUnitCount, 425)

        progress.observe(output: "ordinary output without a percentage")
        XCTAssertEqual(progress.completedUnitCount, 425)
        let afterOutput = progress.completedUnitCount

        progress.observe(output: "[download]  10.0% of 12.0MiB")
        XCTAssertGreaterThanOrEqual(progress.completedUnitCount, afterOutput)

        progress.observe(output: "[ytmeta-progress] phase=encode percent=76.4 eta=8")
        XCTAssertEqual(progress.completedUnitCount, 764)
        XCTAssertLessThan(progress.completedUnitCount, CommandActivityProgress.totalUnitCount)

        progress.complete()
        XCTAssertEqual(progress.completedUnitCount, CommandActivityProgress.totalUnitCount)
    }

    func testCommandActivityLabelDoesNotExposeArguments() throws {
        let command = try ShellCommand("yt-dlp https://example.invalid/private-token")

        XCTAssertEqual(CommandActivityProgress.title(for: command), "Running yt-dlp")
    }

    func testToolManifestSelectsBackgroundProgressFromCatalogMetadata() throws {
        XCTAssertEqual(
            ToolManifest.baseline.progressContract(for: try ShellCommand("uvx yt-dlp URL")),
            .reportedPercentage
        )
        XCTAssertEqual(
            ToolManifest.baseline.progressContract(for: try ShellCommand("youtube-dl URL")),
            .reportedPercentage
        )
        XCTAssertEqual(
            ToolManifest.baseline.progressContract(for: try ShellCommand("sleep 30")),
            .opaque
        )
    }

    func testTerminalRunKeepsOutputAfterCancellationRequestUntilProviderConfirms() {
        var run = TerminalRun(id: RunID(), command: "long-job", path: "~")

        run.requestCancellation()
        run.apply(.output(TranscriptChunk(channel: .stdout, text: "final bytes\n")))

        XCTAssertEqual(run.status, .stopping)
        XCTAssertEqual(run.transcript.map(\.text), ["final bytes\n"])

        run.apply(.cancelled)

        XCTAssertEqual(run.status, .cancelled)
    }

    func testCancellationRequestDoesNotRewriteProviderExitStatus() {
        var run = TerminalRun(id: RunID(), command: "long-job", path: "~")

        run.requestCancellation()
        run.apply(.finished(143))

        XCTAssertEqual(run.status, .failed(143))
        XCTAssertNotEqual(run.status, .cancelled)
    }

    func testPythonPackageStoreActivatesOneCompleteGeneration() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let store = try PythonPackageStore(home: home)
        let transaction = try store.beginTransaction()
        let package = transaction.stagingURL.appendingPathComponent("example.py")
        try Data("version = '1.0'\n".utf8).write(to: package)

        try store.commit(transaction)

        XCTAssertEqual(store.activeSite?.lastPathComponent, transaction.identifier)
        XCTAssertEqual(
            try String(contentsOf: store.activeSite!.appendingPathComponent("example.py"), encoding: .utf8),
            "version = '1.0'\n"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: transaction.stagingURL.path))
    }

    func testPythonPackageStoreDiscardLeavesTheActiveGenerationUntouched() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let store = try PythonPackageStore(home: home)

        let first = try store.beginTransaction()
        try Data("old\n".utf8).write(to: first.stagingURL.appendingPathComponent("package.py"))
        try store.commit(first)

        let second = try store.beginTransaction()
        try Data("incomplete\n".utf8).write(to: second.stagingURL.appendingPathComponent("package.py"))
        store.discard(second)

        XCTAssertEqual(store.activeSite?.lastPathComponent, first.identifier)
        XCTAssertEqual(
            try String(contentsOf: store.activeSite!.appendingPathComponent("package.py"), encoding: .utf8),
            "old\n"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.stagingURL.path))
    }

    func testPythonPackageStoreRejectsATransactionOutsideItsVersionDirectory() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let store = try PythonPackageStore(home: home)
        let outside = temporaryRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let transaction = PythonPackageTransaction(
            identifier: UUID().uuidString,
            stagingURL: outside,
            targetURL: outside
        )

        XCTAssertThrowsError(try store.commit(transaction)) { error in
            XCTAssertEqual(error as? PythonPackageStoreError, .missingTransaction)
        }
    }

    func testPythonPackageStoreRejectsSymbolicLinksBeforeActivation() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let store = try PythonPackageStore(home: home)
        let transaction = try store.beginTransaction()
        let outside = temporaryRoot.appendingPathComponent("outside.py")
        try Data("outside\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: transaction.stagingURL.appendingPathComponent("link.py"),
            withDestinationURL: outside
        )

        XCTAssertThrowsError(try store.commit(transaction)) { error in
            guard case let .incompatiblePayload(reason) = error as? PythonPackageStoreError else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("symbolic link"))
        }
        XCTAssertNil(store.activeSite)
    }

    func testPythonPackageStoreRejectsExecutablePayloadSignatures() throws {
        let home = temporaryRoot.appendingPathComponent("Home", isDirectory: true)
        let store = try PythonPackageStore(home: home)
        let transaction = try store.beginTransaction()
        try Data([0x7f, 0x45, 0x4c, 0x46]).write(
            to: transaction.stagingURL.appendingPathComponent("looks-like-python.py")
        )

        XCTAssertThrowsError(try store.commit(transaction)) { error in
            guard case let .incompatiblePayload(reason) = error as? PythonPackageStoreError else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("executable payload"))
        }
        XCTAssertNil(store.activeSite)
    }

    func testToolManifestHasOneCanonicalEntryPerCommand() {
        let manifest = ToolManifest.baseline
        let names = manifest.tools.map(\.id)

        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertNotNil(manifest.tool(named: "ffmpeg"))
        XCTAssertNotNil(manifest.tool(named: "ffprobe"))
        XCTAssertNotNil(manifest.tool(named: "aria2c"))
        XCTAssertEqual(manifest.tool(named: "ffmpeg")?.kind, .alpinePackage)
        XCTAssertEqual(manifest.tool(named: "ffprobe")?.kind, .alpinePackage)
        XCTAssertEqual(manifest.tool(named: "aria2c")?.kind, .alpinePackage)
        XCTAssertEqual(manifest.tool(named: "yt-dlp")?.smokeCommand, "uvx yt-dlp --help")
    }

    func testToolActivationRetainsRollbackWithoutMutatingTheOldRelease() throws {
        let old = ToolRelease(
            toolID: "ffmpeg",
            version: "1.0.0",
            runtimeABI: "alpine-v1",
            payloadDigest: "old"
        )
        let new = ToolRelease(
            toolID: "ffmpeg",
            version: "1.1.0",
            runtimeABI: "alpine-v1",
            payloadDigest: "new"
        )

        let first = try ToolUpdateCore.activate(
            old,
            in: ToolActivationState(),
            supportedRuntimeABI: "alpine-v1"
        )
        let second = try ToolUpdateCore.activate(
            new,
            in: first,
            supportedRuntimeABI: "alpine-v1"
        )

        XCTAssertEqual(second.active["ffmpeg"]?.version, "1.1.0")
        XCTAssertEqual(second.previous["ffmpeg"]?.version, "1.0.0")

        let rolledBack = try ToolUpdateCore.rollback(
            toolID: "ffmpeg",
            in: second,
            supportedRuntimeABI: "alpine-v1"
        )
        XCTAssertEqual(rolledBack.active["ffmpeg"]?.version, "1.0.0")
        XCTAssertEqual(rolledBack.previous["ffmpeg"]?.version, "1.1.0")
    }

    func testIncompatibleToolReleaseCannotBecomeActive() throws {
        let release = ToolRelease(
            toolID: "aria2c",
            version: "1.0.0",
            runtimeABI: "alpine-v2",
            payloadDigest: "digest"
        )

        XCTAssertThrowsError(
            try ToolUpdateCore.activate(
                release,
                in: ToolActivationState(),
                supportedRuntimeABI: "alpine-v1"
            )
        ) { error in
            XCTAssertEqual(
                error as? ToolUpdateError,
                .incompatibleRuntime(expected: "alpine-v1", actual: "alpine-v2")
            )
        }
    }

    func testInstallStoreVerifiesAndAtomicallyActivatesVersionedPayloads() async throws {
        let store = try ToolInstallStore(root: temporaryRoot, supportedRuntimeABI: "alpine-v1")
        let oldPayload = try makePayload(named: "old-tool", contents: "old")
        let old = try release(toolID: "yt-dlp", version: "1.0.0", payload: oldPayload)

        try await store.stage(old, from: oldPayload)
        let beforeActivation = try await store.activeRelease(for: "yt-dlp")
        XCTAssertNil(beforeActivation)
        try await store.activate(old)

        let newPayload = try makePayload(named: "new-tool", contents: "new")
        let new = try release(toolID: "yt-dlp", version: "1.1.0", payload: newPayload)
        try await store.stage(new, from: newPayload)
        try await store.activate(new)

        let activeVersion = try await store.activeRelease(for: "yt-dlp")?.version
        XCTAssertEqual(activeVersion, "1.1.0")
        let state = try await store.state()
        XCTAssertEqual(state.previous["yt-dlp"]?.version, "1.0.0")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: temporaryRoot
                    .appendingPathComponent("yt-dlp/versions/1.0.0/old-tool")
                    .path
            )
        )

        try await store.rollback(toolID: "yt-dlp")
        let rolledBackVersion = try await store.activeRelease(for: "yt-dlp")?.version
        XCTAssertEqual(rolledBackVersion, "1.0.0")
    }

    func testPayloadDigestIncludesHiddenFiles() throws {
        let payload = try makePayload(named: "tool", contents: "payload")
        let firstDigest = try ToolPayloadDigest.of(directory: payload)

        try Data("metadata-v2".utf8).write(to: payload.appendingPathComponent(".metadata"))

        let secondDigest = try ToolPayloadDigest.of(directory: payload)
        XCTAssertNotEqual(firstDigest, secondDigest)
    }

    private func makePayload(named filename: String, contents: String) throws -> URL {
        let payload = temporaryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: payload.appendingPathComponent(filename))
        return payload
    }

    private func release(toolID: String, version: String, payload: URL) throws -> ToolRelease {
        ToolRelease(
            toolID: toolID,
            version: version,
            runtimeABI: "alpine-v1",
            payloadDigest: try ToolPayloadDigest.of(directory: payload)
        )
    }
}

private final class ThreadSafeCallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (() -> Void)?

    func store(_ callback: @escaping () -> Void) {
        lock.withLock {
            self.callback = callback
        }
    }

    func invoke() {
        let callback: (() -> Void)? = lock.withLock { self.callback }
        callback?()
    }
}

private final class SymlinkInjectingFileManager: FileManager {
    private let target: URL

    init(target: URL) {
        self.target = target
        super.init()
    }

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        try super.copyItem(at: srcURL, to: dstURL)
        guard dstURL.lastPathComponent.hasPrefix(".importing-") else { return }
        try super.removeItem(at: dstURL)
        try super.createSymbolicLink(at: dstURL, withDestinationURL: target)
    }
}
