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

    /// What the connect button does from here.
    ///
    /// Busy states stop rather than connect. Treating them as "not connected" meant the
    /// button restarted a broker stuck retrying, so there was no way to make it stop.
    public var connectAction: ConnectAction {
        switch self {
        case .connected: .disconnect
        case .connecting, .reconnecting: .stopConnecting
        case .disconnected, .failed: .connect
        }
    }
}

public enum ConnectAction: Sendable, Equatable {
    case connect
    case disconnect
    case stopConnecting

    public var title: String {
        switch self {
        case .connect: "Connect"
        case .disconnect: "Disconnect"
        case .stopConnecting: "Stop Connecting"
        }
    }

    public var systemImage: String {
        switch self {
        case .connect: "play.circle"
        case .disconnect: "stop.circle"
        case .stopConnecting: "xmark.circle"
        }
    }
}
