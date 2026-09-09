import PerchCore
import SwiftUI

/// Stream controls: pause, topic filter, payload search, QoS and retained toggles.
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

                // An example as the prompt reads like an applied filter; name the field.
                TextField("Topic filter", text: $filter.topicFilter, prompt: Text("Topic filter"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .font(.system(.callout, design: .monospaced))

                HStack(spacing: 2) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search payloads", text: $filter.searchText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                    if !filter.searchText.isEmpty {
                        Button { filter.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    Toggle(".*", isOn: $filter.usesRegex)
                        .toggleStyle(.button)
                        .font(.system(.caption, design: .monospaced))
                        .help("Treat the search as a regular expression")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .frame(maxWidth: 300)

                ForEach(QoS.allCases, id: \.self) { qos in
                    Toggle("Q\(qos.rawValue)", isOn: Binding(
                        get: { filter.allowedQoS.contains(qos) },
                        set: { isOn in
                            if isOn { filter.allowedQoS.insert(qos) } else { filter.allowedQoS.remove(qos) }
                        }
                    ))
                    .toggleStyle(.button)
                    .font(.caption)
                    .help("Show QoS \(qos.rawValue) messages")
                }

                Toggle(isOn: $filter.retainedOnly) {
                    Image(systemName: "pin")
                }
                .toggleStyle(.button)
                .help("Retained messages only")

                Spacer()

                if let statistics = model.statistics(for: profileID) {
                    VStack(alignment: .trailing, spacing: 0) {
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
                }

                Button {
                    model.clearHistory(profileID)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Clear received messages (⌘⌫)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if let error = filter.regexError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            } else if searchWasTruncated {
                // Say so rather than implying the filter searched everything held.
                Text("Only the most recent messages were searched")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
            }
        }
        .background(.bar)
        .onReceive(of: .perchFocusSearch) { searchFocused = true }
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
