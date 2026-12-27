import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import Synchronization

/// Answers recorded exchanges and enforces pins and body limits as a real transport must.
public final class FixtureTransport: HTTPTransport {
    public struct Exchange: Sendable {
        public let method: String
        public let url: URL
        public let replies: [Reply]

        public init(_ method: String, _ url: URL, _ replies: [Reply]) {
            self.method = method
            self.url = url
            self.replies = replies
        }

        public init(_ method: String, _ url: String, _ replies: Reply...) {
            self.init(method, URL(string: url)!, replies)
        }
    }

    public indirect enum Reply: Sendable {
        case response(status: Int, headers: HTTPHeaders = [:], body: Data = Data(), peerSPKISHA256: Data? = nil)
        case failure(any Error)
        case wait(Gate, Reply)
    }

    public final class Gate: Sendable {
        private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))
        public init() {}
        public func open() {
            let waiters = state.withLock { s in
                s.open = true
                defer { s.waiters = [] }
                return s.waiters
            }
            for waiter in waiters { waiter.resume() }
        }
        public func wait() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let open = state.withLock { s in
                    if !s.open { s.waiters.append(continuation) }
                    return s.open
                }
                if open { continuation.resume() }
            }
        }
    }

    private struct State {
        var queues: [[Reply]]
        var written: [TransportRequest] = []
        var refused: [TransportRequest] = []
        var unexpected: [TransportRequest] = []
    }

    private let exchanges: [Exchange]
    private let defaultPeer: Data?
    private let state: Mutex<State>

    public init(_ exchanges: [Exchange], defaultPeerSPKISHA256: Data? = nil) {
        self.exchanges = exchanges
        self.defaultPeer = defaultPeerSPKISHA256
        self.state = Mutex(State(queues: exchanges.map(\.replies)))
    }

    /// Requests that were written, in order.
    public var requests: [TransportRequest] { state.withLock { $0.written } }
    /// Pinned requests refused before any byte was written.
    public var refused: [TransportRequest] { state.withLock { $0.refused } }
    /// Requests no exchange matched. Assert that this is empty.
    public var unexpected: [TransportRequest] { state.withLock { $0.unexpected } }

    public func count(_ method: String, _ url: String) -> Int {
        requests.filter { $0.method == method && $0.url.absoluteString == url }.count
    }

    public struct NoExchangeLeft: Error, Sendable, CustomStringConvertible {
        public let method: String
        public let url: URL
        public var description: String { "FixtureTransport: no exchange left for \(method) \(url)" }
    }

    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        let https = request.url.scheme?.lowercased() == "https"
        if request.pinnedSPKISHA256 != nil && !https {
            state.withLock { $0.refused.append(request) }
            throw NearAIError.detail(.apiInvalidInput, "field", "pinnedSPKISHA256")
        }
        let reply: Reply = try state.withLock { s in
            guard let i = exchanges.indices.first(where: {
                exchanges[$0].method == request.method && exchanges[$0].url == request.url && !s.queues[$0].isEmpty
            }) else {
                s.unexpected.append(request)
                throw NoExchangeLeft(method: request.method, url: request.url)
            }
            return s.queues[i].removeFirst()
        }
        return try await answer(request, reply, https: https)
    }

    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let response = try await send(request)
        let body = [UInt8](response.body)
        let chunks = stride(from: 0, to: body.count, by: 7).map { Data(body[$0..<min($0 + 7, body.count)]) }
        let stream = HTTPBodyStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
        return TransportStreamingResponse(status: response.status, headers: response.headers, body: stream, peerSPKISHA256: response.peerSPKISHA256)
    }

    private func answer(_ request: TransportRequest, _ reply: Reply, https: Bool) async throws -> TransportResponse {
        if case .wait(let gate, let then) = reply {
            await gate.wait()
            return try await answer(request, then, https: https)
        }
        var peer = defaultPeer
        if case .response(_, _, _, let own) = reply, let own { peer = own }
        if !https { peer = nil }
        if let pin = request.pinnedSPKISHA256, peer != pin {
            state.withLock { $0.refused.append(request) }
            throw NearAIError(.bindingSPKIFingerprintMismatch)
        }
        state.withLock { $0.written.append(request) }
        switch reply {
        case .failure(let error):
            throw error
        case .response(let status, let headers, let body, _):
            if body.count > request.maxResponseBytes {
                throw NearAIError(.apiBodyTooLarge, details: ["limit": .int(request.maxResponseBytes)])
            }
            return TransportResponse(status: status, headers: headers, body: body, peerSPKISHA256: peer)
        case .wait:
            fatalError("unreachable")
        }
    }
}

