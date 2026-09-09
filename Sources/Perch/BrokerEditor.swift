import PerchCore
import SwiftUI

/// Add or edit a broker profile. Everything a connection needs, and nothing it does not.
struct BrokerEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: AppModel

    @State private var profile: BrokerProfile
    @State private var password: String
    @State private var portText: String
    @State private var error: String?
    private let isNew: Bool

    init(model: AppModel, existing: BrokerProfile?) {
        self.model = model
        let profile = existing ?? BrokerProfile(name: "", host: "localhost")
        _profile = State(initialValue: profile)
        _portText = State(initialValue: String(profile.port))
        _password = State(initialValue: existing.flatMap { model.password(for: $0.id) } ?? "")
        isNew = existing == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Broker") {
                    TextField("Name", text: $profile.name, prompt: Text("Fore prod"))
                    Picker("Transport", selection: $profile.transport) {
                        ForEach(Transport.allCases, id: \.self) { transport in
                            Text(transport.scheme).tag(transport)
                        }
                    }
                    TextField("Host", text: $profile.host, prompt: Text("mqtt.example.com"))
                    TextField("Port", text: $portText)
                    Picker("Protocol", selection: $profile.version) {
                        Text("MQTT 5").tag(MQTTVersion.v5)
                        Text("MQTT 3.1.1").tag(MQTTVersion.v3_1_1)
                    }
                }

                Section("Credentials") {
                    TextField("Username", text: Binding(
                        get: { profile.username ?? "" },
                        set: { profile.username = $0.isEmpty ? nil : $0 }
                    ))
                    SecureField("Password", text: $password)
                    Text("Stored in the macOS Keychain, never in profiles.json.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Session") {
                    TextField("Client ID", text: $profile.clientID)
                    Toggle("Clean start", isOn: $profile.cleanStart)
                    LabeledContent("Keep alive") {
                        Stepper("\(Int(profile.keepAlive)) s", value: $profile.keepAlive, in: 5...600, step: 5)
                    }
                    LabeledContent("Connect timeout") {
                        Stepper("\(Int(profile.connectTimeout)) s", value: $profile.connectTimeout, in: 1...120)
                    }
                }
            }
            .formStyle(.grouped)

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
            }

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(profile.name.isEmpty || profile.host.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 460, height: 560)
        .onChange(of: profile.transport) { _, transport in
            // Follow the transport's default port unless the user has typed something else.
            if portText.isEmpty || Transport.allCases.map({ String($0.defaultPort) }).contains(portText) {
                portText = String(transport.defaultPort)
            }
        }
    }

    private func save() {
        guard let port = Int(portText), (1...65_535).contains(port) else {
            error = "Port must be between 1 and 65535"
            return
        }
        profile.port = port
        do {
            try model.save(profile, password: password)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
