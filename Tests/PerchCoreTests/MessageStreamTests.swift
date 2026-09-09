import Foundation
import Testing
@testable import PerchCore

@Suite struct MessageStreamTests {
    private func populatedStore(_ count: Int = 10) -> MessageStore {
        let store = MessageStore(capacity: 1_000, byteBudget: 1 << 20)
        for index in 0..<count {
            store.ingest(
                topic: "fore/tele/unit-\(index % 3)/status",
                payload: Data(#"{"soc":"#.utf8) + Data("\(index)}".utf8),
                qos: index % 2 == 0 ? .atMostOnce : .atLeastOnce,
                retained: index == 0
            )
        }
        return store
    }

    @Test func rowsAreNewestFirst() {
        let stream = MessageStream(store: populatedStore())

        let rows = stream.rows()

        #expect(rows.first?.messageID == 10)
        #expect(rows.last?.messageID == 1)
    }

    @Test func rowsCarryResolvedTopicText() {
        let stream = MessageStream(store: populatedStore(1))

        let row = stream.rows().first

        // The topic is resolved once per row, not per cell.
        #expect(row?.topic == "fore/tele/unit-0/status")
    }

    @Test func rowsCarryDisplayFieldsWithoutTheCallerTouchingThePayload() {
        let stream = MessageStream(store: populatedStore(1))

        let row = try! #require(stream.rows().first)

        #expect(row.qos == .atMostOnce)
        #expect(row.retained)
        #expect(row.byteCount > 0)
        #expect(row.preview.contains("soc"))
        #expect(row.format == .json)
    }

    @Test func filteringNarrowsRows() {
        let store = populatedStore(30)
        var filter = MessageFilter()
        filter.topicFilter = "fore/tele/unit-1/#"
        let stream = MessageStream(store: store, filter: filter)

        let rows = stream.rows()

        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.topic == "fore/tele/unit-1/status" })
        // Filtering is a view concern: the store still holds everything.
        #expect(store.statistics.messageCount == 30)
    }

    @Test func retainedOnlyFilterWorksOnRows() {
        var filter = MessageFilter()
        filter.retainedOnly = true
        let stream = MessageStream(store: populatedStore(10), filter: filter)

        #expect(stream.rows().count == 1)
    }

    @Test func rowLimitCapsWhatIsMaterialized() {
        let store = MessageStore(capacity: 100_000, byteBudget: 64 << 20)
        for index in 0..<50_000 {
            store.ingest(topic: "a/\(index % 10)", payload: Data([1]), qos: .atMostOnce, retained: false)
        }
        let stream = MessageStream(store: store, rowLimit: 2_000)

        let rows = stream.rows()

        // 50 000 held, 2 000 turned into rows: the table never materializes history it
        // cannot show.
        #expect(rows.count == 2_000)
        #expect(rows.first?.messageID == 50_000)
    }

    @Test func materializingRowsIsFastEnoughForAFrame() {
        let store = MessageStore(capacity: 250_000, byteBudget: 128 << 20)
        for index in 0..<250_000 {
            store.ingest(topic: "fore/tele/unit-\(index % 500)/status", payload: Data(#"{"soc":78}"#.utf8), qos: .atMostOnce, retained: false)
        }
        let stream = MessageStream(store: store, rowLimit: 2_000)

        let start = ContinuousClock.now
        let rows = stream.rows()
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        #expect(rows.count == 2_000)
        // Generous on purpose: the point is that 250 000 held messages do not become
        // 250 000 rows, and a debug build on a loaded machine should not fail for it.
        #expect(seconds < 0.2, "row build took \(seconds)s for 2 000 rows")
    }

    @Test func aFilteredScanIsBounded() {
        // A filter matching nothing used to walk the entire ring on every frame.
        let store = MessageStore(capacity: 200_000, byteBudget: 64 << 20)
        for index in 0..<200_000 {
            store.ingest(topic: "noise/\(index % 50)", payload: Data([1]), qos: .atMostOnce, retained: false)
        }
        var filter = MessageFilter()
        filter.topicFilter = "matches/nothing"

        let budgeted = MessageStream(store: store, filter: filter, rowLimit: 100, scanBudget: 1_000)
        let generous = MessageStream(store: store, filter: filter, rowLimit: 100, scanBudget: 200_000)

        let budgetedStart = ContinuousClock.now
        _ = budgeted.rows()
        let budgetedCost = ContinuousClock.now - budgetedStart

        let generousStart = ContinuousClock.now
        _ = generous.rows()
        let generousCost = ContinuousClock.now - generousStart

        // Comparison, not a clock threshold: the budget must actually bound the work.
        #expect(budgetedCost < generousCost / 3, "budgeted \(budgetedCost), generous \(generousCost)")
    }

    @Test func aFilteredStreamReportsWhenItStoppedSearching() {
        let store = MessageStore(capacity: 10_000, byteBudget: 8 << 20)
        for index in 0..<5_000 {
            store.ingest(topic: "noise/\(index)", payload: Data([1]), qos: .atMostOnce, retained: false)
        }
        var filter = MessageFilter()
        filter.topicFilter = "noise/0"
        let stream = MessageStream(store: store, filter: filter, rowLimit: 100, scanBudget: 100)

        // The UI must be able to say history was not fully searched, rather than implying
        // the filter found everything there is.
        #expect(stream.searchWasTruncated)
        #expect(MessageStream(store: store, filter: filter, rowLimit: 100, scanBudget: 10_000).searchWasTruncated == false)
    }

    @Test func anUnfilteredStreamStopsAtTheRowLimitRegardless() {
        let store = MessageStore(capacity: 10_000, byteBudget: 8 << 20)
        for index in 0..<5_000 {
            store.ingest(topic: "a/b", payload: Data([1]), qos: .atMostOnce, retained: false)
        }

        let stream = MessageStream(store: store, rowLimit: 50, scanBudget: 100)

        #expect(stream.rows().count == 50)
        #expect(stream.searchWasTruncated == false)
    }

    @Test func previewIsBoundedEvenForAHugePayload() {
        let store = MessageStore(capacity: 10, byteBudget: 8 << 20)
        store.ingest(topic: "big", payload: Data(repeating: 0x41, count: 1 << 20), qos: .atMostOnce, retained: false)
        let stream = MessageStream(store: store)

        let preview = try! #require(stream.rows().first?.preview)

        // A 1 MB payload must not become a 1 MB cell string.
        #expect(preview.count <= 200)
    }

    @Test func previewOfBinaryPayloadIsSafeToRender() {
        let store = MessageStore(capacity: 10, byteBudget: 1 << 20)
        store.ingest(topic: "bin", payload: Data([0x00, 0xFF, 0xFE]), qos: .atMostOnce, retained: false)
        let stream = MessageStream(store: store)

        let row = try! #require(stream.rows().first)

        #expect(row.format == .binary)
        #expect(!row.preview.contains("\u{FFFD}"))
    }

    @Test func detailOfARowIsFormattedOnDemand() {
        let stream = MessageStream(store: populatedStore(3))
        let row = try! #require(stream.rows().first)

        let detail = stream.detail(for: row.messageID)

        // Full formatting happens for the selected message only.
        #expect(detail?.payload.format == .json)
        #expect(detail?.payload.text.contains("\n") == true)
        #expect(detail?.topic == row.topic)
    }

    @Test func detailOfAnEvictedMessageIsNil() {
        let stream = MessageStream(store: populatedStore(3))

        #expect(stream.detail(for: 999) == nil)
    }

    @Test func emptyStoreProducesNoRows() {
        let stream = MessageStream(store: MessageStore(capacity: 10, byteBudget: 1 << 20))

        #expect(stream.rows().isEmpty)
    }
}
