import Foundation

/// Fixed-capacity message history with a payload byte budget.
///
/// Lock-guarded rather than an actor: ingest runs on NIO event-loop threads and must never
/// suspend. When full it overwrites the oldest and counts the drop — it never blocks the
/// producer to protect the UI, and it never grows without bound.
public final class MessageRing: @unchecked Sendable {
    public let capacity: Int
    public let byteBudget: Int

    private var storage: [Message?]
    private var head = 0
    private var count = 0
    private var bytes = 0
    private var dropped: UInt64 = 0
    private var ingested: UInt64 = 0
    private let lock = NSLock()

    public init(capacity: Int = 250_000, byteBudget: Int = 256 << 20) {
        self.capacity = max(1, capacity)
        self.byteBudget = max(1, byteBudget)
        storage = Array(repeating: nil, count: self.capacity)
    }

    public func append(_ message: Message) {
        lock.lock()
        defer { lock.unlock() }

        ingested += 1

        if count == capacity {
            evictOldestLocked()
        }
        // Make room for the payload, but stop before emptying the ring for one message
        // that could never fit anyway: better to hold the newest message alone than to
        // discard history pointlessly.
        while bytes + message.byteCount > byteBudget, count > 0 {
            evictOldestLocked()
        }

        let index = (head + count) % capacity
        storage[index] = message
        count += 1
        bytes += message.byteCount
    }

    private func evictOldestLocked() {
        guard count > 0 else { return }
        if let evicted = storage[head] {
            bytes -= evicted.byteCount
        }
        storage[head] = nil
        head = (head + 1) % capacity
        count -= 1
        dropped += 1
    }

    /// Oldest first. A value copy, so the caller can render it while ingest continues.
    public func snapshot() -> [Message] {
        lock.lock()
        defer { lock.unlock() }
        return (0..<count).compactMap { storage[(head + $0) % capacity] }
    }

    /// Newest first, at most `limit` messages.
    public func mostRecent(_ limit: Int) -> [Message] {
        lock.lock()
        defer { lock.unlock() }
        let wanted = min(limit, count)
        return (0..<wanted).compactMap { offset in
            storage[(head + count - 1 - offset + capacity) % capacity]
        }
    }

    public var messageCount: Int {
        lock.withLock { count }
    }

    public var byteCount: Int {
        lock.withLock { bytes }
    }

    public var droppedCount: UInt64 {
        lock.withLock { dropped }
    }

    public var totalIngested: UInt64 {
        lock.withLock { ingested }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        for index in storage.indices { storage[index] = nil }
        head = 0
        count = 0
        bytes = 0
        dropped = 0
        ingested = 0
    }
}
