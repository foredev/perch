import Foundation

/// Reconnect delays: exponential, capped, and jittered so a fleet of clients reconnecting
/// after a broker restart does not arrive in lockstep.
public struct BackoffPolicy: Sendable, Equatable {
    public let base: TimeInterval
    public let factor: Double
    public let cap: TimeInterval
    /// Fraction of the delay to vary by, applied as ±fraction.
    public let jitterFraction: Double

    public static let `default` = BackoffPolicy(base: 1, factor: 2, cap: 30, jitterFraction: 0.2)

    public init(base: TimeInterval, factor: Double, cap: TimeInterval, jitterFraction: Double) {
        self.base = base
        self.factor = factor
        self.cap = cap
        self.jitterFraction = jitterFraction
    }

    /// Delay for `attempt` with an explicit jitter in -1...1, so tests are deterministic.
    /// An attempt below one is treated as the first: an off-by-one must never produce a
    /// zero-second delay and a reconnect hot loop.
    public func delay(forAttempt attempt: Int, jitter: Double) -> TimeInterval {
        let exponent = Double(max(1, attempt) - 1)
        // pow can overflow to infinity for large exponents; min against the cap first.
        let unclamped = exponent > 64 ? cap : base * pow(factor, exponent)
        let bounded = min(unclamped, cap)
        return bounded * (1 + jitterFraction * max(-1, min(1, jitter)))
    }

    /// Delay for `attempt` with real jitter.
    public func nextDelay(forAttempt attempt: Int) -> TimeInterval {
        delay(forAttempt: attempt, jitter: jitterFraction == 0 ? 0 : Double.random(in: -1...1))
    }
}
