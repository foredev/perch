import PerchCore
import SwiftUI

/// The publish inspector: compose a message for one broker, see what came back, and
/// keep the messages worth sending again as commands.
///
/// The draft lives in the model, one per broker, so switching brokers in the sidebar
/// swaps the draft along with the header: a half-written message never moves to another
/// broker. The header and the send button both name the broker, because publishing is
/// the one thing Perch does that changes state for everybody else.
struct PublishPanel: View {
    let model: AppModel
    let profileID: UUID
    /// The topic selected in the tree. Fills placeholders and lets a command be sent
    /// in one click.
    let selectedTopic: String?
    /// Narrows the stream to the traffic around a sent topic and shows it.
    let showReplies: (String) -> Void
    @Environment(\.publishActions) private var publishActions
    @State private var sendError: String?
    @State private var confirmingRetained = false
    @State private var isReplyExpanded = false
    @State private var isPropertiesExpanded = false

    private var profile: BrokerProfile? { model.profiles.first { $0.id == profileID } }
    private var brokerName: String { profile?.name ?? "Broker" }
    private var isConnected: Bool { model.state(for: profileID).isConnected }
    private var isV5: Bool { profile?.version == .v5 }

    private var draft: PublishDraft { model.draft(for: profileID) }

    private var binding: Binding<PublishDraft> {
        Binding(
            get: { model.draft(for: profileID) },
            set: { model.setDraft($0, for: profileID) }
        )
    }

