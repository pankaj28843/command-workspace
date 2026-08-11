import Foundation

struct EmbeddedRuntimeError: LocalizedError, Equatable {
    let operation: String
    let code: Int

    var errorDescription: String? {
        "embedded runtime \(operation) failed (errno \(code))"
    }
}

final class EmbeddedTerminalRuntime: TerminalRuntime, @unchecked Sendable {
    let descriptor = RuntimeDescriptor(
        name: "Alpine i386 guest",
        detail: "Linux compatibility lane with Alpine packages, shells, Python tools, and media utilities.",
        runtimeABI: "ish-alpine-3.22.5-x86-v2",
        supportsPackageManager: true,
        supportsPythonTools: true
    )

    private let location: WorkspaceLocation
    private let coordinator: EmbeddedRuntimeCoordinator

    init(location: WorkspaceLocation, shell: ShellProfile = .sh) {
        self.location = location
        self.coordinator = EmbeddedRuntimeCoordinator(
            rootPath: location.guestRoot.path,
            homePath: location.home.path,
            managedToolsPath: Bundle.main.url(
                forResource: "ManagedGuestTools",
                withExtension: nil
            )?.path ?? "",
            shellPath: shell.path
        )
    }

    func supportsInteractiveInput(for command: ShellCommand, at path: GuestPath) -> Bool {
        true
    }

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        _ = try GuestRootProvisioner.install(location: location)
        return try coordinator.stream(
            command: command.rawValue,
            path: path,
            environment: [
                "HOME": GuestPath.home.unixValue,
                "PWD": path.unixValue,
            ]
        )
    }

    func interrupt() {
        coordinator.interrupt()
    }

    func sendInput(_ input: Data) {
        coordinator.sendInput(input)
    }

    func shutdown() {
        coordinator.shutdown()
    }
}

