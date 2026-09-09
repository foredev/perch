import Foundation
import Testing
@testable import PerchCore

@Suite struct TopicOutlineTests {
    private func store(_ topics: [String], retained: Set<String> = []) -> MessageStore {
        let store = MessageStore(capacity: 10_000, byteBudget: 8 << 20)
        for topic in topics {
            store.ingest(
                topic: topic,
                payload: Data(#"{"v":1}"#.utf8),
                qos: .atMostOnce,
                retained: retained.contains(topic)
            )
        }
        return store
    }

    private func outline(_ topics: [String], retained: Set<String> = []) -> TopicOutline {
        TopicOutline(store: store(topics, retained: retained))
    }

    @Test func collapsedOutlineShowsOnlyRoots() {
        let outline = outline(["fore/tele/unit-7/status", "other/thing", "fore/cmd/x"])

        let rows = outline.rows(expanded: [])

        #expect(rows.map(\.name) == ["fore", "other"])
        #expect(rows.allSatisfy { $0.depth == 0 })
    }

    @Test func expandingARootRevealsItsChildrenOnly() {
        let outline = outline(["fore/tele/unit-7/status", "fore/cmd/x"])

        let rows = outline.rows(expanded: ["fore"])

        // Grandchildren stay hidden until their parent is expanded too.
        #expect(rows.map(\.path) == ["fore", "fore/cmd", "fore/tele"])
    }

    @Test func expandingDeeplyRevealsOneLevelAtATime() {
        let outline = outline(["fore/tele/unit-7/status"])

        let rows = outline.rows(expanded: ["fore", "fore/tele"])

        #expect(rows.map(\.path) == ["fore", "fore/tele", "fore/tele/unit-7"])
    }

    @Test func depthIsReportedForIndentation() {
        let outline = outline(["fore/tele/unit-7"])

        let rows = outline.rows(expanded: ["fore", "fore/tele"])

        #expect(rows.map(\.depth) == [0, 1, 2])
    }

    @Test func rowsAreSortedByNameAtEveryLevel() {
        let outline = outline(["a/zebra/x", "a/ant/x", "a/moose/x"])

        let rows = outline.rows(expanded: ["a"])

        #expect(rows.dropFirst().map(\.name) == ["ant", "moose", "zebra"])
    }

    @Test func leavesAreNotExpandable() {
        let outline = outline(["a/b"])

        let rows = outline.rows(expanded: ["a"])

        #expect(rows.first { $0.path == "a" }?.isExpandable == true)
        #expect(rows.first { $0.path == "a/b" }?.isExpandable == false)
    }

    @Test func expandingAnUnknownPathIsIgnored() {
        let outline = outline(["a/b"])

        let rows = outline.rows(expanded: ["does/not/exist"])

        #expect(rows.map(\.path) == ["a"])
    }

    @Test func rowsCarryCountRateRetainedAndChildCount() {
        let store = MessageStore(capacity: 100, byteBudget: 1 << 20)
        let start = Date(timeIntervalSince1970: 1_000)
        for step in 0..<600 {
            store.ingest(
                topic: "a/b",
                payload: Data([1]),
                qos: .atMostOnce,
                retained: step == 599,
                at: start.addingTimeInterval(Double(step) * 0.01)
            )
        }
        let outline = TopicOutline(store: store)

        let rows = outline.rows(expanded: ["a"], asOf: start.addingTimeInterval(6))
        let leaf = rows.first { $0.path == "a/b" }

        #expect(leaf?.messageCount == 600)
        #expect(leaf?.isRetained == true)
        #expect((leaf?.messagesPerSecond ?? 0) > 90)
        #expect(rows.first { $0.path == "a" }?.childCount == 1)
    }

    @Test func cappedTreeIsReported() {
        let store = MessageStore(capacity: 1_000, byteBudget: 1 << 20, nodeCap: 3)
        for index in 0..<50 {
            store.ingest(topic: "junk/\(index)", payload: Data([1]), qos: .atMostOnce, retained: false)
        }

        #expect(TopicOutline(store: store).isCapped)
    }

    @Test func hugeTreeCostsOnlyTheVisibleRows() {
        let store = MessageStore(capacity: 100_000, byteBudget: 64 << 20)
        for index in 0..<50_000 {
            store.ingest(topic: "root-\(index % 50)/branch-\(index)/leaf", payload: Data([1]), qos: .atMostOnce, retained: false)
        }
        let outline = TopicOutline(store: store)

        // Compare like with like rather than against the clock: an absolute threshold
        // measures the machine and the build configuration, and a debug build on a busy
        // machine failed a 16 ms bound that release meets twenty times over.
        let allRoots = Set((0..<50).map { "root-\($0)" })
        let oneStart = ContinuousClock.now
        let fewRows = outline.rows(expanded: ["root-0"])
        let oneCost = ContinuousClock.now - oneStart

        let allStart = ContinuousClock.now
        let manyRows = outline.rows(expanded: allRoots)
        let allCost = ContinuousClock.now - allStart

        // 50 roots plus one expanded root's children — not 50 000 nodes.
        #expect(fewRows.count < 1_200)
        #expect(manyRows.count > 40_000)
        // Laziness is the property under test: showing one branch must cost a fraction of
        // showing them all.
        #expect(oneCost < allCost / 3, "one branch cost \(oneCost), all branches \(allCost)")
        #expect(Double(oneCost / .seconds(1)) < 1, "outline build took \(oneCost)")
    }

    // MARK: - Latest values

    @Test func latestValueForALeafIsItsMostRecentMessage() {
        let store = MessageStore(capacity: 100, byteBudget: 1 << 20)
        store.ingest(topic: "a/b", payload: Data(#"{"v":1}"#.utf8), qos: .atMostOnce, retained: false)
        store.ingest(topic: "a/b", payload: Data(#"{"v":2}"#.utf8), qos: .atMostOnce, retained: false)
        let outline = TopicOutline(store: store)

        let latest = outline.latestValue(at: "a/b")

        #expect(latest?.preview.contains("2") == true)
        #expect(latest?.format == .json)
    }

    @Test func interiorNodesThatNeverReceivedAMessageHaveNoValue() {
        let outline = outline(["fore/tele/unit-7/status"])

        // "fore" is a path segment, not a topic anyone published to.
        #expect(outline.latestValue(at: "fore") == nil)
        #expect(outline.latestValue(at: "fore/tele/unit-7/status") != nil)
    }

    @Test func latestValueIsNilOnceEvicted() {
        let store = MessageStore(capacity: 2, byteBudget: 1 << 20)
        store.ingest(topic: "a/old", payload: Data([1]), qos: .atMostOnce, retained: false)
        store.ingest(topic: "a/new1", payload: Data([1]), qos: .atMostOnce, retained: false)
        store.ingest(topic: "a/new2", payload: Data([1]), qos: .atMostOnce, retained: false)
        let outline = TopicOutline(store: store)

        // The tree still knows the topic existed; the payload is gone with the ring.
        #expect(outline.rows(expanded: ["a"]).contains { $0.path == "a/old" })
        #expect(outline.latestValue(at: "a/old") == nil)
    }

    @Test func latestValuePreviewIsBounded() {
        let store = MessageStore(capacity: 10, byteBudget: 8 << 20)
        store.ingest(topic: "a/big", payload: Data(repeating: 0x41, count: 1 << 20), qos: .atMostOnce, retained: false)
        let outline = TopicOutline(store: store)

        #expect((outline.latestValue(at: "a/big")?.preview.count ?? 0) <= 200)
    }

    // MARK: - Search

    @Test func searchKeepsMatchingLeavesAndTheirAncestors() {
        let outline = outline(["fore/tele/unit-7/status", "fore/cmd/reboot", "other/thing"])

        let rows = outline.rows(expanded: [], search: "reboot")

        // Ancestors are kept so a match stays in context.
        #expect(rows.map(\.path) == ["fore", "fore/cmd", "fore/cmd/reboot"])
    }

    @Test func searchIsCaseInsensitive() {
        let outline = outline(["fore/tele/Unit-7/status"])

        #expect(!outline.rows(expanded: [], search: "unit-7").isEmpty)
    }

    @Test func searchMatchesAnyPathSegment() {
        let outline = outline(["fore/tele/unit-7/status", "other/unrelated"])

        let rows = outline.rows(expanded: [], search: "tele")

        #expect(rows.contains { $0.path == "fore/tele" })
        #expect(!rows.contains { $0.path.hasPrefix("other") })
    }

    @Test func searchRevealsMatchesWithoutExpansion() {
        let outline = outline(["a/b/c/d/deep-match"])

        let rows = outline.rows(expanded: [], search: "deep-match")

        // Nothing is expanded, yet the match and its whole path are visible.
        #expect(rows.count == 5)
        #expect(rows.last?.name == "deep-match")
    }

    @Test func nonMatchingSearchShowsNothing() {
        let outline = outline(["a/b"])

        #expect(outline.rows(expanded: [], search: "nope").isEmpty)
    }

    @Test func emptySearchBehavesAsNoSearch() {
        let outline = outline(["a/b", "c/d"])

        #expect(outline.rows(expanded: [], search: "").map(\.path) == ["a", "c"])
    }
}
