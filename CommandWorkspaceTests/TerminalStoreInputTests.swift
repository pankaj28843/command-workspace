import Foundation
import XCTest
@testable import CommandWorkspace

@MainActor
final class TerminalStoreInputTests: XCTestCase {
    func testBuffersGuestInputUntilTheRuntimeStreamExists() async throws {
        let runtime = DelayedInputRuntime(acceptsInput: true)
        let store = TerminalStore(runtime: runtime)
        store.setCommandText("read -r value")

        store.submit()
        XCTAssertTrue(store.canSendTerminalInput)
        store.sendTerminalInput(Data("typed-before-start\r".utf8))

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(runtime.receivedInput, [Data("typed-before-start\r".utf8)])
        runtime.finish()
    }

    func testDoesNotAdvertiseInputForOneShotProviders() {
        let runtime = DelayedInputRuntime(acceptsInput: false)
        let store = TerminalStore(runtime: runtime)
        store.setCommandText("python -c 'print(1)'")

        store.submit()

        XCTAssertFalse(store.canSendTerminalInput)
        store.sendTerminalInput(Data("discard-me".utf8))
        XCTAssertTrue(runtime.receivedInput.isEmpty)
        runtime.finish()
    }

    func testBuffersSubmittedLineUntilTheRuntimeStreamExists() async throws {
        let runtime = DelayedInputRuntime(acceptsInput: true)
        let store = TerminalStore(runtime: runtime)
        store.setCommandText("read -r value")

        store.submit()
        store.setCommandText("typed-before-start")
        store.submitTerminalInput()

        XCTAssertEqual(store.commandText, "")
        XCTAssertTrue(runtime.receivedInput.isEmpty)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(runtime.receivedInput, [Data("typed-before-start\r".utf8)])
        runtime.finish()
    }

    func testCancellationWaitsForTheProviderTerminalEvent() async throws {
        let runtime = DelayedInputRuntime(acceptsInput: true, finishesOnInterrupt: false)
        let store = TerminalStore(runtime: runtime)
        store.setCommandText("long-running-command")
        store.submit()
        try await Task.sleep(for: .milliseconds(300))

        store.cancel()

        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(store.latestRun?.status, .stopping)
        runtime.finish(with: .cancelled)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(store.isRunning)
        XCTAssertEqual(store.latestRun?.status, .cancelled)
    }

    func testClearHistoryPreservesTheComposerAndSessionAvailability() async throws {
        let runtime = DelayedInputRuntime(acceptsInput: false)
        let store = TerminalStore(runtime: runtime)
        store.setCommandText("printf proof")
        store.submit()
        try await Task.sleep(for: .milliseconds(300))
        runtime.finish()
        try await Task.sleep(for: .milliseconds(50))
        store.setCommandText("next command")

        store.clearHistory()

        XCTAssertTrue(store.runs.isEmpty)
        XCTAssertEqual(store.commandText, "next command")
        XCTAssertTrue(store.canManageSession)
    }

    func testDeferredContinuationStartsTheRuntimeExactlyOnce() async throws {
        let runtime = DelayedInputRuntime(acceptsInput: false)
        let continuation = DeferredCommandContinuation()
        let store = TerminalStore(runtime: runtime, commandContinuation: continuation)
        store.setCommandText("yt-dlp https://example.invalid/video")

        store.submit()

        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(runtime.executionCount, 0)
        continuation.launch()
        continuation.launch()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(runtime.executionCount, 1)

        runtime.finish()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(continuation.finishedStatuses, [.succeeded(0)])
    }

    func testCancellationBeforeContinuationLaunchNeverStartsTheRuntime() {
        let runtime = DelayedInputRuntime(acceptsInput: false)
        let continuation = DeferredCommandContinuation()
        let store = TerminalStore(runtime: runtime, commandContinuation: continuation)
        store.setCommandText("yt-dlp https://example.invalid/video")
        store.submit()

        store.cancel()
        continuation.launch()

        XCTAssertFalse(store.isRunning)
        XCTAssertEqual(store.latestRun?.status, .interrupted)
        XCTAssertEqual(runtime.executionCount, 0)
        XCTAssertEqual(continuation.cancellationCount, 1)
        XCTAssertEqual(continuation.finishedStatuses, [.interrupted])
    }
}

private final class DelayedInputRuntime: TerminalRuntime, @unchecked Sendable {
    let descriptor = RuntimeDescriptor(
        name: "test",
        detail: "test",
        runtimeABI: "test-v1",
        supportsPackageManager: false,
        supportsPythonTools: false
    )

    private let lock = NSLock()
    private let acceptsInput: Bool
    private let finishesOnInterrupt: Bool
    private var continuation: AsyncStream<RuntimeEvent>.Continuation?
    private var input: [Data] = []
    private var executions = 0

    init(acceptsInput: Bool, finishesOnInterrupt: Bool = true) {
        self.acceptsInput = acceptsInput
        self.finishesOnInterrupt = finishesOnInterrupt
    }

    var receivedInput: [Data] {
        lock.withLock { input }
    }

    var executionCount: Int {
        lock.withLock { executions }
    }

    func supportsInteractiveInput(for command: ShellCommand, at path: GuestPath) -> Bool {
        acceptsInput
    }

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        lock.withLock { executions += 1 }
        try await Task.sleep(for: .milliseconds(150))
        return AsyncStream { continuation in
            lock.withLock { self.continuation = continuation }
        }
    }

    func sendInput(_ input: Data) {
        lock.withLock { self.input.append(input) }
    }

    func interrupt() {
        if finishesOnInterrupt {
            finish()
        }
    }

    func finish(with event: RuntimeEvent = .finished(0)) {
        let current = lock.withLock { () -> AsyncStream<RuntimeEvent>.Continuation? in
            defer { continuation = nil }
            return continuation
        }
        current?.yield(event)
        current?.finish()
    }
}

@MainActor
private final class DeferredCommandContinuation: CommandContinuationManaging {
    private var startHandler: (@MainActor () -> Void)?
    private(set) var cancellationCount = 0
    private(set) var finishedStatuses: [RunStatus] = []

    func begin(
        command: ShellCommand,
        progressContract: CommandProgressContract,
        start: @escaping @MainActor () -> Void,
        expiration: @escaping @MainActor () -> Void
    ) {
        startHandler = start
    }

    func launch() {
        let start = startHandler
        startHandler = nil
        start?()
    }

    func observe(_ event: RuntimeEvent) {}

    func cancel() {
        cancellationCount += 1
        startHandler = nil
    }

    func finish(status: RunStatus) {
        startHandler = nil
        finishedStatuses.append(status)
    }

    func applicationDidEnterBackground() {}
    func applicationDidBecomeActive() {}
}
