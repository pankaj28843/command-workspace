import UIKit

/// Owns the bounded iOS background-time request for an active guest command.
/// Expiration is a handoff signal, not a promise that arbitrary work can run
/// indefinitely while the app is suspended.
@MainActor
final class BackgroundExecutionLease {
    typealias BeginTask = (@escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    typealias EndTask = (UIBackgroundTaskIdentifier) -> Void

    private let beginTask: BeginTask
    private let endTask: EndTask
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var generation: UUID?

    init(
        beginTask: @escaping BeginTask = { expiration in
            UIApplication.shared.beginBackgroundTask(
                withName: "CommandWorkspace command",
                expirationHandler: expiration
            )
        },
        endTask: @escaping EndTask = { identifier in
            UIApplication.shared.endBackgroundTask(identifier)
        }
    ) {
        self.beginTask = beginTask
        self.endTask = endTask
    }

    var isActive: Bool { identifier != .invalid }

    func begin(expiration: @escaping () -> Void) {
        end()

        let generation = UUID()
        self.generation = generation
        let expirationHandoff = MainActorHandoff { [weak self] in
            guard let self,
                  self.generation == generation,
                  self.isActive else { return }
            self.identifier = .invalid
            self.generation = nil
            expiration()
        }
        let newIdentifier = beginTask { @Sendable in
            expirationHandoff()
        }
        guard newIdentifier != .invalid else {
            if self.generation == generation {
                self.generation = nil
            }
            return
        }
        identifier = newIdentifier
    }

    func end() {
        guard isActive else { return }
        let oldIdentifier = identifier
        identifier = .invalid
        generation = nil
        endTask(oldIdentifier)
    }
}
