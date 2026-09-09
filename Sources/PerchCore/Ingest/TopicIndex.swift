import Foundation

/// Interns topic strings to integer ids.
///
/// A busy broker repeats the same few thousand topics endlessly. Interning once means the
/// hot path stores an integer per message instead of retaining and hashing a string, and
/// the stream can group by topic without comparing text.
public final class TopicIndex: @unchecked Sendable {
    private var idsByTopic: [String: TopicID] = [:]
    private var topicsByID: [String] = []
    private let lock = NSLock()

    public init() {}

    public func id(for topic: String) -> TopicID {
        lock.lock()
        defer { lock.unlock() }
        if let existing = idsByTopic[topic] { return existing }
        let id = TopicID(topicsByID.count)
        topicsByID.append(topic)
        idsByTopic[topic] = id
        return id
    }

    public func topic(for id: TopicID) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard topicsByID.indices.contains(id.rawValue) else { return nil }
        return topicsByID[id.rawValue]
    }

    public var count: Int {
        lock.withLock { topicsByID.count }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        idsByTopic.removeAll()
        topicsByID.removeAll()
    }
}
