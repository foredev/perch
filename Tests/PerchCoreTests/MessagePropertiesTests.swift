import Foundation
import Testing
@testable import PerchCore

@Suite struct MessagePropertiesTests {
    @Test func messagesCarryNoPropertiesByDefault() {
        let message = Message(
            id: 1,
            topicID: TopicID(0),
            payload: Data(),
            qos: .atMostOnce,
            retained: false,
            timestamp: Date()
        )

        // MQTT 3.1.1 has no properties; inventing empty ones would imply otherwise.
        #expect(message.properties.isEmpty)
        #expect(message.properties.userProperties.isEmpty)
    }

    @Test func userPropertiesKeepTheirOrderAndAllowDuplicateNames() {
        var properties = MessageProperties()
        properties.userProperties = [
            UserProperty(name: "trace", value: "abc"),
            UserProperty(name: "tag", value: "one"),
            UserProperty(name: "tag", value: "two"),
        ]

        // Duplicate names are legal in MQTT 5 and their order is significant.
        #expect(properties.userProperties.map(\.name) == ["trace", "tag", "tag"])
        #expect(properties.userProperties.map(\.value) == ["abc", "one", "two"])
        #expect(!properties.isEmpty)
    }

    @Test func standardPropertiesAreExposedIndividually() {
        var properties = MessageProperties()
        properties.contentType = "application/json"
        properties.responseTopic = "fore/reply/7"
        properties.correlationData = Data([0x01, 0x02])

        #expect(properties.isEmpty == false)
        #expect(properties.displayPairs.contains { $0.name == "Content type" && $0.value == "application/json" })
        #expect(properties.displayPairs.contains { $0.name == "Response topic" && $0.value == "fore/reply/7" })
        // Correlation data is bytes, so it is shown as hex rather than mangled text.
        #expect(properties.displayPairs.contains { $0.name == "Correlation data" && $0.value == "0102" })
    }

    @Test func displayPairsListUserPropertiesLast() {
        var properties = MessageProperties()
        properties.contentType = "text/plain"
        properties.userProperties = [UserProperty(name: "trace", value: "abc")]

        // Standard properties first: they are fewer and better known.
        #expect(properties.displayPairs.first?.name == "Content type")
        #expect(properties.displayPairs.last?.name == "trace")
    }
}
