import Foundation
import Testing
@testable import PerchCore

/// The sidebar's traffic line lives in PerchCore so it can be verified without a screen.
@Suite struct TrafficSummaryTests {
    /// Grouping separators are locale-dependent — Swedish uses a non-breaking space, and
    /// pinning one would only assert the machine's locale. Compare the digits instead.
    private func digits(_ text: String) -> String {
        text.filter(\.isNumber)
    }

    private func statistics(
        total: UInt64 = 0,
        dropped: UInt64 = 0,
        held: Int = 0,
        topics: Int = 0,
        capped: Bool = false
    ) -> IngestStatistics {
        IngestStatistics(
            messageCount: held,
            totalIngested: total,
            droppedCount: dropped,
            byteCount: 0,
            topicCount: topics,
            nodeCount: topics,
            isTreeCapped: capped
        )
    }

    @Test func countAndRateAreShownTogether() {
        let text = TrafficSummary.text(for: statistics(total: 1_842, held: 1_842), rate: 12.44)

        #expect(digits(text).contains("1842"))
        #expect(text.contains("12.4/s"))
    }

    @Test func aTrickleShowsNoRateRatherThanZeroPerSecond() {
        // "0.0/s" next to a rising count reads like a bug; omit it instead.
        let text = TrafficSummary.text(for: statistics(total: 3, held: 3), rate: 0.02)

        #expect(!text.contains("/s"))
        #expect(text.contains("3"))
    }

    @Test func droppedMessagesAreCalledOutNotHidden() {
        let text = TrafficSummary.text(for: statistics(total: 500_000, dropped: 250_000, held: 250_000), rate: 9_000)

        #expect(text.localizedCaseInsensitiveContains("dropped"))
    }

    @Test func aCappedTreeIsCalledOut() {
        let text = TrafficSummary.text(for: statistics(total: 10, held: 10, topics: 200_000, capped: true), rate: 1)

        #expect(text.localizedCaseInsensitiveContains("topic limit"))
    }

    @Test func noTrafficYetReadsAsWaiting() {
        let text = TrafficSummary.text(for: statistics(), rate: 0)

        #expect(text == "Connected, no messages yet")
    }

    @Test func singularMessageIsNotPluralised() {
        let text = TrafficSummary.text(for: statistics(total: 1, held: 1), rate: 0)

        #expect(text.contains("1 msg"))
        #expect(!text.contains("1 msgs"))
    }

    @Test func filteredCountIsShownAgainstTheHeldTotal() throws {
        // With a filter active the row count alone is ambiguous: 4 rows out of 4 received
        // and 4 out of 60 000 mean very different things.
        let text = try #require(TrafficSummary.filterText(showing: 4, of: 60_000))

        #expect(digits(text).contains("4"))
        #expect(digits(text).contains("60000"))
        #expect(text.localizedCaseInsensitiveContains("of"))
    }

    @Test func filterTextIsNilWhenNothingIsFilteredOut() {
        #expect(TrafficSummary.filterText(showing: 12, of: 12) == nil)
    }

    @Test func filterTextHandlesNoMatches() throws {
        let text = try #require(TrafficSummary.filterText(showing: 0, of: 500))

        #expect(text.localizedCaseInsensitiveContains("no matches"))
    }

    @Test func filterTextIsNilForAnEmptyStore() {
        #expect(TrafficSummary.filterText(showing: 0, of: 0) == nil)
    }

    @Test func filterTextNotesWhenTheRowLimitIsReached() {
        // At the row cap the stream is showing a window, not a filtered set.
        let text = TrafficSummary.filterText(showing: 2_000, of: 60_000, rowLimit: 2_000)

        #expect(text?.localizedCaseInsensitiveContains("newest") == true)
    }

    @Test func hugeCountsStayReadable() {
        let text = TrafficSummary.text(for: statistics(total: 12_345_678, held: 250_000), rate: 4_321)

        #expect(digits(text).contains("12345678"))
        // A four-figure rate is shown without decimals; a decimal place there is noise.
        #expect(digits(text).contains("4321"))
        #expect(!text.contains("4321.0"))
    }
}
