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

    private var connectLabel: String {
        guard let id = model.selectedProfileID else { return "Connect" }
        return model.state(for: id).isConnected ? "Disconnect" : "Connect"
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, layout: layout)
        }
        .defaultSize(width: 1_280, height: 800)
        .commands {
            CommandMenu("Connection") {
                Button(connectLabel) {
                    guard let id = model.selectedProfileID else { return }
                    Task { await model.toggleConnection(id) }
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(model.selectedProfileID == nil)

                Button("Pause Stream") {
                    guard let id = model.selectedProfileID else { return }
                    model.togglePause(id)
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(model.selectedProfileID.map { model.store(for: $0) == nil } ?? true)

                Button("Clear Received Messages") {
                    guard let id = model.selectedProfileID else { return }
                    model.clearHistory(id)
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.selectedProfileID.map { model.store(for: $0) == nil } ?? true)

                Button("Resubscribe") {
                    guard let id = model.selectedProfileID else { return }
                    Task { await model.subscribe(id) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selectedProfileID.map { !model.state(for: $0).isConnected } ?? true)
            }
            CommandGroup(replacing: .textEditing) {
                Button("Find in Payloads") {
                    NotificationCenter.default.post(name: .perchFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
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
