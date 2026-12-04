import Foundation
import Testing
@testable import PerchCore

@Suite struct ReplyTrackerTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let correlation = Data([0xAB, 0xCD])

    private func request(responseTopic: String = "replies/perch", correlation: Data? = nil) -> SentMessage {
        SentMessage(
            topic: "devices/unit-7/cmd",
            byteCount: 2,
            qos: .atLeastOnce,
            retain: false,
            sentAt: start,
            responseTopic: responseTopic,
            correlationData: correlation ?? self.correlation
        )
    }

    private func properties(_ correlation: Data?) -> MessageProperties {
        var properties = MessageProperties()
        properties.correlationData = correlation
        return properties
    }

    @Test func aReplyIsPairedWithItsSendAndTimed() {
        let tracker = ReplyTracker()
        tracker.record(request())

        let paired = tracker.ingest(
            topic: "replies/perch",
            payload: Data("ok".utf8),
            properties: properties(correlation),
            at: start.addingTimeInterval(0.12)
        )

        #expect(paired)
        let sent = try! #require(tracker.snapshot().latest)
        #expect(sent.replies.count == 1)
        #expect(sent.replies.first?.payload == Data("ok".utf8))
        #expect(abs((sent.replies.first?.latency ?? 0) - 0.12) < 0.000_1)
        #expect(!sent.isAwaitingReply)
    }

    @Test func messagesWithoutCorrelationDataAreIgnored() {
        let tracker = ReplyTracker()
        tracker.record(request())

        #expect(!tracker.ingest(topic: "replies/perch", payload: Data(), properties: properties(nil), at: start))
        #expect(tracker.snapshot().latest?.isAwaitingReply == true)
    }

    @Test func otherCorrelationDataIsIgnored() {
        let tracker = ReplyTracker()
        tracker.record(request())

        #expect(!tracker.ingest(topic: "replies/perch", payload: Data(), properties: properties(Data([1])), at: start))
    }

    @Test func theRequestEchoedBackIsNotAReply() {
        // Subscribed to # the request arrives back with the same correlation data, on
        // the request topic. Only the response topic carries replies.
        let tracker = ReplyTracker()
        tracker.record(request())

        #expect(!tracker.ingest(topic: "devices/unit-7/cmd", payload: Data(), properties: properties(correlation), at: start))
    }

    @Test func aSendWithoutAResponseTopicIsNotPending() {
        let plain = SentMessage(topic: "a", byteCount: 0, qos: .atMostOnce, retain: false)

        #expect(!plain.expectsReply)
        #expect(!plain.isAwaitingReply)
    }

    @Test func theLogKeepsTheMostRecentSendsNewestFirst() {
        var log = RecentSends(capacity: 3)
        for index in 0..<5 {
            log.record(SentMessage(topic: "t/\(index)", byteCount: 0, qos: .atMostOnce, retain: false))
        }

        #expect(log.sends.map(\.topic) == ["t/4", "t/3", "t/2"])
    }

    @Test func anEvictedSendNoLongerCollectsReplies() {
        let tracker = ReplyTracker(capacity: 1)
        tracker.record(request())
        tracker.record(SentMessage(topic: "other", byteCount: 0, qos: .atMostOnce, retain: false))

        #expect(!tracker.ingest(topic: "replies/perch", payload: Data(), properties: properties(correlation), at: start))
    }

    @Test func responseTopicsAreThoseOfLoggedRequests() {
        let tracker = ReplyTracker(capacity: 2)
        tracker.record(request(responseTopic: "replies/a"))
        tracker.record(SentMessage(topic: "plain", byteCount: 0, qos: .atMostOnce, retain: false))
        #expect(tracker.responseTopics() == ["replies/a"])

        // Evicted from the log, so nothing waits on it any more.
        tracker.record(request(responseTopic: "replies/b"))
        tracker.record(request(responseTopic: "replies/b"))
        #expect(tracker.responseTopics() == ["replies/b"])
    }

    @Test func repliesPerSendAreBoundedButCounted() {
        var log = RecentSends()
        log.record(request())
        let total = RecentSends.repliesPerSend + 5
        for index in 0..<total {
            log.attach(
                topic: "replies/perch",
                payload: Data("\(index)".utf8),
                correlationData: correlation,
                at: start.addingTimeInterval(Double(index))
            )
        }

        let sent = try! #require(log.latest)
        #expect(sent.replies.count == RecentSends.repliesPerSend)
        #expect(sent.replyCount == total)
        // The newest are kept.
        #expect(sent.replies.last?.payload == Data("\(total - 1)".utf8))
    }

    @Test func replyPayloadsAreTrimmedToAPreview() {
        let reply = Reply(topic: "r", payload: Data(count: 10_000), receivedAt: start, latency: 0)

        #expect(reply.payload.count == RecentSends.replyPreviewLimit)
        #expect(reply.byteCount == 10_000)
    }

    @Test func removingAFailedSendForgetsIt() {
        let tracker = ReplyTracker()
        let sent = request()
        tracker.record(sent)

        tracker.remove(sent.id)

        #expect(tracker.snapshot().sends.isEmpty)
        #expect(!tracker.ingest(topic: "replies/perch", payload: Data(), properties: properties(correlation), at: start))
    }

    @Test func aBurstOfRepliesNotifiesOnceUntilRead() {
        let tracker = ReplyTracker()
        tracker.record(request())
        let counter = ChangeCounter()
        tracker.setOnChange { counter.increment() }

        for _ in 0..<3 {
            tracker.ingest(topic: "replies/perch", payload: Data(), properties: properties(correlation), at: start)
        }
        #expect(counter.value == 1)

        _ = tracker.snapshot()
        tracker.ingest(topic: "replies/perch", payload: Data(), properties: properties(correlation), at: start)
        #expect(counter.value == 2)
    }

    @Test func generatedCorrelationDataIsSixteenRandomBytes() {
        let first = ReplyTracker.makeCorrelationData()
        let second = ReplyTracker.makeCorrelationData()

        #expect(first.count == 16)
        #expect(first != second)
    }

    @Test func repliesFilterWidensToSiblings() {
        #expect(request().repliesFilter == "devices/unit-7/#")
    }
}

private final class ChangeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}
