import Foundation

/// One collapsible pane's geometry.
///
/// Collapsing is not just cosmetic: `needsUpdates` gates the per-frame UI drain, so a
/// hidden pane costs nothing while messages pour in.
public struct PaneState: Codable, Sendable, Equatable {
    /// Width of the thin rail left behind when a pane is collapsed.
    public static let railWidth: Double = 28

    public private(set) var isCollapsed: Bool
    public let minimumWidth: Double
    public let maximumWidth: Double
    /// Width to return to when the pane is expanded again.
    private var expandedWidth: Double

    public init(
        preferredWidth: Double,
        minimumWidth: Double = 180,
        maximumWidth: Double = 600,
        isCollapsed: Bool = false
    ) {
        self.minimumWidth = minimumWidth
        self.maximumWidth = maximumWidth
        self.expandedWidth = min(max(preferredWidth, minimumWidth), maximumWidth)
        self.isCollapsed = isCollapsed
    }

    public var currentWidth: Double {
        isCollapsed ? PaneState.railWidth : expandedWidth
    }

    /// False while collapsed, so the frame drain can skip this pane's work entirely.
    public var needsUpdates: Bool { !isCollapsed }

    public mutating func collapse() {
        isCollapsed = true
    }

    public mutating func expand() {
        isCollapsed = false
    }

    public mutating func toggle() {
        isCollapsed.toggle()
    }

    /// Applies a divider drag of `translation` points from the width the pane had when
    /// the gesture began. Keeping this in the model means the snap and clamp rules are
    /// the same whether a pane is resized by drag, menu or restore.
    public mutating func applyDrag(startWidth: Double, translation: Double) {
        resize(to: startWidth + translation)
    }

    /// Applies a divider drag. Dragging well past the minimum snaps the pane shut,
    /// and dragging a collapsed pane open restores it.
    public mutating func resize(to width: Double) {
        if width < minimumWidth / 2 {
            collapse()
            return
        }
        isCollapsed = false
        expandedWidth = min(max(width, minimumWidth), maximumWidth)
    }
}

/// Window layout: which panes are showing and how wide they are.
public struct LayoutState: Codable, Sendable, Equatable {
    public var sidebar: PaneState
    public var topicTree: PaneState

    public init(
        sidebar: PaneState = PaneState(preferredWidth: 220, minimumWidth: 180, maximumWidth: 420),
        topicTree: PaneState = PaneState(preferredWidth: 320, minimumWidth: 200, maximumWidth: 700)
    ) {
        self.sidebar = sidebar
        self.topicTree = topicTree
    }
}

// Persisted through SwiftUI's @SceneStorage, which stores plain strings.
extension LayoutState {
    public var storedValue: String {
        guard let data = try? JSONEncoder().encode(self),
              let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    public init(storedValue: String) throws {
        self = try JSONDecoder().decode(LayoutState.self, from: Data(storedValue.utf8))
    }

    /// Never fails: an empty store means first launch, and an undecodable one means a
    /// value written by an older build. Neither should stop a window from opening.
    public static func restore(from storedValue: String) -> LayoutState {
        (try? LayoutState(storedValue: storedValue)) ?? LayoutState()
    }
}
