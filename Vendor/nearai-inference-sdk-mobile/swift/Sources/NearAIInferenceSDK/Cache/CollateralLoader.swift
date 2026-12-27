import Foundation

struct CollateralRequest: Sendable {
    let key: String
    let preflight: (@Sendable () async throws -> Void)?
    let forget: @Sendable () async -> Void
    let verified: @Sendable () async -> Void
    let fetch: @Sendable () async throws -> Fetched

    init(key: String, preflight: (@Sendable () async throws -> Void)? = nil, download: @escaping @Sendable () async throws -> [UInt8]) {
        self.init(key: key, preflight: preflight, forget: {}, verified: {}, fetch: { Fetched(bytes: try await download()) })
    }

    init(
        key: String, preflight: (@Sendable () async throws -> Void)?, forget: @escaping @Sendable () async -> Void,
        verified: @escaping @Sendable () async -> Void, fetch: @escaping @Sendable () async throws -> Fetched
    ) {
        self.key = key
        self.preflight = preflight
        self.forget = forget
        self.verified = verified
        self.fetch = fetch
    }
}

struct Fetched: Sendable {
    let bytes: [UInt8]
    var since: ContinuousClock.Instant?
}

/// Collateral is verified on every use and remembered only after it verified.
struct CollateralLoader: Sendable {
    typealias Entry = Download<String, [UInt8]>

    struct VerifyFailure: Error {
        let underlying: any Error
    }

    let cache: VerifiedCache<String, [UInt8]>

    func verifyWith<R: Sendable>(
        _ requests: [CollateralRequest], evictOn: @Sendable (any Error) -> Set<Int>, verify: @Sendable ([Entry]) async throws -> R
    ) async throws -> R {
        var remembered: [Entry?] = []
        for request in requests { remembered.append(await cache.peek(request.key)) }
        let entries = try await complete(requests, remembered)
        let value: R
        do {
            value = try await verify(entries)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            for i in evictOn(error) where entries.indices.contains(i) {
                await cache.evict(entries[i])
                await requests[i].forget()
            }
            throw VerifyFailure(underlying: error)
        }
        for (i, entry) in entries.enumerated() {
            await cache.remember(entry)
            if remembered[i] == nil { await requests[i].verified() }
        }
        return value
    }

    private func complete(_ requests: [CollateralRequest], _ remembered: [Entry?]) async throws -> [Entry] {
        let missing = remembered.indices.filter { remembered[$0] == nil }
        if !missing.isEmpty { try Task.checkCancellation() }
        for i in missing { try await requests[i].preflight?() }
        var entries = remembered
        try await withThrowingTaskGroup(of: (Int, Entry).self) { group in
            for i in missing { group.addTask { (i, try await download(requests[i])) } }
            for try await (i, entry) in group { entries[i] = entry }
        }
        return entries.map { $0! }
    }

    private func download(_ request: CollateralRequest) async throws -> Entry {
        let cache = self.cache
        return try await cache.getEntry(request.key) {
            let fetched = try await request.fetch()
            return await cache.entry(request.key, fetched.bytes, since: fetched.since)
        }
    }

    static func callerError(_ error: any Error) -> any Error {
        if let failure = error as? VerifyFailure { return NearAIError.fromVerifierCall(failure.underlying) }
        return CollateralUnavailable.error(error)
    }
}
