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

    private static func count(_ value: UInt64) -> String {
        formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()
}
