import PerchCore
import SwiftUI

/// A connection's lifecycle log: connects, drops, retries and their real reasons.
struct EventLogView: View {
    let model: AppModel
    let profileID: UUID

    private static let timeFormat = Date.FormatStyle(date: .omitted, time: .standard)
        .secondFraction(.fractional(3))

    var body: some View {
        let events = model.events(for: profileID)

        Group {
            if events.isEmpty {
                Placeholder(
                    icon: "clock.arrow.circlepath",
                    title: "No events yet",
                    detail: "Connect to see the connection log."
                )
            } else {
                Table(events.reversed()) {
                    TableColumn("Time") { event in
                        Text(event.timestamp.formatted(Self.timeFormat))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .width(110)

                    TableColumn("") { event in
                        Image(systemName: icon(for: event.severity))
                            .foregroundStyle(color(for: event.severity))
                            .help(String(describing: event.severity))
                    }
                    .width(24)

                    TableColumn("Event") { event in
                        Text(event.message).textSelection(.enabled)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if model.droppedEventCount(for: profileID) > 0 {
                        Text("\(model.droppedEventCount(for: profileID)) earlier events dropped")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .background(.quaternary.opacity(0.5))
                    }
                }
            }
        }
    }

    private func icon(for severity: ConnectionEvent.Severity) -> String {
        switch severity {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    private func color(for severity: ConnectionEvent.Severity) -> Color {
        switch severity {
        case .info: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}
