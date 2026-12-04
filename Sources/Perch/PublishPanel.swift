import PerchCore
import SwiftUI

/// Compose and send a message, and keep the ones worth re-firing.
struct PublishPanel: View {
    let model: AppModel
    let profileID: UUID
    @State private var draft = PublishDraft()
    @State private var saveName = ""
    @State private var editingMessageID: UUID?
    @State private var sendResult: SendResult?
    @State private var confirmingRetained = false
    @FocusState private var payloadFocused: Bool

    private enum SendResult: Equatable {
        case sent(topic: String, bytes: Int)
        case failed(String)
    }

    private var isConnected: Bool { model.state(for: profileID).isConnected }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                composer
                    .frame(minWidth: 380)
                savedList
                    .frame(minWidth: 180, idealWidth: 220, maxWidth: 320)
            }

            // Outside the split on purpose. HSplitView sizes a pane to its content's
            // ideal height and clips what overflows, so a footer stacked under the
            // form was laid out past the bottom edge: the Publish button existed,
            // took its keyboard shortcut, and was never on screen.
            footer
        }
    }

    // MARK: - Composer

    private var composer: some View {
        Form {
            Section {
                TextField("Topic", text: $draft.topic, prompt: Text("devices/unit-7/cmd"))
                    .font(.system(.body, design: .monospaced))

                Picker("QoS", selection: $draft.qos) {
                    ForEach(QoS.allCases, id: \.self) { qos in
                        Text("\(qos.rawValue) — \(qosLabel(qos))").tag(qos)
                    }
                }
                Toggle("Retain", isOn: $draft.retain)
            }

            Section {
                Picker("Format", selection: $draft.input.format) {
                    ForEach(PayloadInputFormat.allCases, id: \.self) { format in
                        Text(format.label).tag(format)
                    }
                }
                .pickerStyle(.segmented)

                if draft.input.format == .file {
                    fileRow
                } else {
                    TextEditor(text: $draft.input.text)
                        .font(.system(.callout, design: .monospaced))
                        .frame(minHeight: 120)
                        .focused($payloadFocused)
                        .overlay(alignment: .topLeading) {
                            if draft.input.text.isEmpty {
                                Text(placeholder)
                                    .font(.system(.callout, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 5)
                                    .padding(.top, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                LabeledContent("Size") {
                    if let bytes = draft.input.estimatedByteCount {
                        // ByteCountFormatStyle renders 0 as "Zero kB", which reads as a
                        // bug next to an empty editor.
                        Text(bytes < 1_024
                             ? "\(bytes) byte\(bytes == 1 ? "" : "s")"
                             : ByteCountFormatStyle(style: .memory).format(Int64(bytes)))
                            .monospacedDigit()
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            } header: {
                Text("Payload")
            }

            if model.selectedProfile?.version == .v5 {
                propertiesSection
            }
        }
        .formStyle(.grouped)
    }

    /// The file to send. A file picked with Choose… is readable for the rest of the
    /// session. If the path still fails (text carried over from another format, say), the
    /// footer shows PayloadInput's message, which points back at Choose….
    private var fileRow: some View {
        ChosenFileField(
            title: "File",
            path: draft.input.text.trimmingCharacters(in: .whitespacesAndNewlines),
            removeHelp: "Remove the file",
            choose: chooseFile,
            remove: { draft.input.text = "" }
        )
    }

    private var propertiesSection: some View {
        Section {
            TextField("Content type", text: Binding(
                get: { draft.properties.contentType ?? "" },
                set: { draft.properties.contentType = $0.isEmpty ? nil : $0 }
            ), prompt: Text("application/json"))

            TextField("Response topic", text: Binding(
                get: { draft.properties.responseTopic ?? "" },
                set: { draft.properties.responseTopic = $0.isEmpty ? nil : $0 }
            ))

            ForEach(Array(draft.properties.userProperties.enumerated()), id: \.offset) { index, _ in
                HStack {
                    TextField("Name", text: Binding(
                        get: { draft.properties.userProperties[index].name },
                        set: { draft.properties.userProperties[index].name = $0 }
                    ))
                    TextField("Value", text: Binding(
                        get: { draft.properties.userProperties[index].value },
                        set: { draft.properties.userProperties[index].value = $0 }
                    ))
                    Button {
                        draft.properties.userProperties.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                }
                .font(.callout)
            }

            Button {
                draft.properties.userProperties.append(UserProperty(name: "", value: ""))
            } label: {
                Label("Add user property", systemImage: "plus")
            }
            .font(.callout)
        } header: {
            Text("MQTT 5 properties")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = draft.validationError, !draft.isPristine {
                Label(error, systemImage: "exclamationmark.octagon")
                    .foregroundStyle(.red)
            }
            ForEach(draft.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            switch sendResult {
            case let .sent(topic, bytes):
                Label("Sent \(bytes) bytes to \(topic)", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            case let .failed(message):
                Label(message, systemImage: "xmark.octagon").foregroundStyle(.red)
            case nil:
                EmptyView()
            }

            HStack {
                TextField("Name to save as", text: $saveName)
                    .frame(maxWidth: 180)
                Button(editingMessageID == nil ? "Save" : "Update") { saveMessage() }
                    .disabled(saveName.isEmpty || draft.validationError != nil)

                Spacer()

                if !isConnected {
                    Text("Not connected").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    if draft.retain { confirmingRetained = true } else { send() }
                } label: {
                    Label("Publish", systemImage: "paperplane.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!isConnected || draft.validationError != nil)
                .help("Publish this message (⌘↩)")
            }
        }
        .font(.callout)
        .padding(10)
        .background(.bar)
        .confirmationDialog(
            "Publish as a retained message?",
            isPresented: $confirmingRetained,
            titleVisibility: .visible
        ) {
            Button("Publish Retained", role: .destructive) { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(draft.input.estimatedByteCount == 0
                 ? "An empty retained payload clears the retained value on \(draft.topic)."
                 : "The broker will keep this on \(draft.topic) and send it to every future subscriber.")
        }
    }

    // MARK: - Saved messages

    private var savedList: some View {
        let messages = model.savedPublishes(for: profileID)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Saved messages")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

            if messages.isEmpty {
                Text("Nothing saved yet")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .padding(10)
                Spacer()
            } else {
                List {
                    ForEach(messages) { message in
                        Button {
                            load(message)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(message.name).lineLimit(1)
                                Text(message.topic)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Load") { load(message) }
                            Button("Publish Now") {
                                Task {
                                    await model.publishSaved(message, on: profileID)
                                    sendResult = .sent(topic: message.topic, bytes: message.payload.count)
                                }
                            }
                            .disabled(!isConnected)
                            Divider()
                            Button("Delete", role: .destructive) {
                                try? model.deleteMessage(message.id, on: profileID)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
        // Without this the column's own width is its widest label, and the list floats
        // in the middle of the pane it was given.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background)
    }

    // MARK: - Actions

    private func send() {
        Task {
            if let error = await model.publish(draft, on: profileID) {
                sendResult = .failed(error)
            } else {
                sendResult = .sent(topic: draft.topic, bytes: draft.input.estimatedByteCount ?? 0)
            }
        }
    }

    private func saveMessage() {
        do {
            var message = try draft.makeSavedPublish(name: saveName)
            if let editingMessageID {
                message.id = editingMessageID
            }
            try model.saveMessage(message, on: profileID)
            editingMessageID = message.id
        } catch {
            sendResult = .failed(error.localizedDescription)
        }
    }

    private func load(_ message: SavedPublish) {
        draft = PublishDraft(message)
        saveName = message.name
        editingMessageID = message.id
        sendResult = nil
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            draft.input.text = url.path
        }
    }

    private var placeholder: String {
        switch draft.input.format {
        case .text: "plain text"
        case .json: #"{"soc": 78.4}"#
        case .hex: "00 ff 10 80"
        case .base64: "aGVsbG8="
        case .file: ""
        }
    }

    private func qosLabel(_ qos: QoS) -> String {
        switch qos {
        case .atMostOnce: "at most once"
        case .atLeastOnce: "at least once"
        case .exactlyOnce: "exactly once"
        }
    }
}
