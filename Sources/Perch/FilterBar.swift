import PerchCore
import SwiftUI

/// Stream controls: pause, topic filter, payload search, and the category filter menu.
///
/// The two text fields share one chrome so they read as a pair of inputs, and everything
/// that is merely *set* rather than typed — QoS, retained-only — lives behind a single
/// menu. An earlier bar put Q0, Q1, Q2 and a retained pin on the toolbar permanently, all
/// four lit, which made a bar that was filtering nothing the busiest thing in the window.
///
/// The bar draws no background of its own: attach it with `glassBar(edge: .top)` to the
/// pane it filters, which floats it over the stream on macOS 26 and puts it on the `.bar`
/// material before.
struct FilterBar: View {
    let model: AppModel
    let profileID: UUID
    @Binding var filter: MessageFilter
    /// How many rows the stream is showing, so the bar can say how much is hidden.
    let shownRowCount: Int
    let rowLimit: Int
    /// True when the filter could not search the whole history.
    let searchWasTruncated: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    model.togglePause(profileID)
                } label: {
                    Image(systemName: model.isPaused(profileID) ? "play.fill" : "pause.fill")
                }
                .help(model.isPaused(profileID) ? "Resume (Space)" : "Pause (Space)")

                topicField
                searchField
                categoryMenu

                Spacer(minLength: 8)

                if let statistics = model.statistics(for: profileID) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(TrafficSummary.text(for: statistics, rate: model.messagesPerSecond(for: profileID) ?? 0))
                        if let scope = TrafficSummary.filterText(
                            showing: shownRowCount,
                            of: statistics.messageCount,
                            rowLimit: rowLimit
                        ) {
                            Text(scope).foregroundStyle(.tertiary)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                }

                Button {
                    model.clearHistory(profileID)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Clear received messages (⇧⌘⌫)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if let error = filter.regexError {
                note(error, color: .orange)
            } else if searchWasTruncated {
                // Say so rather than implying the filter searched everything held.
                note("Only the most recent messages were searched", color: .secondary)
            }
        }
        .onReceive(of: .perchFocusSearch) { searchFocused = true }
    }

    // MARK: - Fields

    /// `#` is the MQTT multi-level wildcard, so it names this field without a word.
    private var topicField: some View {
        HStack(spacing: 4) {
            Image(systemName: "number")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Topic filter", text: $filter.topicFilter)
                .textFieldStyle(.plain)
                .font(.system(.callout, design: .monospaced))
            ClearButton(text: $filter.topicFilter)
        }
        .filterFieldChrome(maxWidth: 220)
        .help("Show only topics matching this filter, e.g. sensors/+/status")
    }

    private var searchField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Search payloads", text: $filter.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            ClearButton(text: $filter.searchText)
            Toggle(".*", isOn: $filter.usesRegex)
                .toggleStyle(.button)
                .controlSize(.mini)
                .font(.system(.caption2, design: .monospaced))
                .help("Treat the search as a regular expression")
        }
        .filterFieldChrome(maxWidth: 300)
    }

    /// Quiet until it is hiding something, then accented and carrying the count. The whole
    /// point of the menu is that the toolbar says nothing while nothing is filtered.
    private var categoryMenu: some View {
        let hidden = filter.hiddenCategoryCount

        return Menu {
            ForEach(QoS.allCases, id: \.self) { qos in
                Toggle("QoS \(qos.rawValue)", isOn: Binding(
                    get: { filter.allowedQoS.contains(qos) },
                    set: { isOn in
                        if isOn { filter.allowedQoS.insert(qos) } else { filter.allowedQoS.remove(qos) }
                    }
                ))
            }
            Divider()
            Toggle("Retained only", isOn: $filter.retainedOnly)
            if hidden > 0 {
                Divider()
                Button("Show Everything") { filter.showAllCategories() }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: hidden > 0
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
                if hidden > 0 {
                    Text("\(hidden)").font(.caption2).monospacedDigit()
                }
            }
            .foregroundStyle(hidden > 0 ? Color.accentColor : Color.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(hidden > 0
              ? "Filtering by message kind — \(hidden) hidden"
              : "Filter by QoS or retained")
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
    }
}

/// Clears a field, and takes up no room while the field is empty.
struct ClearButton: View {
    @Binding var text: String

    var body: some View {
        if !text.isEmpty {
            Button { text = "" } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Clear")
        }
    }
}

extension View {
    /// One chrome for both filter fields. They do different jobs — one matches topics, the
    /// other searches payloads — but they are the same kind of control, and giving them
    /// different borders made the bar look like a pile of unrelated widgets.
    func filterFieldChrome(maxWidth: CGFloat) -> some View {
        padding(.horizontal, 6)
            .padding(.vertical, 3)
            .glassField()
            .frame(maxWidth: maxWidth)
    }
}

extension Notification.Name {
    /// Posted by the Find command so ⌘F reaches whichever stream is showing.
    static let perchFocusSearch = Notification.Name("dev.fore.Perch.focusSearch")
}

extension View {
    func onReceive(of name: Notification.Name, perform action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: name)) { _ in action() }
    }
}
