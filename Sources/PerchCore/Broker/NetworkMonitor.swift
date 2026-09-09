import Foundation
import Network

/// Reports whether the machine currently has a usable network path.
///
/// Behind a protocol so connection logic can be driven directly in tests instead of
/// waiting for real Wi-Fi to come and go.
public protocol NetworkPathMonitoring: Sendable {
    /// `onChange` receives true when a path is satisfied.
    func start(onChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

/// `NWPathMonitor`-backed implementation.
///
/// Watching the path matters because a laptop waking from sleep or changing network gives
/// no TCP error for a long time: without this, Perch would sit on a dead socket until the
/// keep-alive eventually timed out.
public final class NetworkMonitor: NetworkPathMonitoring, @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.fore.Perch.network")
    private var isRunning = false
    private let lock = NSLock()

    public init() {}

    public func start(onChange: @escaping @Sendable (Bool) -> Void) {
        lock.withLock {
            guard !isRunning else { return }
            isRunning = true
            monitor.pathUpdateHandler = { path in
                onChange(path.status == .satisfied)
            }
            monitor.start(queue: queue)
        }
    }

    public func stop() {
        lock.withLock {
            guard isRunning else { return }
            isRunning = false
            monitor.cancel()
        }
    }
}
