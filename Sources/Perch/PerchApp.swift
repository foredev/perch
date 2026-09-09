import PerchCore
import SwiftUI

@main
struct PerchApp: App {
    @State private var layout = LayoutState()

    var body: some Scene {
        WindowGroup {
            RootView(layout: $layout)
        }
        .defaultSize(width: 1_280, height: 800)
        .commands {
            CommandGroup(after: .sidebar) {
                Button(layout.sidebar.isCollapsed ? "Show Connections" : "Hide Connections") {
                    layout.sidebar.toggle()
                }
                .keyboardShortcut("1", modifiers: .command)

                Button(layout.topicTree.isCollapsed ? "Show Topic Tree" : "Hide Topic Tree") {
                    layout.topicTree.toggle()
                }
                .keyboardShortcut("2", modifiers: .command)
            }
        }
    }
}
