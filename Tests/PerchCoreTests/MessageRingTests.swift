import Foundation
import Testing
@testable import PerchCore

@Suite struct MessageRingTests {
    private func message(_ sequence: UInt64, topic: TopicID = TopicID(0), bytes: Int = 8) -> Message {
        Message(
            id: sequence,
            topicID: topic,
            payload: Data(repeating: UInt8(sequence % 251), count: bytes),
            qos: .atMostOnce,
            retained: false,
            timestamp: Date(timeIntervalSince1970: Double(sequence))
        )
    }

    @Test func appendingBeyondCapacityOverwritesOldest() {
        let ring = MessageRing(capacity: 3, byteBudget: 1 << 20)

        for sequence in UInt64(1)...5 { ring.append(message(sequence)) }

        let snapshot = ring.snapshot()
        #expect(snapshot.count == 3)
        #expect(snapshot.map(\.id) == [3, 4, 5])
    }

    @Test func droppedCountIsReported() {
        let ring = MessageRing(capacity: 2, byteBudget: 1 << 20)

        for sequence in UInt64(1)...7 { ring.append(message(sequence)) }

        #expect(ring.droppedCount == 5)
        #expect(ring.totalIngested == 7)
    }

    @Test func exceedingTheByteBudgetEvictsOldestUntilItFits() {
        // Room for roughly four 100-byte payloads.
        let ring = MessageRing(capacity: 1_000, byteBudget: 450)

        for sequence in UInt64(1)...10 { ring.append(message(sequence, bytes: 100)) }

        let snapshot = ring.snapshot()
        #expect(snapshot.count == 4)
        #expect(ring.byteCount <= 450)
        #expect(snapshot.last?.id == 10)
    }

    @Test func oneOversizedPayloadDoesNotEmptyTheRing() {
        let ring = MessageRing(capacity: 100, byteBudget: 1_000)
        for sequence in UInt64(1)...5 { ring.append(message(sequence, bytes: 100)) }

        // A single payload larger than the whole budget must be kept as the newest
        // message without evicting history it cannot make room for anyway.
        ring.append(message(6, bytes: 5_000))

        let snapshot = ring.snapshot()
        #expect(snapshot.last?.id == 6)
        #expect(!snapshot.isEmpty)
    }

    @Test func snapshotIsStableWhileAppendsContinue() {
        let ring = MessageRing(capacity: 100, byteBudget: 1 << 20)
        for sequence in UInt64(1)...10 { ring.append(message(sequence)) }

        let snapshot = ring.snapshot()
        for sequence in UInt64(11)...20 { ring.append(message(sequence)) }

        // A value-type snapshot the UI is rendering must not change underneath it.
        #expect(snapshot.count == 10)
        #expect(snapshot.last?.id == 10)
    }

    @Test func mostRecentReturnsNewestFirst() {
        let ring = MessageRing(capacity: 100, byteBudget: 1 << 20)
        for sequence in UInt64(1)...10 { ring.append(message(sequence)) }

        let recent = ring.mostRecent(3)

        #expect(recent.map(\.id) == [10, 9, 8])
    }

    @Test func mostRecentClampsToWhatExists() {
        let ring = MessageRing(capacity: 100, byteBudget: 1 << 20)
        for sequence in UInt64(1)...2 { ring.append(message(sequence)) }

        #expect(ring.mostRecent(50).count == 2)
    }

    @Test func clearEmptiesEverything() {
        let ring = MessageRing(capacity: 10, byteBudget: 1 << 20)
        for sequence in UInt64(1)...20 { ring.append(message(sequence)) }

        ring.clear()

        #expect(ring.snapshot().isEmpty)
        #expect(ring.byteCount == 0)
        #expect(ring.droppedCount == 0)
        #expect(ring.totalIngested == 0)
    }

    @Test func concurrentAppendsLoseNothing() async {
        let ring = MessageRing(capacity: 10_000, byteBudget: 1 << 24)
        let writers = 8
        let perWriter = 500

        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<writers {
                group.addTask {
                    for index in 0..<perWriter {
                        let sequence = UInt64(writer * perWriter + index + 1)
                        ring.append(Message(
                            id: sequence,
                            topicID: TopicID(0),
                            payload: Data(repeating: 7, count: 16),
                            qos: .atMostOnce,
                            retained: false,
                            timestamp: Date()
                        ))
                    }
                }
            }
        }

        #expect(ring.totalIngested == UInt64(writers * perWriter))
        #expect(ring.snapshot().count == writers * perWriter)
    }

    @Test func lookupFindsAMessageByID() {
        let ring = MessageRing(capacity: 100, byteBudget: 1 << 20)
        for sequence in UInt64(1)...50 { ring.append(message(sequence)) }

        #expect(ring.message(withID: 1)?.id == 1)
        #expect(ring.message(withID: 25)?.id == 25)
        #expect(ring.message(withID: 50)?.id == 50)
    }

    @Test func lookupOfAnEvictedOrUnknownIDReturnsNil() {
        let ring = MessageRing(capacity: 5, byteBudget: 1 << 20)
        for sequence in UInt64(1)...10 { ring.append(message(sequence)) }

        #expect(ring.message(withID: 3) == nil)
        #expect(ring.message(withID: 999) == nil)
        #expect(ring.message(withID: 6)?.id == 6)
    }

    @Test func lookupWorksAcrossWraparound() {
        let ring = MessageRing(capacity: 4, byteBudget: 1 << 20)
        for sequence in UInt64(1)...6 { ring.append(message(sequence)) }

        // Physically the buffer now holds [5, 6, 3, 4]; a naive linear scan of storage
        // order would mis-handle this.
        #expect(ring.message(withID: 3)?.id == 3)
        #expect(ring.message(withID: 6)?.id == 6)
    }

    @Test func lookupInAFullRingIsCheap() {
        let ring = MessageRing(capacity: 250_000, byteBudget: 256 << 20)
        for sequence in UInt64(1)...250_000 { ring.append(message(sequence, bytes: 16)) }

        let start = ContinuousClock.now
        for _ in 0..<1_000 {
            _ = ring.message(withID: UInt64.random(in: 1...250_000))
        }
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        // Selecting a row must not copy the ring: a thousand lookups well inside a frame.
        #expect(seconds < 0.016, "1000 lookups took \(seconds)s")
    }

    @Test func capacityAndBudgetMustBePositive() {
        let ring = MessageRing(capacity: 0, byteBudget: 0)

        ring.append(message(1))

        // A zero-capacity ring would silently discard the firehose it exists to hold.
        #expect(ring.snapshot().count == 1)
    }
}
