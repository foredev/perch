import PerchCore
import SwiftUI

/// Broker list with live connection state, plus the selected profile's subscriptions.
///
/// Rows come from `ConnectionOutline`, which flattens the optional folder tree into one
/// list. Folders never gain the selection — only a broker is a destination — so filing
/// connections away cannot blank the window the way a stray selection once did.
struct ConnectionsSidebar: View {
    let model: AppModel
    @Binding var editing: EditorTarget?
    @Environment(\.subscriptionEditor) private var subscriptionEditor

    @State private var indicator: DropPlacement?
    @State private var renaming: UUID?
    @State private var renameText = ""

    private var outline: ConnectionOutline { ConnectionOutline(library: model.library) }

    /// Short enough not to slow anyone down, long enough to show where rows came from —
    /// the same easing the panes collapse with.
    private static let disclosure = Animation.easeOut(duration: 0.15)

    var body: some View {
        List(selection: Binding(
            get: { model.selectedProfileID },
            // Only ever accept a broker's id. Rows further down the list carry their own
            // identifiers, and a stray one here deselected the broker and blanked the
            // whole window.
            //
            // This guard is the only thing keeping folders, subscriptions and the drop
            // strip out of the selection, and it has to stay that way. Marking rows
            // unselectable with selectionDisabled instead left the list resolving a click
            // through an index that skipped those rows, so a click landed on whatever row
            // sat that many places further on: clicking a broker inside a folder selected
            // a different broker entirely, and once the offsets lined up on an unselectable
            // row the selection stopped moving at all. Anything this returns early on is a
            // row the user cannot select, which is exactly what was wanted.
            set: { candidate in
                guard let candidate, model.profiles.contains(where: { $0.id == candidate }) else { return }
                model.selectedProfileID = candidate
            }
        )) {
            Section("Connections") {
                if model.library.isEmpty {
                    Text("No brokers yet").foregroundStyle(.secondary)
                }
                // Identified by the same UUID the rows are tagged with and the selection
                // is typed as. SidebarRow's own Identifiable id is a SidebarItem, and a
                // ForEach identity of one type under a selection of another leaves the
                // list with two candidate keys for the same row.
                ForEach(outline.rows, id: \.item.id) { row in
                    rowContent(row)
                        .dropTarget(row: row, indicator: $indicator, perform: apply)
                        .sidebarDraggable(row.item, label: row.name)
                        // The whole row, indent gutter included, is the click target.
                        .contentShape(Rectangle())
                        // Outermost: a tag is a view trait, and the list reads it from the
                        // row it is given.
                        .tag(row.item.id)
                }
                RootDropStrip(indicator: $indicator, perform: apply)
            }

            if let profile = model.selectedProfile {
                Section("Subscriptions") {
                    if profile.subscriptions.isEmpty {
                        Text("Not subscribed to anything yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(profile.subscriptions) { subscription in
                        SubscriptionRow(model: model, profileID: profile.id, subscription: subscription)
                    }
                    Button {
                        subscriptionEditor?()
                    } label: {
                        Label("Add Subscription…", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Subscribe to a topic on this broker (⌘L)")
                }
                // Subscriptions are controls, not destinations. Keeping them out of the
                // selection is the binding's job, not selectionDisabled's — see the note
                // on the List.
                
            }
        }
        .listStyle(.sidebar)
        // A bar rather than a band: on macOS 26 the buttons sit directly on the sidebar's
        // glass, plain like Apple's own sidebar footers, and the list scrolls under them.
        // The list is inset by the bar's height, so the root drop strip after the last row
        // still scrolls clear of it.
        .glassBar(edge: .bottom) {
            HStack(spacing: 10) {
                Button {
                    editing = .new(in: nil)
                } label: {
                    Label("Add Broker", systemImage: "plus")
                        // Wrapping split it into "Add / Broke / r" in a narrow sidebar.
                        .lineLimit(1)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Add a broker")

                Button {
                    newFolder(in: nil)
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .help("New folder — an optional group for connections")

                Spacer()

                GitHubButton()
            }
            .padding(8)
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func rowContent(_ row: SidebarRow) -> some View {
        if let profile = row.profile {
            BrokerRow(model: model, profile: profile, depth: row.depth)
                .contextMenu { brokerMenu(profile) }
        } else {
            FolderRow(
                row: row,
                isRenaming: renaming == row.item.id,
                renameText: $renameText,
                toggle: { toggleFolder(row) },
                commitRename: commitRename
            )
            .contextMenu { folderMenu(row) }
        }
    }

    // MARK: - Menus

    @ViewBuilder
    private func folderMenu(_ row: SidebarRow) -> some View {
        Button("New Folder Inside") { newFolder(in: row.item.id) }
        Button("Add Broker Here…") { editing = .new(in: row.item.id) }
        Divider()
        Button("Rename") { beginRename(row) }
        // Says what it does, because "Delete" next to a folder full of brokers reads like
        // a threat to the brokers. Nothing inside is lost; it moves up one level.
        Button("Delete Folder — Keeps Its Connections", role: .destructive) {
            if renaming == row.item.id { renaming = nil }
            model.deleteFolder(row.item.id)
        }
    }

    @ViewBuilder
    private func brokerMenu(_ profile: BrokerProfile) -> some View {
        Button("Edit…") { editing = .existing(profile) }
        Button(model.state(for: profile.id).connectAction.title) {
            Task { await model.toggleConnection(profile.id) }
        }
        // Dragging is the quick way; this is the one that works from the keyboard and for
        // anyone who cannot hold a drag steady.
        Menu("Move to") {
            Button("No Folder") { model.move(.profile(profile.id), into: nil) }
            if !model.folders.isEmpty {
                Divider()
                ForEach(model.folders) { folder in
                    Button(model.library.displayPath(of: folder.id)) {
                        model.move(.profile(profile.id), into: folder.id)
                    }
                    .disabled(profile.folderID == folder.id)
                }
            }
        }
        Divider()
        Button("Delete", role: .destructive) { try? model.delete(profile.id) }
    }

    // MARK: - Actions

    private func toggleFolder(_ row: SidebarRow) {
        withAnimation(Self.disclosure) {
            model.setFolder(row.item.id, expanded: !row.isExpanded)
        }
    }

    /// Applies a drop. Dropping into a collapsed folder opens it, so the row never simply
    /// disappears from under the pointer.
    private func apply(_ item: SidebarItem, _ placement: DropPlacement) {
        guard let destination = destination(for: placement, dragging: item, in: outline) else { return }
        withAnimation(Self.disclosure) {
            guard model.move(item, into: destination.parent, before: destination.before) else { return }
            if let parent = destination.parent {
                model.setFolder(parent, expanded: true)
            }
        }
    }

    private func newFolder(in parent: UUID?) {
        let folder = withAnimation(Self.disclosure) { () -> Folder in
            let folder = model.addFolder(in: parent)
            if let parent { model.setFolder(parent, expanded: true) }
            return folder
        }
        // Straight into rename, the way the Finder does: a folder called "New Folder" is
        // no more use than no folder at all.
        renameText = folder.name
        renaming = folder.id
    }

    private func beginRename(_ row: SidebarRow) {
        renameText = row.name
        renaming = row.item.id
    }

    private func commitRename(_ name: String?) {
        if let name, let id = renaming {
            model.renameFolder(id, to: name)
        }
        renaming = nil
    }
}

/// One folder: disclosure, name, and what it holds.
struct FolderRow: View {
    let row: SidebarRow
    let isRenaming: Bool
    @Binding var renameText: String
    let toggle: () -> Void
    /// `nil` to abandon the rename.
    let commitRename: (String?) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            // Indentation and disclosure are drawn rather than nested, the same as the
            // topic tree: the rows are already a flat list built from the expansion state.
            Color.clear.frame(width: CGFloat(row.depth) * 12, height: 1)

            // Rotated rather than swapped for a second glyph, so the disclosure turns
            // with the rows instead of popping. Not a Button: the whole row is the
            // target, and a Button inside it would fire alongside the row's own tap and
            // toggle twice, which looks like nothing happening at all.
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(row.isEmptyFolder ? .tertiary : .secondary)
                .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                .frame(width: 12)

            Image(systemName: row.isExpanded && !row.isEmptyFolder ? "folder" : "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(.tint)

            if isRenaming {
                TextField("", text: $renameText)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { commitRename(renameText) }
                    .onExitCommand { commitRename(nil) }
                    .onChange(of: focused) { _, hasFocus in
                        // Clicking away commits, rather than trapping the row in edit mode.
                        if !hasFocus { commitRename(renameText) }
                    }
                    .task { focused = true }
            } else {
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .fontWeight(.medium)
            }

            Spacer(minLength: 4)

            if !isRenaming, !row.isExpanded, row.descendantProfileCount > 0 {
                // Only while collapsed: with the contents on screen the count is noise.
                Text("\(row.descendantProfileCount)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .help("\(row.descendantProfileCount) connections inside")
            }
        }
        .contentShape(Rectangle())
        // Single click, the way every sidebar disclosure works. Suppressed mid-rename so
        // a click into the text field does not collapse the row under the cursor.
        .onTapGesture { if !isRenaming { toggle() } }
    }
}

/// The strip below the last row. Without it there is no way to drag a connection back out
/// to the top level once every broker has been filed into a folder.
struct RootDropStrip: View {
    @Binding var indicator: DropPlacement?
    let perform: @MainActor @Sendable (SidebarItem, DropPlacement) -> Void

    var body: some View {
        Color.clear
            .frame(height: 22)
            .contentShape(Rectangle())
            .overlay(alignment: .top) {
                if indicator == .root { InsertionLine(depth: 0) }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .onDrop(
                of: [.perchSidebarItem],
                delegate: SidebarDropDelegate(
                    placement: { _ in .root },
                    indicator: $indicator,
                    perform: perform
                )
            )
    }
}

extension View {
    /// Wires a row up as a drop target and draws whichever indicator applies to it.
    ///
    /// The row measures itself because the placement depends on where in its height the
    /// pointer is, and rows are not all the same height — a broker row carries two lines.
    func dropTarget(
        row: SidebarRow,
        indicator: Binding<DropPlacement?>,
        perform: @escaping @MainActor @Sendable (SidebarItem, DropPlacement) -> Void
    ) -> some View {
        modifier(DropTargetModifier(row: row, indicator: indicator, perform: perform))
    }
}

private struct DropTargetModifier: ViewModifier {
    let row: SidebarRow
    @Binding var indicator: DropPlacement?
    let perform: @MainActor @Sendable (SidebarItem, DropPlacement) -> Void

    @State private var height: CGFloat = 0

    private var shown: DropPlacement? { indicator }

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { height = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, new in height = new }
                }
            }
            .background {
                if shown == .into(row.item.id) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor.opacity(0.25))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(Color.accentColor, lineWidth: 1)
                        }
                }
            }
            .overlay(alignment: .top) {
                if shown == .before(row.item) { InsertionLine(depth: row.depth) }
            }
            .overlay(alignment: .bottom) {
                if shown == .after(row.item) { InsertionLine(depth: row.depth) }
            }
            .onDrop(
                of: [.perchSidebarItem],
                delegate: SidebarDropDelegate(
                    placement: { DropPlacement.resolve(in: row, at: $0.y, height: height) },
                    indicator: $indicator,
                    perform: perform
                )
            )
    }
}

/// One broker row: a state dot, its name and address, and a connect toggle on hover.
struct BrokerRow: View {
    let model: AppModel
    let profile: BrokerProfile
    /// How deep in the folder tree this broker sits. Drawn, not nested.
    var depth: Int = 0
    @State private var isHovering = false

    var body: some View {
        let state = model.state(for: profile.id)

        HStack(spacing: 7) {
            if depth > 0 {
                // Lines up with the folder row's chevron and icon above it.
                Color.clear.frame(width: CGFloat(depth) * 12 + 4, height: 1)
            }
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
                let action = state.connectAction
                Button {
                    Task { await model.toggleConnection(profile.id) }
                } label: {
                    Image(systemName: action.systemImage)
                }
                .buttonStyle(.plain)
                .help(action.title)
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

/// One subscription: status dot, filter, QoS, and controls to pause, mute or remove it.
///
/// Pausing unsubscribes but keeps the filter, for turning a noisy topic off and on.
/// Muting keeps receiving and only hides it from the stream.
struct SubscriptionRow: View {
    let model: AppModel
    let profileID: UUID
    let subscription: Subscription
    @Environment(\.subscriptionEditor) private var editor
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(subscription.filter)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(subscription.isPaused || subscription.isMuted ? .secondary : .primary)
                .help(status)
            Spacer(minLength: 4)
            if isHovering {
                Button { editor?(subscription) } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.plain)
                .help("Edit filter and QoS")

                Button(action: togglePaused) {
                    Image(systemName: subscription.isPaused ? "play.circle" : "pause.circle")
                }
                .buttonStyle(.plain)
                .help(subscription.isPaused
                      ? "Resume: subscribe to this filter again"
                      : "Pause: stop receiving this filter, but keep it in the list")

                Button(action: toggleMuted) {
                    Image(systemName: subscription.isMuted ? "speaker.slash" : "speaker.wave.2")
                }
                .buttonStyle(.plain)
                .help(subscription.isMuted ? "Unmute" : "Mute: keep receiving, but hide from the stream")

                Button(action: remove) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .help("Unsubscribe and remove")
            } else if subscription.isPaused {
                Text("Paused")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Text("\(subscription.qos.rawValue)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .help("QoS \(subscription.qos.rawValue)")
        }
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { editor?(subscription) }
        .contextMenu {
            Button("Edit…") { editor?(subscription) }
            Button(subscription.isPaused ? "Resume" : "Pause", action: togglePaused)
            Button(subscription.isMuted ? "Unmute" : "Mute", action: toggleMuted)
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
            Button("Unsubscribe and Remove", role: .destructive, action: remove)
        }
    }

    private var dotColor: Color {
        if subscription.isPaused { return .clear }
        return subscription.isMuted ? Color.secondary.opacity(0.4) : Color.accentColor
    }

    private var status: String {
        if subscription.isPaused { return "Paused: not subscribed. Resume to receive it again." }
        if subscription.isMuted { return "Muted: still subscribed, hidden from the message stream" }
        return subscription.filter
    }

    private func togglePaused() {
        try? model.setSubscriptionPaused(!subscription.isPaused, id: subscription.id, on: profileID)
    }

    private func toggleMuted() {
        try? model.setSubscriptionMuted(!subscription.isMuted, id: subscription.id, on: profileID)
    }

    private func remove() {
        try? model.deleteSubscription(subscription.id, on: profileID)
    }
}

/// What the editor sheet is editing, if anything.
enum EditorTarget: Identifiable {
    /// A broker that does not exist yet, destined for this folder — or the root.
    case new(in: UUID?)
    case existing(BrokerProfile)

    var id: String {
        switch self {
        case let .new(folder): "new-\(folder?.uuidString ?? "root")"
        case let .existing(profile): profile.id.uuidString
        }
    }

    var profile: BrokerProfile? {
        switch self {
        case .new: nil
        case let .existing(profile): profile
        }
    }

    var newFolder: UUID? {
        switch self {
        case let .new(folder): folder
        case .existing: nil
        }
    }
}
