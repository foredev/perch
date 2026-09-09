import Foundation

/// What the UI needs to know about a connection's traffic.
public struct IngestStatistics: Sendable, Equatable {
    /// Messages currently held.
    public let messageCount: Int
    /// Everything ever received, including what has since been dropped.
    public let totalIngested: UInt64
    public let droppedCount: UInt64
    public let byteCount: Int
    public let topicCount: Int
    public let nodeCount: Int
    public let isTreeCapped: Bool
}

/// One coalesced update for the UI.
public struct IngestUpdate: Sendable, Equatable {
    public let newMessageCount: UInt64
    public let statistics: IngestStatistics
    public let messagesPerSecond: Double
}

/// Everything received on one connection: bounded history, interned topics, topic tree.
///
/// Lock-guarded and non-suspending, because ingest is called from NIO event-loop threads.
/// The UI never reads this directly on the hot path; a `Coalescer` drains it per frame.
public final class MessageStore: @unchecked Sendable {
    public let ring: MessageRing
    public let topicIndex = TopicIndex()
    public let tree: TopicTree

    /// Pausing stops UI updates, not ingest: the network keeps filling the ring so
    /// nothing is missed while the user reads.
    public var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }

    private var sequence: UInt64 = 0
    private var lastDrainedSequence: UInt64 = 0
    private var paused = false
    private var rate = RateMeter()
    private let lock = NSLock()

    public init(capacity: Int = 250_000, byteBudget: Int = 256 << 20, nodeCap: Int = 200_000) {
        ring = MessageRing(capacity: capacity, byteBudget: byteBudget)
        tree = TopicTree(nodeCap: nodeCap)
    }

    /// The hot path. `at` is a parameter so rates are testable without sleeping.
    public func ingest(
        topic: String,
        payload: Data,
        qos: QoS,
        retained: Bool,
        properties: MessageProperties = MessageProperties(),
        at time: Date = Date()
    ) {
        let id = lock.withLock {
            sequence += 1
            rate.record(at: time)
            return sequence
        }

        let topicID = topicIndex.id(for: topic)
        ring.append(Message(
            id: id,
            topicID: topicID,
            payload: payload,
            qos: qos,
            retained: retained,
            timestamp: time,
            properties: properties
        ))
        tree.record(topic: topic, messageID: id, retained: retained, byteCount: payload.count, at: time)
    }

    /// True when messages have arrived since the last drain.
    public var isDirty: Bool {
        lock.withLock { sequence > lastDrainedSequence }
    }

    /// Returns nil when there is nothing to show, so a quiet connection costs no UI work.
    public func drain(asOf now: Date = Date()) -> IngestUpdate? {
        let (newMessages, paused) = lock.withLock { () -> (UInt64, Bool) in
            let delta = sequence - lastDrainedSequence
            if !self.paused, delta > 0 {
                lastDrainedSequence = sequence
            }
            return (delta, self.paused)
        }
        guard !paused, newMessages > 0 else { return nil }

        return IngestUpdate(
            newMessageCount: newMessages,
            statistics: statistics,
            messagesPerSecond: messagesPerSecond(asOf: now)
        )
    }

    public var statistics: IngestStatistics {
        IngestStatistics(
            messageCount: ring.messageCount,
            totalIngested: ring.totalIngested,
            droppedCount: ring.droppedCount,
            byteCount: ring.byteCount,
            topicCount: topicIndex.count,
            nodeCount: tree.nodeCount,
            isTreeCapped: tree.isCapped
        )
    }

    public func messagesPerSecond(asOf now: Date = Date()) -> Double {
        lock.withLock { rate.rate(at: now) }
    }

    public func clear() {
        ring.clear()
        topicIndex.clear()
        tree.clear()
        lock.withLock {
            sequence = 0
            lastDrainedSequence = 0
            rate = RateMeter()
        }
    }
}
