import PerchCore
import SwiftUI

struct RootView: View {
    @Binding var layout: LayoutState
    @SceneStorage("layout") private var storedLayout: String = ""
    /// Width the tree pane had when the current divider drag began.
    @State private var dragStartWidth: Double?

    var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            ConnectionsSidebar()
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
                    TopicTreePane()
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

                MessagePane()
                    .frame(minWidth: 360, maxWidth: .infinity)
            }
        }
        .navigationTitle("Perch")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { layout.topicTree.toggle() }
                } label: {
                    Label("Toggle Topic Tree", systemImage: "list.bullet.indent")
                }
                .help("Show or hide the topic tree (⌘2)")
            }
        }
        .onAppear(perform: restoreLayout)
        .onChange(of: layout) { _, new in storedLayout = new.storedValue }
    }

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { layout.sidebar.isCollapsed ? .detailOnly : .all },
            set: { visibility in
                if visibility == .detailOnly { layout.sidebar.collapse() } else { layout.sidebar.expand() }
            }
        )
    }

    /// A layout written by an older build may no longer decode; defaults are fine then.
    private func restoreLayout() {
        guard !storedLayout.isEmpty, let restored = try? LayoutState(storedValue: storedLayout) else { return }
        layout = restored
    }
}

/// Draggable divider with a wider invisible hit area than its visible hairline.
struct PaneDivider: View {
    let onChanged: (Double) -> Void
    let onEnded: () -> Void

    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .overlay {
                Rectangle()
                    .fill(.clear)
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { onChanged($0.translation.width) }
                            .onEnded { _ in onEnded() }
                    )
            }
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

struct ConnectionsSidebar: View {
    var body: some View {
        List {
            Section("Connections") {
                Text("No brokers yet").foregroundStyle(.secondary)
            }
            Section("Subscriptions") {
                Text("No subscriptions").foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }
}

struct TopicTreePane: View {
    var body: some View {
        Placeholder(icon: "list.bullet.indent", title: "Topic tree", detail: "Connect to a broker to browse topics.")
    }
}

struct MessagePane: View {
    var body: some View {
        Placeholder(icon: "waveform", title: "No messages", detail: "Subscribe to a topic filter to see traffic.")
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