/// Fails every request. Use it where none may happen.
public final class BlockingTransport: HTTPTransport {
    private let attempted = Mutex<[TransportRequest]>([])

    public init() {}

    public var attempts: [TransportRequest] { attempted.withLock { $0 } }

    public func send(_ request: TransportRequest) async throws -> TransportResponse { throw block(request) }
    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw block(request) }

    private func block(_ request: TransportRequest) -> BlockedRequest {
        attempted.withLock { $0.append(request) }
        return BlockedRequest(method: request.method, url: request.url)
    }
}

public struct BlockedRequest: Error, Sendable, Equatable {
    public let method: String
    public let url: URL
}

/// A clock that moves only when told to. Sleeping advances it at once.
public final class FixedClock: SDKClock {
    private struct State {
        var wall: Date
        var offset: Duration = .zero
        var sleeps: [Duration] = []
        var nextWaiter: UInt64 = 0
        var waiters: [UInt64: (deadline: Duration, continuation: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let base = ContinuousClock.now
    private let state: Mutex<State>

    public init(start: Date = Date(timeIntervalSince1970: 1_797_724_800)) {
        state = Mutex(State(wall: start))
    }

    public var sleeps: [Duration] { state.withLock { $0.sleeps } }

    public func now() -> Date { state.withLock { $0.wall } }
    public func monotonic() -> ContinuousClock.Instant { base.advanced(by: state.withLock { $0.offset }) }

    public func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        state.withLock { $0.sleeps.append(duration) }
        advance(by: duration)
        await Task.yield()
        try Task.checkCancellation()
    }

    public func advance(by duration: Duration) {
        precondition(duration >= .zero, "a clock does not go back")
        let c = duration.components
        let due = state.withLock { s in
            s.wall = s.wall.addingTimeInterval(Double(c.seconds) + Double(c.attoseconds) / 1e18)
            s.offset += duration
            let ids = s.waiters.filter { $0.value.deadline <= s.offset }.map(\.key)
            return ids.compactMap { s.waiters.removeValue(forKey: $0)?.continuation }
        }
        for continuation in due { continuation.resume() }
    }

    public var pendingWaits: Int { state.withLock { $0.waiters.count } }

    /// Never moves the clock. Returns when the clock has reached the deadline.
    public func wait(until deadline: ContinuousClock.Instant) async throws {
        let target = base.duration(to: deadline)
        let id = state.withLock { s in
            s.nextWaiter += 1
            return s.nextWaiter
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Now { case due, cancelled, waiting }
                let now: Now = state.withLock { s in
                    if s.offset >= target { return .due }
                    if Task.isCancelled { return .cancelled }
                    s.waiters[id] = (target, continuation)
                    return .waiting
                }
                switch now {
                case .due: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .waiting: break
                }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id)?.continuation }?.resume(throwing: CancellationError())
        }
    }

    public func setWallClock(_ date: Date) {
        state.withLock { $0.wall = date }
    }
}

extension SDKEnvironment {
    public init(
        transport: any HTTPTransport, clock: FixedClock,
        timeouts: SDKTimeouts = SDKTimeouts(), caches: VerifiedCaches? = nil, verifierLimits: VerifierLimits = .mobile
    ) {
        self.init(
            transport: transport, clock: clock as any SDKClock, timeouts: timeouts,
            caches: caches ?? VerifiedCaches(clock: clock), verifierLimits: verifierLimits)
    }
}

extension VerifiedCaches {
    public convenience init(clock: FixedClock) { self.init(clock: clock as any SDKClock) }
}

extension PreparedE2EEChatRequest {
    public init(request: TransportRequest, key: E2EEModelKey, version: E2EEVersion = .v4, keyMode: E2EEKeyMode? = nil, clock: FixedClock) throws {
        try self.init(request: request, key: key, version: version, keyMode: keyMode, clock: clock as any SDKClock)
    }
}
