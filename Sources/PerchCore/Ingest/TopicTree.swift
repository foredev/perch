import Foundation

/// One node in the topic namespace: a level of a topic, with the traffic beneath it.
public struct TopicNodeSnapshot: Sendable, Identifiable, Equatable {
    public let id: String
    /// This level's name only, e.g. `unit-7`.
    public let name: String
    /// Full topic path to this node.
    public let path: String
    public let messageCount: UInt64
    public let byteCount: UInt64
    public let lastMessageID: UInt64?
    public let isRetained: Bool
    public let messagesPerSecond: Double
    public let childCount: Int
}

/// The topic namespace as a tree, with counts, rates and retained flags per node.
///
/// Counts accumulate at every level, so a parent shows the traffic beneath it — the thing
/// that makes the tree worth having when a broker carries thousands of topics.
public final class TopicTree: @unchecked Sendable {
    /// Beyond this many nodes, messages still count against existing nodes but no new
    /// nodes are created: one misbehaving publisher inventing topics must not exhaust
    /// memory.
    public let nodeCap: Int

    private final class Node {
        let name: String
        let path: String
        var children: [String: Node] = [:]
        var messageCount: UInt64 = 0
        var byteCount: UInt64 = 0
        var lastMessageID: UInt64?
        var isRetained = false
        var rate = RateMeter()

        init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    private var roots: [String: Node] = [:]
    private var nodes = 0
    private var capped = false
    private let lock = NSLock()

    public init(nodeCap: Int = 200_000) {
        self.nodeCap = max(1, nodeCap)
    }

    public func record(topic: String, messageID: UInt64, retained: Bool, byteCount: Int, at time: Date) {
        // MQTT treats an empty level as a level, so "a//b" is three levels and "/a" is two.
        let levels = topic.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !levels.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        var parentPath = ""
        var path: [Node] = []
        var missing = false

        for (depth, level) in levels.enumerated() {
            let fullPath = depth == 0 ? level : parentPath + "/" + level
            let existing = depth == 0 ? roots[level] : path[depth - 1].children[level]

            let node: Node
            if let existing {
                node = existing
            } else if nodes < nodeCap {
                node = Node(name: level, path: fullPath)
                nodes += 1
                if depth == 0 {
                    roots[level] = node
                } else {
                    path[depth - 1].children[level] = node
                }
            } else {
                capped = true
                missing = true
                break
            }

            path.append(node)
            parentPath = fullPath
        }
        // Count against whatever part of the path exists; a capped tree still reports
        // traffic on the nodes it already has.
        for (depth, node) in path.enumerated() {
            node.messageCount += 1
            node.byteCount += UInt64(byteCount)
            node.rate.record(at: time)
            let isLeaf = !missing && depth == path.count - 1
            if isLeaf {
                node.lastMessageID = messageID
                if retained {
                    // An empty retained payload is how a retained value is cleared.
                    node.isRetained = byteCount > 0
                }
            }
        }
    }

    public var nodeCount: Int {
        lock.withLock { nodes }
    }

    public var isCapped: Bool {
        lock.withLock { capped }
    }

    /// `asOf` is the moment rates are evaluated at. A parameter rather than `Date()`
    /// inside, so a snapshot is reproducible and rates are testable by arithmetic.
    public func node(at levels: [String], asOf now: Date = Date()) -> TopicNodeSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let node = findLocked(levels) else { return nil }
        return snapshotLocked(node, asOf: now)
    }

    /// Children of a node, sorted by name so the outline does not reshuffle as traffic
    /// arrives.
    public func children(at levels: [String], asOf now: Date = Date()) -> [TopicNodeSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        let container: [String: Node]
        if levels.isEmpty {
            container = roots
        } else if let node = findLocked(levels) {
            container = node.children
        } else {
            return []
        }
        return container.values
            .sorted { $0.name < $1.name }
            .map { snapshotLocked($0, asOf: now) }
    }

    /// Marks a topic as no longer retained.
    ///
    /// Needed because a broker forwarding a live publish to an existing subscriber strips
    /// the retain flag (MQTT 3.1.1 §3.3.1.3), so the zero-byte message that clears a
    /// retained value arrives looking like an ordinary empty publish. When Perch is the
    /// one clearing it, it knows better than the flag on the wire.
    public func clearRetainedFlag(topic: String) {
        let levels = topic.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        lock.lock()
        defer { lock.unlock() }
        findLocked(levels)?.isRetained = false
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        roots.removeAll()
        nodes = 0
        capped = false
    }

    private func findLocked(_ levels: [String]) -> Node? {
        guard let first = levels.first, var node = roots[first] else { return nil }
        for level in levels.dropFirst() {
            guard let next = node.children[level] else { return nil }
            node = next
        }
        return node
    }

    private func snapshotLocked(_ node: Node, asOf now: Date) -> TopicNodeSnapshot {
        TopicNodeSnapshot(
            id: node.path,
            name: node.name,
            path: node.path,
            messageCount: node.messageCount,
            byteCount: node.byteCount,
            lastMessageID: node.lastMessageID,
            isRetained: node.isRetained,
            messagesPerSecond: node.rate.rate(at: now),
            childCount: node.children.count
        )
    }
}
