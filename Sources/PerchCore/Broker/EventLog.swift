import Foundation

/// Capped lifecycle log for one connection. Bounded on purpose: a broker flapping for a
/// week must not grow memory, and the UI can still say how many lines were lost.
public struct EventLog: Sendable, Equatable {
    public let capacity: Int
    public private(set) var events: [ConnectionEvent] = []
    public private(set) var droppedCount: Int = 0

    public init(capacity: Int = 500) {
        self.capacity = max(1, capacity)
    }

    public mutating func append(_ event: ConnectionEvent) {
        events.append(event)
        if events.count > capacity {
            let excess = events.count - capacity
            events.removeFirst(excess)
            droppedCount += excess
        }
    }

    public mutating func clear() {
        events.removeAll(keepingCapacity: true)
        droppedCount = 0
    }
}
