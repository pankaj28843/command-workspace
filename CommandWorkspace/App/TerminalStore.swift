import Foundation
import Observation

@MainActor
@Observable
final class TerminalStore {
    let sessionID: TerminalSessionID
    private(set) var runs: [TerminalRun] = []
    private(set) var isRunning = false
    var commandText = ""
    private(set) var currentPath = GuestPath.home
    private(set) var homeEntries: [HomeFileEntry] = []
    private(set) var homeError: String?
    private(set) var persistenceError: String?

    private(set) var runtime: any TerminalRuntime
    private(set) var selectedShell: ShellProfile
    let manifest = ToolManifest.baseline
    let location: WorkspaceLocation?
    let toolStore: ToolInstallStore?
    let homeStore: HomeFileStore?
    let journal: TerminalJournal?
    private(set) var updateState = ToolActivationState()
    private var activeTask: Task<Void, Never>?
    private var runtimeInputReady = false
    private var activeCommandAcceptsInput = false
    private var pendingTerminalInput = Data()
    private let commandContinuation: any CommandContinuationManaging
    private var commandHistory = CommandHistory()
    private var hasStartedShellSession = false

    var canSelectShell: Bool {
        !isRunning && !hasStartedShellSession && location != nil
    }

    var canSendTerminalInput: Bool {
        isRunning && activeCommandAcceptsInput && latestRun?.status == .running
    }

    var canManageSession: Bool { !isRunning }

    convenience init(
        runtime: (any TerminalRuntime)? = nil,
        commandContinuation: (any CommandContinuationManaging)? = nil
    ) {
        let location = try? WorkspaceLocation.current()
        let journal = location.flatMap {
            try? TerminalJournal(
                root: TerminalJournalLocation.resolve(workspaceRoot: $0.root)
            )
        }
        self.init(
            sessionID: TerminalSessionID(),
            location: location,
            journal: journal,
            runtime: runtime,
            commandContinuation: commandContinuation
        )
    }

    init(
        sessionID: TerminalSessionID,
        location: WorkspaceLocation?,
        journal: TerminalJournal?,
        runtime: (any TerminalRuntime)? = nil,
        commandContinuation: (any CommandContinuationManaging)? = nil
    ) {
        var snapshot: TerminalSnapshot?
        var journalLoadError: Error?
        if let journal {
            do {
                snapshot = try journal.load()
            } catch {
                journalLoadError = error
            }
        }
        let selectedShell = snapshot?.shell ?? .sh
        let selectedRuntime = runtime ?? location.map {
            HybridTerminalRuntime(
                location: $0,
                shell: selectedShell,
                sessionIdentifier: sessionID.rawValue.uuidString
            )
        } ?? PreviewRuntime()
        self.sessionID = sessionID
        self.location = location
        self.runtime = selectedRuntime
        self.commandContinuation = commandContinuation ?? (
            runtime == nil ? CommandContinuationController() : NoopCommandContinuation()
        )
        self.toolStore = location.flatMap {
            try? ToolInstallStore(root: $0.tools, supportedRuntimeABI: selectedRuntime.descriptor.runtimeABI)
        }
        self.homeStore = location.flatMap { try? HomeFileStore(root: $0.home) }
        self.selectedShell = selectedShell
        self.journal = journal

        if let snapshot {
            runs = snapshot.runs
            currentPath = snapshot.currentPath
            commandHistory = CommandHistory(commands: runs.map(\.command))
        } else if let journalLoadError {
            persistenceError = journalLoadError.localizedDescription
        }
        isRunning = runs.contains { $0.status == .running || $0.status == .stopping }
        refreshHome()

        if let toolStore {
            Task { [weak self] in
                try? await toolStore.recover()
                if let state = try? await toolStore.state() {
                    self?.updateState = state
                }
            }
        }
    }

    var latestRun: TerminalRun? { runs.last }
    var currentDirectory: String { currentPath.displayValue }

    var transcriptText: String {
        TerminalTranscript.plainText(for: runs)
    }

    func setCommandText(_ text: String) {
        commandText = text
        commandHistory.edited(text)
    }

    func appendInput(_ text: String) {
        setCommandText(commandText + text)
    }

    func clearInput() {
        setCommandText("")
    }

    /// Clears persisted scrollback while preserving the current shell process,
    /// working directory, environment, and in-memory command history.
    func clearHistory() {
        guard canManageSession else { return }
        runs.removeAll(keepingCapacity: true)
        persist()
    }

    func selectShell(_ shell: ShellProfile) {
        guard canSelectShell, shell != selectedShell, let location else { return }
        selectedShell = shell
        runtime = HybridTerminalRuntime(
            location: location,
            shell: shell,
            sessionIdentifier: sessionID.rawValue.uuidString
        )
        persist()
    }

    func historyPrevious() {
        guard let previous = commandHistory.previous(from: commandText) else { return }
        commandText = previous
    }

    func historyNext() {
        guard let next = commandHistory.next() else { return }
        commandText = next
    }

    func handleControlC() {
        if isRunning {
            cancel()
        } else {
            clearInput()
        }
    }

    func sendTerminalInput(_ input: Data) {
        guard canSendTerminalInput, !input.isEmpty else { return }
        if runtimeInputReady {
            runtime.sendInput(input)
        } else {
            pendingTerminalInput.append(input)
        }
    }

    func sendTerminalText(_ text: String) {
        sendTerminalInput(ShellInput.text(text))
    }

    func submitTerminalInput() {
        guard canSendTerminalInput else { return }
        let input = ShellInput.line(commandText)
        clearInput()
        sendTerminalInput(input)
    }

