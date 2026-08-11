import Foundation

struct EmbeddedPythonRuntimeError: LocalizedError, Equatable {
    let operation: String
    let code: Int

    var errorDescription: String? {
        "embedded Python \(operation) failed (errno \(code))"
    }
}

final class EmbeddedPythonTerminalRuntime: TerminalRuntime, @unchecked Sendable {
    let descriptor = RuntimeDescriptor(
        name: "ARM64 embedded Python",
        detail: "Persistent pure-Python packages run in an in-process ARM64 CPython; native-extension and Linux tool work stays in Alpine.",
        runtimeABI: "ios-python-3.14-arm64-v1",
        supportsPackageManager: false,
        supportsPythonTools: true
    )

    private let coordinator: EmbeddedPythonRuntimeCoordinator

    init(location: WorkspaceLocation) {
        coordinator = EmbeddedPythonRuntimeCoordinator(location: location)
    }

    func canExecute(_ command: ShellCommand, at path: GuestPath) -> Bool {
        coordinator.canExecute(command, at: path)
    }

    func execute(_ command: ShellCommand, at path: GuestPath) async throws -> AsyncStream<RuntimeEvent> {
        try coordinator.stream(command: command, at: path)
    }

    func sendInput(_ input: Data) {
        _ = input
    }

    func interrupt() {
        coordinator.interrupt()
    }
}

private final class EmbeddedPythonRuntimeCoordinator: @unchecked Sendable {
    private enum InvocationKind: Equatable {
        case pip(arguments: [String])
        case python(arguments: [String])
    }

    private struct InvocationPlan: Equatable {
        let providerArguments: [String]
        let kind: InvocationKind
        let installToPackageStore: Bool
    }

    private let lock = NSLock()
    private let location: WorkspaceLocation
    private let packageStore: PythonPackageStore
    private lazy var native: CommandWorkspaceEmbeddedPythonRuntime = {
        CommandWorkspaceEmbeddedPythonRuntime(
            homePath: location.home.path,
            packageRoot: packageStore.root.path,
            output: { [weak self] data, isError in
                self?.receiveOutput(data, isError: isError)
            },
            exit: { [weak self] status in
                self?.receiveExit(status)
            }
        )
    }()
    private var activeContinuation: AsyncStream<RuntimeEvent>.Continuation?
    private var activeTransaction: PythonPackageTransaction?
    private var activePath: GuestPath = .home

    init(location: WorkspaceLocation) {
        self.location = location
        packageStore = (try? PythonPackageStore(home: location.home)) ??
            PythonPackageStore.unchecked(home: location.home)
    }

    func canExecute(_ command: ShellCommand, at path: GuestPath) -> Bool {
        guard path.homePath != nil,
              let plan = plan(for: command),
              !plan.providerArguments.isEmpty else {
            return false
        }
        return native.canExecute(plan.providerArguments)
    }

