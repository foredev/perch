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

    init(model: AppModel, existing: BrokerProfile?, newFolder: UUID? = nil) {
        self.model = model
        let profile = existing ?? BrokerProfile(name: "", folderID: newFolder, host: "localhost")
        _profile = State(initialValue: profile)
        _portText = State(initialValue: String(profile.port))
        _password = State(initialValue: existing.flatMap { model.password(for: $0.id) } ?? "")
        isNew = existing == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Broker") {
                    TextField("Name", text: $profile.name, prompt: Text("Production broker"))
                    Picker("Transport", selection: $profile.transport) {
                        ForEach(Transport.allCases, id: \.self) { transport in
                            Text(transport.scheme).tag(transport)
                        }
                    }
                    if !model.folders.isEmpty {
                        // Grouping is optional, so this only appears once there is a
                        // folder to choose. It is also the way to file a connection
                        // without a drag.
                        Picker("Folder", selection: $profile.folderID) {
                            Text("None").tag(UUID?.none)
                            ForEach(model.folders) { folder in
                                Text(model.library.displayPath(of: folder.id)).tag(UUID?.some(folder.id))
                            }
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

                if profile.transport == .ws || profile.transport == .wss {
                    Section("WebSocket") {
                        TextField("Path", text: $profile.webSocketPath, prompt: Text("/mqtt"))
                            .font(.system(.callout, design: .monospaced))
                        Text("Brokers behind a proxy often use something other than /mqtt.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if profile.transport.isEncrypted {
                    tlsSection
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

    /// Shown only for encrypted transports: these fields mean nothing otherwise.
    private var tlsSection: some View {
        Section("TLS") {
            ForEach(TLSFile.allCases, id: \.self) { file in
                fileRow(file)
            }

            if let tls = profile.tls, tls.usesMutualTLS {
                Label("Mutual TLS: the client certificate will be presented to the broker",
                      systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Allow untrusted certificates", isOn: Binding(
                get: { profile.tls?.allowUntrusted ?? false },
                set: { isOn in updateTLS { $0.allowUntrusted = isOn } }
            ))
            if profile.tls?.allowUntrusted == true {
                Label("Certificates are not verified. Anyone on the network path can read and alter this traffic.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if ClientConfiguration.isIPLiteral(profile.host) {
                // Say it here, where the choice is being made.
                Label("Connecting by IP address: the certificate chain is verified, but its hostname cannot be.",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// One TLS file. Only a file picked in the open panel comes with a bookmark that lets
    /// Perch read it again on a later launch.
    private func fileRow(_ file: TLSFile) -> some View {
        let reference = profile.tls?[file]
        return VStack(alignment: .leading, spacing: 4) {
            ChosenFileField(
                title: file.label,
                path: reference?.path,
                removeHelp: "Remove the \(file.label.lowercased())",
                choose: { choose(file) },
                remove: { updateTLS { $0[file] = nil } }
            )
            if reference?.needsBookmark == true {
                // Profiles saved before the sandbox hold a bare path, which the sandbox
                // will not open. Choosing the file again records the permission.
                Label("Choose this file again so Perch can read it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func choose(_ file: TLSFile) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose the \(file.label.lowercased()) for this broker."
        if let current = profile.tls?[file] {
            panel.directoryURL = URL(fileURLWithPath: current.path).deletingLastPathComponent()
        }
        // The bookmark must be made now, while the panel's grant is fresh; it is what
        // carries the permission into later launches.
        if panel.runModal() == .OK, let url = panel.url {
            updateTLS { $0[file] = .chosen(url) }
        }
    }

    /// Changes the TLS configuration, creating it on first use and clearing it again when
    /// nothing is set, so an unused profile carries no empty TLS block.
    private func updateTLS(_ apply: (inout TLSConfig) -> Void) {
        var tls = profile.tls ?? TLSConfig()
        apply(&tls)
        profile.tls = tls.isEmpty ? nil : tls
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