    func refreshHome() {
        guard let homeStore else {
            homeEntries = []
            return
        }

        do {
            homeEntries = try homeStore.list()
            homeError = nil
        } catch {
            homeError = error.localizedDescription
        }
    }

    func importHomeItem(from url: URL) {
        guard let homeStore else { return }
        do {
            _ = try homeStore.importItem(from: url)
            refreshHome()
        } catch {
            homeError = error.localizedDescription
        }
    }

    func exportURL(for entry: HomeFileEntry) -> URL? {
        guard let homeStore else { return nil }
        do {
            homeError = nil
            return try homeStore.exportURL(for: entry.path)
        } catch {
            homeError = error.localizedDescription
            return nil
        }
    }

    func submit() {
        guard !isRunning else { return }
        let command: ShellCommand
        do {
            command = try ShellCommand(commandText)
        } catch {
            let run = TerminalRun(id: RunID(), command: commandText, path: currentDirectory, status: .failed(2))
            runs.append(run)
            commandHistory.record(commandText)
            commandText = ""
            persist()
            return
        }

        let runID = RunID()
        runs.append(TerminalRun(id: runID, command: command.rawValue, path: currentDirectory))
        commandHistory.record(command.rawValue)
        commandText = ""
        isRunning = true
        runtimeInputReady = false
        pendingTerminalInput.removeAll(keepingCapacity: true)
        hasStartedShellSession = true
        persist()
        let runtime = self.runtime
        let path = currentPath
        activeCommandAcceptsInput = runtime.supportsInteractiveInput(for: command, at: path)
        commandContinuation.begin(
            command: command,
            progressContract: manifest.progressContract(for: command),
            start: { [weak self] in
                self?.startRuntimeExecution(
                    runID: runID,
                    command: command,
                    runtime: runtime,
                    path: path
                )
            },
            expiration: { [weak self] in
                self?.backgroundExecutionExpired()
            }
        )
    }

    func cancel() {
        guard isRunning else { return }
        guard let index = runs.lastIndex(where: { $0.status == .running }) else { return }
        let runID = runs[index].id
        runs[index].requestCancellation()
        runtimeInputReady = false
        activeCommandAcceptsInput = false
        pendingTerminalInput.removeAll(keepingCapacity: true)
        persist()
        commandContinuation.cancel()

        guard activeTask != nil else {
            runs[index].apply(.interrupted)
            finish(runID)
            return
        }
        runtime.interrupt()
    }

    func applicationDidEnterBackground() {
        // Persist before suspension or termination. Continuation policy is
        // selected when the command starts; changing scenes does not upgrade
        // an opaque command into an untruthful indefinite background claim.
        persist()
        commandContinuation.applicationDidEnterBackground()
    }

    func applicationDidBecomeActive() {
        commandContinuation.applicationDidBecomeActive()
    }

    func shutdown() {
        guard !isRunning else { return }
        runtime.shutdown()
    }

    private func startRuntimeExecution(
        runID: RunID,
        command: ShellCommand,
        runtime: any TerminalRuntime,
        path: GuestPath
    ) {
        guard isRunning,
              activeTask == nil,
              runs.first(where: { $0.id == runID })?.status == .running else {
            return
        }

        activeTask = Task { [weak self] in
            guard !Task.isCancelled else {
                self?.finish(runID)
                return
            }
            do {
                let events = try await runtime.execute(command, at: path)
                if Task.isCancelled {
                    runtime.interrupt()
                    self?.finish(runID)
                    return
                }
                self?.markRuntimeInputReady(runtime: runtime, runID: runID)
                for await event in events {
                    self?.apply(event, to: runID)
                }
                self?.finish(runID)
            } catch {
                if Task.isCancelled {
                    self?.finish(runID)
                    return
                }
                self?.apply(
                    .output(TranscriptChunk(
                        channel: .stderr,
                        text: "runtime error: \(error.localizedDescription)\n"
                    )),
                    to: runID
                )
                self?.apply(.finished(70), to: runID)
                self?.finish(runID)
            }
        }
    }

    private func apply(_ event: RuntimeEvent, to runID: RunID) {
        commandContinuation.observe(event)
        if case .workingDirectory(let path) = event {
            if let guestPath = try? GuestPath(path) {
                currentPath = guestPath
            }
        }
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[index].apply(event)
        switch event {
        case .workingDirectory, .finished, .cancelled, .interrupted:
            persist()
        case .output:
            break
        }
    }

    private func finish(_ runID: RunID) {
        guard isRunning,
              let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        if runs[index].status == .stopping {
            runs[index].apply(.interrupted)
        } else if runs[index].status == .running {
            runs[index].apply(.interrupted)
        }
        isRunning = false
        runtimeInputReady = false
        activeCommandAcceptsInput = false
        pendingTerminalInput.removeAll(keepingCapacity: true)
        activeTask = nil
        commandContinuation.finish(status: runs[index].status)
        persist()
    }

    private func markRuntimeInputReady(runtime: any TerminalRuntime, runID: RunID) {
        guard let index = runs.firstIndex(where: { $0.id == runID }),
              runs[index].status == .running else {
            pendingTerminalInput.removeAll(keepingCapacity: true)
            return
        }
        runtimeInputReady = true
        guard activeCommandAcceptsInput, !pendingTerminalInput.isEmpty else { return }
        let buffered = pendingTerminalInput
        pendingTerminalInput.removeAll(keepingCapacity: true)
        runtime.sendInput(buffered)
    }

    private func backgroundExecutionExpired() {
        cancel()
    }

    private func persist() {
        guard let journal else { return }
        do {
            try journal.save(
                TerminalSnapshot(currentPath: currentPath, runs: runs, shell: selectedShell)
            )
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }
}
