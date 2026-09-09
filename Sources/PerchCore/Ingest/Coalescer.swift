import Foundation

/// Publishes at most one store update per interval, however fast messages arrive.
///
/// This is the half of the performance thesis the UI is responsible for: 10 000
/// messages a second should cost about 60 UI updates a second, not 10 000. A quiet
/// connection costs nothing, because a drain with no new messages publishes nothing.
public final class Coalescer: @unchecked Sendable {
    private let store: MessageStore
    private let interval: Duration
    private let onUpdate: @Sendable (IngestUpdate) -> Void
    private var task: Task<Void, Never>?
    private let lock = NSLock()

    /// The default interval is one display frame at 60 Hz.
    public init(
        store: MessageStore,
        interval: Duration = .milliseconds(16),
        onUpdate: @escaping @Sendable (IngestUpdate) -> Void
    ) {
        self.store = store
        self.interval = interval
        self.onUpdate = onUpdate
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil else { return }
        let store = store
        let interval = interval
        let onUpdate = onUpdate
        task = Task.detached(priority: .userInitiated) {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                if let update = store.drain() {
                    onUpdate(update)
                }
            }
        }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}
