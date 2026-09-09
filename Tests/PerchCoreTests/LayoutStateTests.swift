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
