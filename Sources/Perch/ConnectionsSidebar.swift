import PerchCore
import SwiftUI

/// Broker list with live connection state, plus the selected profile's subscriptions.
struct ConnectionsSidebar: View {
    let model: AppModel
    @Binding var editing: EditorTarget?

    var body: some View {
        List(selection: Binding(
            get: { model.selectedProfileID },
            set: { model.selectedProfileID = $0 }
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
                        Text("No subscriptions").foregroundStyle(.secondary)
                    }
                    ForEach(profile.subscriptions) { subscription in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(subscription.isMuted ? Color.secondary : Color.accentColor)
                                .frame(width: 7, height: 7)
                            Text(subscription.filter).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text("\(subscription.qos.rawValue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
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
