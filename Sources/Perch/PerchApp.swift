import PerchCore
import SwiftUI

@main
struct PerchApp: App {
    /// The stored string is the single source of truth. An earlier version kept a
    /// separate @State copy and restored it in onAppear, which lost the saved layout on
    /// relaunch: the default value was written back before the restore ran.
    ///
    /// v2: v1 never recorded the sidebar's dragged width, so every saved v1 layout holds
    /// the old 220-point default and would hide the wider one.
    @AppStorage("layout.v2") private var storedLayout: String = ""
    @State private var model = AppModel()

    private var layout: Binding<LayoutState> {
        Binding(
            get: { LayoutState.restore(from: storedLayout) },
            set: { storedLayout = $0.storedValue }
        )
    }

    private var connectLabel: String {
        guard let id = model.selectedProfileID else { return "Connect" }
        return model.state(for: id).connectAction.title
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

                Button("Add Subscription…") {
                    NotificationCenter.default.post(name: .perchAddSubscription, object: nil)
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(model.selectedProfileID == nil)

                Button(layout.wrappedValue.isPublishPanelOpen ? "Hide Publish Panel" : "Publish…") {
                    layout.isPublishPanelOpen.wrappedValue.toggle()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Divider()

                // No Space shortcut here: a menu key equivalent wins over text fields, so
                // every space typed into a topic or payload paused the stream. The stream
                // and the tree handle Space themselves while they have focus.
                Button("Pause Stream") {
                    guard let id = model.selectedProfileID else { return }
                    model.togglePause(id)
                }
                .disabled(model.selectedProfileID.map { model.store(for: $0) == nil } ?? true)

                Button("Clear Received Messages") {
                    guard let id = model.selectedProfileID else { return }
                    model.clearHistory(id)
                }
                // Not ⌘⌫, which text fields use to delete to the start of the line: as a
                // menu shortcut it cleared every message instead.
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model.selectedProfileID.map { model.store(for: $0) == nil } ?? true)

                Button("Resubscribe") {
                    guard let id = model.selectedProfileID else { return }
                    Task { await model.subscribe(id) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selectedProfileID.map { !model.state(for: $0).isConnected } ?? true)
            }
            // Perch has nothing to print, and the default Page Setup… would claim ⇧⌘P
            // from Publish….
            CommandGroup(replacing: .printItem) {}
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
            HelpCommands()
        }

        Window(AppName.aboutTitle, id: PerchWindow.about) {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        Window("Acknowledgements", id: PerchWindow.acknowledgements) {
            AcknowledgementsView()
        }
        .defaultSize(width: 640, height: 560)
        .restorationBehavior(.disabled)
    }
}
