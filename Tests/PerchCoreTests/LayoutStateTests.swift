import Foundation
import Testing
@testable import PerchCore

@Suite struct PaneStateTests {
    @Test func paneStartsExpandedAtItsPreferredWidth() {
        let pane = PaneState(preferredWidth: 320)

        #expect(pane.isCollapsed == false)
        #expect(pane.currentWidth == 320)
    }

    @Test func collapsingReportsRailWidth() {
        var pane = PaneState(preferredWidth: 320)

        pane.collapse()

        #expect(pane.isCollapsed)
        #expect(pane.currentWidth == PaneState.railWidth)
        #expect(PaneState.railWidth == 28)
    }

    @Test func restoringReturnsThePreviousWidth() {
        var pane = PaneState(preferredWidth: 320)
        pane.resize(to: 415)

        pane.collapse()
        pane.expand()

        #expect(pane.isCollapsed == false)
        #expect(pane.currentWidth == 415)
    }

    @Test func togglingFlipsCollapsedState() {
        var pane = PaneState(preferredWidth: 320)

        pane.toggle()
        #expect(pane.isCollapsed)

        pane.toggle()
        #expect(pane.isCollapsed == false)
        #expect(pane.currentWidth == 320)
    }

    @Test func widthIsClampedToBounds() {
        var pane = PaneState(preferredWidth: 320, minimumWidth: 180, maximumWidth: 600)

        // Above the snap-shut threshold (minimum / 2), so this clamps rather than collapses.
        pane.resize(to: 120)
        #expect(pane.currentWidth == 180)
        #expect(pane.isCollapsed == false)

        pane.resize(to: 5_000)
        #expect(pane.currentWidth == 600)
    }

    @Test func resizingBelowHalfTheMinimumSnapsCollapsed() {
        var pane = PaneState(preferredWidth: 320, minimumWidth: 180, maximumWidth: 600)

        // Dragging a divider hard to the left should snap shut, as it does in Finder.
        pane.resize(to: 60)

        #expect(pane.isCollapsed)
    }

    @Test func resizingWhileCollapsedReopensThePane() {
        var pane = PaneState(preferredWidth: 320)
        pane.collapse()

        pane.resize(to: 300)

        #expect(pane.isCollapsed == false)
        #expect(pane.currentWidth == 300)
    }

    @Test func collapsedPaneNeedsNoUIUpdates() {
        var pane = PaneState(preferredWidth: 320)

        #expect(pane.needsUpdates)
        pane.collapse()
        // The drain skips hidden panes, which is what buys frames under a firehose.
        #expect(pane.needsUpdates == false)
    }
}

@Suite struct LayoutStateTests {
    @Test func bothPanesStartVisible() {
        let layout = LayoutState()

        #expect(layout.sidebar.isCollapsed == false)
        #expect(layout.topicTree.isCollapsed == false)
    }

    @Test func panesToggleIndependently() {
        var layout = LayoutState()

        layout.topicTree.toggle()

        #expect(layout.topicTree.isCollapsed)
        #expect(layout.sidebar.isCollapsed == false)
    }

    @Test func layoutRoundTripsThroughItsStoredRepresentation() throws {
        var layout = LayoutState()
        layout.sidebar.resize(to: 260)
        layout.topicTree.collapse()

        let restored = try LayoutState(storedValue: layout.storedValue)

        #expect(restored.sidebar.currentWidth == 260)
        #expect(restored.topicTree.isCollapsed)
        #expect(restored == layout)
    }

    @Test func payloadHeightIsRemembered() throws {
        var layout = LayoutState()
        layout.resizePayload(to: 420, available: 900)

        let restored = try LayoutState(storedValue: layout.storedValue)

        #expect(restored.payloadHeight == 420)
    }

    @Test func payloadPaneLeavesRoomForTheMessageList() {
        var layout = LayoutState()

        layout.resizePayload(to: 2_000, available: 700)
        #expect(layout.payloadHeight == 700 - LayoutState.minimumStreamHeight)

        layout.resizePayload(to: 10, available: 700)
        #expect(layout.payloadHeight == LayoutState.minimumPayloadHeight)
    }

    @Test func aSavedPayloadHeightShrinksToFitASmallerWindowWithoutBeingForgotten() {
        var layout = LayoutState()
        layout.resizePayload(to: 500, available: 1_000)

        #expect(layout.payloadHeight(fitting: 400) == 400 - LayoutState.minimumStreamHeight)
        #expect(layout.payloadHeight == 500)
    }

