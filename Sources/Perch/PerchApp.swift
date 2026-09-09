import PerchCore
import SwiftUI

@main
struct PerchApp: App {
    /// The stored string is the single source of truth. An earlier version kept a
    /// separate @State copy and restored it in onAppear, which lost the saved layout on
    /// relaunch: the default value was written back before the restore ran.
    @AppStorage("layout.v1") private var storedLayout: String = ""
    @State private var model = AppModel()

    private var layout: Binding<LayoutState> {
        Binding(
            get: { LayoutState.restore(from: storedLayout) },
            set: { storedLayout = $0.storedValue }
        )
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, layout: layout)
        }
        .defaultSize(width: 1_280, height: 800)
        .commands {
            CommandGroup(after: .sidebar) {
                Button(layout.wrappedValue.sidebar.isCollapsed ? "Show Connections" : "Hide Connections") {
                    layout.sidebar.wrappedValue.toggle()
                }
                .keyboardShortcut("1", modifiers: .command)

                Button(layout.wrappedValue.topicTree.isCollapsed ? "Show Topic Tree" : "Hide Topic Tree") {
                    layout.topicTree.wrappedValue.toggle()
                }
                .keyboardShortcut("2", modifiers: .command)
            }
        }
    }
}
