import Foundation
import Testing
@testable import PerchCore

@Suite struct MessageStoreTests {
    private func store(capacity: Int = 100, byteBudget: Int = 1 << 20) -> MessageStore {
        MessageStore(capacity: capacity, byteBudget: byteBudget)
    }

    @Test func ingestingUpdatesRingIndexAndTree() {
        let store = store()

        store.ingest(topic: "fore/tele/unit-7/status", payload: Data(#"{"soc":1}"#.utf8), qos: .atLeastOnce, retained: false)

        #expect(store.statistics.messageCount == 1)
        #expect(store.topicIndex.count == 1)
        #expect(store.tree.node(at: ["fore", "tele", "unit-7", "status"])?.messageCount == 1)
        let latest = store.ring.mostRecent(1).first
        #expect(latest?.qos == .atLeastOnce)
        #expect(store.topicIndex.topic(for: latest!.topicID) == "fore/tele/unit-7/status")
    }

    @Test func sequenceNumbersAreAssignedInOrder() {
        let store = store()

        for index in 0..<5 {
            store.ingest(topic: "a/\(index)", payload: Data(), qos: .atMostOnce, retained: false)
        }

        #expect(store.ring.snapshot().map(\.id) == [1, 2, 3, 4, 5])
    }

    @Test func payloadBytesSurviveExactly() {
        let store = store()
        let payload = Data([0x00, 0xFF, 0x10, 0x80, 0x7F, 0x00])

        store.ingest(topic: "binary", payload: payload, qos: .atMostOnce, retained: false)

        #expect(store.ring.mostRecent(1).first?.payload == payload)
    }

    @Test func dirtyFlagIsSetOnIngestAndClearedByDrain() {
        let store = store()
        #expect(store.isDirty == false)

        store.ingest(topic: "a", payload: Data(), qos: .atMostOnce, retained: false)
        #expect(store.isDirty)

        _ = store.drain()
        #expect(store.isDirty == false)
    }

    @Test func drainWithNoTrafficReportsNothingToDo() {
        let store = store()

        #expect(store.drain() == nil)
    }

    @Test func drainReportsWhatArrivedSinceTheLastDrain() {
        let store = store()
        store.ingest(topic: "a", payload: Data([1]), qos: .atMostOnce, retained: false)
        store.ingest(topic: "b", payload: Data([2]), qos: .atMostOnce, retained: false)

        let update = store.drain()

        #expect(update?.newMessageCount == 2)
        #expect(update?.statistics.messageCount == 2)
    }

    @Test func statisticsCountTotalDroppedAndTopics() {
        let store = store(capacity: 3)

        for index in 0..<10 {
            store.ingest(topic: "a/\(index % 2)", payload: Data([1]), qos: .atMostOnce, retained: false)
        }

        #expect(store.statistics.totalIngested == 10)
        #expect(store.statistics.droppedCount == 7)
        #expect(store.statistics.messageCount == 3)
        #expect(store.statistics.topicCount == 2)
    }

    @Test func pausingStopsDrainingButNotIngesting() {
        let store = store()
        store.isPaused = true

        store.ingest(topic: "a", payload: Data([1]), qos: .atMostOnce, retained: false)

        // Pause is a UI concern: the network keeps filling the ring so nothing is missed.
        #expect(store.drain() == nil)
        #expect(store.statistics.messageCount == 1)

        store.isPaused = false
        #expect(store.drain()?.newMessageCount == 1)
    }

    @Test func clearResetsEverything() {
        let store = store()
        store.ingest(topic: "a/b", payload: Data([1]), qos: .atMostOnce, retained: false)

        store.clear()

        #expect(store.statistics.messageCount == 0)
        #expect(store.statistics.totalIngested == 0)
        #expect(store.tree.nodeCount == 0)
        #expect(store.topicIndex.count == 0)
    }

    @Test func overallRateIsReported() {
        let store = store(capacity: 10_000)
        let start = Date(timeIntervalSince1970: 5_000)

        for step in 0..<600 {
            store.ingest(
                topic: "a",
                payload: Data([1]),
                qos: .atMostOnce,
                retained: false,
                at: start.addingTimeInterval(Double(step) * 0.01)
            )
        }

        let rate = store.messagesPerSecond(asOf: start.addingTimeInterval(6))
        #expect(rate > 90)
        #expect(rate < 110)
    }
}

@Suite struct CoalescerTests {
    @Test func manyIngestsProduceOneFlushPerInterval() async throws {
        let store = MessageStore(capacity: 100_000, byteBudget: 1 << 22)
        let flushes = Counter()
        let coalescer = Coalescer(store: store, interval: .milliseconds(50)) { _ in
            flushes.increment()
        }
        coalescer.start()
        defer { coalescer.stop() }

        for index in 0..<10_000 {
            store.ingest(topic: "a/\(index % 50)", payload: Data([1]), qos: .atMostOnce, retained: false)
        }
        try await Task.sleep(for: .milliseconds(250))

        // Ten thousand messages must not mean ten thousand UI updates.
        #expect(flushes.value > 0)
        #expect(flushes.value <= 8)
    }

    @Test func nothingIsFlushedWhenNothingChanged() async throws {
        let store = MessageStore(capacity: 100, byteBudget: 1 << 20)
        let flushes = Counter()
        let coalescer = Coalescer(store: store, interval: .milliseconds(20)) { _ in
            flushes.increment()
        }
        coalescer.start()
        defer { coalescer.stop() }

        try await Task.sleep(for: .milliseconds(200))

        #expect(flushes.value == 0)
    }

    @Test func stoppingPreventsFurtherFlushes() async throws {
        let store = MessageStore(capacity: 100, byteBudget: 1 << 20)
        let flushes = Counter()
        let coalescer = Coalescer(store: store, interval: .milliseconds(20)) { _ in
            flushes.increment()
        }
        coalescer.start()
        store.ingest(topic: "a", payload: Data([1]), qos: .atMostOnce, retained: false)
        try await Task.sleep(for: .milliseconds(100))
        let afterStart = flushes.value

        coalescer.stop()
        store.ingest(topic: "b", payload: Data([1]), qos: .atMostOnce, retained: false)
        try await Task.sleep(for: .milliseconds(150))

        #expect(flushes.value == afterStart)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
