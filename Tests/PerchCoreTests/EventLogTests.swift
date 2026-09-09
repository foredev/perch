import Foundation
import Testing
@testable import PerchCore

@Suite struct ConnectionEventTests {
    @Test func severityFollowsKind() {
        #expect(ConnectionEvent(kind: .connecting).severity == .info)
        #expect(ConnectionEvent(kind: .connected(sessionPresent: false)).severity == .info)
        #expect(ConnectionEvent(kind: .disconnected(reason: nil)).severity == .info)
        #expect(ConnectionEvent(kind: .reconnectScheduled(attempt: 2, delay: 4)).severity == .warning)
        #expect(ConnectionEvent(kind: .failed(reason: "connection refused")).severity == .error)
        #expect(ConnectionEvent(kind: .subscribeRejected(filter: "a/#", reason: "not authorized")).severity == .error)
    }

    @Test func failureTextIncludesTheRealReason() {
        let event = ConnectionEvent(kind: .failed(reason: "certificate has expired"))

        // Never a generic "connection failed": the reason is the whole point of the log.
        #expect(event.message.contains("certificate has expired"))
    }

    @Test func reconnectTextNamesAttemptAndDelay() {
        let event = ConnectionEvent(kind: .reconnectScheduled(attempt: 3, delay: 4))

        #expect(event.message.contains("3"))
        #expect(event.message.contains("4"))
    }

    @Test func sessionPresenceIsSpelledOut() {
        let resumed = ConnectionEvent(kind: .connected(sessionPresent: true))
        let fresh = ConnectionEvent(kind: .connected(sessionPresent: false))

        #expect(resumed.message.localizedCaseInsensitiveContains("resumed"))
        #expect(fresh.message.localizedCaseInsensitiveContains("new session"))
    }

    @Test func grantedSubscriptionsAreListed() {
        let event = ConnectionEvent(kind: .subscribed(granted: [("fore/tele/#", .atLeastOnce)]))

        #expect(event.message.contains("fore/tele/#"))
        #expect(event.message.contains("1"))
    }
}

@Suite struct EventLogTests {
    @Test func appendingBeyondCapacityDropsOldest() {
        var log = EventLog(capacity: 3)

        for index in 1...5 {
            log.append(ConnectionEvent(kind: .failed(reason: "error \(index)")))
        }

        #expect(log.events.count == 3)
        #expect(log.events.first?.message.contains("error 3") == true)
        #expect(log.events.last?.message.contains("error 5") == true)
    }

    @Test func eventsKeepInsertionOrder() {
        var log = EventLog(capacity: 10)

        log.append(ConnectionEvent(kind: .connecting))
        log.append(ConnectionEvent(kind: .connected(sessionPresent: false)))
        log.append(ConnectionEvent(kind: .disconnected(reason: "closed by broker")))

        #expect(log.events.map(\.kind.label) == ["connecting", "connected", "disconnected"])
    }

    @Test func droppedCountIsReported() {
        var log = EventLog(capacity: 2)

        for index in 1...6 {
            log.append(ConnectionEvent(kind: .failed(reason: "\(index)")))
        }

        // The UI must be able to say events were lost rather than pretend it has them all.
        #expect(log.droppedCount == 4)
    }

    @Test func emptyLogHasNoDrops() {
        let log = EventLog(capacity: 5)

        #expect(log.events.isEmpty)
        #expect(log.droppedCount == 0)
    }

    @Test func clearingKeepsCapacityAndResetsDrops() {
        var log = EventLog(capacity: 2)
        for index in 1...5 { log.append(ConnectionEvent(kind: .failed(reason: "\(index)"))) }

        log.clear()

        #expect(log.events.isEmpty)
        #expect(log.droppedCount == 0)
    }

    @Test func capacityMustBePositive() {
        // A zero-capacity log would silently discard everything.
        #expect(EventLog(capacity: 0).capacity == 1)
    }
}
