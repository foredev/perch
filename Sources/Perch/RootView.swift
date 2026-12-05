import PerchCore
import SwiftUI

struct RootView: View {
    let model: AppModel
    @Binding var layout: LayoutState
    @State private var editing: EditorTarget?
    /// The broker the subscribe sheet is adding to, if it is open.
    @State private var subscribing: SubscribeTarget?
    /// Shared so selecting a topic in the tree narrows the stream.
    @State private var streamFilter = MessageFilter()
    /// Shared so the main pane can show the selected topic's history. Kept with the
    /// broker it was selected on: views rebuilt for a newly selected broker can read it
    /// before any onChange has cleared it, and must not see the previous broker's topic.
    @State private var topicSelection: TopicSelection?
    /// Shared so the topic tree can switch the main pane to the chart.
    @State private var mainTab: MainTab = .messages
    /// Width the tree pane had when the current divider drag began.
    @State private var dragStartWidth: Double?
    /// The sidebar's width at launch. Fixed for the window's life: feeding the live width
    /// back in as the column's ideal while it is being dragged makes the split fight
    /// the drag.
    @State private var initialSidebarWidth: Double
    /// Saves the sidebar width once a drag settles, not on every frame of it.
    @State private var sidebarSave: Task<Void, Never>?
    /// A topic selected in the tree, and the broker whose tree it was selected in.
struct TopicSelection: Equatable {
    let profileID: UUID
    let topic: String
}

/// A retained command waiting for confirmation, from a menu or the command list.
    @State private var pendingRetained: PendingCommand?
    /// Why a send from a menu failed. The composer shows its own errors inline; a menu
    /// has nowhere to, so this becomes an alert.
    @State private var sendFailure: String?

