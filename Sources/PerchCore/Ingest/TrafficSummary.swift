import Foundation

/// The one-line traffic summary shown under a connected broker's name.
///
/// In PerchCore rather than in the view so its wording and edge cases are testable
/// without a screen: rounding, pluralisation, and — the ones that matter — dropped
/// messages and a capped topic tree being stated rather than quietly hidden.
public enum TrafficSummary {
    public static func text(for statistics: IngestStatistics, rate: Double) -> String {
        guard statistics.totalIngested > 0 else { return "Connected, no messages yet" }

        var parts = ["\(count(statistics.totalIngested)) \(statistics.totalIngested == 1 ? "msg" : "msgs")"]

        // Below a tenth of a message per second, "0.0/s" beside a rising count reads as a
        // bug rather than as a trickle.
        if rate >= 0.1 {
            parts.append(rate >= 100 ? "\(count(UInt64(rate.rounded())))/s" : String(format: "%.1f/s", rate))
        }
        if statistics.droppedCount > 0 {
            parts.append("\(count(statistics.droppedCount)) dropped")
        }
        if statistics.isTreeCapped {
            parts.append("topic limit reached")
        }
        return parts.joined(separator: " · ")
    }

    /// How much of the held history the stream is currently showing, or nil when the
    /// answer is "all of it".
    ///
    /// A bare row count is ambiguous: 4 rows out of 4 received and 4 out of 60 000 mean
    /// very different things.
    public static func filterText(showing shown: Int, of held: Int, rowLimit: Int? = nil) -> String? {
        guard held > 0 else { return nil }
        if let rowLimit, shown >= rowLimit, held > shown {
            return "newest \(count(UInt64(shown))) of \(count(UInt64(held)))"
        }
        guard shown < held else { return nil }
        guard shown > 0 else { return "no matches in \(count(UInt64(held)))" }
        return "\(count(UInt64(shown))) of \(count(UInt64(held)))"
    }

    private static func count(_ value: UInt64) -> String {
        formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()
}
