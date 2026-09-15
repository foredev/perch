import Foundation
import Testing
@testable import PerchCore

@Suite struct TopicFilterTests {
    private func matches(_ filter: String, _ topic: String) -> Bool {
        TopicFilter(filter).matches(topic)
    }

    @Test func exactTopicMatches() {
        #expect(matches("fore/tele/unit-7", "fore/tele/unit-7"))
        #expect(!matches("fore/tele/unit-7", "fore/tele/unit-8"))
    }

    @Test func singleLevelWildcardMatchesExactlyOneLevel() {
        #expect(matches("fore/+/status", "fore/tele/status"))
        #expect(!matches("fore/+/status", "fore/tele/unit-7/status"))
        #expect(!matches("fore/+/status", "fore/status"))
    }

    @Test func multiLevelWildcardMatchesRemainingLevels() {
        #expect(matches("fore/#", "fore/tele"))
        #expect(matches("fore/#", "fore/tele/unit-7/status"))
        #expect(!matches("fore/#", "other/tele"))
    }

    @Test func multiLevelWildcardMatchesTheParentItself() {
        // Per MQTT 3.1.1 §4.7.1.2: "sport/#" also matches "sport".
        #expect(matches("fore/#", "fore"))
    }

    @Test func hashAloneMatchesOrdinaryTopics() {
        #expect(matches("#", "a"))
        #expect(matches("#", "a/b/c"))
    }

    @Test func hashAloneMustNotMatchDollarTopics() {
        // §4.7.2: wildcards do not match topics beginning with $. Getting this wrong
        // floods the stream with broker statistics the user never asked for.
        #expect(!matches("#", "$SYS/broker/uptime"))
        #expect(!matches("+/broker/uptime", "$SYS/broker/uptime"))
    }

    @Test func explicitDollarPrefixDoesMatchSystemTopics() {
        #expect(matches("$SYS/#", "$SYS/broker/uptime"))
        #expect(matches("$SYS/broker/+", "$SYS/broker/uptime"))
    }

    @Test func dollarOnlyMattersAtTheFirstLevel() {
        #expect(matches("a/#", "a/$b"))
        #expect(matches("a/+", "a/$b"))
    }

    @Test func emptyLevelsAreMatchedExactly() {
        #expect(matches("a//b", "a//b"))
        #expect(!matches("a/b", "a//b"))
        #expect(matches("a/+/b", "a//b"))
    }

    @Test func caseIsSignificant() {
        #expect(!matches("Fore/#", "fore/tele"))
    }

    @Test func emptyFilterMatchesNothing() {
        #expect(!matches("", "a"))
    }

    @Test func filterIsReportedAsWildcardOrExact() {
        #expect(TopicFilter("a/#").isWildcard)
        #expect(TopicFilter("a/+/b").isWildcard)
        #expect(!TopicFilter("a/b").isWildcard)
    }
}

@Suite struct MessageFilterTests {
    private let index = TopicIndex()

    private func message(
        _ topic: String,
        payload: String = "",
        qos: QoS = .atMostOnce,
        retained: Bool = false
    ) -> Message {
        Message(
            id: 1,
            topicID: index.id(for: topic),
            payload: Data(payload.utf8),
            qos: qos,
            retained: retained,
            timestamp: Date()
        )
    }

    @Test func emptyFilterKeepsEverything() {
        let filter = MessageFilter()

        #expect(filter.matches(message("a/b"), topicIndex: index))
        #expect(filter.isActive == false)
    }

    // MARK: - What the filter menu shows

    @Test func aFilterHidingNothingCountsNothing() {
        // The toolbar's filter button stays quiet on this: every QoS allowed is the
        // default, not a choice worth shouting about.
        #expect(MessageFilter().hiddenCategoryCount == 0)
    }

    @Test func eachHiddenCategoryIsCounted() {
        var filter = MessageFilter()
        filter.allowedQoS.remove(.atMostOnce)
        #expect(filter.hiddenCategoryCount == 1)

        filter.allowedQoS.remove(.atLeastOnce)
        #expect(filter.hiddenCategoryCount == 2)

        filter.retainedOnly = true
        #expect(filter.hiddenCategoryCount == 3)
    }

    @Test func showingAllCategoriesLeavesWhatTheUserTyped() {
        var filter = MessageFilter()
        filter.topicFilter = "fore/+/status"
        filter.searchText = "charging"
        filter.allowedQoS = [.exactlyOnce]
        filter.retainedOnly = true

        filter.showAllCategories()

        #expect(filter.hiddenCategoryCount == 0)
        // Un-hiding a QoS level is not a request to throw away the search.
        #expect(filter.topicFilter == "fore/+/status")
        #expect(filter.searchText == "charging")
        #expect(filter.isActive)
    }

    @Test func topicFilterNarrowsByTopic() {
        var filter = MessageFilter()
        filter.topicFilter = "fore/+/status"

        #expect(filter.matches(message("fore/tele/status"), topicIndex: index))
        #expect(!filter.matches(message("fore/tele/unit-7/status"), topicIndex: index))
        #expect(filter.isActive)
    }