    var body: some View {
        // The header and footer are bars on the form, so on macOS 26 the composer scrolls
        // under them. Before that they stack above and below it behind hairlines, as they
        // always did, and only the footer sits on the bar material.
        Form {
            messageSection
            if draft.hasPlaceholders {
                valuesSection
            }
            payloadSection
            replySection
            if isV5 {
                propertiesSection
            }
            repliesSection
            commandsSection
        }
        .formStyle(.grouped)
        .glassBar(edge: .top, fallback: .stacked(divider: true, material: false)) { header }
        .glassBar(edge: .bottom, fallback: .stacked(divider: true)) { footer }
        .onAppear {
            fillBlanks()
            if draft.properties.responseTopic != nil { isReplyExpanded = true }
            if hasProperties { isPropertiesExpanded = true }
        }
        // A command loaded from the list or a menu may come with these set; hiding them
        // behind a closed disclosure would send things the user cannot see.
        .onChange(of: draft.properties.responseTopic != nil) { _, has in
            if has { isReplyExpanded = true }
        }
        .onChange(of: hasProperties) { _, has in
            if has { isPropertiesExpanded = true }
        }
        .onChange(of: draft.topic) { fillBlanks() }
        .onChange(of: draft) { sendError = nil }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            StateDot(state: model.state(for: profileID))
            VStack(alignment: .leading, spacing: 1) {
                Text(brokerName)
                    .font(.headline)
                    .lineLimit(1)
                if let profile {
                    Text("\(profile.host):\(String(profile.port))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Text(isV5 ? "MQTT 5" : "MQTT 3.1.1")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Button {
                model.setDraft(PublishDraft(), for: profileID)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .disabled(draft.isBlank)
            .help("Start a new message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .help("Messages from this panel go to \(brokerName)")
    }

    // MARK: - Composer

    private var messageSection: some View {
        Section {
            TextField("Topic", text: binding.topic, prompt: Text("devices/{device}/cmd"))
                .font(.system(.body, design: .monospaced))

            if Placeholders.contains(draft.topic) {
                LabeledContent("Sends to") {
                    Text(draft.resolvedTopic)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            Picker("QoS", selection: binding.qos) {
                ForEach(QoS.allCases, id: \.self) { qos in
                    Text("\(qos.rawValue)").tag(qos).help(qosLabel(qos))
                }
            }
            .pickerStyle(.segmented)
            Toggle("Retain", isOn: binding.retain)
        }
    }

    /// One field per placeholder. Only there when the draft has placeholders.
    private var valuesSection: some View {
        Section {
            ForEach(draft.placeholderNames, id: \.self) { name in
                TextField("{\(name)}", text: Binding(
                    get: { model.draft(for: profileID).placeholderValues[name] ?? "" },
                    set: { binding.wrappedValue.placeholderValues[name] = $0 }
                ), prompt: Text("value"))
                .font(.system(.body, design: .monospaced))
            }
        } header: {
            Text("Values")
        } footer: {
            if !draft.unfilledPlaceholders.isEmpty, Placeholders.contains(draft.topic) {
                Text("Selecting a matching topic in the tree fills these in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var payloadSection: some View {
        Section {
            Picker("Format", selection: binding.input.format) {
                ForEach(PayloadInputFormat.allCases, id: \.self) { format in
                    Text(format.label).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if draft.input.format == .file {
                ChosenFileField(
                    title: "File",
                    path: draft.input.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    removeHelp: "Remove the file",
                    choose: chooseFile,
                    remove: { binding.wrappedValue.input.text = "" }
                )
            } else {
                TextEditor(text: binding.input.text)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 110)
                    .overlay(alignment: .topLeading) {
                        if draft.input.text.isEmpty {
                            Text(payloadPrompt)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 5)
                                .padding(.top, 8)
                                .allowsHitTesting(false)
                        }
                    }
            }

            LabeledContent("Size") {
                if let bytes = draft.resolvedInput.estimatedByteCount {
                    // ByteCountFormatStyle renders 0 as "Zero kB", which reads as a bug
                    // next to an empty editor.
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
    }

    /// Collapsed until used: most messages expect no reply.
    private var replySection: some View {
        Section {
            DisclosureGroup("Expect a reply", isExpanded: $isReplyExpanded) {
                if isV5 {
                    TextField("Response topic", text: Binding(
                        get: { model.draft(for: profileID).properties.responseTopic ?? "" },
                        set: { binding.wrappedValue.properties.responseTopic = $0.isEmpty ? nil : $0 }
                    ), prompt: Text("replies/{device}"))
                    .font(.system(.body, design: .monospaced))

                    Text("Perch listens on the response topic and pairs each reply with this send by its correlation data.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Request and response needs MQTT 5. For devices that answer on a nearby topic, use Show Replies after sending.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var hasProperties: Bool {
        draft.properties.contentType != nil || !draft.properties.userProperties.isEmpty
    }

    private var propertiesSection: some View {
        Section {
            DisclosureGroup("MQTT 5 properties", isExpanded: $isPropertiesExpanded) {
                TextField("Content type", text: Binding(
                    get: { model.draft(for: profileID).properties.contentType ?? "" },
                    set: { binding.wrappedValue.properties.contentType = $0.isEmpty ? nil : $0 }
                ), prompt: Text("application/json"))

                ForEach(Array(draft.properties.userProperties.enumerated()), id: \.offset) { index, _ in
                    HStack {
                        TextField("Name", text: Binding(
                            get: { userProperty(at: index)?.name ?? "" },
                            set: { binding.wrappedValue.properties.userProperties[index].name = $0 }
                        ))
                        TextField("Value", text: Binding(
                            get: { userProperty(at: index)?.value ?? "" },
                            set: { binding.wrappedValue.properties.userProperties[index].value = $0 }
                        ))
                        Button {
                            binding.wrappedValue.properties.userProperties.remove(at: index)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .help("Remove this user property")
                    }
                    .labelsHidden()
                    .font(.callout)
                }

                Button {
                    binding.wrappedValue.properties.userProperties.append(UserProperty(name: "", value: ""))
                } label: {
                    Label("Add User Property", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
        }
    }

    /// A removed row can still be asked for while SwiftUI tears it down.
    private func userProperty(at index: Int) -> UserProperty? {
        let properties = model.draft(for: profileID).properties.userProperties
        return properties.indices.contains(index) ? properties[index] : nil
    }

    // MARK: - Replies

    /// Requests sent the MQTT 5 way, with what came back. Absent until there is one.
    @ViewBuilder
    private var repliesSection: some View {
        let requests = model.recentSends(for: profileID).filter(\.expectsReply).prefix(5)
        if !requests.isEmpty {
            Section {
                ForEach(requests) { request in
                    RequestRow(request: request)
                }
            } header: {
                Text("Replies")
            }
        }
    }

    // MARK: - Commands

    private var commandsSection: some View {
        let commands = model.savedPublishes(for: profileID)
        let isUpdating = draft.commandID.map { id in commands.contains { $0.id == id } } ?? false
        let name = draft.commandName.trimmingCharacters(in: .whitespacesAndNewlines)

        return Section {
            HStack {
                TextField("Name", text: binding.commandName, prompt: Text("Name this message"))
                    .labelsHidden()
                Button(isUpdating ? "Update" : "Save", action: saveCommand)
                    .disabled(name.isEmpty || draft.saveValidationError != nil)
                    .help(isUpdating ? "Update the loaded command" : "Save this message as a command")
            }

            ForEach(commands) { command in
                CommandRow(
                    command: command,
                    isLoaded: command.id == draft.commandID,
                    canSend: isConnected,
                    sendHelp: sendHelp(for: command),
                    load: { load(command) },
                    send: { sendDirectly(command) },
                    delete: { delete(command) }
                )
            }
        } header: {
            Text("Commands")
        } footer: {
            if commands.isEmpty {
                Text("Saved commands can be sent again in one click, here or from a topic's menu in the tree.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        // Computed once: building the outgoing message reads a chosen file.
        let validationError = draft.validationError

        return VStack(alignment: .leading, spacing: 6) {
            if let validationError, !draft.isPristine {
                Label(validationError, systemImage: "exclamationmark.octagon")
                    .foregroundStyle(.red)
            }
            ForEach(draft.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let sendError {
                Label(sendError, systemImage: "xmark.octagon").foregroundStyle(.red)
            }
            if let latest = model.latestSend(for: profileID) {
                sentRow(latest)
            }
            if !isConnected {
                Label("Not connected", systemImage: "bolt.horizontal.circle")
                    .foregroundStyle(.secondary)
            }

            Button {
                if draft.retain { confirmingRetained = true } else { send() }
            } label: {
                Label("Publish to \(brokerName)", systemImage: "paperplane.fill")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .glassProminentControl()
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!isConnected || validationError != nil)
            .help("Publish this message to \(brokerName) (⌘↩)")
        }
        .font(.callout)
        .padding(12)
        .confirmationDialog(RetainedConfirmation.title, isPresented: $confirmingRetained, titleVisibility: .visible) {
            Button("Publish Retained", role: .destructive) { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(RetainedConfirmation.message(
                topic: draft.resolvedTopic,
                isEmpty: draft.resolvedInput.estimatedByteCount == 0
            ))
        }
    }

    private func sentRow(_ sent: SentMessage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text("Sent to \(sent.topic) at \(sent.sentAt.formatted(date: .omitted, time: .standard))")
                .lineLimit(1)
                .truncationMode(.middle)
                .help(sent.topic)
            Spacer(minLength: 4)
            Button("Show Replies") { showReplies(sent.repliesFilter) }
                .controlSize(.small)
                .help("Show \(sent.repliesFilter) in the message stream")
        }
    }

    // MARK: - Actions

    private func send() {
        let draft = draft
        Task {
            sendError = await model.publish(draft, on: profileID)
        }
    }

    private func saveCommand() {
        var draft = draft
        draft.commandName = draft.commandName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let command = try draft.makeSavedPublish(name: draft.commandName)
            try model.saveMessage(command, on: profileID)
            draft.commandID = command.id
            model.setDraft(draft, for: profileID)
        } catch {
            sendError = error.localizedDescription
        }
    }

    private func load(_ command: SavedPublish) {
        model.loadCommand(command, fillingFrom: selectedTopic, for: profileID)
    }

    /// Sends a command as it stands when nothing is missing, using the selected topic for
    /// its placeholders. Otherwise loads it, so the missing values can be typed.
    private func sendDirectly(_ command: SavedPublish) {
        guard let values = directValues(for: command) else {
            load(command)
            return
        }
        publishActions?.sendCommand(CommandMatch(command: command, values: values), profileID)
    }

    private func directValues(for command: SavedPublish) -> [String: String]? {
        if command.placeholderNames(includingResponseTopic: isV5).isEmpty { return [:] }
        return selectedTopic.flatMap { command.values(fitting: $0, includingResponseTopic: isV5) }
    }

    private func sendHelp(for command: SavedPublish) -> String {
        guard directValues(for: command) != nil else {
            let names = command.placeholderNames(includingResponseTopic: isV5).map { "{\($0)}" }.joined(separator: ", ")
            return "Load it to fill in \(names)"
        }
        if command.placeholderNames(includingResponseTopic: isV5).isEmpty || selectedTopic == nil {
            return "Publish to \(brokerName)"
        }
        return "Publish to \(brokerName) for \(selectedTopic ?? "")"
    }

    private func delete(_ command: SavedPublish) {
        do {
            try model.deleteMessage(command.id, on: profileID)
        } catch {
            sendError = error.localizedDescription
            return
        }
        // The draft stays, but saving it again should add a command, not revive this one.
        if draft.commandID == command.id {
            var draft = draft
            draft.commandID = nil
            model.setDraft(draft, for: profileID)
        }
    }

    /// Fills placeholders the selected topic reveals, without overwriting values the user
    /// typed. Selecting a node in the tree overwrites; this runs as a template is typed.
    private func fillBlanks() {
        guard let selectedTopic, Placeholders.contains(draft.topic),
              let captured = Placeholders.match(template: draft.topic, topic: selectedTopic)
        else { return }
        var draft = draft
        for (name, value) in captured where (draft.placeholderValues[name] ?? "").isEmpty {
            draft.placeholderValues[name] = value
        }
        if draft != self.draft {
            model.setDraft(draft, for: profileID)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            binding.wrappedValue.input.text = url.path
        }
    }

    private var payloadPrompt: String {
        switch draft.input.format {
        case .text: "plain text"
        case .json: #"{"state": "on"}"#
        case .hex: "00 ff 10 80"
        case .base64: "aGVsbG8="
        case .file: ""
        }
    }

    private func qosLabel(_ qos: QoS) -> String {
        switch qos {
        case .atMostOnce: "At most once"
        case .atLeastOnce: "At least once"
        case .exactlyOnce: "Exactly once"
        }
    }
}

/// A command in the list: click to load it, or send it straight from the hover button.
private struct CommandRow: View {
    let command: SavedPublish
    let isLoaded: Bool
    let canSend: Bool
    let sendHelp: String
    let load: () -> Void
    let send: () -> Void
    let delete: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: load) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(command.name)
                        .fontWeight(isLoaded ? .semibold : .regular)
                        .lineLimit(1)
                    Text(command.topic)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isLoaded ? "Loaded in the composer" : "Load into the composer")

            if isHovering {
                Button(action: send) {
                    Image(systemName: "paperplane")
                }
                .buttonStyle(.borderless)
                .disabled(!canSend)
                .help(canSend ? sendHelp : "Not connected")
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Load", action: load)
            Button("Send", action: send).disabled(!canSend)
            Divider()
            Button("Delete", role: .destructive, action: delete)
        }
    }
}

/// A request sent with a response topic, and the replies paired with it.
private struct RequestRow: View {
    let request: SentMessage
    /// Enough to see the pattern; the stream holds the rest.
    private static let repliesShown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(request.topic)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(request.sentAt.formatted(date: .omitted, time: .standard))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if request.replies.isEmpty {
                Label("Waiting for a reply on \(request.responseTopic ?? "")", systemImage: "hourglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                ForEach(request.replies.suffix(Self.repliesShown).reversed()) { reply in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Reply after \(Self.latency(reply.latency)) on \(reply.topic)")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(Self.preview(reply))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if request.replyCount > Self.repliesShown {
                    Text("\(request.replyCount) replies, newest shown")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    static func latency(_ seconds: TimeInterval) -> String {
        seconds < 1
            ? "\(Int((seconds * 1_000).rounded())) ms"
            : String(format: "%.1f s", seconds)
    }

    static func preview(_ reply: Reply) -> String {
        if reply.byteCount == 0 { return "(empty)" }
        // The kept prefix can end inside a multi-byte character; trimming up to three
        // bytes finds the last whole one.
        for trim in 0...min(3, reply.payload.count) {
            if let text = String(data: reply.payload.dropLast(trim), encoding: .utf8) {
                return text.replacingOccurrences(of: "\n", with: " ")
            }
            if reply.byteCount == reply.payload.count { break }
        }
        return PayloadFormatter.format(reply.payload).text
    }
}
