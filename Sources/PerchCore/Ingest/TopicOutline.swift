import Foundation

/// One visible row of the topic outline.
public struct TopicOutlineRow: Sendable, Identifiable, Equatable {
    public var id: String { path }
    /// This level's name, e.g. `unit-7`.
    public let name: String
    /// Full topic path, e.g. `sensors/unit-7/temperature`.
    public let path: String
    /// Indentation level.
    public let depth: Int
    public let messageCount: UInt64
    public let byteCount: UInt64
    public let messagesPerSecond: Double
    public let isRetained: Bool
    public let childCount: Int

    public var isExpandable: Bool { childCount > 0 }
}

/// The latest value seen on a topic, prepared for a one-line display.
public struct TopicLatestValue: Sendable, Equatable {
    public let messageID: UInt64
    public let timestamp: Date
    public let format: PayloadFormat
    public let preview: String
    public let byteCount: Int
}

/// Flattens the topic tree into the rows an outline actually shows.
///
/// Rows are materialized from the expansion set only: a broker carrying 200 000 topics must
/// cost what is on screen, not what exists. Search is the one exception — it walks the tree
/// to find matches, then keeps their ancestors so a match stays in context.
public struct TopicOutline: Sendable {
    public let store: MessageStore

    public init(store: MessageStore) {
        self.store = store
    }

    public var isCapped: Bool { store.tree.isCapped }

    public func rows(
        expanded: Set<String>,
        search: String = "",
        asOf now: Date = Date()
    ) -> [TopicOutlineRow] {
        guard search.isEmpty else { return searchRows(search, asOf: now) }

        var rows: [TopicOutlineRow] = []
        appendChildren(of: [], depth: 0, expanded: expanded, asOf: now, into: &rows)
        return rows
    }

    private func appendChildren(
        of levels: [String],
        depth: Int,
        expanded: Set<String>,
        asOf now: Date,
        into rows: inout [TopicOutlineRow]
    ) {
        for node in store.tree.children(at: levels, asOf: now) {
            rows.append(row(from: node, depth: depth))
            guard expanded.contains(node.path) else { continue }
            appendChildren(
                of: levels + [node.name],
                depth: depth + 1,
                expanded: expanded,
                asOf: now,
                into: &rows
            )
        }
    }

    /// Nodes whose path contains the search text, plus every ancestor of a match.
    private func searchRows(_ search: String, asOf now: Date) -> [TopicOutlineRow] {
        var rows: [TopicOutlineRow] = []
        collectMatches(of: [], depth: 0, search: search, asOf: now, into: &rows)
        return rows
    }

    @discardableResult
    private func collectMatches(
        of levels: [String],
        depth: Int,
        search: String,
        asOf now: Date,
        into rows: inout [TopicOutlineRow]
    ) -> Bool {
        var anyMatch = false
        for node in store.tree.children(at: levels, asOf: now) {
            let selfMatches = node.name.localizedCaseInsensitiveContains(search)
            let position = rows.count
            rows.append(row(from: node, depth: depth))

            let childMatched = collectMatches(
                of: levels + [node.name],
                depth: depth + 1,
                search: search,
                asOf: now,
                into: &rows
            )

            if selfMatches || childMatched {
                anyMatch = true
            } else {
                // Neither this node nor anything beneath it matched: drop the whole branch.
                rows.removeSubrange(position..<rows.count)
            }
        }
        return anyMatch
    }

    private func row(from node: TopicNodeSnapshot, depth: Int) -> TopicOutlineRow {
        TopicOutlineRow(
            name: node.name,
            path: node.path,
            depth: depth,
            messageCount: node.messageCount,
            byteCount: node.byteCount,
            messagesPerSecond: node.messagesPerSecond,
            isRetained: node.isRetained,
            childCount: node.childCount
        )
    }

    /// The most recent message on a topic, if it is still in the ring.
    ///
    /// Found through the node's `lastMessageID` and the ring's binary search, so opening a
    /// node costs no scan. An interior path segment nobody published to has no value, and
    /// neither does a topic whose messages have been evicted — the tree remembers the
    /// topic longer than the ring keeps its payloads.
    public func latestValue(at path: String) -> TopicLatestValue? {
        let levels = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let node = store.tree.node(at: levels), let messageID = node.lastMessageID else { return nil }
        guard let message = store.ring.message(withID: messageID) else { return nil }

        let formatted = PayloadFormatter.format(message.payload.prefix(512), limit: 512)
        return TopicLatestValue(
            messageID: message.id,
            timestamp: message.timestamp,
            format: message.payload.isEmpty ? .empty : formatted.format,
            preview: formatted.preview,
            byteCount: message.byteCount
        )
    }
}
