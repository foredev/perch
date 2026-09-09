import Foundation

/// One row of the stream table. Everything a cell needs, resolved once.
///
/// Cells are asked for values constantly while scrolling, so nothing here may parse a
/// payload or look up a topic on demand.
public struct MessageRow: Sendable, Identifiable, Equatable {
    public var id: UInt64 { messageID }
    public let messageID: UInt64
    public let timestamp: Date
    public let topic: String
    public let qos: QoS
    public let retained: Bool
    public let byteCount: Int
    public let format: PayloadFormat
    /// Single-line, bounded: a 1 MB payload must not become a 1 MB cell string.
    public let preview: String
}

/// The selected message, formatted in full.
public struct MessageDetail: Sendable, Equatable {
    public let messageID: UInt64
    public let timestamp: Date
    public let topic: String
    public let qos: QoS
    public let retained: Bool
    public let payload: FormattedPayload
    public let properties: MessageProperties
    public let rawPayload: Data
}

/// Turns a store plus a filter into display rows.
///
/// Rows are built newest-first and capped: the table never materializes history it cannot
/// show, so 250 000 held messages still cost one frame's work.
public struct MessageStream: Sendable {
    public let store: MessageStore
    public var filter: MessageFilter
    /// How many rows to materialize at most.
    public let rowLimit: Int
    /// How many messages to examine when a filter is active.
    ///
    /// Without a budget, a filter matching nothing walked the whole ring on every frame.
    /// The cost of the budget is that an old match may be out of reach, which the UI says
    /// rather than implying the filter searched everything.
    public let scanBudget: Int
    /// Payload bytes considered when building a row preview.
    private let previewBudget = 512

    public init(
        store: MessageStore,
        filter: MessageFilter = MessageFilter(),
        rowLimit: Int = 2_000,
        scanBudget: Int = 50_000
    ) {
        self.store = store
        self.filter = filter
        self.rowLimit = max(1, rowLimit)
        self.scanBudget = max(1, scanBudget)
    }

    /// True when a filter is active and the ring holds more messages than the budget
    /// allows examining.
    public var searchWasTruncated: Bool {
        filter.isActive && store.ring.messageCount > scanBudget
    }

    public func rows() -> [MessageRow] {
        let index = store.topicIndex
        var rows: [MessageRow] = []
        rows.reserveCapacity(min(rowLimit, store.ring.messageCount))

        // Scan newest-first and stop as soon as the limit is reached. With an active
        // filter this walks further back, bounded by the budget.
        let scanLimit = filter.isActive ? min(store.ring.messageCount, scanBudget) : rowLimit
        for message in store.ring.mostRecent(scanLimit) {
            guard rows.count < rowLimit else { break }
            guard filter.matches(message, topicIndex: index) else { continue }

            // Only a prefix of the payload is formatted for the preview.
            let formatted = PayloadFormatter.format(message.payload.prefix(previewBudget), limit: previewBudget)
            rows.append(MessageRow(
                messageID: message.id,
                timestamp: message.timestamp,
                topic: index.topic(for: message.topicID) ?? "",
                qos: message.qos,
                retained: message.retained,
                byteCount: message.byteCount,
                format: message.payload.isEmpty ? .empty : formatted.format,
                preview: formatted.preview
            ))
        }
        return rows
    }

    /// Full formatting for one message, done only for the selection.
    public func detail(for messageID: UInt64) -> MessageDetail? {
        guard let message = store.ring.message(withID: messageID) else { return nil }
        return MessageDetail(
            messageID: message.id,
            timestamp: message.timestamp,
            topic: store.topicIndex.topic(for: message.topicID) ?? "",
            qos: message.qos,
            retained: message.retained,
            payload: PayloadFormatter.format(message.payload),
            properties: message.properties,
            rawPayload: message.payload
        )
    }
}
