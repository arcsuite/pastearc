import Foundation

/// Serialized FIFO background persistence queue ensuring rapid mutations
/// (e.g. Delete → Undo → Delete → Restore) always hit SQLite and disk strictly in submission order.
public actor PersistenceWriteQueue {
    private var tailTask: Task<Void, Never>?

    public init() {}

    /// Enqueues an async persistence operation to execute strictly after all previously enqueued operations.
    public func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let previous = tailTask
        let next = Task {
            await previous?.value
            await operation()
        }
        tailTask = next
    }

    /// Waits until all currently enqueued persistence operations have completed (ideal for deterministic tests & app termination).
    public func drain() async {
        await tailTask?.value
    }
}
