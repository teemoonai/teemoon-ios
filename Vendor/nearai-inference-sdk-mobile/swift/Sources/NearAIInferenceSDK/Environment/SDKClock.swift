import Foundation

package protocol SDKClock: Sendable {
    func now() -> Date
    func monotonic() -> ContinuousClock.Instant
    func sleep(for duration: Duration) async throws
    func wait(until deadline: ContinuousClock.Instant) async throws
}

extension SDKClock {
    package func wait(until deadline: ContinuousClock.Instant) async throws {
        while true {
            let left = monotonic().duration(to: deadline)
            if left <= .zero { return }
            try await sleep(for: left)
        }
    }
}

package struct SystemClock: SDKClock {
    package init() {}
    package func now() -> Date { Date() }
    package func monotonic() -> ContinuousClock.Instant { ContinuousClock.now }
    package func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}
