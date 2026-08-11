import Foundation

/// Moves callbacks owned by system queues onto the UI actor before touching
/// app state. The unchecked conformance is limited to one invariant: the
/// stored operation is only invoked from a MainActor task.
struct MainActorHandoff: @unchecked Sendable {
    private let operation: @MainActor () -> Void

    @MainActor
    init(_ operation: @escaping @MainActor () -> Void) {
        self.operation = operation
    }

    nonisolated func callAsFunction() {
        Task { @MainActor in
            operation()
        }
    }
}

/// The value variant performs the same queue handoff for framework objects
/// whose Objective-C APIs are not annotated Sendable.
struct MainActorValueHandoff<Value>: @unchecked Sendable {
    private let operation: @MainActor (Value) -> Void

    @MainActor
    init(_ operation: @escaping @MainActor (Value) -> Void) {
        self.operation = operation
    }

    nonisolated func callAsFunction(_ value: Value) {
        let transfer = UncheckedTransfer(value: value)
        Task { @MainActor in
            operation(transfer.value)
        }
    }
}

private struct UncheckedTransfer<Value>: @unchecked Sendable {
    let value: Value
}
