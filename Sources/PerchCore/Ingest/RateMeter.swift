import Foundation

/// Exponentially decaying message rate, in messages per second.
///
/// A decaying counter rather than a sliding window of timestamps: constant memory per
/// topic, which matters when there are tens of thousands of them. The time source is a
/// parameter, so rates are tested by arithmetic instead of by sleeping.
public struct RateMeter: Sendable, Equatable {
    /// Smoothing window in seconds. Larger is steadier and slower to react.
    public let window: TimeInterval
    private var value: Double = 0
    private var lastUpdate: Date?

    public init(window: TimeInterval = 2) {
        self.window = max(0.001, window)
    }

    public mutating func record(count: Int = 1, at time: Date) {
        decay(to: time)
        value += Double(count) / window
        lastUpdate = time
    }

    public func rate(at time: Date) -> Double {
        guard let lastUpdate else { return 0 }
        let elapsed = time.timeIntervalSince(lastUpdate)
        guard elapsed > 0 else { return value }
        return value * exp(-elapsed / window)
    }

    private mutating func decay(to time: Date) {
        guard let lastUpdate else { return }
        let elapsed = time.timeIntervalSince(lastUpdate)
        // A backwards clock (NTP correction, sleep/wake) must not inflate the rate.
        guard elapsed > 0 else { return }
        value *= exp(-elapsed / window)
    }
}
