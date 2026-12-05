import PerchCore
import SwiftUI

/// The browsable topic namespace: one row per level, with its traffic and latest value.
///
/// Rows come from `TopicOutline`, which materializes only what the expansion set makes
/// visible, so a broker with 200 000 topics costs what is on screen.
struct TopicTreeView: View {
    let model: AppModel
    let profileID: UUID
    /// Selecting a node narrows the stream to that topic.
    @Binding var streamFilter: MessageFilter
    /// The topic whose history the main pane shows. The tree is too narrow for a chart.
    @Binding var selectedTopic: String?
    /// Which view the main pane is showing, so "Show History" can actually show it.
    @Binding var mainTab: MainTab
    @State private var expanded: Set<String> = []
    @State private var selection: String?
    @State private var search = ""
    @State private var pendingClear: String?
    @Environment(\.publishActions) private var publishActions

    private var outline: TopicOutline? {
        model.store(for: profileID).map { TopicOutline(store: $0) }
    }

    var body: some View {
        treeSection
    }

    private var treeSection: some View {
        VStack(spacing: 0) {
            // The header rides on the tree itself, so on macOS 26 the rows scroll under it.
            // Before that it stacks above the tree, which stops at its edge.
            tree
                .glassBar(edge: .top, fallback: .stacked()) { header }

            if outline?.isCapped == true {
                Label("Topic limit reached — new topics are counted but not listed",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(.quaternary.opacity(0.5))
            }
        }
        .frame(minHeight: 160)
        .onChange(of: selection) { _, path in
            // Selecting a node is a request to see its traffic.
            streamFilter.topicFilter = path ?? ""
            selectedTopic = path
        }
        .confirmationDialog(
            "Clear the retained value on this topic?",
            isPresented: Binding(get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } }),
            titleVisibility: .visible
        ) {
            Button("Clear Retained", role: .destructive) {
                if let topic = pendingClear {
                    Task { await model.clearRetained(topic: topic, on: profileID) }
                }
                pendingClear = nil
            }
            Button("Cancel", role: .cancel) { pendingClear = nil }
        } message: {
            // Say what it actually does: this changes state on the broker for everyone.
            Text("\(pendingClear ?? "") — publishes an empty retained message, so every future subscriber stops receiving the old value.")
        }
    }

    @ViewBuilder
    private var tree: some View {
        if let outline {
            let rows = outline.rows(expanded: expanded, search: search)
            if rows.isEmpty {
                Placeholder(
                    icon: search.isEmpty ? "list.bullet.indent" : "magnifyingglass",
                    title: search.isEmpty ? "No topics yet" : "No topics match",
                    detail: search.isEmpty ? "Topics appear as messages arrive." : "Try a shorter search."
                )
            } else {
                List(rows, selection: $selection) { row in
                    TopicRow(row: row, latest: outline.latestValue(at: row.path), expanded: $expanded)
                        .tag(row.path)
                        .contextMenu { menu(for: row) }
                }
                .listStyle(.inset)
                .environment(\.defaultMinListRowHeight, 26)
                // Space pauses the stream here too, as it does in the stream itself.
                .onKeyPress(.space) {
                    model.togglePause(profileID)
                    return .handled
                }
            }
        } else {
            Placeholder(
                icon: "list.bullet.indent",
                title: "Topic tree",
                detail: "Connect to a broker to browse topics."
            )
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            // The same field chrome as the stream's filters, so on macOS 26 this reads as
            // a search field over the tree rather than one more row.
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                TextField("Filter topics", text: $search)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .filterFieldChrome(maxWidth: .infinity)
            if let count = model.statistics(for: profileID)?.topicCount, count > 0 {
                Text("\(count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("\(count) distinct topics seen")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func menu(for row: TopicOutlineRow) -> some View {
        Button("Copy Topic") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.path, forType: .string)
        }
        Button("Filter Stream to This Topic") {
            streamFilter.topicFilter = row.path
        }
        Button("Filter Stream to This Subtree") {
            streamFilter.topicFilter = row.path + "/#"
        }
        Button("Chart This Topic") {
            selectedTopic = row.path
            streamFilter.topicFilter = row.path
            // Setting the topic without switching the pane left the user looking at the
            // stream, wondering what the menu item had done.
            mainTab = .history
        }

        Divider()
        Button("Publish to This Topic…") {
            model.setDraftTopic(row.path, for: profileID)
            publishActions?.open()
        }
        // Only commands that fit this node, so every item can be sent as it stands.
        let matches = model.commands(fitting: row.path, on: profileID)
        if !matches.isEmpty {
            Menu("Send") {
                ForEach(matches) { match in
                    Button(match.command.name) { publishActions?.sendCommand(match, profileID) }
                }
            }
            .disabled(!model.state(for: profileID).isConnected)
        }

        if row.isRetained {
            Divider()
            Button("Clear Retained Value…", role: .destructive) {
                pendingClear = row.path
            }
        }
    }
}

/// One outline row: disclosure, name, retained pin, latest value, count and rate.
struct TopicRow: View {
    let row: TopicOutlineRow
    let latest: TopicLatestValue?
    @Binding var expanded: Set<String>

    var body: some View {
        HStack(spacing: 4) {
            // Indentation and disclosure are drawn rather than nested, because the rows
            // are already a flat list built from the expansion set.
            Color.clear.frame(width: CGFloat(row.depth) * 12, height: 1)

            if row.isExpandable {
                Button {
                    if expanded.contains(row.path) { expanded.remove(row.path) } else { expanded.insert(row.path) }
                } label: {
                    Image(systemName: expanded.contains(row.path) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 12, height: 1)
            }

            Text(row.name.isEmpty ? "␀" : row.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.name.isEmpty ? "An empty topic level" : row.path)

            if row.isRetained {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
                    .help("Has a retained value")
            }

            if let latest {
                Text(latest.preview)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(latest.format == .binary ? .tertiary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if row.messagesPerSecond >= 0.1 {
                Text(String(format: "%.1f/s", row.messagesPerSecond))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            Text("\(row.messageCount)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .help("\(row.messageCount) messages at or beneath this level")
        }
    }
}
