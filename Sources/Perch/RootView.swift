import PerchCore
import SwiftUI

struct RootView: View {
    let model: AppModel
    @Binding var layout: LayoutState
    @State private var editing: EditorTarget?
    /// Shared so selecting a topic in the tree narrows the stream.
    @State private var streamFilter = MessageFilter()
    /// Shared so the main pane can show the selected topic's history.
    @State private var selectedTopic: String?
    /// Shared so the topic tree can switch the main pane to the chart.
    @State private var mainTab: MainTab = .messages
    /// Width the tree pane had when the current divider drag began.
    @State private var dragStartWidth: Double?

    var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            ConnectionsSidebar(model: model, editing: $editing)
                .navigationSplitViewColumnWidth(
                    min: layout.sidebar.minimumWidth,
                    ideal: layout.sidebar.currentWidth,
                    max: layout.sidebar.maximumWidth
                )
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
                                selectedTopic: $selectedTopic,
                                mainTab: $mainTab
                            )
                                .id(id)
                        } else {
                            TopicTreePane(model: model)
                        }
                    }
                    .frame(width: layout.topicTree.currentWidth)
                } else {
                    CollapsedRail(label: "Topic Tree") {
                        withAnimation(.easeOut(duration: 0.15)) { layout.topicTree.expand() }
                    }
                }

                PaneDivider(
                    onChanged: { translation in
                        let start = dragStartWidth ?? layout.topicTree.currentWidth
                        dragStartWidth = start
                        layout.topicTree.applyDrag(startWidth: start, translation: translation)
                    },
                    onEnded: { dragStartWidth = nil }
                )

                if let id = model.selectedProfileID {
                    MessagePane(
                        model: model,
                        profileID: id,
                        filter: $streamFilter,
                        selectedTopic: $selectedTopic,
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
                    .frame(minWidth: 360, maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Perch")
        .sheet(item: $editing) { target in
            BrokerEditor(model: model, existing: target.profile, newFolder: target.newFolder)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ConnectButton(model: model)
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

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { layout.sidebar.isCollapsed ? .detailOnly : .all },
            set: { visibility in
                if visibility == .detailOnly { layout.sidebar.collapse() } else { layout.sidebar.expand() }
            }
        )
    }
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
    let onChanged: (Double) -> Void
    let onEnded: () -> Void

    var body: some View {
        ZStack {
            Color.clear
            Rectangle().fill(.separator).frame(width: 1)
        }
        .frame(width: 6)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        // Global coordinate space: the divider moves as it is dragged, so a translation
        // measured in its own space would shrink every frame.
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { onChanged($0.location.x - $0.startLocation.x) }
                .onEnded { _ in onEnded() }
        )
    }
}

/// A collapsed pane leaves a rail behind so it can be brought back without the menu.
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

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
