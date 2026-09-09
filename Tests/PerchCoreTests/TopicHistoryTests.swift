import Foundation
import Testing
@testable import PerchCore

@Suite struct TopicHistoryTests {
    private let start = Date(timeIntervalSince1970: 100_000)

    private func store(topics: [String], count: Int, payload: (Int) -> String) -> MessageStore {
        let store = MessageStore(capacity: 100_000, byteBudget: 32 << 20)
        for index in 0..<count {
            store.ingest(
                topic: topics[index % topics.count],
                payload: Data(payload(index).utf8),
                qos: .atMostOnce,
                retained: false,
                at: start.addingTimeInterval(Double(index))
            )
        }
        return store
    }

    @Test func historyReturnsOnlyTheSelectedTopicsMessages() {
        let store = store(topics: ["a/one", "a/two"], count: 20) { "\($0)" }
        let history = TopicHistory(store: store)

        let messages = history.messages(forTopic: "a/one")

        #expect(messages.count == 10)
        #expect(messages.allSatisfy { store.topicIndex.topic(for: $0.topicID) == "a/one" })
    }

    @Test func historyIsNewestFirstAndCapped() {
        let store = store(topics: ["a/one"], count: 50) { "\($0)" }
        let history = TopicHistory(store: store, messageLimit: 10)

        let messages = history.messages(forTopic: "a/one")

        #expect(messages.count == 10)
        #expect(messages.first?.id == 50)
        #expect(messages.last?.id == 41)
    }

    @Test func unknownTopicHasNoHistory() {
        let store = store(topics: ["a/one"], count: 5) { "\($0)" }

        #expect(TopicHistory(store: store).messages(forTopic: "nope").isEmpty)
    }

    @Test func scanBudgetBoundsTheWorkForARareTopic() {
        // One message on the rare topic, buried under many others.
        let store = MessageStore(capacity: 100_000, byteBudget: 32 << 20)
        store.ingest(topic: "rare/one", payload: Data("1".utf8), qos: .atMostOnce, retained: false)
        for index in 0..<50_000 {
            store.ingest(topic: "noise/\(index % 10)", payload: Data("0".utf8), qos: .atMostOnce, retained: false)
        }

        let budgeted = TopicHistory(store: store, scanBudget: 1_000)
        let unbudgeted = TopicHistory(store: store, scanBudget: 100_000)

        // With a small budget the old message is out of reach; that is the trade, and it
        // is explicit rather than a surprise stall.
        #expect(budgeted.messages(forTopic: "rare/one").isEmpty)
        #expect(unbudgeted.messages(forTopic: "rare/one").count == 1)
    }

    @Test func seriesCarriesTimestampsAndValuesChronologically() {
        let store = store(topics: ["a/one"], count: 5) { #"{"soc":\#($0 * 10)}"# }
        let history = TopicHistory(store: store)

        let series = history.series(forTopic: "a/one", path: "soc")

        // Oldest first: a chart plots forwards in time, unlike the list.
        #expect(series.points.map(\.value) == [0, 10, 20, 30, 40])
        #expect(series.points.first?.time == start)
        #expect(series.points.count == 5)
    }

    @Test func bareNumericPayloadsPlotWithoutAPath() {
        let store = store(topics: ["a/one"], count: 3) { "\($0 * 5)" }

        let series = TopicHistory(store: store).series(forTopic: "a/one", path: nil)

        #expect(series.points.map(\.value) == [0, 5, 10])
    }

    @Test func seriesSkipsMessagesWhereThePathIsMissing() {
        // A fleet that changes payload shape mid-stream must not break the chart.
        let store = MessageStore(capacity: 1_000, byteBudget: 1 << 20)
        for (index, payload) in [#"{"soc":1}"#, #"{"other":2}"#, "not json", #"{"soc":3}"#].enumerated() {
            store.ingest(
                topic: "a/one",
                payload: Data(payload.utf8),
                qos: .atMostOnce,
                retained: false,
                at: start.addingTimeInterval(Double(index))
            )
        }

        let series = TopicHistory(store: store).series(forTopic: "a/one", path: "soc")

        #expect(series.points.map(\.value) == [1, 3])
        #expect(series.skippedCount == 2)
    }

    @Test func nothingNumericGivesAnEmptySeries() {
        let store = store(topics: ["a/one"], count: 5) { _ in "charging" }

        let series = TopicHistory(store: store).series(forTopic: "a/one", path: nil)

        #expect(series.points.isEmpty)
        #expect(series.isEmpty)
    }

    @Test func rangeIsReportedForAxisScaling() {
        let store = store(topics: ["a/one"], count: 5) { #"{"soc":\#($0)}"# }

        let series = TopicHistory(store: store).series(forTopic: "a/one", path: "soc")

        #expect(series.minimum == 0)
        #expect(series.maximum == 4)
    }

    @Test func aFlatSeriesStillGetsAUsableRange() {
        let store = store(topics: ["a/one"], count: 5) { _ in #"{"soc":42}"# }

        let series = TopicHistory(store: store).series(forTopic: "a/one", path: "soc")

        // Every value identical would otherwise produce a zero-height axis.
        #expect(series.minimum < series.maximum)
        #expect(series.minimum <= 42)
        #expect(series.maximum >= 42)
    }

    @Test func seriesIsDownsampledAboveThePointLimit() {
        let store = store(topics: ["a/one"], count: 5_000) { #"{"soc":\#($0)}"# }
        let history = TopicHistory(store: store, messageLimit: 5_000, pointLimit: 200)

        let series = history.series(forTopic: "a/one", path: "soc")

        #expect(series.points.count <= 200)
        #expect(series.isDownsampled)
    }

    @Test func downsamplingKeepsTheEndsOfTheSeries() {
        let store = store(topics: ["a/one"], count: 5_000) { #"{"soc":\#($0)}"# }
        let history = TopicHistory(store: store, messageLimit: 5_000, pointLimit: 200)

        let series = history.series(forTopic: "a/one", path: "soc")

        // The ends carry the trend, so they must survive thinning.
        #expect(series.points.first?.value == 0)
        #expect(series.points.last?.value == 4_999)
    }

    @Test func plottablePathsComeFromTheMostRecentMessages() {
        let store = MessageStore(capacity: 100, byteBudget: 1 << 20)
        store.ingest(topic: "a/one", payload: Data(#"{"old":1}"#.utf8), qos: .atMostOnce, retained: false)
        store.ingest(topic: "a/one", payload: Data(#"{"soc":2,"w":3}"#.utf8), qos: .atMostOnce, retained: false)

        let paths = TopicHistory(store: store).plottablePaths(forTopic: "a/one")

        // The newest shape wins, but a field seen recently is still offered.
        #expect(paths.contains("soc"))
        #expect(paths.contains("w"))
    }
}
