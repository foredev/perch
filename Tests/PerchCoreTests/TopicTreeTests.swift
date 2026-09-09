import Foundation
import Testing
@testable import PerchCore

@Suite struct TopicIndexTests {
    @Test func sameTopicInternsToTheSameID() {
        let index = TopicIndex()

        let first = index.id(for: "fore/tele/unit-7/status")
        let second = index.id(for: "fore/tele/unit-7/status")

        #expect(first == second)
    }

    @Test func differentTopicsGetDifferentIDs() {
        let index = TopicIndex()

        #expect(index.id(for: "a/b") != index.id(for: "a/c"))
    }

    @Test func theStringIsRecoverableFromTheID() {
        let index = TopicIndex()
        let id = index.id(for: "fore/cmd/unit-7")

        #expect(index.topic(for: id) == "fore/cmd/unit-7")
    }

    @Test func unknownIDHasNoTopic() {
        let index = TopicIndex()

        #expect(index.topic(for: TopicID(999)) == nil)
    }

    @Test func countReflectsDistinctTopics() {
        let index = TopicIndex()

        _ = index.id(for: "a")
        _ = index.id(for: "b")
        _ = index.id(for: "a")

        #expect(index.count == 2)
    }
}

@Suite struct TopicTreeTests {
    private func record(
        _ tree: TopicTree,
        _ topic: String,
        retained: Bool = false,
        bytes: Int = 4,
        at time: Date = Date(timeIntervalSince1970: 0)
    ) {
        tree.record(topic: topic, messageID: 1, retained: retained, byteCount: bytes, at: time)
    }

    @Test func insertingBuildsOneNodePerLevel() {
        let tree = TopicTree()

        record(tree, "a/b/c")

        #expect(tree.node(at: ["a"]) != nil)
        #expect(tree.node(at: ["a", "b"]) != nil)
        #expect(tree.node(at: ["a", "b", "c"]) != nil)
        #expect(tree.nodeCount == 3)
    }

    @Test func countsAccumulateAtEveryLevel() {
        let tree = TopicTree()

        record(tree, "a/b/c")
        record(tree, "a/b/d")

        // A parent's count is the traffic beneath it, which is what makes the tree useful.
        #expect(tree.node(at: ["a"])?.messageCount == 2)
        #expect(tree.node(at: ["a", "b"])?.messageCount == 2)
        #expect(tree.node(at: ["a", "b", "c"])?.messageCount == 1)
        #expect(tree.node(at: ["a", "b", "d"])?.messageCount == 1)
    }

    @Test func byteCountsAccumulateToo() {
        let tree = TopicTree()

        record(tree, "a/b", bytes: 100)
        record(tree, "a/c", bytes: 50)

        #expect(tree.node(at: ["a"])?.byteCount == 150)
    }

    @Test func retainedFlagIsSetOnTheLeaf() {
        let tree = TopicTree()

        record(tree, "a/b", retained: true)

        #expect(tree.node(at: ["a", "b"])?.isRetained == true)
        // Only the topic that carries the retained message, not its parents.
        #expect(tree.node(at: ["a"])?.isRetained == false)
    }

    @Test func emptyRetainedPayloadClearsTheFlag() {
        let tree = TopicTree()
        record(tree, "a/b", retained: true, bytes: 12)

        // This is exactly what "clear retained" publishes.
        record(tree, "a/b", retained: true, bytes: 0)

        #expect(tree.node(at: ["a", "b"])?.isRetained == false)
    }

    @Test func emptyLevelsArePreserved() {
        let tree = TopicTree()

        record(tree, "a//b")

        // MQTT treats an empty level as a level; collapsing it would show a false hierarchy.
        #expect(tree.nodeCount == 3)
        #expect(tree.node(at: ["a", "", "b"]) != nil)
    }

    @Test func leadingSlashIsALevel() {
        let tree = TopicTree()

        record(tree, "/a")

        #expect(tree.node(at: ["", "a"]) != nil)
    }

    @Test func systemTopicsStaySeparateFromOrdinaryOnes() {
        let tree = TopicTree()

        record(tree, "$SYS/broker/uptime")
        record(tree, "SYS/broker/uptime")

        #expect(tree.node(at: ["$SYS"])?.messageCount == 1)
        #expect(tree.node(at: ["SYS"])?.messageCount == 1)
    }

    @Test func childrenAreSortedForStableDisplay() {
        let tree = TopicTree()

        record(tree, "a/zebra")
        record(tree, "a/ant")
        record(tree, "a/moose")

        #expect(tree.children(at: ["a"]).map(\.name) == ["ant", "moose", "zebra"])
    }

    @Test func nodeCapStopsCreatingNodesButKeepsCounting() {
        let tree = TopicTree(nodeCap: 3)

        record(tree, "a/b")          // creates a, a/b
        record(tree, "a/c")          // creates a/c -> at the cap
        record(tree, "d/e")          // must not create more
        record(tree, "a/b")          // an existing node still counts

        #expect(tree.nodeCount == 3)
        #expect(tree.isCapped)
        #expect(tree.node(at: ["a", "b"])?.messageCount == 2)
        #expect(tree.node(at: ["d"]) == nil)
    }

    @Test func lastMessageIDIsTrackedPerTopic() {
        let tree = TopicTree()

        tree.record(topic: "a/b", messageID: 41, retained: false, byteCount: 1, at: Date())
        tree.record(topic: "a/b", messageID: 42, retained: false, byteCount: 1, at: Date())

        #expect(tree.node(at: ["a", "b"])?.lastMessageID == 42)
    }

    @Test func rateIsReportedPerTopic() {
        let tree = TopicTree()
        let start = Date(timeIntervalSince1970: 1_000)

        // Traffic must outlast the meter's smoothing window to converge: one second of
        // 100/s read through a two-second window is legitimately ~40/s, not ~100/s.
        for step in 0..<600 {
            tree.record(
                topic: "a/b",
                messageID: UInt64(step),
                retained: false,
                byteCount: 1,
                at: start.addingTimeInterval(Double(step) * 0.01)
            )
        }

        let rate = tree.node(at: ["a", "b"], asOf: start.addingTimeInterval(6))?.messagesPerSecond ?? 0
        #expect(rate > 90)
        #expect(rate < 110)
    }

    @Test func retainedFlagCanBeClearedDirectly() {
        let tree = TopicTree()
        record(tree, "a/b", retained: true)

        tree.clearRetainedFlag(topic: "a/b")

        #expect(tree.node(at: ["a", "b"])?.isRetained == false)
        // Clearing a flag must not disturb the counters.
        #expect(tree.node(at: ["a", "b"])?.messageCount == 1)
    }

    @Test func clearingTheFlagOnAnUnknownTopicIsHarmless() {
        let tree = TopicTree()
        record(tree, "a/b", retained: true)

        tree.clearRetainedFlag(topic: "nothing/here")

        #expect(tree.node(at: ["a", "b"])?.isRetained == true)
    }

    @Test func clearRemovesEverything() {
        let tree = TopicTree()
        record(tree, "a/b/c")

        tree.clear()

        #expect(tree.nodeCount == 0)
        #expect(tree.node(at: ["a"]) == nil)
    }
}