    @Test func aLayoutSavedBeforePayloadHeightExistedKeepsItsPanes() throws {
        var old = LayoutState()
        old.sidebar.resize(to: 300)
        old.topicTree.collapse()
        var json = try #require(try JSONSerialization.jsonObject(with: Data(old.storedValue.utf8)) as? [String: Any])
        json.removeValue(forKey: "payloadHeight")
        let stored = try #require(String(data: JSONSerialization.data(withJSONObject: json), encoding: .utf8))

        let restored = try LayoutState(storedValue: stored)

        #expect(restored.sidebar.currentWidth == 300)
        #expect(restored.topicTree.isCollapsed)
        #expect(restored.payloadHeight == LayoutState.defaultPayloadHeight)
    }

    @Test func thePublishPanelStartsClosedAndIsRemembered() throws {
        #expect(LayoutState().isPublishPanelOpen == false)

        var layout = LayoutState()
        layout.isPublishPanelOpen = true
        let restored = try LayoutState(storedValue: layout.storedValue)

        #expect(restored.isPublishPanelOpen)
    }

    @Test func aLayoutSavedBeforeThePublishPanelExistedStillDecodes() throws {
        // Written by the previous release, which had no publish panel field.
        let stored = """
        {"sidebar":{"isCollapsed":false,"minimumWidth":180,"maximumWidth":480,"expandedWidth":310},\
        "topicTree":{"isCollapsed":true,"minimumWidth":200,"maximumWidth":700,"expandedWidth":320},\
        "payloadHeight":400}
        """

        let restored = try LayoutState(storedValue: stored)

        #expect(restored.sidebar.currentWidth == 310)
        #expect(restored.topicTree.isCollapsed)
        #expect(restored.payloadHeight == 400)
        #expect(restored.isPublishPanelOpen == false)
    }

    @Test func aSavedSidebarNarrowerThanTodaysMinimumWidensToIt() throws {
        // Saved when the minimum was 180, which let the footer's Add Broker wrap.
        let stored = """
        {"sidebar":{"isCollapsed":false,"minimumWidth":180,"maximumWidth":480,"expandedWidth":221}}
        """

        let restored = try LayoutState(storedValue: stored)

        #expect(restored.sidebar.minimumWidth == LayoutState().sidebar.minimumWidth)
        #expect(restored.sidebar.currentWidth == LayoutState().sidebar.minimumWidth)
    }

    @Test func corruptStoredValueFallsBackToDefaults() {
        let restored = try? LayoutState(storedValue: "not-json")

        #expect(restored == nil)
    }
}

@Suite struct PaneDragTests {
    @Test func draggingRightWidensThePane() {
        var pane = PaneState(preferredWidth: 320)

        pane.applyDrag(startWidth: 320, translation: 80)

        #expect(pane.currentWidth == 400)
    }

    @Test func draggingLeftNarrowsThePane() {
        var pane = PaneState(preferredWidth: 320, minimumWidth: 200, maximumWidth: 700)

        pane.applyDrag(startWidth: 320, translation: -60)

        #expect(pane.currentWidth == 260)
    }

    @Test func draggingFarLeftSnapsShut() {
        var pane = PaneState(preferredWidth: 320, minimumWidth: 200, maximumWidth: 700)

        pane.applyDrag(startWidth: 320, translation: -280)

        #expect(pane.isCollapsed)
    }

    @Test func draggingBeyondMaximumClamps() {
        var pane = PaneState(preferredWidth: 320, minimumWidth: 200, maximumWidth: 700)

        pane.applyDrag(startWidth: 320, translation: 2_000)

        #expect(pane.currentWidth == 700)
    }

    @Test func draggingACollapsedPaneOpensItFromTheRail() {
        var pane = PaneState(preferredWidth: 320, minimumWidth: 200, maximumWidth: 700)
        pane.collapse()

        // A drag starting from the rail should reopen at rail + translation, clamped up
        // to the minimum, rather than jumping back to the old width.
        pane.applyDrag(startWidth: PaneState.railWidth, translation: 300)

        #expect(pane.isCollapsed == false)
        #expect(pane.currentWidth == 328)
    }
}

@Suite struct LayoutRestoreTests {
    @Test func restoringAnEmptyValueGivesDefaults() {
        // First launch: nothing stored yet.
        #expect(LayoutState.restore(from: "") == LayoutState())
    }

    @Test func restoringGarbageGivesDefaults() {
        // A value written by an older build must not prevent the window opening.
        #expect(LayoutState.restore(from: "{ not json") == LayoutState())
    }

    @Test func restoringARealValueRoundTrips() {
        var layout = LayoutState()
        layout.topicTree.collapse()
        layout.sidebar.resize(to: 300)

        let restored = LayoutState.restore(from: layout.storedValue)

        #expect(restored == layout)
        #expect(restored.topicTree.isCollapsed)
        #expect(restored.sidebar.currentWidth == 300)
    }
}
