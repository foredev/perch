import Foundation

/// Times `body` several times and returns the fastest run, in seconds.
///
/// For tests that hold code to a time budget. In a full `swift test` they share the machine
/// with every other suite and the Docker broker, and a single measurement swings by a factor
/// of four. Contention slows some runs; a real regression slows all of them, so the fastest
/// run is what the code costs. Do any per-run setup inside `body` only if it belongs in the
/// measurement; otherwise prepare it before calling.
func fastestSeconds(of runs: Int = 3, _ body: () -> Void) -> Double {
    var fastest = Double.infinity
    for _ in 0..<runs {
        let start = ContinuousClock.now
        body()
        fastest = min(fastest, (ContinuousClock.now - start) / .seconds(1))
    }
    return fastest
}
