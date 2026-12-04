import Foundation

/// A reply paired with a send by its MQTT 5 correlation data.
public struct Reply: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let topic: String
    /// The start of the payload, enough for a preview. The full message is in the stream.
    public let payload: Data
    public let byteCount: Int
    public let receivedAt: Date
    /// Time from sending the request to receiving this reply.
    public let latency: TimeInterval

    public init(topic: String, payload: Data, receivedAt: Date, latency: TimeInterval) {
        id = UUID()
        self.topic = topic
        self.payload = payload.prefix(RecentSends.replyPreviewLimit)
        byteCount = payload.count
        self.receivedAt = receivedAt
        self.latency = latency
    }
}

/// One message Perch sent, and the replies it has had.
public struct SentMessage: Sendable, Equatable, Identifiable {
    public let id: UUID
    /// The topic as sent, placeholders filled.
    public let topic: String
    public let byteCount: Int
    public let qos: QoS
    public let retain: Bool
    public let sentAt: Date
    /// Set when the send asked for a reply the MQTT 5 way.
    public let responseTopic: String?
    public let correlationData: Data?
    /// The most recent replies, oldest first, at most `RecentSends.repliesPerSend`.
    public internal(set) var replies: [Reply] = []
    /// Every reply received, including those no longer kept.
    public internal(set) var replyCount = 0

    public init(
        id: UUID = UUID(),
        topic: String,
        byteCount: Int,
        qos: QoS,
        retain: Bool,
        sentAt: Date = Date(),
        responseTopic: String? = nil,
        correlationData: Data? = nil
    ) {
        self.id = id
        self.topic = topic
        self.byteCount = byteCount
        self.qos = qos
        self.retain = retain
        self.sentAt = sentAt
        self.responseTopic = responseTopic
        self.correlationData = correlationData
    }

    /// The message as sent, before Perch knows about any reply.
    public init(_ message: SavedPublish, at date: Date = Date()) {
        self.init(
            topic: message.topic,
            byteCount: message.payload.count,
            qos: message.qos,
            retain: message.retain,
            sentAt: date,
            responseTopic: message.properties.responseTopic,
            correlationData: message.properties.correlationData
        )
    }

    /// True when replies to this send are paired with it.
    public var expectsReply: Bool {
        responseTopic != nil && correlationData != nil
    }

    public var isAwaitingReply: Bool {
        expectsReply && replyCount == 0
    }

    /// The stream filter that shows this send and the traffic around it, for devices that
    /// answer on a sibling topic rather than through MQTT 5 request/response.
    public var repliesFilter: String {
        TopicFilter.siblings(of: topic)
    }
}

/// A bounded log of recent sends, newest first, with their replies.
public struct RecentSends: Sendable, Equatable {
    public static let defaultCapacity = 50
    public static let repliesPerSend = 20
    /// How much of a reply's payload is kept for the preview.
    public static let replyPreviewLimit = 4_096

    public let capacity: Int
    public private(set) var sends: [SentMessage] = []

    public init(capacity: Int = RecentSends.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var latest: SentMessage? { sends.first }

    public mutating func record(_ sent: SentMessage) {
        sends.insert(sent, at: 0)
        if sends.count > capacity {
            sends.removeLast(sends.count - capacity)
        }
    }

    public mutating func remove(_ id: UUID) {
        sends.removeAll { $0.id == id }
    }

    /// Attaches a reply to the newest send it answers, if any.
    ///
    /// The topic has to be the send's response topic as well as the correlation data
    /// matching. Correlation data the user typed is often short and reused, and the
    /// request itself carries it: someone subscribed to `#` receives their own request
    /// back, and that is not a reply.
    @discardableResult
    public mutating func attach(
        topic: String,
        payload: Data,
        correlationData: Data,
        at date: Date
    ) -> Bool {
        guard let index = sends.firstIndex(where: {
            $0.correlationData == correlationData && $0.responseTopic == topic
        }) else { return false }
        let latency = max(0, date.timeIntervalSince(sends[index].sentAt))
        sends[index].replies.append(Reply(topic: topic, payload: payload, receivedAt: date, latency: latency))
        sends[index].replyCount += 1
        if sends[index].replies.count > Self.repliesPerSend {
            sends[index].replies.removeFirst(sends[index].replies.count - Self.repliesPerSend)
        }
        return true
    }
}

/// Pairs incoming replies with recent sends on one connection.
///
/// Lock-guarded rather than an actor for the same reason as `MessageStore`: it is
/// called from the NIO publish listener, which must never wait on Perch's actors.
public final class ReplyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var log: RecentSends
    /// Correlation data of sends still listening, so a message with correlation data
    /// that nobody asked for costs one set lookup.
    private var pending: [Data: Int] = [:]
    private var onChange: (@Sendable () -> Void)?
    private var changeScheduled = false

    public init(capacity: Int = RecentSends.defaultCapacity) {
        log = RecentSends(capacity: capacity)
    }

    /// Random correlation data for a request whose sender did not set any.
    public static func makeCorrelationData() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// Called at most once per batch of replies until `snapshot()` is read, so a burst of
    /// replies costs the UI one update rather than one per message.
    public func setOnChange(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { onChange = handler }
    }

    public func snapshot() -> RecentSends {
        lock.withLock {
            changeScheduled = false
            return log
        }
    }

    /// Record a send before publishing it, so a reply faster than the publish call's
    /// return still finds it.
    public func record(_ sent: SentMessage) {
        lock.withLock {
            log.record(sent)
            rebuildPending()
        }
    }

    /// Forgets a send that failed to go out.
    public func remove(_ id: UUID) {
        lock.withLock {
            log.remove(id)
            rebuildPending()
        }
    }

    /// Response topics of the sends still in the log that asked for a reply. A reply
    /// subscription outside this set has nobody left to pair with.
    public func responseTopics() -> Set<String> {
        lock.withLock {
            Set(log.sends.compactMap { $0.expectsReply ? $0.responseTopic : nil })
        }
    }

    /// The ingest hook. Returns true when the message was a reply to a recent send.
    @discardableResult
    public func ingest(topic: String, payload: Data, properties: MessageProperties, at date: Date) -> Bool {
        // The hot path: almost nothing carries correlation data, and those messages must
        // not pay for the lock.
        guard let correlationData = properties.correlationData else { return false }
        let (attached, handler) = lock.withLock { () -> (Bool, (@Sendable () -> Void)?) in
            guard pending[correlationData] != nil,
                  log.attach(topic: topic, payload: payload, correlationData: correlationData, at: date)
            else { return (false, nil) }
            guard !changeScheduled else { return (true, nil) }
            changeScheduled = true
            return (true, onChange)
        }
        // Outside the lock: the handler hops to the main actor, which may read back.
        handler?()
        return attached
    }

    private func rebuildPending() {
        pending = [:]
        for send in log.sends where send.expectsReply {
            if let correlationData = send.correlationData {
                pending[correlationData, default: 0] += 1
            }
        }
    }
}
