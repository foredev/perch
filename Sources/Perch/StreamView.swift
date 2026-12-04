import PerchCore
import SwiftUI

/// The message stream: a virtualized table of everything received, newest first.
struct StreamView: View {
    let model: AppModel
    let profileID: UUID
    @Binding var filter: MessageFilter
    @Binding var selection: UInt64?
    /// Rows are rebuilt when the model's coalesced statistics change, not per message.
    let rows: [MessageRow]
    /// The selected message in full, for ⌘C. Already computed for the payload inspector.
    let selected: MessageDetail?
    /// Any message in full, for the row menu: right-clicking need not select first.
    let detail: (UInt64) -> MessageDetail?
    @Environment(\.subscriptionEditor) private var subscriptionEditor
    @Environment(\.publishActions) private var publishActions

    private static let timeFormat = Date.FormatStyle(date: .omitted, time: .standard)
        .secondFraction(.fractional(3))

    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("Time") { row in
                Text(row.timestamp.formatted(Self.timeFormat))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(105)

            TableColumn("Topic") { row in
                Text(row.topic).lineLimit(1).truncationMode(.middle)
            }
            .width(min: 160, ideal: 260)

            TableColumn("QoS") { row in
                Text("\(row.qos.rawValue)").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(36)

            TableColumn("R") { row in
                if row.retained {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(.orange)
                        .help("Retained")
                }
            }
            .width(20)

            TableColumn("Size") { row in
                Text(ByteCountFormatStyle(style: .memory, allowedUnits: .all, spellsOutZero: false)
                    .format(Int64(row.byteCount)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(64)

            TableColumn("Payload") { row in
                Text(row.preview)
                    .lineLimit(1)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(row.format == .binary ? .secondary : .primary)
            }
        }
        .tableStyle(.inset)
        .font(.callout)
        // A closure rather than .copyable: it runs when the user copies, so a megabyte
        // payload is not re-encoded on every redraw. It also lights up Edit ▸ Copy
        // whenever the table has focus, with no menu command of our own.
        .contextMenu(forSelectionType: UInt64.self) { ids in
            if let id = ids.first, let message = detail(id) {
                Button("Copy Payload") { Pasteboard.copy(message.copyablePayload) }
                Button("Copy Topic") { Pasteboard.copy(message.topic) }
                Button("Copy as JSON") { Pasteboard.copy(MessageJSON.encode(message)) }
                Divider()
                Button("Resend") { publishActions?.resend(message, profileID) }
                    .disabled(!model.state(for: profileID).isConnected)
                Button("Edit and Resend…") {
                    model.loadResend(message, for: profileID)
                    publishActions?.open()
                }
            }
        }
        .onKeyPress(.space) {
            model.togglePause(profileID)
            return .handled
        }
        .onCopyCommand {
            guard let selected else { return [] }
            return [NSItemProvider(object: MessageJSON.encode(selected) as NSString)]
        }
        .overlay {
            if rows.isEmpty {
                emptyState
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if filter.isActive {
            Placeholder(
                icon: "line.3.horizontal.decrease.circle",
                title: "No messages match",
                detail: "\(model.statistics(for: profileID)?.messageCount ?? 0) held · adjust or clear the filter."
            )
        } else if model.state(for: profileID).isConnected, model.subscriptionsToApply(for: profileID).isEmpty {
            // Connected but asking for nothing: say so, and offer the fix right here,
            // where the person is looking for messages.
            if model.profiles.first(where: { $0.id == profileID })?.subscriptions.isEmpty == false {
                Placeholder(
                    icon: "pause.circle",
                    title: "All subscriptions are paused",
                    detail: "Resume one in the sidebar to start receiving messages."
                )
            } else {
                Placeholder(
                    icon: "plus.bubble",
                    title: "Not subscribed to anything",
                    detail: "Subscribe to a topic to start receiving messages.",
                    action: subscriptionEditor.map { editor in ("Add Subscription…", { editor() }) }
                )
            }
        } else if model.state(for: profileID).isConnected {
            Placeholder(icon: "waveform", title: "Waiting for messages", detail: "Subscribed and listening.")
        } else {
            Placeholder(icon: "waveform", title: "No messages", detail: "Connect to start receiving.")
        }
    }
}
