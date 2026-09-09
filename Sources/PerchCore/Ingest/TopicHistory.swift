import Foundation

/// One plotted point.
public struct SeriesPoint: Sendable, Equatable, Identifiable {
    public var id: UInt64 { messageID }
    public let messageID: UInt64
    public let time: Date
    public let value: Double
}

/// A topic's numeric values over time, ready to plot.
public struct NumericSeries: Sendable, Equatable {
    public let path: String?
    public let points: [SeriesPoint]
    /// Messages that were examined but had no value at this path.
    public let skippedCount: Int
    public let isDownsampled: Bool

    public var isEmpty: Bool { points.isEmpty }

    /// Axis bounds. A series whose values are all identical is padded, because a
    /// zero-height axis draws nothing.
    public var minimum: Double {
        guard let low = points.map(\.value).min(), let high = points.map(\.value).max() else { return 0 }
        return low == high ? low - max(abs(low) * 0.05, 0.5) : low
    }

    public var maximum: Double {
        guard let low = points.map(\.value).min(), let high = points.map(\.value).max() else { return 1 }
        return low == high ? high + max(abs(high) * 0.05, 0.5) : high
    }

    public var latest: SeriesPoint? { points.last }
}

/// Reads one topic's recent messages, and their numeric values, out of the ring.
///
/// History is a view of what is already held rather than a second copy: nothing extra is
/// stored per topic. The cost is that a rare topic must be found by scanning, so the scan
/// has an explicit budget — without one, plotting a topic with a single message in a full
/// ring would walk a quarter of a million messages every frame.
public struct TopicHistory: Sendable {
    public let store: MessageStore
    /// How many of the topic's messages to return at most.
    public let messageLimit: Int
    /// How many messages to examine while looking for them.
    public let scanBudget: Int
    /// How many points a plotted series may contain.
    public let pointLimit: Int

    public init(
        store: MessageStore,
        messageLimit: Int = 2_000,
        scanBudget: Int = 50_000,
        pointLimit: Int = 1_000
    ) {
        self.store = store
        self.messageLimit = max(1, messageLimit)
        self.scanBudget = max(1, scanBudget)
        self.pointLimit = max(2, pointLimit)
    }

    /// Newest first, like the stream.
    public func messages(forTopic topic: String) -> [Message] {
        var found: [Message] = []
        found.reserveCapacity(min(messageLimit, 64))

        for message in store.ring.mostRecent(scanBudget) {
            guard found.count < messageLimit else { break }
            if store.topicIndex.topic(for: message.topicID) == topic {
                found.append(message)
            }
        }
        return found
    }

    /// Chronological, for plotting.
    public func series(forTopic topic: String, path: String?) -> NumericSeries {
        var points: [SeriesPoint] = []
        var skipped = 0

        for message in messages(forTopic: topic).reversed() {
            if let value = NumericValue.extract(from: message.payload, path: path) {
                points.append(SeriesPoint(messageID: message.id, time: message.timestamp, value: value))
            } else {
                // A fleet that changes payload shape mid-stream should thin the chart, not
                // break it.
                skipped += 1
            }
        }

        let downsampled = points.count > pointLimit
        return NumericSeries(
            path: path,
            points: downsampled ? TopicHistory.downsample(points, to: pointLimit) : points,
            skippedCount: skipped,
            isDownsampled: downsampled
        )
    }

    /// Numeric paths seen in this topic's recent messages, newest shapes first.
    public func plottablePaths(forTopic topic: String, sampling: Int = 20) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []

        for message in messages(forTopic: topic).prefix(sampling) {
            for path in NumericValue.numericPaths(in: message.payload) where !seen.contains(path) {
                seen.insert(path)
                ordered.append(path)
            }
        }
        return ordered
    }

    /// Evenly thins a series while keeping its first and last point, because the ends
    /// carry the trend.
    static func downsample(_ points: [SeriesPoint], to limit: Int) -> [SeriesPoint] {
        guard points.count > limit, limit >= 2 else { return points }

        var thinned: [SeriesPoint] = [points[0]]
        let interior = limit - 2
        if interior > 0 {
            let step = Double(points.count - 2) / Double(interior)
            for index in 0..<interior {
                let position = 1 + Int((Double(index) + 0.5) * step)
                thinned.append(points[min(position, points.count - 2)])
            }
        }
        thinned.append(points[points.count - 1])
        return thinned
    }
}
