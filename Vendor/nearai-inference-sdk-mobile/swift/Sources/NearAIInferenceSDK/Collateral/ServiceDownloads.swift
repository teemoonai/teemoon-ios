import Foundation
import Synchronization

public enum CollateralUnavailableReason: String, Sendable, CaseIterable {
    case busy
    case unreachable
    case timeout
    case httpStatus = "http_status"
    case bodyTooLarge = "body_too_large"
    case invalid
}

struct CollateralUnavailable: Error, Sendable {
    let reason: CollateralUnavailableReason
    let service: String
    let collateral: String?
    var status: Int? = nil
    var retryAfter: Duration? = nil
    var cause: (any Error)? = nil

    var details: [String: DetailValue] {
        var details: [String: DetailValue] = ["reason": .string(reason.rawValue), "service": .string(service)]
        if let collateral { details["collateral"] = .string(collateral) }
        if let status { details["status"] = .int(status) }
        if let retryAfter {
            let c = retryAfter.components
            let millis = Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
            details["retryAfterMs"] = .int(Int(max(0, min(millis.rounded(.up), 86_400_000))))
        }
        return details
    }

    var nearAIError: NearAIError {
        NearAIError(.quoteCollateralUnavailable, details: details, isRetryable: true, cause: cause ?? self)
    }

    static func error(_ error: any Error) -> any Error {
        if error is CancellationError { return error }
        if let failure = error as? CollateralUnavailable { return failure.nearAIError }
        if let known = error as? NearAIError, known.code == .quoteCollateralUnavailable { return known }
        return NearAIError(.quoteCollateralUnavailable, isRetryable: true, cause: error)
    }
}

/// Downloads from one collateral service under one budget, honoring its 429 holds.
struct ServiceDownloads: Sendable {
    enum RetryRule: Sendable, Equatable {
        case never
        case onceWithinBudget
    }

    enum Outcome<Verified: Sendable>: Sendable {
        case response(TransportResponse)
        case verified(Verified)
    }

    let service: String
    let holds: DownloadHolds
    let budget: Duration
    let maxBodyBytes: Int
    let retry: RetryRule
    let purpose: RequestPurpose
    let accepts: @Sendable (Int) -> Bool
    let transport: any HTTPTransport
    let clock: any SDKClock

    func heldPastBudget(_ key: String, piece: String) -> CollateralUnavailable? {
        guard let held = holds.remaining(key), held >= budget else { return nil }
        return failure(.busy, piece, status: 429, retryAfter: held)
    }

    func download<Verified: Sendable>(
        method: String = "GET", _ url: URL, key: String, piece: String, headers: HTTPHeaders = [:], body: Data? = nil,
        maxBodyBytes limit: Int? = nil, verified: @escaping @Sendable () async -> Verified?
    ) async throws -> Outcome<Verified> {
        let deadline = clock.monotonic().advanced(by: budget)
        let exchange = Exchange(method: method, url: url, key: key, piece: piece, headers: headers, body: body, maxBodyBytes: min(limit ?? maxBodyBytes, maxBodyBytes))
        do {
            return try await withBudget(clock: clock, until: deadline) { try await attempt(exchange, deadline: deadline, verified: verified) }
        } catch is BudgetExceeded {
            throw failure(.timeout, piece)
        }
    }

    func download(
        method: String = "GET", _ url: URL, key: String, piece: String, headers: HTTPHeaders = [:], body: Data? = nil,
        maxBodyBytes limit: Int? = nil
    ) async throws -> TransportResponse {
        let outcome: Outcome<Never> = try await download(
            method: method, url, key: key, piece: piece, headers: headers, body: body, maxBodyBytes: limit, verified: { nil })
        switch outcome {
        case .response(let response): return response
        }
    }

    func failure(_ reason: CollateralUnavailableReason, _ piece: String?, status: Int? = nil, retryAfter: Duration? = nil, cause: (any Error)? = nil)
        -> CollateralUnavailable
    {
        CollateralUnavailable(reason: reason, service: service, collateral: piece, status: status, retryAfter: retryAfter, cause: cause)
    }

    private struct Exchange: Sendable {
        let method: String
        let url: URL
        let key: String
        let piece: String
        let headers: HTTPHeaders
        let body: Data?
        let maxBodyBytes: Int
    }

