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

    /// This pane's width and collapsed state within `limits`' minimum and maximum.
    ///
    /// Limits are saved with the layout, so without this a limit raised in a later
    /// version would never reach a layout saved before it.
    public func clamped(to limits: PaneState) -> PaneState {
        PaneState(
            preferredWidth: expandedWidth,
            minimumWidth: limits.minimumWidth,
            maximumWidth: limits.maximumWidth,
            isCollapsed: isCollapsed
        )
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

/// Window layout: which panes are showing and how big they are.
public struct LayoutState: Codable, Sendable, Equatable {
    public static let defaultPayloadHeight: Double = 360
    public static let minimumPayloadHeight: Double = 120
    /// The message list keeps at least this much when the payload pane grows.
    public static let minimumStreamHeight: Double = 160

    public var sidebar: PaneState
    public var topicTree: PaneState
    /// Height of the payload inspector under the message list, as last dragged.
    public private(set) var payloadHeight: Double
    /// Whether the publish inspector is showing. Closed by default: most sessions only
    /// watch, and an empty composer would be clutter.
    public var isPublishPanelOpen: Bool

    public init(
        // The minimum keeps the sidebar's footer (Add Broker, New Folder, GitHub) on one line.
        sidebar: PaneState = PaneState(preferredWidth: 300, minimumWidth: 240, maximumWidth: 480),
        topicTree: PaneState = PaneState(preferredWidth: 320, minimumWidth: 200, maximumWidth: 700),
        payloadHeight: Double = LayoutState.defaultPayloadHeight,
        isPublishPanelOpen: Bool = false
    ) {
        self.sidebar = sidebar
        self.topicTree = topicTree
        self.payloadHeight = max(payloadHeight, Self.minimumPayloadHeight)
        self.isPublishPanelOpen = isPublishPanelOpen
    }

    private enum CodingKeys: String, CodingKey {
        case sidebar, topicTree, payloadHeight, isPublishPanelOpen
    }

    /// Written by hand so a layout saved before a field existed keeps the rest of itself.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LayoutState()
        sidebar = try container.decodeIfPresent(PaneState.self, forKey: .sidebar)?
            .clamped(to: defaults.sidebar) ?? defaults.sidebar
        topicTree = try container.decodeIfPresent(PaneState.self, forKey: .topicTree)?
            .clamped(to: defaults.topicTree) ?? defaults.topicTree
        payloadHeight = try container.decodeIfPresent(Double.self, forKey: .payloadHeight)
            ?? defaults.payloadHeight
        isPublishPanelOpen = try container.decodeIfPresent(Bool.self, forKey: .isPublishPanelOpen)
            ?? defaults.isPublishPanelOpen
    }

    /// The payload pane's height in a pane `available` points tall: the saved height,
    /// shrunk if needed so the message list keeps its minimum.
    public func payloadHeight(fitting available: Double) -> Double {
        Self.clampPayload(payloadHeight, available: available)
    }

    /// Sets the payload pane's height, within what a pane `available` points tall allows.
    public mutating func resizePayload(to height: Double, available: Double) {
        payloadHeight = Self.clampPayload(height, available: available)
    }

    private static func clampPayload(_ height: Double, available: Double) -> Double {
        let maximum = max(minimumPayloadHeight, available - minimumStreamHeight)
        return min(max(height, minimumPayloadHeight), maximum)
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
