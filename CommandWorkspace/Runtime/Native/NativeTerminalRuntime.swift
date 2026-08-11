import Foundation

struct NativeRuntimeError: LocalizedError, Equatable {
    let operation: String
    let code: Int

    var errorDescription: String? {
        "native runtime (operation) failed (errno \(code))"
    }
}

/// The ARM64-native command lane. It intentionally handles one command at a
/// time and shares the host's Home URL; the Linux guest remains the fallback
/// for shell state, package managers, and arbitrary Linux executables.
final class NativeTerminalRuntime: TerminalRuntime, @unchecked Sendable {
    let descriptor = RuntimeDescriptor(
        name: "iOS native command lane",
        detail: "ARM64-native filesystem commands with the Alpine Linux compatibility lane behind one session contract.",
        runtimeABI: "ios-native-command-v1",
        supportsPackageManager: false,
        supportsPythonTools: false
    )

    private let coordinator: NativeTerminalRuntimeCoordinator

    init(location: WorkspaceLocation, sessionIdentifier: String = UUID().uuidString) {
        coordinator = NativeTerminalRuntimeCoordinator(
            location: location,
            sessionIdentifier: sessionIdentifier
        )
    }

    func canExecute(_ command: ShellCommand, at path: GuestPath) -> Bool {
        coordinator.canExecute(command, at: path)
    }

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        try coordinator.stream(command: command, at: path)
    }

    func sendInput(_ input: Data) {
        // Native commands are deliberately one-shot. Interactive input stays
        // on the embedded PTY lane until a native full-screen provider exists.
        _ = input
    }

    func interrupt() {
        coordinator.interrupt()
    }
}

private final class NativeTerminalRuntimeCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let location: WorkspaceLocation
    private let sessionIdentifier: String
    private lazy var native: CommandWorkspaceNativeIOSRuntime = {
        CommandWorkspaceNativeIOSRuntime(
            homePath: location.home.path,
            sessionIdentifier: sessionIdentifier,
            output: { [weak self] data, isError in
                self?.receiveOutput(data, isError: isError)
            },
            exit: { [weak self] status, workingDirectory in
                self?.receiveExit(status, workingDirectory: workingDirectory)
            }
        )
    }()
    private var activeContinuation: AsyncStream<RuntimeEvent>.Continuation?

    init(location: WorkspaceLocation, sessionIdentifier: String) {
        self.location = location
        self.sessionIdentifier = sessionIdentifier
    }

    func canExecute(_ command: ShellCommand, at path: GuestPath) -> Bool {
        guard path.homePath != nil,
              isSimpleCommand(command),
              representedCommand(command, location: location) != nil else {
            return false
        }
        return native.canExecute(command.executable)
    }

    func stream(command: ShellCommand, at path: GuestPath) throws -> AsyncStream<RuntimeEvent> {
        guard let nativeDirectory = nativeDirectory(for: path),
              let represented = representedCommand(command, location: location) else {
            throw NativeRuntimeError(operation: "plan", code: 13)
        }

        return AsyncStream { continuation in
            continuation.onTermination = { @Sendable [weak self] _ in
                self?.cancel()
            }

            self.lock.lock()
            guard self.activeContinuation == nil else {
                self.lock.unlock()
                continuation.yield(.output(TranscriptChunk(
                    channel: .stderr,
                    text: "native runtime is already running a command\n"
                )))
                continuation.yield(.finished(16))
                continuation.finish()
                return
            }
            self.activeContinuation = continuation
            self.lock.unlock()

            let result = self.native.startCommand(represented, atDirectory: nativeDirectory)
            guard result == 0 else {
                self.lock.lock()
                self.activeContinuation = nil
                self.lock.unlock()
                continuation.yield(.output(TranscriptChunk(
                    channel: .stderr,
                    text: "native runtime start failed (errno \(abs(Int(result))))\n"
                )))
                continuation.yield(.finished(Int32(abs(result))))
                continuation.finish()
                return
            }
        }
    }

    func interrupt() {
        native.interrupt()
    }

    private func receiveOutput(_ data: Data, isError: Bool) {
        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else { return }

        lock.lock()
        let continuation = activeContinuation
        lock.unlock()

        continuation?.yield(.output(TranscriptChunk(
            channel: isError ? .stderr : .stdout,
            text: text
        )))
    }

    private func receiveExit(_ status: Int, workingDirectory: String) {
        lock.lock()
        let continuation = activeContinuation
        activeContinuation = nil
        lock.unlock()

        guard let continuation else { return }
        continuation.yield(.workingDirectory(guestPath(for: workingDirectory)))
        continuation.yield(.finished(Int32(status)))
        continuation.finish()
    }

    private func cancel() {
        lock.lock()
        let hasActiveCommand = activeContinuation != nil
        lock.unlock()
        if hasActiveCommand {
            native.interrupt()
        }
    }

    private func nativeDirectory(for path: GuestPath) -> String? {
        guard let homePath = path.homePath else { return nil }
        var directory = location.home
        for component in homePath.components {
            directory.appendPathComponent(component, isDirectory: true)
        }
        return directory.path
    }

    private func guestPath(for nativePath: String) -> String {
        let nativeHome = location.home.standardizedFileURL.path
        let standardized = URL(fileURLWithPath: nativePath).standardizedFileURL.path
        if standardized == nativeHome { return "/home/workspace" }
        let prefix = nativeHome + "/"
        if standardized.hasPrefix(prefix) {
            return "/home/workspace/" + String(standardized.dropFirst(prefix.count))
        }
        return standardized
    }
}

private func isSimpleCommand(_ command: ShellCommand) -> Bool {
    guard !command.rawValue.isEmpty else { return false }
    let forbidden = CharacterSet(charactersIn: "\n\r|;&><`()")
    return command.rawValue.rangeOfCharacter(from: forbidden) == nil
}

private func representedCommand(_ command: ShellCommand, location: WorkspaceLocation) -> String? {
    guard isSimpleCommand(command) else { return nil }
    var arguments: [String] = []
    for (index, argument) in command.arguments.enumerated() {
        if index == 0 {
            arguments.append(argument)
        } else if let translated = nativeArgument(argument, location: location) {
            arguments.append(translated)
        } else {
            return nil
        }
    }
    return arguments
        .map(shellQuote)
        .joined(separator: " ")
}

private func nativeArgument(_ argument: String, location: WorkspaceLocation) -> String? {
    guard argument.hasPrefix("/") || argument == "~" || argument.hasPrefix("~/") else {
        return argument
    }

    // Keep ordinary Home paths logical when passing them to ios_system. Its
    // mini-root expands an unquoted `~` to the physical Home. Quoted arguments
    // deliberately skip that expansion, so paths containing shell-sensitive
    // characters use the equivalent physical path below.
    if let homePath = try? HomePath(argument) {
        let logical = homePath.displayValue
        if isSafeLogicalHomeArgument(logical) {
            return logical
        }

        var physical = location.home
        for component in homePath.components {
            physical.appendPathComponent(component, isDirectory: false)
        }
        return physical.standardizedFileURL.path
    }
    return nil
}

private func isSafeLogicalHomeArgument(_ value: String) -> Bool {
    guard value == "~" || value.hasPrefix("~/") else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/~")
    return value.unicodeScalars.allSatisfy { allowed.contains($0) }
}

private func shellQuote(_ value: String) -> String {
    if isSafeLogicalHomeArgument(value) {
        return value
    }
    return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