    private func attempt<Verified: Sendable>(
        _ exchange: Exchange, deadline: ContinuousClock.Instant, verified: @Sendable () async -> Verified?
    ) async throws -> Outcome<Verified> {
        let key = exchange.key, piece = exchange.piece
        func left() -> Duration { clock.monotonic().duration(to: deadline) }

        func waitOutTheHold() async throws -> Verified? {
            while let held = holds.remaining(key) {
                guard held < left() else {
                    if let value = await verified() { return value }
                    throw failure(.busy, piece, status: 429, retryAfter: held)
                }
                try await clock.sleep(for: held)
                if let value = await verified() {
                    holds.settle(key)
                    return value
                }
            }
            return nil
        }

        if let value = try await waitOutTheHold() { return .verified(value) }
        var response = try await send(exchange, left: left())
        if response.status == 429 {
            // Record the strike before anything can suspend.
            let strike = holds.strike(key, response.headers)
            if retry == .onceWithinBudget, let wait = strike.retryWait, wait < left() {
                try await clock.sleep(for: wait)
                if let value = await verified() {
                    holds.settle(key)
                    return .verified(value)
                }
                if let value = try await waitOutTheHold() { return .verified(value) }
                response = try await send(exchange, left: left())
                if response.status == 429 { _ = holds.strike(key, response.headers) }
            }
        }
        guard accepts(response.status) else {
            if response.status == 429 {
                if let value = await verified() { return .verified(value) }
                throw failure(.busy, piece, status: 429, retryAfter: holds.remaining(key) ?? .zero)
            }
            throw failure(.httpStatus, piece, status: response.status)
        }
        guard response.body.count <= exchange.maxBodyBytes else { throw failure(.bodyTooLarge, piece) }
        holds.settle(key)
        return .response(response)
    }

    private func send(_ exchange: Exchange, left: Duration) async throws -> TransportResponse {
        try Task.checkCancellation()
        guard left > .zero else { throw failure(.timeout, exchange.piece) }
        do {
            let request = try TransportRequest(
                method: exchange.method, url: exchange.url, headers: exchange.headers, body: exchange.body, timeout: left,
                maxResponseBytes: exchange.maxBodyBytes, purpose: purpose)
            return try await transport.send(request)
        } catch let error as CancellationError {
            throw error
        } catch let error as NearAIError where error.code == .apiBodyTooLarge {
            throw failure(.bodyTooLarge, exchange.piece, cause: error)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw failure(.unreachable, exchange.piece, cause: error)
        }
    }
}

final class DownloadHolds: Sendable {
    struct Hold: Sendable, Equatable {
        var until: ContinuousClock.Instant
        var strikes: Int
    }

    struct Strike: Sendable, Equatable {
        let hold: Duration
        let retryWait: Duration?
    }

    static let maxHold: Duration = .seconds(120)
    static let maxServiceHold: Duration = .seconds(3600)
    static let maxStrikes = 16

    private let clock: any SDKClock
    private let capacity: Int
    private let defaultDelay: Duration
    private let state = Mutex<[String: Hold]>([:])

    init(clock: any SDKClock, capacity: Int = 64, defaultDelay: Duration = .seconds(10)) {
        self.clock = clock
        self.capacity = capacity
        self.defaultDelay = defaultDelay
    }

    func remaining(_ key: String) -> Duration? {
        let now = clock.monotonic()
        return state.withLock { holds in
            guard let hold = holds[key] else { return nil }
            let left = now.duration(to: hold.until)
            return left > .zero ? left : nil
        }
    }

    func strike(_ key: String, _ headers: HTTPHeaders) -> Strike {
        let wall = clock.now()
        let decision = responseRetryDelay(status: 429, headers: headers, now: wall)
        let noHint = (headers["retry-after"] ?? "").isEmpty && (headers["retry-after-ms"] ?? "").isEmpty
        let now = clock.monotonic()
        return state.withLock { holds in
            let strikes = min((holds[key]?.strikes ?? 0) + 1, Self.maxStrikes)
            let escalated = min(defaultDelay * (1 << min(strikes - 1, 8)), Self.maxHold)
            let hold: Duration
            let retryWait: Duration?
            switch decision {
            case .after(let delay):
                hold = delay
                retryWait = delay
            case .backoff:
                hold = escalated
                retryWait = noHint ? escalated : nil
            case .no:
                // Honor longer holds without waiting for them in this call.
                hold = min(max(serverRetryDelayBeyondCap(headers: headers, now: wall) ?? .zero, Self.maxHold), Self.maxServiceHold)
                retryWait = nil
            }
            let until = max(holds[key]?.until ?? now, now.advanced(by: hold))
            if holds[key] == nil, holds.count >= capacity, let first = holds.min(by: { $0.value.until < $1.value.until }) {
                holds[first.key] = nil
            }
            holds[key] = Hold(until: until, strikes: strikes)
            return Strike(hold: hold, retryWait: retryWait)
        }
    }

    func settle(_ key: String) {
        state.withLock { $0[key] = nil }
    }

    func hold(_ key: String) -> Hold? { state.withLock { $0[key] } }
    var count: Int { state.withLock { $0.count } }
}
