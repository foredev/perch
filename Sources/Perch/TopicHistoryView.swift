import Charts
import PerchCore
import SwiftUI

/// The selected topic's recent values: a chart when they are numeric, and always a list.
struct TopicHistoryView: View {
    let model: AppModel
    let profileID: UUID
    let topic: String
    @State private var path: String?
    @State private var pathsForTopic: String?

    private static let timeFormat = Date.FormatStyle(date: .omitted, time: .standard)

    private var history: TopicHistory? {
        model.store(for: profileID).map { TopicHistory(store: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let history {
                let paths = history.plottablePaths(forTopic: topic)
                let series = paths.isEmpty ? nil : history.series(forTopic: topic, path: effectivePath(paths))
                let messages = history.messages(forTopic: topic)

                header(paths: paths, series: series)
                Divider()

                if let series, !series.isEmpty {
                    chart(series)
                    Divider()
                }

                valueList(messages)
            } else {
                Placeholder(icon: "chart.xyaxis.line", title: "Not connected", detail: "Connect to see history.")
            }
        }
        // A topic change must not keep the previous topic's field selected.
        .onChange(of: topic) { _, _ in
            path = nil
            pathsForTopic = nil
        }
    }

    private func header(paths: [String], series: NumericSeries?) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(topic)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let latest = series?.latest {
                    Text(format(latest.value))
                        .font(.title3)
                        .monospacedDigit()
                } else if paths.isEmpty {
                    Text("No numeric values")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if paths.count > 1 {
                Picker("Field", selection: Binding(
                    get: { effectivePath(paths) },
                    set: { path = $0 }
                )) {
                    ForEach(paths, id: \.self) { candidate in
                        Text(candidate == NumericValue.wholePayloadPath ? "value" : candidate)
                            .tag(Optional(candidate))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
                .help("Which numeric field to plot")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func chart(_ series: NumericSeries) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Chart(series.points) { point in
                LineMark(x: .value("Time", point.time), y: .value("Value", point.value))
                    .interpolationMethod(.monotone)
                AreaMark(x: .value("Time", point.time), y: .value("Value", point.value))
                    .foregroundStyle(.linearGradient(
                        colors: [.accentColor.opacity(0.25), .accentColor.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
            }
            .chartYScale(domain: series.minimum...series.maximum)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
            .frame(height: 120)
            .padding(.horizontal, 10)
            .padding(.top, 4)

            HStack(spacing: 8) {
                Text("\(series.points.count) points")
                if series.isDownsampled {
                    Text("thinned to fit").foregroundStyle(.tertiary)
                }
                if series.skippedCount > 0 {
                    // Say it rather than quietly plotting a partial series.
                    Text("\(series.skippedCount) without this field").foregroundStyle(.tertiary)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
        }
    }

    private func valueList(_ messages: [Message]) -> some View {
        Table(messages.map { message in
            HistoryRow(
                id: message.id,
                time: message.timestamp,
                preview: PayloadFormatter.format(message.payload.prefix(256), limit: 256).preview,
                byteCount: message.byteCount,
                retained: message.retained
            )
        }) {
            TableColumn("Time") { row in
                Text(row.time.formatted(Self.timeFormat))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(90)

            TableColumn("Value") { row in
                Text(row.preview)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
            }

            TableColumn("") { row in
                if row.retained {
                    Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.orange)
                }
            }
            .width(16)
        }
        .tableStyle(.inset)
    }

    /// Falls back to the first offered path, so a chart appears without the user choosing.
    private func effectivePath(_ paths: [String]) -> String? {
        if let path, paths.contains(path) { return path }
        return paths.first
    }

    private func format(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15
            ? String(Int(value))
            : String(format: "%.4g", value)
    }

    struct HistoryRow: Identifiable {
        let id: UInt64
        let time: Date
        let preview: String
        let byteCount: Int
        let retained: Bool
    }
}