    func stream(command: ShellCommand, at path: GuestPath) throws -> AsyncStream<RuntimeEvent> {
        guard let homePath = path.homePath,
              let plan = plan(for: command) else {
            throw EmbeddedPythonRuntimeError(operation: "plan", code: 13)
        }

        var transaction: PythonPackageTransaction?
        if plan.installToPackageStore {
            transaction = try packageStore.beginTransaction()
        }

        var directory = location.home
        for component in homePath.components {
            directory.appendPathComponent(component, isDirectory: true)
        }

        let activeSite = packageStore.activeSite?.path
        let installTarget = transaction?.targetURL.path
        return AsyncStream { continuation in
            continuation.onTermination = { @Sendable [weak self] _ in
                self?.cancel()
            }

            self.lock.lock()
            guard self.activeContinuation == nil else {
                self.lock.unlock()
                transaction.map(self.packageStore.discard)
                continuation.yield(.output(TranscriptChunk(
                    channel: .stderr,
                    text: "embedded Python is already running a command\n"
                )))
                continuation.yield(.finished(16))
                continuation.finish()
                return
            }
            self.activeContinuation = continuation
            self.activeTransaction = transaction
            self.activePath = path
            self.lock.unlock()

            let result = self.native.startArguments(
                plan.providerArguments.map(self.nativeArgument),
                atDirectory: directory.path,
                activeSite: activeSite,
                installTarget: installTarget
            )
            guard result == 0 else {
                self.lock.lock()
                self.activeContinuation = nil
                self.activeTransaction = nil
                self.lock.unlock()
                transaction.map(self.packageStore.discard)
                let message = result == -16
                    ? "embedded Python is busy in another session; retry when it finishes\n"
                    : "embedded Python start failed (errno \(abs(Int(result))))\n"
                continuation.yield(.output(TranscriptChunk(channel: .stderr, text: message)))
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

    private func receiveExit(_ status: Int) {
        lock.lock()
        let continuation = activeContinuation
        let transaction = activeTransaction
        activeContinuation = nil
        activeTransaction = nil
        let path = activePath
        lock.unlock()

        if let transaction {
            if status == 0 {
                do {
                    try packageStore.commit(transaction)
                } catch {
                    packageStore.discard(transaction)
                    continuation?.yield(.output(TranscriptChunk(
                        channel: .stderr,
                        text: "embedded Python package activation failed: \(error.localizedDescription)\n"
                    )))
                    continuation?.yield(.finished(70))
                    continuation?.finish()
                    return
                }
            } else {
                packageStore.discard(transaction)
            }
        }

        guard let continuation else { return }
        continuation.yield(.workingDirectory(path.unixValue))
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

    private func nativeArgument(_ argument: String) -> String {
        let isExplicitHomePath = argument == "~" || argument.hasPrefix("~/") ||
            argument == "/home/workspace" || argument.hasPrefix("/home/workspace/")
        if isExplicitHomePath, let homePath = try? HomePath(argument) {
            var physical = location.home
            for component in homePath.components {
                physical.appendPathComponent(component, isDirectory: false)
            }
            return physical.path
        }

        return argument
            .replacingOccurrences(of: "/home/workspace", with: location.home.path)
            .replacingOccurrences(of: "~/", with: location.home.path + "/")
    }

    private func plan(for command: ShellCommand) -> InvocationPlan? {
        guard !command.rawValue.isEmpty else {
            return nil
        }

        let arguments = command.arguments
        guard let executable = arguments.first else { return nil }
        if executable == "pip" || executable == "pip3" || executable == "pip3.14" {
            guard !command.rawValue.contains(where: { "\n\r|;&><`".contains($0) }) else {
                return nil
            }
            let pipArguments = Array(arguments.dropFirst())
            guard supportsNativePip(pipArguments) else { return nil }
            return InvocationPlan(
                providerArguments: arguments,
                kind: .pip(arguments: pipArguments),
                installToPackageStore: shouldStagePipInstall(pipArguments)
            )
        }

        guard executable == "python" || executable == "python3" || executable == "python3.14" else {
            return nil
        }
        guard arguments.count > 1 else { return nil }
        if arguments[1] == "-m", arguments.count > 2, arguments[2] == "pip" {
            guard !command.rawValue.contains(where: { "\n\r|;&><`".contains($0) }) else {
                return nil
            }
            let pipArguments = Array(arguments.dropFirst(3))
            guard supportsNativePip(pipArguments) else { return nil }
            return InvocationPlan(
                providerArguments: arguments,
                kind: .pip(arguments: pipArguments),
                installToPackageStore: shouldStagePipInstall(pipArguments)
            )
        }
        if arguments[1] == "--version" || arguments[1] == "-V" {
            guard !command.rawValue.contains(where: { "\n\r|;&><`".contains($0) }) else {
                return nil
            }
            return InvocationPlan(providerArguments: arguments, kind: .python(arguments: arguments), installToPackageStore: false)
        }
        if arguments[1] == "-c", arguments.count > 2 {
            return InvocationPlan(providerArguments: arguments, kind: .python(arguments: arguments), installToPackageStore: false)
        }
        if arguments[1] == "-m", arguments.count > 2 {
            guard !command.rawValue.contains(where: { "\n\r|;&><`".contains($0) }) else {
                return nil
            }
            return InvocationPlan(providerArguments: arguments, kind: .python(arguments: arguments), installToPackageStore: false)
        }
        return nil
    }

    private func shouldStagePipInstall(_ arguments: [String]) -> Bool {
        guard let installIndex = arguments.firstIndex(where: { $0 == "install" }) else {
            return false
        }
        let beforeInstall = arguments[..<installIndex]
        let reservedOptions = [
            "--target", "-t", "--root", "--prefix", "--user",
            "-e", "--editable", "--no-binary", "--only-binary"
        ]
        return !beforeInstall.contains(where: { argument in
            reservedOptions.contains(argument) || reservedOptions.contains(where: { argument.hasPrefix($0 + "=") })
        }) && !arguments.contains(where: { argument in
            reservedOptions.contains(argument) || reservedOptions.contains(where: { argument.hasPrefix($0 + "=") })
        })
    }

    private func supportsNativePip(_ arguments: [String]) -> Bool {
        guard let subcommand = arguments.first(where: { !$0.hasPrefix("-") }) else {
            return arguments.contains("--version") || arguments.contains("-V")
        }

        if subcommand == "install" {
            guard shouldStagePipInstall(arguments),
                  let installIndex = arguments.firstIndex(of: subcommand) else {
                return false
            }

            let requested = arguments[(installIndex + 1)...]
            return !requested.contains(where: { argument in
                argument == "pip" || argument.hasPrefix("pip==") || argument.hasPrefix("pip>=") ||
                    argument.hasPrefix("pip<=") || argument.hasPrefix("pip!=")
            })
        }

        return ["list", "show", "check", "freeze", "debug"].contains(subcommand)
    }
}

private extension PythonPackageStore {
    static func unchecked(home: URL) -> PythonPackageStore {
        // WorkspaceLocation creates Home before runtimes are initialized. This
        // fallback only keeps construction non-throwing if that invariant is
        // violated; the first transaction will surface the real filesystem
        // error through the runtime stream.
        try! PythonPackageStore(home: home)
    }
}
