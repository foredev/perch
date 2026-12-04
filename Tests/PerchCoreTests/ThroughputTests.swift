import Foundation
import Testing
@testable import PerchCore

/// Guards so a later change cannot quietly make Perch slow. They print their measurements
/// so a regression is legible rather than just a failed assertion.
@Suite(.serialized) struct ThroughputTests {
    private func elapsed(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        return Double(ContinuousClock.now - start > .zero ? (ContinuousClock.now - start) / .seconds(1) : 0)
    }

    @Test func ingestOfTwoHundredThousandMessagesStaysUnderBudget() {
        let payload = Data(#"{"soc":78.4,"mode":"charging","w":1420}"#.utf8)
        let topics = (0..<2_000).map { "fore/tele/unit-\($0)/status" }
        let count = 200_000

        // Each run gets a fresh store. Its allocation is part of the measurement, but it is
        // tiny next to 200 000 ingests.
        var stores: [MessageStore] = []
        let seconds = fastestSeconds {
            let store = MessageStore(capacity: 250_000, byteBudget: 256 << 20)
            for index in 0..<count {
                store.ingest(topic: topics[index % topics.count], payload: payload, qos: .atMostOnce, retained: false)
            }
            stores.append(store)
        }
        for store in stores {
            #expect(store.statistics.totalIngested == UInt64(count))
            #expect(store.statistics.topicCount == topics.count)
        }

        let rate = Double(count) / seconds
        print(String(format: "ingest: %d messages in %.3f s = %.0f msg/s", count, seconds, rate))
        // The design promises thousands per second sustained; this is the floor, well
        // below what a release build manages, so it catches a change that makes ingest an
        // order of magnitude slower rather than ordinary noise.
        #expect(rate > 50_000, "ingest fell to \(Int(rate)) msg/s")
        #expect(seconds < 8)
    }

    @Test func memoryStaysBoundedWellPastTheRingCapacity() {
        // A small ring fed far more than it can hold: the point is that nothing grows.
        let store = MessageStore(capacity: 10_000, byteBudget: 4 << 20)
        let payload = Data(repeating: 0xAB, count: 256)

        for index in 0..<200_000 {
            store.ingest(topic: "fore/tele/unit-\(index % 100)/blob", payload: payload, qos: .atMostOnce, retained: false)
        }

        let statistics = store.statistics
        print("bounded: held \(statistics.messageCount), dropped \(statistics.droppedCount), \(statistics.byteCount) bytes")
        #expect(statistics.messageCount <= 10_000)
        #expect(statistics.byteCount <= 4 << 20)
        #expect(statistics.droppedCount == 190_000)
        #expect(statistics.totalIngested == 200_000)
    }

    @Test func topicExplosionOfFiftyThousandTopicsStaysBounded() {
        let store = MessageStore(capacity: 100_000, byteBudget: 64 << 20, nodeCap: 20_000)
        let payload = Data([1])

        let seconds = elapsed {
            for index in 0..<50_000 {
                store.ingest(topic: "junk/\(index)/leaf", payload: payload, qos: .atMostOnce, retained: false)
            }
        }

        let statistics = store.statistics
        print(String(format: "explosion: 50 000 topics in %.3f s, %d nodes, capped=%@",
                     seconds, statistics.nodeCount, statistics.isTreeCapped ? "yes" : "no"))
        // Past the cap, messages still count but no new nodes appear.
        #expect(statistics.nodeCount <= 20_000)
        #expect(statistics.isTreeCapped)
        #expect(statistics.totalIngested == 50_000)
        #expect(seconds < 8)
    }

    @Test func concurrentIngestFromEightProducersLosesNothing() async {
        let store = MessageStore(capacity: 200_000, byteBudget: 64 << 20)
        let payload = Data(repeating: 7, count: 64)
        let producers = 8
        let each = 20_000

        let start = ContinuousClock.now
        await withTaskGroup(of: Void.self) { group in
            for producer in 0..<producers {
                group.addTask {
                    for index in 0..<each {
                        store.ingest(
                            topic: "p\(producer)/topic-\(index % 25)",
                            payload: payload,
                            qos: .atMostOnce,
                            retained: false
                        )
                    }
                }
            }
        }
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        let total = UInt64(producers * each)
        print(String(format: "concurrent: %d messages from %d producers in %.3f s = %.0f msg/s",
                     total, producers, seconds, Double(total) / seconds))
        // Sequence numbers must be unique even under contention, or history is corrupt.
        #expect(store.statistics.totalIngested == total)
        let ids = Set(store.ring.snapshot().map(\.id))
        #expect(ids.count == store.ring.messageCount)
    }

    @Test func drainingDoesNotSlowIngestToACrawl() async throws {
        let store = MessageStore(capacity: 250_000, byteBudget: 128 << 20)
        let payload = Data(repeating: 1, count: 64)
        let flushes = Counter()
        let coalescer = Coalescer(store: store, interval: .milliseconds(16)) { _ in flushes.increment() }
        coalescer.start()
        defer { coalescer.stop() }

        let start = ContinuousClock.now
        for index in 0..<100_000 {
            store.ingest(topic: "fore/tele/unit-\(index % 500)/status", payload: payload, qos: .atMostOnce, retained: false)
        }
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        print(String(format: "with drain: 100 000 messages in %.3f s = %.0f msg/s, %d flushes",
                     seconds, 100_000 / seconds, flushes.value))
        #expect(store.statistics.totalIngested == 100_000)
        // The whole design claim: ingest cost must not scale with UI updates.
        #expect(seconds < 8)
        #expect(flushes.value < 200)
    }
}
