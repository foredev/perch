import PerchCore
import SwiftUI

struct RootView: View {
    @Binding var layout: LayoutState
    @SceneStorage("layout") private var storedLayout: String = ""

    var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            ConnectionsSidebar()
                .navigationSplitViewColumnWidth(
                    min: layout.sidebar.minimumWidth,
                    ideal: layout.sidebar.currentWidth,
                    max: layout.sidebar.maximumWidth
                )
        } detail: {
            HSplitView {
                if layout.topicTree.needsUpdates {
                    TopicTreePane()
                        .frame(
                            minWidth: layout.topicTree.minimumWidth,
                            idealWidth: layout.topicTree.currentWidth,
                            maxWidth: layout.topicTree.maximumWidth
                        )
                } else {
                    CollapsedRail(label: "Topic Tree") { layout.topicTree.expand() }
                }

                MessagePane()
                    .frame(minWidth: 420)
            }
        }
        .navigationTitle("Perch")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    layout.topicTree.toggle()
                } label: {
                    Label("Toggle Topic Tree", systemImage: "sidebar.squares.left")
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

/// A collapsed pane leaves a rail behind so it can be brought back without the menu.
struct CollapsedRail: View {
    let label: String
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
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
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
