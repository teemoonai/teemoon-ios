// Ported from nearai/inference-sdk go/verified_cache.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

struct Download<Key: Hashable & Sendable, Value: Sendable & Equatable>: Sendable, Equatable {
    let key: Key
    let value: Value
    let expires: ContinuousClock.Instant
    let serial: UInt64
}

/// Remembers downloads, never verdicts.
actor VerifiedCache<Key: Hashable & Sendable, Value: Sendable & Equatable> {
    typealias Entry = Download<Key, Value>

    private struct Outcome: Sendable {
        let result: Result<Entry, any Error>
        let starterCancelled: Bool
    }

    private struct FlightGone: Error {}

    private final class Flight {
        var outcome: Outcome?
        var starterCancelled = false
        var abandoned = false
        var task: Task<Void, Never>?
        var waiters: [UInt64: CheckedContinuation<Outcome, any Error>] = [:]
    }

    nonisolated let ttl: Duration
    nonisolated let capacity: Int
    nonisolated let maxCost: Int?
    private let cost: @Sendable (Value) -> Int
    private let clock: any SDKClock
    private var entries: [Key: Entry] = [:]
    private var pending: [Key: UInt64] = [:]
    private var flights: [UInt64: Flight] = [:]
    private var serial: UInt64 = 0

    init(
        ttl: Duration = .seconds(30), capacity: Int = 64, maxCost: Int? = nil, cost: @escaping @Sendable (Value) -> Int = { _ in 0 },
        clock: any SDKClock
    ) {
        self.ttl = ttl
        self.capacity = capacity
        self.maxCost = maxCost
        self.cost = cost
        self.clock = clock
    }

    private func next() -> UInt64 {
        serial += 1
        return serial
    }

    func entry(_ key: Key, _ value: Value, since: ContinuousClock.Instant? = nil) -> Entry {
        Entry(key: key, value: value, expires: (since ?? clock.monotonic()).advanced(by: ttl), serial: next())
    }

    nonisolated func monotonic() -> ContinuousClock.Instant { clock.monotonic() }

    nonisolated func arrived(_ entry: Entry) -> ContinuousClock.Instant { entry.expires.advanced(by: .zero - ttl) }

    func clear() { entries = [:] }

    func peek(_ key: Key) -> Entry? { lookup(key) }

    private func lookup(_ key: Key) -> Entry? {
        if let entry = entries[key], clock.monotonic() < entry.expires { return entry }
        entries[key] = nil
        return nil
    }

    func evict(_ entry: Entry) {
        if entries[entry.key] == entry { entries[entry.key] = nil }
    }

    func get(_ key: Key, load: @escaping @Sendable () async throws -> Value) async throws -> Entry {
        try await getEntry(key) { [self] in
            let value = try await load()
            return await self.entry(key, value)
        }
    }

    func getEntry(_ key: Key, load: @escaping @Sendable () async throws -> Entry) async throws -> Entry {
        while true {
            try Task.checkCancellation()
            if let entry = lookup(key) { return entry }
            let id: UInt64
            let isStarter: Bool
            if let existing = pending[key] {
                id = existing
                isStarter = false
            } else {
                id = next()
                isStarter = true
                let flight = Flight()
                flights[id] = flight
                pending[key] = id
                flight.task = Task.detached { [self] in
                    let result: Result<Entry, any Error>
                    do { result = .success(try await load()) } catch { result = .failure(error) }
                    await self.finish(key, id, result)
                }
            }
            let outcome: Outcome
            do {
                outcome = try await wait(id, isStarter: isStarter)
            } catch is FlightGone {
                continue
            }
            switch outcome.result {
            case .success(let entry):
                return entry
            case .failure(let error):
                if outcome.starterCancelled { continue }
                throw error
            }
        }
    }

    private func wait(_ id: UInt64, isStarter: Bool) async throws -> Outcome {
        let waiter = next()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Outcome, any Error>) in
                guard let flight = flights[id] else {
                    // This caller was not cancelled. Look the entry up again.
                    continuation.resume(throwing: FlightGone())
                    return
                }
                if let outcome = flight.outcome {
                    continuation.resume(returning: outcome)
                } else if Task.isCancelled {
                    if isStarter { flight.starterCancelled = true }
                    abandonIfNobodyWaits(flight)
                    continuation.resume(throwing: CancellationError())
                } else {
                    flight.waiters[waiter] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id, waiter, isStarter: isStarter) }
        }
    }

    private func cancelWaiter(_ id: UInt64, _ waiter: UInt64, isStarter: Bool) {
        guard let flight = flights[id] else { return }
        if isStarter && flight.outcome == nil { flight.starterCancelled = true }
        flight.waiters.removeValue(forKey: waiter)?.resume(throwing: CancellationError())
        abandonIfNobodyWaits(flight)
    }

    private func abandonIfNobodyWaits(_ flight: Flight) {
        guard flight.outcome == nil, flight.waiters.isEmpty, !flight.abandoned else { return }
        flight.abandoned = true
        flight.task?.cancel()
    }

    private func finish(_ key: Key, _ id: UInt64, _ result: Result<Entry, any Error>) {
        if pending[key] == id { pending[key] = nil }
        guard let flight = flights.removeValue(forKey: id) else { return }
        var cancelled = false
        var result = result
        if case .failure = result, flight.abandoned {
            cancelled = true
        } else if case .failure(let error) = result, error is CancellationError {
            cancelled = flight.starterCancelled
            if !cancelled {
                // Waiters must not see a cancellation that looks like their own.
                result = .failure(NearAIError(.quoteCollateralUnavailable, isRetryable: true, cause: error))
            }
        }
        let outcome = Outcome(result: result, starterCancelled: cancelled)
        flight.outcome = outcome
        for continuation in flight.waiters.values { continuation.resume(returning: outcome) }
        flight.waiters = [:]
    }

    func remember(_ entry: Entry) {
        if lookup(entry.key) != nil || clock.monotonic() >= entry.expires { return }
        if let maxCost {
            let weight = cost(entry.value)
            if weight > maxCost { return }
            var total = entries.values.reduce(0) { $0 + cost($1.value) }
            while total + weight > maxCost, let oldest = entries.values.min(by: { $0.expires < $1.expires }) {
                entries[oldest.key] = nil
                total -= cost(oldest.value)
            }
        }
        if entries.count >= capacity, let oldest = entries.values.min(by: { $0.expires < $1.expires }) {
            entries[oldest.key] = nil
        }
        entries[entry.key] = entry
    }

    var rememberedCount: Int { entries.count }

    func waiterCount(_ key: Key) -> Int? { pending[key].flatMap { flights[$0] }?.waiters.count }
}

