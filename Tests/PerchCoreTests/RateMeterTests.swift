import Foundation
import Testing
@testable import PerchCore

@Suite struct RateMeterTests {
    private let start = Date(timeIntervalSince1970: 10_000)

    @Test func rateIsZeroBeforeAnyMessage() {
        let meter = RateMeter()

        #expect(meter.rate(at: start) == 0)
    }

    @Test func steadyRateConvergesToTheTrueRate() {
        var meter = RateMeter(window: 2)

        // 100 messages per second for ten seconds.
        for step in 0..<1_000 {
            meter.record(at: start.addingTimeInterval(Double(step) * 0.01))
        }

        let rate = meter.rate(at: start.addingTimeInterval(10))
        #expect(rate > 90)
        #expect(rate < 110)
    }

    @Test func aSlowSteadyRateIsAlsoMeasured() {
        var meter = RateMeter(window: 2)

        // Two messages per second for twenty seconds.
        for step in 0..<40 {
            meter.record(at: start.addingTimeInterval(Double(step) * 0.5))
        }

        let rate = meter.rate(at: start.addingTimeInterval(20))
        #expect(rate > 1.5)
        #expect(rate < 2.5)
    }

    @Test func rateDecaysTowardsZeroWhenTrafficStops() {
        var meter = RateMeter(window: 2)
        for step in 0..<1_000 {
            meter.record(at: start.addingTimeInterval(Double(step) * 0.01))
        }

        let later = meter.rate(at: start.addingTimeInterval(60))

        #expect(later < 1)
    }

    @Test func shortBurstReadsAsItsWindowAverageNotItsPeak() {
        var meter = RateMeter(window: 2)

        // 100 messages inside 100 ms is 1000/s instantaneous, but over the two-second
        // window it is 50/s — reporting the peak would make every burst look like a
        // sustained firehose.
        for step in 0..<100 {
            meter.record(at: start.addingTimeInterval(Double(step) * 0.001))
        }

        let rate = meter.rate(at: start.addingTimeInterval(0.1))
        #expect(rate > 30)
        #expect(rate < 70)
    }

    @Test func clockGoingBackwardsIsIgnored() {
        var meter = RateMeter(window: 2)
        for step in 0..<100 {
            meter.record(at: start.addingTimeInterval(Double(step) * 0.01))
        }
        let before = meter.rate(at: start.addingTimeInterval(1))

        // A system clock adjustment must not produce a negative or exploding rate.
        meter.record(at: start.addingTimeInterval(-500))
        let after = meter.rate(at: start.addingTimeInterval(1))

        #expect(after >= 0)
        #expect(after < before * 3)
    }

    @Test func recordingManyAtOnceMatchesRecordingOneByOne() {
        var single = RateMeter(window: 2)
        var batched = RateMeter(window: 2)

        for _ in 0..<10 { single.record(at: start) }
        batched.record(count: 10, at: start)

        #expect(abs(single.rate(at: start) - batched.rate(at: start)) < 0.001)
    }
}
