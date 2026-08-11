import Foundation

struct RuntimeDescriptor: Equatable, Sendable {
    let name: String
    let detail: String
    let runtimeABI: String
    let supportsPackageManager: Bool
    let supportsPythonTools: Bool
}

protocol TerminalRuntime: Sendable {
    var descriptor: RuntimeDescriptor { get }
    func supportsInteractiveInput(for command: ShellCommand, at path: GuestPath) -> Bool
    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent>
    func sendInput(_ input: Data)
    func interrupt()
    func shutdown()
}

extension TerminalRuntime {
    func supportsInteractiveInput(for command: ShellCommand, at path: GuestPath) -> Bool {
        false
    }

    func shutdown() {
        interrupt()
    }
}

struct PreviewRuntime: TerminalRuntime {
    let descriptor = RuntimeDescriptor(
        name: "Embedded runtime",
        detail: "Self-contained command harness; native and script lanes are next.",
        runtimeABI: "preview-v1",
        supportsPackageManager: false,
        supportsPythonTools: false
    )

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        AsyncStream { continuation in
            Task {
                let args = command.arguments
                switch command.executable {
                case "echo":
                    continuation.yield(.output(TranscriptChunk(
                        channel: .stdout,
                        text: args.dropFirst().joined(separator: " ") + "\n"
                    )))
                    continuation.yield(.finished(0))
                case "pwd":
                    continuation.yield(.workingDirectory(path.unixValue))
                    continuation.yield(.output(TranscriptChunk(channel: .stdout, text: path.unixValue + "\n")))
                    continuation.yield(.finished(0))
                case "ls":
                    continuation.yield(.output(TranscriptChunk(
                        channel: .stdout,
                        text: "Documents\nLibrary\nTmp\n"
                    )))
                    continuation.yield(.finished(0))
                case "help":
                    continuation.yield(.output(TranscriptChunk(
                        channel: .stdout,
                        text: "preview commands: echo, pwd, ls, help\n"
                    )))
                    continuation.yield(.output(TranscriptChunk(
                        channel: .stdout,
                        text: "next runtime: embedded POSIX shell + package catalog\n"
                    )))
                    continuation.yield(.finished(0))
                case "apk", "pip", "uvx", "python", "python3":
                    continuation.yield(.output(TranscriptChunk(
                        channel: .stderr,
                        text: "\(command.executable): unavailable in the embedded runtime milestone\n"
                    )))
                    continuation.yield(.finished(127))
                default:
                    continuation.yield(.output(TranscriptChunk(
                        channel: .stderr,
                        text: "\(command.executable): command not found in the embedded runtime\n"
                    )))
                    continuation.yield(.finished(127))
                }
                continuation.finish()
            }
        }
    }

    func sendInput(_ input: Data) {}

    func interrupt() {}

    func shutdown() {}
}