    @Test func payloadSearchIsCaseInsensitiveByDefault() {
        var filter = MessageFilter()
        filter.searchText = "CHARGING"

        #expect(filter.matches(message("a", payload: #"{"mode":"charging"}"#), topicIndex: index))
        #expect(!filter.matches(message("a", payload: #"{"mode":"idle"}"#), topicIndex: index))
    }

    @Test func payloadSearchAlsoMatchesTheTopic() {
        var filter = MessageFilter()
        filter.searchText = "unit-7"

        // Searching for a device name should find its messages whether the name is in the
        // topic or the payload.
        #expect(filter.matches(message("fore/tele/unit-7/status"), topicIndex: index))
    }

    @Test func regexSearchIsSupported() {
        var filter = MessageFilter()
        filter.searchText = #"soc":\s*[89]\d"#
        filter.usesRegex = true

        #expect(filter.matches(message("a", payload: #"{"soc": 92}"#), topicIndex: index))
        #expect(!filter.matches(message("a", payload: #"{"soc": 12}"#), topicIndex: index))
    }

    @Test func invalidRegexIsReportedAndMatchesNothingQuietly() {
        var filter = MessageFilter()
        filter.searchText = "["
        filter.usesRegex = true

        // A half-typed pattern must not crash or silently match everything.
        #expect(filter.regexError != nil)
        #expect(!filter.matches(message("a", payload: "["), topicIndex: index))
    }

    @Test func qosSelectionNarrows() {
        var filter = MessageFilter()
        filter.allowedQoS = [.atLeastOnce, .exactlyOnce]

        #expect(!filter.matches(message("a", qos: .atMostOnce), topicIndex: index))
        #expect(filter.matches(message("a", qos: .atLeastOnce), topicIndex: index))
    }

    @Test func retainedOnlyNarrows() {
        var filter = MessageFilter()
        filter.retainedOnly = true

        #expect(filter.matches(message("a", retained: true), topicIndex: index))
        #expect(!filter.matches(message("a", retained: false), topicIndex: index))
    }

    @Test func predicatesCombineWithAnd() {
        var filter = MessageFilter()
        filter.topicFilter = "fore/#"
        filter.searchText = "charging"
        filter.retainedOnly = true

        #expect(filter.matches(message("fore/x", payload: "charging", retained: true), topicIndex: index))
        #expect(!filter.matches(message("other/x", payload: "charging", retained: true), topicIndex: index))
        #expect(!filter.matches(message("fore/x", payload: "idle", retained: true), topicIndex: index))
        #expect(!filter.matches(message("fore/x", payload: "charging", retained: false), topicIndex: index))
    }

    @Test func mutedFiltersHideTheirMessages() {
        var filter = MessageFilter()
        filter.mutedFilters = ["$SYS/#"]

        #expect(!filter.matches(message("$SYS/broker/uptime"), topicIndex: index))
        #expect(filter.matches(message("fore/tele/status"), topicIndex: index))
    }

    @Test func aMessageAlsoCoveredByAnAudibleFilterStaysVisible() {
        // Overlapping subscriptions: muting the broad one must not hide traffic the user
        // is watching through a narrower one.
        var filter = MessageFilter()
        filter.mutedFilters = ["fore/#"]
        filter.audibleFilters = ["fore/tele/+/status"]

        #expect(filter.matches(message("fore/tele/unit-7/status"), topicIndex: index))
        #expect(!filter.matches(message("fore/cmd/reboot"), topicIndex: index))
    }

    @Test func mutingCountsAsAnActiveFilter() {
        var filter = MessageFilter()
        filter.mutedFilters = ["$SYS/#"]

        // The bar should say the view is narrowed, or the counts look wrong.
        #expect(filter.isActive)
    }

    @Test func noMutedFiltersHidesNothing() {
        var filter = MessageFilter()
        filter.audibleFilters = ["fore/#"]

        #expect(filter.matches(message("anything/at/all"), topicIndex: index))
        #expect(filter.isActive == false)
    }

    @Test func mutedFiltersCombineWithTheUsersOwnFilter() {
        var filter = MessageFilter()
        filter.mutedFilters = ["fore/noise/#"]
        filter.searchText = "charging"

        #expect(filter.matches(message("fore/tele/x", payload: "charging"), topicIndex: index))
        #expect(!filter.matches(message("fore/noise/x", payload: "charging"), topicIndex: index))
        #expect(!filter.matches(message("fore/tele/x", payload: "idle"), topicIndex: index))
    }

    @Test func binaryPayloadIsSearchedAsHex() {
        var filter = MessageFilter()
        filter.searchText = "ff10"

        let binary = Message(
            id: 1,
            topicID: index.id(for: "bin"),
            payload: Data([0x00, 0xFF, 0x10]),
            qos: .atMostOnce,
            retained: false,
            timestamp: Date()
        )
        // Searching a non-text payload should still be possible.
        #expect(filter.matches(binary, topicIndex: index))
    }
}
