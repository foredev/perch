import PerchCore
import SwiftUI

/// Broker list with live connection state, plus the selected profile's subscriptions.
struct ConnectionsSidebar: View {
    let model: AppModel
    @Binding var editing: EditorTarget?

    var body: some View {
        List(selection: Binding(
            get: { model.selectedProfileID },
            // Only ever accept a broker's id. Rows further down the list carry their own
            // identifiers, and a stray one here deselected the broker and blanked the
            // whole window.
            set: { candidate in
                guard let candidate, model.profiles.contains(where: { $0.id == candidate }) else { return }
                model.selectedProfileID = candidate
            }
        )) {
            Section("Connections") {
                if model.profiles.isEmpty {
                    Text("No brokers yet").foregroundStyle(.secondary)
                }
                ForEach(model.profiles) { profile in
                    BrokerRow(model: model, profile: profile)
                        .tag(profile.id)
                        .contextMenu {
                            Button("Edit…") { editing = .existing(profile) }
                            Button(model.state(for: profile.id).isConnected ? "Disconnect" : "Connect") {
                                Task { await toggle(profile.id) }
                            }
                            Divider()
                            Button("Delete", role: .destructive) { try? model.delete(profile.id) }
                        }
                }
            }

            if let profile = model.selectedProfile {
                Section("Subscriptions") {
                    if profile.subscriptions.isEmpty {
                        Text("No subscriptions yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(profile.subscriptions) { subscription in
                        SubscriptionRow(model: model, profileID: profile.id, subscription: subscription)
                    }
                    SubscriptionField(model: model, profileID: profile.id)
                }
                // Subscriptions are not selectable: they are controls, not destinations,
                // and letting the list select them stole the broker's selection.
                .selectionDisabled()
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    editing = .new
                } label: {
                    Label("Add Broker", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .help("Add a broker")
                Spacer()
            }
            .padding(8)
            .background(.bar)
        }
    }

    private func toggle(_ id: UUID) async {
        await model.toggleConnection(id)
    }
}

/// One broker row: a state dot, its name and address, and a connect toggle on hover.
struct BrokerRow: View {
    let model: AppModel
    let profile: BrokerProfile
    @State private var isHovering = false

    var body: some View {
        let state = model.state(for: profile.id)

        HStack(spacing: 7) {
            StateDot(state: state)
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name).lineLimit(1)
                Text(statusText(state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if isHovering || state.isBusy {
                Button {
                    Task { await model.toggleConnection(profile.id) }
                } label: {
                    Image(systemName: state.isConnected ? "stop.circle" : "play.circle")
                }
                .buttonStyle(.plain)
                .help(state.isConnected ? "Disconnect" : "Connect")
            }
        }
        .onHover { isHovering = $0 }
    }

    private func statusText(_ state: ConnectionState) -> String {
        switch state {
        case .disconnected: profile.displayAddress
        case .connecting: "Connecting…"
        case .connected:
            // While connected, traffic is more informative than the address.
            trafficText ?? "Connected"
        case let .reconnecting(attempt, delay): "Reconnecting in \(Int(delay.rounded()))s · attempt \(attempt)"
        case let .failed(reason): reason
        }
    }

    /// Formatting lives in PerchCore's TrafficSummary so it is tested without a screen.
    private var trafficText: String? {
        guard let statistics = model.statistics(for: profile.id) else { return nil }
        return TrafficSummary.text(for: statistics, rate: model.messagesPerSecond(for: profile.id) ?? 0)
    }
}

struct StateDot: View {
    let state: ConnectionState

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay {
                if state.isBusy {
                    Circle().stroke(color.opacity(0.4), lineWidth: 3).scaleEffect(1.8)
                }
            }
            .help(String(describing: state))
    }

    private var color: Color {
        switch state {
        case .disconnected: .secondary
        case .connecting, .reconnecting: .orange
        case .connected: .green
        case .failed: .red
        }
    }
}

/// One subscription: colour dot, filter, QoS, and a menu to mute or remove it.
struct SubscriptionRow: View {
    let model: AppModel
    let profileID: UUID
    let subscription: Subscription
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(subscription.isMuted ? Color.secondary.opacity(0.4) : Color.accentColor)
                .frame(width: 7, height: 7)
            Text(subscription.filter)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(subscription.isMuted ? .secondary : .primary)
                .help(subscription.isMuted
                      ? "Muted: still subscribed, hidden from the message stream"
                      : subscription.filter)
            Spacer(minLength: 4)
            if isHovering {
                Button {
                    try? model.setSubscriptionMuted(!subscription.isMuted, id: subscription.id, on: profileID)
                } label: {
                    Image(systemName: subscription.isMuted ? "speaker.slash" : "speaker.wave.2")
                }
                .buttonStyle(.plain)
                .help(subscription.isMuted ? "Unmute" : "Mute — keep subscribed but hide from the stream")

                Button {
                    try? model.deleteSubscription(subscription.id, on: profileID)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .help("Unsubscribe and remove")
            }
            Text("\(subscription.qos.rawValue)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .help("QoS \(subscription.qos.rawValue)")
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(subscription.isMuted ? "Unmute" : "Mute") {
                try? model.setSubscriptionMuted(!subscription.isMuted, id: subscription.id, on: profileID)
            }
            Menu("QoS") {
                ForEach(QoS.allCases, id: \.self) { qos in
                    Button("\(qos.rawValue)") {
                        var updated = subscription
                        updated.qos = qos
                        try? model.updateSubscription(updated, on: profileID)
                    }
                }
            }
            Divider()
            Button("Unsubscribe", role: .destructive) {
                try? model.deleteSubscription(subscription.id, on: profileID)
            }
        }
    }
}

/// Adds a subscription. Inline in the list rather than behind a sheet: subscribing is the
/// main thing a person does with an MQTT client, so it should cost one field and Return.
struct SubscriptionField: View {
    let model: AppModel
    let profileID: UUID
    @State private var filter = ""
    @State private var qos: QoS = .atMostOnce
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Add filter, e.g. fore/tele/#", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.system(.callout, design: .monospaced))
                    .focused($focused)
                    .onSubmit(add)
                Picker("", selection: $qos) {
                    ForEach(QoS.allCases, id: \.self) { level in
                        Text("Q\(level.rawValue)").tag(level)
                    }
                }
                .labelsHidden()
                .frame(width: 58)
                .help("Quality of service to request")
                Button(action: add) {
                    Image(systemName: "return")
                }
                .buttonStyle(.plain)
                .disabled(filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Subscribe")
            }
            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func add() {
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try model.addSubscription(filter: trimmed, qos: qos, on: profileID)
            filter = ""
            error = nil
            // Keep focus: adding several filters in a row is the common case.
            focused = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// What the editor sheet is editing, if anything.
enum EditorTarget: Identifiable {
    case new
    case existing(BrokerProfile)

    var id: String {
        switch self {
        case .new: "new"
        case let .existing(profile): profile.id.uuidString
        }
    }

    var profile: BrokerProfile? {
        switch self {
        case .new: nil
        case let .existing(profile): profile
        }
    }
}
