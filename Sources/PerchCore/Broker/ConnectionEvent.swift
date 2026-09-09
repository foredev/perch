import Foundation

/// One line in a connection's lifecycle log, separate from the message stream.
public struct ConnectionEvent: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, Equatable {
        case connecting
        case connected(sessionPresent: Bool)
        case disconnected(reason: String?)
        case reconnectScheduled(attempt: Int, delay: TimeInterval)
        case failed(reason: String)
        case subscribed(granted: [(filter: String, qos: QoS)])
        case unsubscribed(filters: [String])
        case subscribeRejected(filter: String, reason: String)
        case published(topic: String, bytes: Int)
        case networkUnavailable
        case networkRestored

        public var label: String {
            switch self {
            case .connecting: "connecting"
            case .connected: "connected"
            case .disconnected: "disconnected"
            case .reconnectScheduled: "reconnecting"
            case .failed: "failed"
            case .subscribed: "subscribed"
            case .unsubscribed: "unsubscribed"
            case .subscribeRejected: "subscribe rejected"
            case .published: "published"
            case .networkUnavailable: "network unavailable"
            case .networkRestored: "network restored"
            }
        }

        public static func == (lhs: Kind, rhs: Kind) -> Bool {
            switch (lhs, rhs) {
            case (.connecting, .connecting),
                 (.networkUnavailable, .networkUnavailable),
                 (.networkRestored, .networkRestored):
                true
            case let (.connected(a), .connected(b)): a == b
            case let (.disconnected(a), .disconnected(b)): a == b
            case let (.reconnectScheduled(a1, a2), .reconnectScheduled(b1, b2)): a1 == b1 && a2 == b2
            case let (.failed(a), .failed(b)): a == b
            case let (.subscribed(a), .subscribed(b)): a.map(\.filter) == b.map(\.filter) && a.map(\.qos) == b.map(\.qos)
            case let (.unsubscribed(a), .unsubscribed(b)): a == b
            case let (.subscribeRejected(a1, a2), .subscribeRejected(b1, b2)): a1 == b1 && a2 == b2
            case let (.published(a1, a2), .published(b1, b2)): a1 == b1 && a2 == b2
            default: false
            }
        }
    }

    public enum Severity: Sendable, Equatable, Comparable {
        case info, warning, error
    }

    public let id: UUID
    public let timestamp: Date
    public let kind: Kind

    public init(id: UUID = UUID(), timestamp: Date = Date(), kind: Kind) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
    }

    public var severity: Severity {
        switch kind {
        case .connecting, .connected, .disconnected, .subscribed, .unsubscribed, .published, .networkRestored:
            .info
        case .reconnectScheduled, .networkUnavailable:
            .warning
        case .failed, .subscribeRejected:
            .error
        }
    }

    /// Human-readable text. Failures always carry the broker's or system's own words:
    /// a generic "connection failed" is useless when diagnosing TLS or auth problems.
    public var message: String {
        switch kind {
        case .connecting:
            "Connecting…"
        case let .connected(sessionPresent):
            sessionPresent ? "Connected, session resumed" : "Connected, new session"
        case let .disconnected(reason):
            reason.map { "Disconnected: \($0)" } ?? "Disconnected"
        case let .reconnectScheduled(attempt, delay):
            "Reconnecting, attempt \(attempt), in \(formatted(delay)) s"
        case let .failed(reason):
            "Connection failed: \(reason)"
        case let .subscribed(granted):
            "Subscribed to " + granted.map { "\($0.filter) (QoS \($0.qos.rawValue))" }.joined(separator: ", ")
        case let .unsubscribed(filters):
            "Unsubscribed from " + filters.joined(separator: ", ")
        case let .subscribeRejected(filter, reason):
            "Subscription to \(filter) rejected: \(reason)"
        case let .published(topic, bytes):
            "Published \(bytes) bytes to \(topic)"
        case .networkUnavailable:
            "Network unavailable"
        case .networkRestored:
            "Network restored"
        }
    }

    private func formatted(_ delay: TimeInterval) -> String {
        delay == delay.rounded() ? String(Int(delay)) : String(format: "%.1f", delay)
    }
}
