import PerchCore
import SwiftUI

/// The main pane: filter bar, message stream, and the selected message's payload.
///
/// Rows are rebuilt when the model's coalesced figures change — once per frame at most —
/// never per message.
struct MessagePane: View {
    let model: AppModel
    let profileID: UUID
    /// Owned by RootView so the topic tree can narrow the stream.
    @Binding var filter: MessageFilter
    @State private var selection: UInt64?
    @State private var showEvents = false

    private var stream: MessageStream? {
        guard let store = model.store(for: profileID) else { return nil }
        return MessageStream(store: store, filter: filter, rowLimit: Self.rowLimit)
    }

    private static let rowLimit = 2_000

    var body: some View {
        VStack(spacing: 0) {
            let rows = showEvents ? [] : (stream?.rows() ?? [])
            FilterBar(
                model: model,
                profileID: profileID,
                filter: $filter,
                shownRowCount: rows.count,
                rowLimit: Self.rowLimit
            )
            Divider()

            if showEvents {
                EventLogView(model: model, profileID: profileID)
            } else if let stream {
                VSplitView {
                    StreamView(
                        model: model,
                        profileID: profileID,
                        filter: $filter,
                        selection: $selection,
                        rows: rows
                    )
                    .frame(minHeight: 160)

                    if let selection, let detail = stream.detail(for: selection) {
                        PayloadView(detail: detail)
                            .frame(minHeight: 140)
                    } else {
                        Placeholder(
                            icon: "hand.point.up.left",
                            title: "No message selected",
                            detail: rows.isEmpty ? "Nothing to inspect yet." : "Select a message to see its payload."
                        )
                        .frame(minHeight: 140)
                    }
                }
            } else {
                Placeholder(
                    icon: "waveform",
                    title: "Not connected",
                    detail: "Connect to this broker to receive messages (⌘K)."
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                Picker("", selection: $showEvents) {
                    Text("Messages").tag(false)
                    Text("Events").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 180)

                if let dropped = model.statistics(for: profileID)?.droppedCount, dropped > 0 {
                    Label("\(dropped) messages dropped — history is bounded", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.bar)
        }
        // Selecting a message that has since been evicted would show a stale payload.
        .onChange(of: model.statistics(for: profileID)?.droppedCount) { _, _ in
            if let selection, stream?.detail(for: selection) == nil {
                self.selection = nil
            }
        }
    }
}
