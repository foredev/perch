import PerchCore
import SwiftUI

/// Adds a subscription to a broker, or edits one. A sheet with a Subscribe button rather
/// than a field in the sidebar: the inline field subscribed only on Return, said nothing
/// about it, and left a typed filter looking like a subscription that was not there.
struct SubscribeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel
    let profileID: UUID
    /// The subscription being edited, or nil to add one.
    let existing: Subscription?

    @State private var filter: String
    @State private var qos: QoS
    @State private var error: String?
    @FocusState private var filterFocused: Bool

    init(model: AppModel, profileID: UUID, existing: Subscription? = nil) {
        self.model = model
        self.profileID = profileID
        self.existing = existing
        _filter = State(initialValue: existing?.filter ?? "")
        _qos = State(initialValue: existing?.qos ?? .atMostOnce)
    }

    private var trimmed: String { filter.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Topic filter", text: $filter, prompt: Text("sensors/#"))
                        .font(.system(.body, design: .monospaced))
                        .focused($filterFocused)
                        .onSubmit(subscribe)
                        .onChange(of: filter) { error = nil }
                    Picker("QoS", selection: $qos) {
                        ForEach(QoS.allCases, id: \.self) { level in
                            Text("\(level.rawValue)").tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        Text("# matches everything below a level, + matches exactly one level. sensors/# receives sensors/kitchen/temp; sensors/+/temp receives sensors/kitchen/temp but not sensors/kitchen/temp/raw.")
                            .foregroundStyle(.secondary)
                        if existing?.isPaused == true {
                            Text("This subscription is paused. Saving keeps it paused.")
                                .foregroundStyle(.secondary)
                        } else if !isConnected {
                            Text("Perch subscribes as soon as this broker connects.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if existing == nil {
                    Button("Everything (#)") {
                        filter = "#"
                        subscribe()
                    }
                    .help("Subscribe to every topic on this broker")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Subscribe" : "Save", action: subscribe)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 420)
        .onAppear { filterFocused = true }
    }

    private var isConnected: Bool { model.state(for: profileID).isConnected }

    private func subscribe() {
        guard !trimmed.isEmpty else { return }
        do {
            if var updated = existing {
                updated.filter = trimmed
                updated.qos = qos
                try model.updateSubscription(updated, on: profileID)
            } else {
                try model.addSubscription(filter: trimmed, qos: qos, on: profileID)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Opens the subscribe sheet for the selected broker: empty to add, or filled in to edit.
/// RootView provides it, so the sidebar, the toolbar and the empty stream all open the
/// same sheet.
struct SubscriptionEditorAction {
    let run: (Subscription?) -> Void
    func callAsFunction(_ existing: Subscription? = nil) { run(existing) }
}

extension EnvironmentValues {
    @Entry var subscriptionEditor: SubscriptionEditorAction?
}

extension Notification.Name {
    /// Posted by the Connection ▸ Add Subscription… command.
    static let perchAddSubscription = Notification.Name("dev.fore.Perch.addSubscription")
}
