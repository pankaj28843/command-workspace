import Foundation

/// Chooses the fastest honest provider for each command while presenting one
/// terminal contract to the store and renderer.
final class HybridTerminalRuntime: TerminalRuntime, @unchecked Sendable {
    let descriptor = RuntimeDescriptor(
        name: "ARM64 native + Alpine Linux",
        detail: "Native common commands share the Files-backed Home; shells, apk, uvx, media tools, and arbitrary Linux programs use the embedded guest.",
        runtimeABI: "ios-native+ish-alpine-3.22.5-x86-v2",
        supportsPackageManager: true,
        supportsPythonTools: true
    )

    private let embedded: EmbeddedTerminalRuntime
    private let embeddedPython: EmbeddedPythonTerminalRuntime
    private let native: NativeTerminalRuntime

    init(
        location: WorkspaceLocation,
        shell: ShellProfile = .sh,
        sessionIdentifier: String = UUID().uuidString
    ) {
        embedded = EmbeddedTerminalRuntime(location: location, shell: shell)
        embeddedPython = EmbeddedPythonTerminalRuntime(location: location)
        native = NativeTerminalRuntime(
            location: location,
            sessionIdentifier: sessionIdentifier
        )
    }

    func supportsInteractiveInput(for command: ShellCommand, at path: GuestPath) -> Bool {
        if native.canExecute(command, at: path) || embeddedPython.canExecute(command, at: path) {
            return false
        }
        return embedded.supportsInteractiveInput(for: command, at: path)
    }

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        if native.canExecute(command, at: path) {
            return try await native.execute(command, at: path)
        }
        if embeddedPython.canExecute(command, at: path) {
            return try await embeddedPython.execute(command, at: path)
        }
        return try await embedded.execute(command, at: path)
    }

    func sendInput(_ input: Data) {
        embeddedPython.sendInput(input)
        embedded.sendInput(input)
    }

    func interrupt() {
        native.interrupt()
        embeddedPython.interrupt()
        embedded.interrupt()
    }

    func shutdown() {
        native.shutdown()
        embeddedPython.shutdown()
        embedded.shutdown()
    }
}
