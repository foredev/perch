import PerchCore
import SwiftUI

/// Which view fills the main pane. Outside MessagePane so RootView and the topic tree can
/// drive it.
enum MainTab: String, CaseIterable, Identifiable {
    case messages, history, events, publish

    var id: String { rawValue }

    var label: String {
        switch self {
        case .messages: "Messages"
        case .history: "History"
        case .events: "Events"
        case .publish: "Publish"
        }
    }
}

/// The main pane: filter bar, message stream, and the selected message's payload —
/// or the event log, or the publish panel.
///
/// Rows are rebuilt when the model's coalesced figures change, once per frame at most,
/// never per message.
struct MessagePane: View {
    let model: AppModel
    let profileID: UUID
    /// For the payload pane's height, which is saved with the rest of the window layout.
    @Binding var layout: LayoutState
    /// Payload height when the current divider drag began.
    @State private var dragStartHeight: Double?
    /// Owned by RootView so the topic tree can narrow the stream.
    @Binding var filter: MessageFilter
    /// The topic selected in the tree, whose history this pane can show.
    @Binding var selectedTopic: String?
    /// Owned by RootView so the tree's "Show History" can actually switch to it.
    @Binding var tab: Tab
    @State private var selection: UInt64?

    private static let rowLimit = 2_000

    typealias Tab = MainTab


    private var stream: MessageStream? {
        guard let store = model.store(for: profileID) else { return nil }
        return MessageStream(store: store, filter: effectiveFilter, rowLimit: Self.rowLimit)
    }

    /// The user's filter plus the profile's muted subscriptions. Kept separate from the
    /// bound filter so muting does not appear as something the user typed.
    private var effectiveFilter: MessageFilter {
        var effective = filter
        let subscriptions = model.profiles.first { $0.id == profileID }?.subscriptions ?? []
        effective.mutedFilters = subscriptions.filter(\.isMuted).map(\.filter)
        effective.audibleFilters = subscriptions.filter { !$0.isMuted }.map(\.filter)
        return effective
    }

    var body: some View {
        VStack(spacing: 0) {
            let rows = tab == .messages ? (stream?.rows() ?? []) : []

            if tab == .messages {
                FilterBar(
                    model: model,
                    profileID: profileID,
                    filter: $filter,
                    shownRowCount: rows.count,
                    rowLimit: Self.rowLimit,
                    searchWasTruncated: stream?.searchWasTruncated ?? false
                )
                Divider()
            }

            switch tab {
            case .history:
                if let topic = selectedTopic, !topic.isEmpty {
                    TopicHistoryView(model: model, profileID: profileID, topic: topic)
                } else {
                    Placeholder(
                        icon: "chart.xyaxis.line",
                        title: "No topic selected",
                        detail: "Pick a topic in the tree to see its values over time."
                    )
                }
            case .events:
                EventLogView(model: model, profileID: profileID)
            case .publish:
                PublishPanel(model: model, profileID: profileID)
            case .messages:
                messages(rows: rows)
            }
        }
        .safeAreaInset(edge: .bottom) { tabBar }
        // Selecting a message that has since been evicted would show a stale payload.
        .onChange(of: model.statistics(for: profileID)?.droppedCount) { _, _ in
            if let selection, stream?.detail(for: selection) == nil {
                self.selection = nil
            }
        }
    }

    @ViewBuilder
    private func messages(rows: [MessageRow]) -> some View {
        if let stream {
            let detail = selection.flatMap { stream.detail(for: $0) }
            // A hand-rolled split rather than VSplitView, which sizes its panes itself and
            // cannot be told where its divider was last left.
            GeometryReader { pane in
                let available = pane.size.height
                VStack(spacing: 0) {
                    StreamView(
                        model: model,
                        profileID: profileID,
                        filter: $filter,
                        selection: $selection,
                        rows: rows,
                        selected: detail,
                        detail: { stream.detail(for: $0) }
                    )
                    .frame(maxHeight: .infinity)

                    PaneDivider(
                        axis: .vertical,
                        onChanged: { translation in
                            let start = dragStartHeight ?? layout.payloadHeight(fitting: available)
                            dragStartHeight = start
                            // Dragging up makes the payload pane taller.
                            layout.resizePayload(to: start - translation, available: available)
                        },
                        onEnded: { dragStartHeight = nil }
                    )

                    Group {
                        if let detail {
                            PayloadView(detail: detail)
                        } else {
                            Placeholder(
                                icon: "hand.point.up.left",
                                title: "No message selected",
                                detail: rows.isEmpty ? "Nothing to inspect yet." : "Select a message to see its payload."
                            )
                        }
                    }
                    .frame(height: layout.payloadHeight(fitting: available))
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

    private var tabBar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 330)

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
}
