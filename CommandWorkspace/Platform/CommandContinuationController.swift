import BackgroundTasks
import Foundation

@MainActor
protocol CommandContinuationManaging: AnyObject {
    func begin(
        command: ShellCommand,
        progressContract: CommandProgressContract,
        start: @escaping @MainActor () -> Void,
        expiration: @escaping @MainActor () -> Void
    )
    func observe(_ event: RuntimeEvent)
    func cancel()
    func finish(status: RunStatus)
    func applicationDidEnterBackground()
    func applicationDidBecomeActive()
}

/// Selects the strongest truthful iOS continuation mechanism for one command.
/// Commands with real percentage output can use iOS 26 continued processing;
/// opaque commands receive UIKit's finite background grace period.
@MainActor
final class CommandContinuationController: CommandContinuationManaging {
    private let fallback: BackgroundExecutionLease
    private var continued: (any ContinuedCommandLeasing)?
    private var expiration: (@MainActor () -> Void)?
    private var commandIsActive = false

    init(fallback: BackgroundExecutionLease = BackgroundExecutionLease()) {
        self.fallback = fallback
    }

    func begin(
        command: ShellCommand,
        progressContract: CommandProgressContract,
        start: @escaping @MainActor () -> Void,
        expiration: @escaping @MainActor () -> Void
    ) {
        resetActiveMechanism()
        self.expiration = expiration
        commandIsActive = true

        if progressContract == .reportedPercentage,
           let candidate = Self.makeContinuedLease(),
           candidate.begin(
               command: command,
               start: start,
               expiration: { [weak self] in
                   self?.expireCommand()
               }
           ) {
            continued = candidate
            return
        }

        fallback.begin { [weak self] in
            Task { @MainActor in
                self?.expireCommand()
            }
        }
        start()
    }

    func observe(_ event: RuntimeEvent) {
        guard commandIsActive else { return }
        continued?.observe(event)
    }

    func cancel() {
        guard commandIsActive else { return }
        continued?.cancel()
    }

    func finish(status: RunStatus) {
        guard commandIsActive else { return }
        continued?.finish(success: status.completedInfrastructureWork)
        resetActiveMechanism()
    }

    func applicationDidEnterBackground() {}

    func applicationDidBecomeActive() {}

    private func expireCommand() {
        guard commandIsActive else { return }
        let handler = expiration
        expiration = nil
        handler?()
    }

    private func resetActiveMechanism() {
        continued?.cancel()
        continued = nil
        fallback.end()
        expiration = nil
        commandIsActive = false
    }

    private static func makeContinuedLease() -> (any ContinuedCommandLeasing)? {
        guard #available(iOS 26.0, *) else { return nil }
        return ContinuedCommandLease()
    }
}

@MainActor
final class NoopCommandContinuation: CommandContinuationManaging {
    func begin(
        command: ShellCommand,
        progressContract: CommandProgressContract,
        start: @escaping @MainActor () -> Void,
        expiration: @escaping @MainActor () -> Void
    ) {
        start()
    }

    func observe(_ event: RuntimeEvent) {}
    func cancel() {}
    func finish(status: RunStatus) {}
    func applicationDidEnterBackground() {}
    func applicationDidBecomeActive() {}
}

private extension RunStatus {
    var completedInfrastructureWork: Bool {
        switch self {
        case .succeeded, .failed:
            true
        case .running, .stopping, .cancelled, .interrupted:
            false
        }
    }
}

@MainActor
private protocol ContinuedCommandLeasing: AnyObject {
    func begin(
        command: ShellCommand,
        start: @escaping @MainActor () -> Void,
        expiration: @escaping @MainActor () -> Void
    ) -> Bool
    func observe(_ event: RuntimeEvent)
    func cancel()
    func finish(success: Bool)
}

@available(iOS 26.0, *)
@MainActor
private final class ContinuedCommandLease: ContinuedCommandLeasing {
    private enum Phase: Equatable {
        case idle
        case submitted
        case running
        case cancelling
        case finished
    }

    private static let identifierPrefix = "dev.pankajsingh.commandworkspace.command."

    private var phase = Phase.idle
    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var start: (@MainActor () -> Void)?
    private var expiration: (@MainActor () -> Void)?
    private var progress = CommandActivityProgress()

    func begin(
        command: ShellCommand,
        start: @escaping @MainActor () -> Void,
        expiration: @escaping @MainActor () -> Void
    ) -> Bool {
        guard case .idle = phase else { return false }

        let identifier = Self.identifierPrefix + UUID().uuidString
        self.identifier = identifier
        self.start = start
        self.expiration = expiration
        progress = CommandActivityProgress()

        let launchHandoff = MainActorValueHandoff<BGTask> { [weak self] launchedTask in
            self?.attach(launchedTask)
        }
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { @Sendable launchedTask in
            launchHandoff(launchedTask)
        }
        guard registered else {
            abandonSubmission()
            return false
        }

        phase = .submitted
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: CommandActivityProgress.title(for: command),
            subtitle: "Terminal command is active"
        )
        request.strategy = .fail

        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            abandonSubmission()
            return false
        }
    }

    func observe(_ event: RuntimeEvent) {
        guard phase == .running || phase == .cancelling else { return }
        guard case .output(let chunk) = event else { return }
        progress.observe(output: chunk.text)
        publishProgress()
    }

    func cancel() {
        switch phase {
        case .submitted:
            if let identifier {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            }
            start = nil
            phase = .cancelling
        case .running:
            start = nil
            phase = .cancelling
        case .idle, .cancelling, .finished:
            break
        }
    }

    func finish(success: Bool) {
        guard phase != .finished else { return }

        if let task {
            if success {
                progress.complete()
                publishProgress()
            }
            task.setTaskCompleted(success: success)
        } else if phase == .submitted, let identifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }

        task = nil
        identifier = nil
        start = nil
        expiration = nil
        phase = .finished
    }

    private func attach(_ launchedTask: BGTask) {
        guard phase == .submitted,
              let identifier,
              launchedTask.identifier == identifier,
              let continuedTask = launchedTask as? BGContinuedProcessingTask else {
            launchedTask.setTaskCompleted(success: false)
            return
        }

        task = continuedTask
        phase = .running
        let expirationHandoff = MainActorHandoff { [weak self] in
            self?.expire()
        }
        continuedTask.expirationHandler = { @Sendable in
            expirationHandoff()
        }
        continuedTask.progress.totalUnitCount = CommandActivityProgress.totalUnitCount
        publishProgress()

        let launch = start
        start = nil
        launch?()
    }

    private func expire() {
        guard phase == .running else { return }
        phase = .cancelling
        let handler = expiration
        expiration = nil
        handler?()
    }

    private func publishProgress() {
        task?.progress.completedUnitCount = progress.completedUnitCount
    }

    private func abandonSubmission() {
        identifier = nil
        task = nil
        start = nil
        expiration = nil
        phase = .finished
    }
}
