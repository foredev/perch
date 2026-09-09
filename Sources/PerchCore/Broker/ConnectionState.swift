import Foundation

/// Where one broker connection currently stands.
public enum ConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    /// `sessionPresent` is the broker's answer: false means queued state was lost.
    case connected(sessionPresent: Bool)
    case reconnecting(attempt: Int, delay: TimeInterval)
    case failed(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    /// True while Perch is working on it, so the UI can show progress rather than an error.
    public var isBusy: Bool {
        switch self {
        case .connecting, .reconnecting: true
        case .disconnected, .connected, .failed: false
        }
    }
}