/// The caches that clients share.
public final class VerifiedCaches: Sendable {
    public static let shared = VerifiedCaches()

    let amdKDS: VerifiedCache<String, [UInt8]>
    let intelCollateral: VerifiedCache<String, [UInt8]>
    let intelDocuments: VerifiedCache<String, IntelDocument>
    let nvidiaJWKS: VerifiedCache<String, [UInt8]>
    let amdKDSHolds: DownloadHolds
    let intelPCSHolds: DownloadHolds
    let nvidiaHolds: DownloadHolds

    static let intelCollateralMaxBytes = 16 << 20

    static let intelDocumentsMaxBytes = 4 << 20

    public convenience init() { self.init(clock: SystemClock()) }

    @_disfavoredOverload
    package init(clock: any SDKClock) {
        amdKDSHolds = DownloadHolds(clock: clock)
        intelPCSHolds = DownloadHolds(clock: clock)
        nvidiaHolds = DownloadHolds(clock: clock)
        amdKDS = VerifiedCache(clock: clock)
        intelCollateral = VerifiedCache(maxCost: Self.intelCollateralMaxBytes, cost: { $0.count }, clock: clock)
        intelDocuments = VerifiedCache(maxCost: Self.intelDocumentsMaxBytes, cost: { $0.weight }, clock: clock)
        nvidiaJWKS = VerifiedCache(clock: clock)
    }
}