    init(model: AppModel, layout: Binding<LayoutState>) {
        self.model = model
        _layout = layout
        _initialSidebarWidth = State(initialValue: layout.wrappedValue.sidebar.currentWidth)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            ConnectionsSidebar(model: model, editing: $editing)
                .navigationSplitViewColumnWidth(
                    min: layout.sidebar.minimumWidth,
                    ideal: layout.sidebar.isCollapsed ? layout.sidebar.minimumWidth : initialSidebarWidth,
                    max: layout.sidebar.maximumWidth
                )
                // NavigationSplitView does not report a dragged width, so measure it.
                .onGeometryChange(for: Double.self) { $0.size.width } action: { width in
                    rememberSidebarWidth(width)
                }
        } detail: {
            // A hand-rolled split rather than HSplitView: HSplitView ignores idealWidth and
            // divides space its own way, which would leave PaneState's tested snap and
            // clamp rules unused.
            HStack(spacing: 0) {
                if layout.topicTree.needsUpdates {
                    Group {
                        if let id = model.selectedProfileID {
                            TopicTreeView(
                                model: model,
                                profileID: id,
                                streamFilter: $streamFilter,
                                selectedTopic: selectedTopicBinding,
                                mainTab: $mainTab
                            )
                                .id(id)
                        } else {
                            TopicTreePane(model: model)
                        }
                    }
                    .frame(width: layout.topicTree.currentWidth)
                } else if !Glass.isAvailable {
                    // Before macOS 26 a collapsed pane leaves a rail to click. From 26 the
                    // glass Toggle Topic Tree button in the toolbar does that job, and an
                    // empty strip under a see-through toolbar only looked unfinished.
                    CollapsedRail(label: "Topic Tree") {
                        withAnimation(.easeOut(duration: 0.15)) { layout.topicTree.expand() }
                    }
                }

                if layout.topicTree.needsUpdates || !Glass.isAvailable {
                    PaneDivider(
                        onChanged: { translation in
                            let start = dragStartWidth ?? layout.topicTree.currentWidth
                            dragStartWidth = start
                            layout.topicTree.applyDrag(startWidth: start, translation: translation)
                        },
                        onEnded: { dragStartWidth = nil }
                    )
                    // A column divider runs the window's full height, up under the
                    // see-through toolbar, as in Apple's own split views.
                    .glassFullHeight()
                }

                if let id = model.selectedProfileID {
                    MessagePane(
                        model: model,
                        profileID: id,
                        layout: $layout,
                        filter: $streamFilter,
                        selectedTopic: selectedTopicBinding,
                        tab: $mainTab
                    )
                        .id(id)
                        .frame(minWidth: 360, maxWidth: .infinity)
                } else {
                    Placeholder(
                        icon: "point.3.connected.trianglepath.dotted",
                        title: "No broker selected",
                        detail: "Add a broker to get started."
                    )
                    .overlay(alignment: .bottom) {
                        OpenSourceNote().padding(.bottom, 16)
                    }
                    .frame(minWidth: 360, maxWidth: .infinity)
                }
            }
            .inspector(isPresented: $layout.isPublishPanelOpen) {
                Group {
                    if let id = model.selectedProfileID {
                        PublishPanel(
                            model: model,
                            profileID: id,
                            selectedTopic: selectedTopic,
                            showReplies: showReplies
                        )
                        .id(id)
                    } else {
                        Placeholder(
                            icon: "paperplane",
                            title: "No broker selected",
                            detail: "Add a broker to publish to it."
                        )
                    }
                }
                .inspectorColumnWidth(min: 300, ideal: 360, max: 560)
            }
        }
        .navigationTitle(AppName.display)
        // A stale selection from the previous broker would fill this broker's
        // placeholders with a topic nobody can see selected.
        .onChange(of: model.selectedProfileID) { topicSelection = nil }
        .onChange(of: topicSelection) { _, selection in
            guard let selection else { return }
            model.fillDraftPlaceholders(fromTopic: selection.topic, for: selection.profileID)
        }
        .environment(\.publishActions, publishActions)
        .confirmationDialog(
            RetainedConfirmation.title,
            isPresented: Binding(get: { pendingRetained != nil }, set: { if !$0 { pendingRetained = nil } }),
            titleVisibility: .visible,
            presenting: pendingRetained
        ) { pending in
            Button("Publish Retained", role: .destructive) { send(pending.match, on: pending.profileID) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(RetainedConfirmation.message(
                topic: Placeholders.resolve(pending.match.command.topic, values: pending.match.values),
                isEmpty: pending.match.command.payload.isEmpty
            ))
        }
        .alert(
            "Could not publish",
            isPresented: Binding(get: { sendFailure != nil }, set: { if !$0 { sendFailure = nil } }),
            presenting: sendFailure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure)
        }
        .sheet(item: $editing) { target in
            BrokerEditor(model: model, existing: target.profile, newFolder: target.newFolder)
        }
        .sheet(item: $subscribing) { target in
            SubscribeSheet(model: model, profileID: target.profileID, existing: target.existing)
        }
        .environment(\.subscriptionEditor, SubscriptionEditorAction(run: openSubscriptionEditor))
        .onReceive(of: .perchAddSubscription) { openSubscriptionEditor(nil) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { openSubscriptionEditor(nil) } label: {
                    Label("Subscribe", systemImage: "plus.bubble")
                }
                .disabled(model.selectedProfileID == nil)
                .help("Subscribe to a topic on this broker (⌘L)")
            }
            ToolbarItem(placement: .primaryAction) {
                ConnectButton(model: model)
            }
            // Subscribe and Connect act on the broker and share one glass group; Publish
            // opens a panel, so it stands apart. Before macOS 26 the toolbar has no groups.
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    layout.isPublishPanelOpen.toggle()
                } label: {
                    Label("Publish", systemImage: "paperplane")
                }
                .help(layout.isPublishPanelOpen
                      ? "Hide the publish panel (⇧⌘P)"
                      : "Compose a message for this broker (⇧⌘P)")
            }
            // The main pane's view switch, centred in the toolbar as in Apple's own apps. It
            // used to float at the bottom of the pane, where on macOS 26 it re-measured
            // itself every time the payload under it changed.
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $mainTab) {
                    ForEach(MainTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.selectedProfileID == nil)
                .help("Show messages, a topic's history, or the connection's events")
            }
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { layout.topicTree.toggle() }
                } label: {
                    Label("Toggle Topic Tree", systemImage: "list.bullet.indent")
                }
                .help("Show or hide the topic tree (⌘2)")
            }
        }
    }

    private func rememberSidebarWidth(_ width: Double) {
        sidebarSave?.cancel()
        sidebarSave = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            // Checked when saving, not when measuring: collapsing animates the column
            // through every width on its way to zero.
            guard !layout.sidebar.isCollapsed,
                  width >= layout.sidebar.minimumWidth,
                  abs(width - layout.sidebar.currentWidth) >= 1
            else { return }
            layout.sidebar.resize(to: width)
        }
    }

    /// The selected topic, as long as it belongs to the selected broker.
    private var selectedTopic: String? {
        guard let topicSelection, topicSelection.profileID == model.selectedProfileID else { return nil }
        return topicSelection.topic
    }

    private var selectedTopicBinding: Binding<String?> {
        Binding(
            get: { selectedTopic },
            set: { topic in
                if let topic, let id = model.selectedProfileID {
                    topicSelection = TopicSelection(profileID: id, topic: topic)
                } else {
                    topicSelection = nil
                }
            }
        )
    }

    private var publishActions: PublishActions {
        PublishActions(
            open: { layout.isPublishPanelOpen = true },
            sendCommand: { match, id in
                if match.command.retain {
                    pendingRetained = PendingCommand(match: match, profileID: id)
                } else {
                    send(match, on: id)
                }
            },
            resend: { detail, id in
                report { await model.resend(detail, on: id) }
            }
        )
    }

    private func send(_ match: CommandMatch, on id: UUID) {
        report { await model.sendCommand(match.command, values: match.values, on: id) }
    }

    private func report(_ send: @escaping @MainActor () async -> String?) {
        Task {
            if let failure = await send() {
                sendFailure = failure
            } else {
                // A send from a menu changes nothing on screen by itself. The panel says
                // what went out and offers Show Replies, so a success opens it.
                layout.isPublishPanelOpen = true
            }
        }
    }

    /// Show Replies: the traffic around a sent topic, in the stream.
    private func showReplies(_ filter: String) {
        streamFilter.topicFilter = filter
        mainTab = .messages
    }

    private func openSubscriptionEditor(_ existing: Subscription?) {
        guard let id = model.selectedProfileID else { return }
        subscribing = SubscribeTarget(profileID: id, existing: existing)
    }

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { layout.sidebar.isCollapsed ? .detailOnly : .all },
            set: { visibility in
                if visibility == .detailOnly { layout.sidebar.collapse() } else { layout.sidebar.expand() }
            }
        )
    }
}

