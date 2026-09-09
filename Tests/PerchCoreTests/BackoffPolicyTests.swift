import Foundation
import Testing
@testable import PerchCore

@Suite struct BackoffPolicyTests {
    let policy = BackoffPolicy.default

    @Test func delaysDoubleWithoutJitter() {
        #expect(policy.delay(forAttempt: 1, jitter: 0) == 1)
        #expect(policy.delay(forAttempt: 2, jitter: 0) == 2)
        #expect(policy.delay(forAttempt: 3, jitter: 0) == 4)
        #expect(policy.delay(forAttempt: 4, jitter: 0) == 8)
        #expect(policy.delay(forAttempt: 5, jitter: 0) == 16)
    }

    @Test func delayIsCappedAtThirtySeconds() {
        #expect(policy.delay(forAttempt: 6, jitter: 0) == 30)
        #expect(policy.delay(forAttempt: 10, jitter: 0) == 30)
        // A long outage must not produce an hour-long wait or an overflow.
        #expect(policy.delay(forAttempt: 1_000, jitter: 0) == 30)
    }

    @Test func positiveJitterLengthensAndNegativeShortens() {
        #expect(policy.delay(forAttempt: 3, jitter: 1) == 4.8)
        #expect(policy.delay(forAttempt: 3, jitter: -1) == 3.2)
    }

    @Test func jitterStaysWithinTwentyPercent() {
        for attempt in 1...12 {
            let base = policy.delay(forAttempt: attempt, jitter: 0)
            for _ in 0..<50 {
                let delay = policy.nextDelay(forAttempt: attempt)
                #expect(delay >= base * 0.8)
                #expect(delay <= base * 1.2)
            }
        }
    }

    @Test func attemptBelowOneIsTreatedAsTheFirst() {
        // Defensive: a caller's off-by-one must not produce a zero-second hot loop.
        #expect(policy.delay(forAttempt: 0, jitter: 0) == 1)
        #expect(policy.delay(forAttempt: -5, jitter: 0) == 1)
    }

    @Test func policyIsConfigurable() {
        let fast = BackoffPolicy(base: 0.5, factor: 3, cap: 5, jitterFraction: 0)

        #expect(fast.delay(forAttempt: 1, jitter: 0) == 0.5)
        #expect(fast.delay(forAttempt: 2, jitter: 0) == 1.5)
        #expect(fast.delay(forAttempt: 3, jitter: 0) == 4.5)
        #expect(fast.delay(forAttempt: 4, jitter: 0) == 5)
    }

    @Test func zeroJitterFractionIsDeterministic() {
        let steady = BackoffPolicy(base: 1, factor: 2, cap: 30, jitterFraction: 0)

        #expect(steady.nextDelay(forAttempt: 4) == 8)
    }
}