private final class EmbeddedRuntimeCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var native: CommandWorkspaceNativeRuntime!
    private var prepared = false
    private var sessionStarted = false
    private var activeContinuation: AsyncStream<RuntimeEvent>.Continuation?
    private var startupParser: ShellStartupParser?
    private var pendingSessionSetupInput: Data?
    private var pendingSessionCommandInput: Data?
    private var pendingTerminalInput = Data()
    private var outputParser: ShellOutputParser?
    private var interruptRequested = false
    private var interruptEscalationTask: Task<Void, Never>?

    private let shellPath: String
    private let completionToken = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    init(
        rootPath: String,
        homePath: String,
        managedToolsPath: String,
        shellPath: String
    ) {
        self.shellPath = shellPath
        native = CommandWorkspaceNativeRuntime(
            rootPath: rootPath,
            homePath: homePath,
            managedToolsPath: managedToolsPath,
            output: { [weak self] data in
                self?.receiveOutput(data)
            },
            exit: { [weak self] status in
                self?.receiveExit(status)
            }
        )
    }

    func stream(
        command: String,
        path: GuestPath,
        environment: [String: String]
    ) throws -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            continuation.onTermination = { @Sendable [weak self] _ in
                self?.cancel()
            }

            do {
                try start(
                    command: command,
                    path: path,
                    environment: environment,
                    continuation: continuation
                )
            } catch let error as EmbeddedRuntimeError {
                continuation.yield(.output(TranscriptChunk(
                    channel: .stderr,
                    text: "\(error.localizedDescription)\n"
                )))
                continuation.yield(.finished(Int32(error.code)))
                continuation.finish()
            } catch {
                continuation.yield(.output(TranscriptChunk(
                    channel: .stderr,
                    text: "embedded runtime failed: \(error.localizedDescription)\n"
                )))
                continuation.yield(.finished(70))
                continuation.finish()
            }
        }
    }

    func interrupt() {
        lock.lock()
        let hasActiveCommand = activeContinuation != nil
        guard hasActiveCommand else {
            lock.unlock()
            return
        }
        let commandWasDispatched = hasActiveCommand
            && startupParser == nil
            && pendingSessionCommandInput == nil
        interruptRequested = true
        lock.unlock()

        if commandWasDispatched {
            native.sendInput(ShellInput.interrupt)
            scheduleInterruptEscalation()
        }
    }

    func sendInput(_ input: Data) {
        guard !input.isEmpty else { return }

        lock.lock()
        let hasActiveCommand = activeContinuation != nil
        if hasActiveCommand,
           startupParser != nil || pendingSessionCommandInput != nil {
            pendingTerminalInput.append(input)
            lock.unlock()
            return
        }
        lock.unlock()

        guard hasActiveCommand else { return }
        native.sendInput(input)
    }

    func shutdown() {
        lock.lock()
        let hasSession = sessionStarted
        lock.unlock()
        if hasSession {
            native.stop()
        }
    }

    private func start(
        command: String,
        path: GuestPath,
        environment: [String: String],
        continuation: AsyncStream<RuntimeEvent>.Continuation
    ) throws {
        lock.lock()
        guard activeContinuation == nil else {
            lock.unlock()
            throw EmbeddedRuntimeError(operation: "start", code: 16)
        }

        interruptEscalationTask?.cancel()
        interruptEscalationTask = nil

        let envelope = ShellCommandEnvelope(
            command: command,
            token: completionToken
        )
        activeContinuation = continuation
        outputParser = ShellOutputParser(marker: envelope.marker)

        if !prepared {
            let preparationCode = native.prepare()
            guard preparationCode == 0 else {
                activeContinuation = nil
                outputParser = nil
                interruptRequested = false
                pendingTerminalInput.removeAll(keepingCapacity: true)
                lock.unlock()
                throw EmbeddedRuntimeError(operation: "prepare", code: abs(Int(preparationCode)))
            }
            prepared = true
        }

        if !sessionStarted {
            var shellEnvironment = environment
            shellEnvironment["PS1"] = ""
            shellEnvironment["TERM"] = "xterm-256color"
            startupParser = ShellStartupParser(marker: ShellStartupHandshake.marker)
            pendingSessionSetupInput = ShellInput.changeDirectory(to: path)
            pendingSessionCommandInput = Data(envelope.input.utf8)
            let startCode = native.startShell(atPath: shellPath, withEnvironment: shellEnvironment)
            guard startCode == 0 else {
                activeContinuation = nil
                startupParser = nil
                pendingSessionSetupInput = nil
                pendingSessionCommandInput = nil
                pendingTerminalInput.removeAll(keepingCapacity: true)
                outputParser = nil
                interruptRequested = false
                lock.unlock()
                throw EmbeddedRuntimeError(operation: "start", code: abs(Int(startCode)))
            }
            sessionStarted = true
        } else {
            native.sendInput(Data(envelope.input.utf8))
        }
        lock.unlock()
    }

    private func scheduleInterruptEscalation() {
        interruptEscalationTask?.cancel()
        interruptEscalationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.escalateInterruptIfNeeded()
        }
    }

    private func receiveOutput(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        lock.lock()
        if var parser = startupParser {
            let remainder = parser.consume(text)
            startupParser = parser
            guard let remainder else {
                lock.unlock()
                return
            }

            startupParser = nil
            let setupInput = pendingSessionSetupInput
            let commandInput = pendingSessionCommandInput
            let terminalInput = pendingTerminalInput
            pendingSessionSetupInput = nil
            pendingSessionCommandInput = nil
            pendingTerminalInput.removeAll(keepingCapacity: true)
            let continuation = activeContinuation
            let wasInterrupted = interruptRequested && continuation != nil
            if wasInterrupted {
                activeContinuation = nil
                outputParser = nil
                interruptRequested = false
                interruptEscalationTask?.cancel()
                interruptEscalationTask = nil
            }

            // Queue setup and command input while holding the state lock. An
            // interrupt that arrives after this point is therefore ordered
            // behind the command on the guest PTY.
            if let setupInput {
                native.sendInput(setupInput)
            }
            if !wasInterrupted, let commandInput {
                native.sendInput(commandInput)
            }
            if !wasInterrupted, !terminalInput.isEmpty {
                native.sendInput(terminalInput)
            }
            lock.unlock()

            if !remainder.isEmpty {
                receiveOutput(Data(remainder.utf8))
            }
            if wasInterrupted {
                continuation?.yield(.interrupted)
                continuation?.finish()
            }
            return
        }

        guard var parser = outputParser, let continuation = activeContinuation else {
            lock.unlock()
            return
        }
        let events = parser.consume(text)
        outputParser = parser
        lock.unlock()

        for event in events {
            switch event {
            case .output(let text):
                continuation.yield(.output(TranscriptChunk(channel: .stdout, text: text)))
            case .finished(let code, let workingDirectory):
                if let path = try? GuestPath(workingDirectory) {
                    continuation.yield(.workingDirectory(path.unixValue))
                } else {
                    continuation.yield(.workingDirectory(workingDirectory))
                }
                completeCommand(with: continuation, status: code)
            }
        }
    }

    private func completeCommand(
        with continuation: AsyncStream<RuntimeEvent>.Continuation,
        status: Int32
    ) {
        lock.lock()
        guard activeContinuation != nil else {
            lock.unlock()
            return
        }
        let wasInterrupted = interruptRequested
        activeContinuation = nil
        startupParser = nil
        pendingSessionSetupInput = nil
        pendingSessionCommandInput = nil
        pendingTerminalInput.removeAll(keepingCapacity: true)
        outputParser = nil
        interruptRequested = false
        interruptEscalationTask?.cancel()
        interruptEscalationTask = nil
        lock.unlock()

        continuation.yield(wasInterrupted ? .interrupted : .finished(status))
        continuation.finish()
    }

    private func receiveExit(_ status: Int) {
        lock.lock()
        let continuation = activeContinuation
        let wasInterrupted = interruptRequested
        activeContinuation = nil
        startupParser = nil
        pendingSessionSetupInput = nil
        pendingSessionCommandInput = nil
        pendingTerminalInput.removeAll(keepingCapacity: true)
        outputParser = nil
        interruptRequested = false
        interruptEscalationTask?.cancel()
        interruptEscalationTask = nil
        sessionStarted = false
        lock.unlock()

        if wasInterrupted {
            continuation?.yield(.interrupted)
        } else {
            continuation?.yield(.finished(Int32(status)))
        }
        continuation?.finish()
    }

    private func escalateInterruptIfNeeded() {
        lock.lock()
        let shouldStop = activeContinuation != nil && interruptRequested
        lock.unlock()

        if shouldStop {
            native.stop()
        }
    }

    private func cancel() {
        lock.lock()
        let hasActiveCommand = activeContinuation != nil
        lock.unlock()
        if hasActiveCommand {
            interrupt()
        }
    }
}
