import Foundation
import Testing
@testable import PerchCore

@Suite struct MessageJSONTests {
    private func detail(
        topic: String = "sensors/kitchen",
        qos: QoS = .atMostOnce,
        retained: Bool = false,
        timestamp: Date = Date(timeIntervalSince1970: 1_757_845_450.394),
        payload: Data
    ) -> MessageDetail {
        MessageDetail(
            messageID: 1,
            timestamp: timestamp,
            topic: topic,
            qos: qos,
            retained: retained,
            payload: PayloadFormatter.format(payload),
            properties: MessageProperties(),
            rawPayload: payload
        )
    }

    private func encoded(_ text: String) -> String {
        MessageJSON.encode(detail(payload: Data(text.utf8)))
    }

    private func parse(_ json: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    }

    @Test func outputIsValidJSON() {
        #expect(parse(encoded(#"{"soc":78.4}"#)) != nil)
    }

    @Test func rowColumnsAreCarried() {
        let json = MessageJSON.encode(detail(
            topic: "sensors/kitchen",
            qos: .exactlyOnce,
            retained: true,
            payload: Data("hi".utf8)
        ))
        let object = parse(json)

        #expect(object?["topic"] as? String == "sensors/kitchen")
        #expect(object?["qos"] as? Int == 2)
        #expect(object?["retained"] as? Bool == true)
        #expect(object?["size"] as? Int == 2)
    }

    @Test func keysFollowTheTablesColumnOrder() {
        let json = encoded("hi")
        let positions = ["time", "topic", "qos", "retained", "size", "payload"]
            .compactMap { json.range(of: "\"\($0)\"")?.lowerBound }

        #expect(positions.count == 6)
        #expect(positions == positions.sorted())
    }

    @Test func timeIsISO8601WithMillisecondsAndOffset() {
        let json = encoded("hi")
        let time = parse(json)?["time"] as? String

        // The table shows milliseconds, so the copy must not round them away.
        #expect(time?.contains(".394") == true)
        #expect(try! Regex(#"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}([+-]\d{2}:\d{2}|Z)$"#)
            .wholeMatch(in: time ?? "") != nil)
    }

    @Test func jsonPayloadIsNestedRatherThanEscaped() {
        let object = parse(encoded(#"{"soc":78.4,"mode":"charging"}"#))
        let payload = object?["payload"] as? [String: Any]

        #expect(payload?["mode"] as? String == "charging")
    }

    @Test func nestedJSONKeepsNumberFormattingAndKeyOrder() {
        // JSONSerialization round-trips through Double and sorts keys; the payload is
        // copied verbatim so a device's own output survives.
        let json = encoded(#"{"soc":78.4,"id":"a","count":1}"#)

        #expect(json.contains("78.4"))
        #expect(!json.contains("78.400000000000006"))
        let soc = json.range(of: "\"soc\"")!.lowerBound
        let id = json.range(of: "\"id\"")!.lowerBound
        let count = json.range(of: "\"count\"")!.lowerBound
        #expect(soc < id && id < count)
    }

    @Test func nestedJSONIsIndentedUnderThePayloadKey() {
        let json = encoded(#"{"a":{"b":1}}"#)

        #expect(json.contains("\n    \"a\""))
    }

    @Test func textPayloadBecomesAJSONString() {
        let object = parse(encoded("charging"))

        #expect(object?["payload"] as? String == "charging")
        #expect(object?["payloadEncoding"] == nil)
    }

    @Test func textPayloadWithQuotesAndNewlinesIsEscaped() {
        let object = parse(encoded("say \"hi\"\nbye\ttab"))

        #expect(object?["payload"] as? String == "say \"hi\"\nbye\ttab")
    }

    @Test func malformedJSONIsCopiedAsTextNotNested() {
        // It looked like JSON but would not parse; nesting it would produce invalid output.
        let object = parse(encoded(#"{"soc":}"#))

        #expect(object?["payload"] as? String == #"{"soc":}"#)
    }

    @Test func binaryPayloadIsBase64WithAnEncodingMarker() {
        let bytes = Data([0xDE, 0xAD, 0xBE, 0xEF])
        let object = parse(MessageJSON.encode(detail(payload: bytes)))

        #expect(object?["payload"] as? String == "3q2+7w==")
        #expect(object?["payloadEncoding"] as? String == "base64")
        #expect(object?["size"] as? Int == 4)
    }

    @Test func emptyPayloadIsAnEmptyStringWithZeroSize() {
        let object = parse(MessageJSON.encode(detail(payload: Data())))

        #expect(object?["payload"] as? String == "")
        #expect(object?["size"] as? Int == 0)
    }

    @Test func largePayloadIsCopiedInFull() {
        // The inspector truncates for display; the clipboard must not.
        let big = String(repeating: "x", count: 300_000)
        let object = parse(encoded(big))

        #expect((object?["payload"] as? String)?.count == 300_000)
    }
}