/// What the subscribe sheet is for: a new subscription on a broker, or an existing one.
struct SubscribeTarget: Identifiable {
    let profileID: UUID
    let existing: Subscription?
    var id: String { "\(profileID)-\(existing?.id.uuidString ?? "new")" }
}

/// A retained command waiting for the user to confirm, and the broker it is for.
struct PendingCommand: Identifiable {
    let match: CommandMatch
    let profileID: UUID
    var id: UUID { match.id }
}

/// Connect or disconnect the selected broker. In the toolbar rather than hover-only, so
/// it is reachable by keyboard and visible to assistive technology.
struct ConnectButton: View {
    let model: AppModel

    var body: some View {
        let id = model.selectedProfileID
        let action = (id.map { model.state(for: $0) } ?? .disconnected).connectAction

        Button {
            guard let id else { return }
            Task { await model.toggleConnection(id) }
        } label: {
            Label(action.title, systemImage: action.systemImage)
        }
        // Not disabled while busy: that is exactly when a broker that keeps retrying
        // needs stopping.
        .disabled(id == nil)
        .help(help(for: action))
    }

    private func help(for action: ConnectAction) -> String {
        switch action {
        case .connect: "Connect to the selected broker (⌘K)"
        case .disconnect: "Disconnect from the selected broker (⌘K)"
        case .stopConnecting: "Stop trying to connect to the selected broker (⌘K)"
        }
    }
}

/// Draggable divider. The whole 6pt strip is the hit target, with a hairline drawn
/// inside it, so the pointer does not have to find a 1pt line.
struct PaneDivider: View {
    /// .horizontal splits side by side and drags left and right; .vertical stacks panes
    /// and drags up and down.
    var axis: Axis = .horizontal
    let onChanged: (Double) -> Void
    let onEnded: () -> Void

    var body: some View {
        ZStack {
            Color.clear
            if axis == .horizontal {
                Rectangle().fill(.separator).frame(width: 1)
            } else {
                Rectangle().fill(.separator).frame(height: 1)
            }
        }
        .frame(width: axis == .horizontal ? 6 : nil, height: axis == .vertical ? 6 : nil)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            } else {
                NSCursor.pop()
            }
        }
        // Global coordinate space: the divider moves as it is dragged, so a translation
        // measured in its own space would shrink every frame.
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    onChanged(axis == .horizontal
                              ? drag.location.x - drag.startLocation.x
                              : drag.location.y - drag.startLocation.y)
                }
                .onEnded { _ in onEnded() }
        )
    }
}

/// Before macOS 26 a collapsed pane leaves a rail behind so it can be brought back
/// without the menu.
struct CollapsedRail: View {
    let label: String
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: PaneState.railWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(0.4))
        .help("Show \(label)")
        .accessibilityLabel("Show \(label)")
    }
}

/// The tree itself lands in Milestone 5; until then say so rather than claiming the user
/// needs to connect when they already have.
struct TopicTreePane: View {
    let model: AppModel

    var body: some View {
        if let id = model.selectedProfileID, let statistics = model.statistics(for: id) {
            Placeholder(
                icon: "list.bullet.indent",
                title: "\(statistics.topicCount) topics seen",
                detail: "The browsable topic tree is not built yet."
            )
        } else {
            Placeholder(
                icon: "list.bullet.indent",
                title: "Topic tree",
                detail: "Connect to a broker to browse topics."
            )
        }
    }
}

struct Placeholder: View {
    let icon: String
    let title: String
    let detail: String
    /// An optional button under the text: the next step, where it is needed.
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
            if let action {
                Button(action.title, action: action.run)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
