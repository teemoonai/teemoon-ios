#if canImport(Network)
import Foundation
import Network
import Security

/// The pin is enforced in the handshake, before any request byte leaves.
final class PinnedConnection: @unchecked Sendable {
    struct Head: Sendable {
        let status: Int
        let headers: HTTPHeaders
        let peer: [UInt8]
    }

    enum Sessions: Sendable {
        case fullHandshake
        case offerResumption
    }

    typealias VerifyObserver = @Sendable (_ leafSPKISHA256: [UInt8]?) -> Void

    static let minimumHeadDeadline: Double = 30

    static let connectLimit: Double = 15

    static let timerKey = "inference-sdk-mobile.timer"

    static let receivedBytesKey = "inference-sdk-mobile.received-bytes"

    private let queue = DispatchQueue(label: "inference-sdk-mobile.pinned-connection")
    private let pin: [UInt8]
    private let host: String
    private let port: NWEndpoint.Port
    private let trustAnchorsDER: [Data]?
    private let requestBytes: Data
    private let timeout: Double
    private let headDeadline: Double
    private let connectLimit: Double
    private let beforeFirstByte: (@Sendable () async throws -> Void)?
    private let sessions: Sessions
    private let onVerify: VerifyObserver?
    private let beforeVerify: (@Sendable () -> Void)?
    private let sharedOptions: SharedTLSOptions?

    private var connection: NWConnection?
    private var parser: HTTP1.ResponseParser
    private var headWaiter: CheckedContinuation<Head, any Error>?
    private var bodyContinuation: HTTPBodyStream.Continuation?
    private var buffered: [Data] = []
    private var outcome: (any Error)??
    private var verifyFailure: (any Error)?
    private var observed: [UInt8]?
    private var ready = false
    private var written = false
    private var look: Task<Void, Never>?
    private var timer: DispatchWorkItem?
    private var headTimer: DispatchWorkItem?
    private var receivedBytes = 0

    init(
        request: TransportRequest, pin: [UInt8], trustAnchorsDER: [Data]?, sessions: Sessions = .fullHandshake,
        headDeadline: Double? = nil, connectLimit: Double = PinnedConnection.connectLimit,
        beforeFirstByte: (@Sendable () async throws -> Void)? = nil, onVerify: VerifyObserver? = nil, beforeVerify: (@Sendable () -> Void)? = nil,
        sharedOptions: SharedTLSOptions? = nil
    ) throws {
        guard let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false), var host = components.host, !host.isEmpty else {
            throw NearAIError.detail(.apiInvalidInput, "field", "url")
        }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let number = components.port ?? 443
        guard (1...65535).contains(number), let port = NWEndpoint.Port(rawValue: UInt16(number)) else {
            throw NearAIError.detail(.apiInvalidInput, "field", "url")
        }
        self.pin = pin
        self.host = host
        self.port = port
        self.trustAnchorsDER = trustAnchorsDER
        self.requestBytes = try HTTP1.requestBytes(request, fixedHeaders: URLSessionTransport.fixedHeaders)
        let seconds = request.timeout.components
        self.timeout = max(0.001, Double(seconds.seconds) + Double(seconds.attoseconds) / 1e18)
        self.headDeadline = headDeadline ?? max(Self.minimumHeadDeadline, self.timeout)
        self.connectLimit = min(connectLimit, self.timeout)
        self.beforeFirstByte = beforeFirstByte
        self.sessions = sessions
        self.onVerify = onVerify
        self.beforeVerify = beforeVerify
        self.sharedOptions = sharedOptions
        self.parser = HTTP1.ResponseParser(method: request.method, limit: request.maxResponseBytes)
    }

    static func stream(
        _ request: TransportRequest, pin: [UInt8], trustAnchorsDER: [Data]?, beforeFirstByte: (@Sendable () async throws -> Void)? = nil
    ) async throws -> TransportStreamingResponse {
        try await stream(try PinnedConnection(request: request, pin: pin, trustAnchorsDER: trustAnchorsDER, beforeFirstByte: beforeFirstByte))
    }

    static func stream(_ exchange: PinnedConnection) async throws -> TransportStreamingResponse {
        let pin = exchange.pin
        let head = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Head, any Error>) in
                exchange.start(continuation)
            }
        } onCancel: {
            exchange.cancel()
        }
        // The handshake checked this already. Check the reported key too.
        guard constantTimeEqual(pin, head.peer) else {
            exchange.cancel()
            throw NearAIError(.bindingSPKIFingerprintMismatch)
        }
        return TransportStreamingResponse(
            status: head.status, headers: head.headers, body: exchange.body(), peerSPKISHA256: Data(head.peer),
            onClose: { exchange.cancel() })
    }

    func start(_ continuation: CheckedContinuation<Head, any Error>) {
        queue.async { [self] in
            if let outcome {
                continuation.resume(throwing: outcome ?? HTTP1.ResponseParser.truncated())
                return
            }
            headWaiter = continuation
            let parameters: NWParameters
            if let sharedOptions {
                parameters = sharedOptions.parameters
                sharedOptions.bind(queue: queue) { [weak self] trust in
                    guard let self else { return false }
                    return self.verify(trust)
                }
            } else {
                parameters = Self.parameters(host: host, timeout: connectLimit, sessions: sessions, queue: queue) { [weak self] trust in
                    guard let self else { return false }
                    return self.verify(trust)
                }
            }
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [self] state in changed(state) }
            connection.start(queue: queue)
            armTimer(connectLimit) { Self.connectTimedOut() }
            armHeadTimer()
        }
    }

    func cancel() {
        queue.async { [self] in finish(CancellationError()) }
    }

    func body() -> HTTPBodyStream {
        HTTPBodyStream { continuation in
            continuation.onTermination = { [self] termination in
                if case .cancelled = termination { cancel() }
            }
            queue.async { [self] in
                for chunk in buffered { continuation.yield(chunk) }
                buffered.removeAll()
                if let outcome {
                    if let failure = outcome { continuation.finish(throwing: failure) } else { continuation.finish() }
                } else {
                    bodyContinuation = continuation
                }
            }
        }
    }

    static func parameters(
        host: String, timeout: Double, sessions: Sessions, queue: DispatchQueue, verify: @escaping @Sendable (SecTrust) -> Bool
    ) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let resume = sessions == .offerResumption
        sec_protocol_options_set_tls_resumption_enabled(options, resume)
        sec_protocol_options_set_tls_tickets_enabled(options, resume)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        if IPv4Address(host) == nil && IPv6Address(host) == nil {
            sec_protocol_options_set_tls_server_name(options, host)
        }
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            complete(verify(sec_trust_copy_ref(trust).takeRetainedValue()))
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = max(1, Int(exactly: timeout.rounded(.up)) ?? Int(Int32.max))
        return NWParameters(tls: tls, tcp: tcp)
    }

    private func verify(_ trust: SecTrust) -> Bool {
        beforeVerify?()
        guard outcome == nil else { return false }
        let evaluated = evaluatedLeafSPKI(trust, host: host, anchorsDER: trustAnchorsDER)
        onVerify?(evaluated)
        guard let spki = evaluated else {
            verifyFailure = NearAIError(.apiTransportFailed, details: ["reason": "tls"])
            return false
        }
        if let earlier = observed, earlier != spki {
            // Two handshakes with different keys leave no single peer to pin.
            verifyFailure = NearAIError(.bindingSPKIFingerprintMismatch)
            return false
        }
        observed = spki
        guard constantTimeEqual(pin, spki) else {
            verifyFailure = NearAIError(.bindingSPKIFingerprintMismatch)
            return false
        }
        return true
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard outcome == nil, !ready else { return }
            // Fail closed: write only after this handshake observed the pinned key.
            guard let observed, constantTimeEqual(observed, pin) else {
                finish(NearAIError(.bindingSPKIFingerprintMismatch))
                return
            }
            ready = true
            guard let beforeFirstByte else {
                write()
                return
            }
            armTimer(timeout) { URLError(.timedOut, userInfo: [Self.timerKey: "before_first_byte"]) }
            look = Task { [self] in
                do {
                    try await beforeFirstByte()
                    queue.async { [self] in
                        guard outcome == nil else { return }
                        armHeadTimer()
                        write()
                    }
                } catch {
                    queue.async { [self] in finish(error) }
                }
            }
        case .waiting(let error), .failed(let error):
            finish(written ? mappedAfterWrite(error) : mapped(error))
        case .cancelled:
            finish(CancellationError())
        default:
            break
        }
    }

    private func write() {
        guard outcome == nil, ready, !written else { return }
        written = true
        connection?.send(content: requestBytes, completion: .contentProcessed { [self] error in
            if let error { finish(mappedAfterWrite(error)) }
        })
        armTimer()
        receive()
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            guard outcome == nil else { return }
            do {
                if let data, !data.isEmpty {
                    receivedBytes += data.count
                    deliver(try parser.feed(data))
                }
                if outcome != nil { return }
                // A failed connection also reports itself complete. Check the error first.
                if let error {
                    finish(mappedAfterWrite(error))
                    return
                }
                if isComplete {
                    deliver(try parser.finish())
                    return
                }
                armTimer()
                receive()
            } catch {
                finish(error)
            }
        }
    }

    private func deliver(_ events: [HTTP1.Event]) {
        for event in events {
            switch event {
            case .head(let head):
                guard let peer = observed else {
                    finish(NearAIError(.bindingSPKIFingerprintMismatch))
                    return
                }
                headTimer?.cancel()
                headTimer = nil
                let waiter = headWaiter
                headWaiter = nil
                waiter?.resume(returning: Head(status: head.status, headers: head.headers, peer: peer))
            case .body(let data):
                if let bodyContinuation { bodyContinuation.yield(data) } else { buffered.append(data) }
            case .end:
                finish(nil)
            }
        }
    }

    private func finish(_ reported: (any Error)?) {
        guard outcome == nil else { return }
        var failure = reported
        if let verifyFailure, let reported, !(reported is CancellationError) { failure = verifyFailure }
        outcome = .some(failure)
        timer?.cancel()
        timer = nil
        headTimer?.cancel()
        headTimer = nil
        look?.cancel()
        look = nil
        connection?.cancel()
        connection = nil
        if let waiter = headWaiter {
            headWaiter = nil
            waiter.resume(throwing: failure ?? HTTP1.ResponseParser.truncated())
        }
        if let continuation = bodyContinuation {
            bodyContinuation = nil
            if let failure { continuation.finish(throwing: failure) } else { continuation.finish() }
        }
    }

    private func armTimer() {
        armTimer(timeout) { URLError(.timedOut, userInfo: [Self.timerKey: "idle"]) }
    }

    private func armTimer(_ seconds: Double, _ failure: @escaping @Sendable () -> any Error) {
        timer?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.finish(failure()) }
        timer = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func armHeadTimer() {
        headTimer?.cancel()
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finish(URLError(.timedOut, userInfo: [Self.timerKey: "head_deadline", Self.receivedBytesKey: self.receivedBytes]))
        }
        headTimer = deadline
        queue.asyncAfter(deadline: .now() + headDeadline, execute: deadline)
    }

    static func connectTimedOut() -> NearAIError {
        connectTimeout(cause: URLError(.timedOut, userInfo: [timerKey: "connect"]))
    }

    private func mappedAfterWrite(_ error: NWError) -> any Error {
        if let verifyFailure { return verifyFailure }
        if case .posix(.ETIMEDOUT) = error { return URLError(.timedOut) }
        return URLError(.networkConnectionLost)
    }

    private func mapped(_ error: NWError) -> any Error {
        if let verifyFailure { return verifyFailure }
        switch error {
        case .posix(.ETIMEDOUT) where !ready:
            return Self.connectTimedOut()
        case .posix(let code):
            return POSIXError(code)
        case .dns:
            return URLError(.cannotFindHost)
        case .tls:
            return NearAIError(.apiTransportFailed, details: ["reason": "tls"], cause: error)
        default:
            return URLError(.cannotConnectToHost)
        }
    }
}
final class SharedTLSOptions: @unchecked Sendable {
    private final class Binding: @unchecked Sendable {
        let lock = NSLock()
        var current: (queue: DispatchQueue, verify: @Sendable (SecTrust) -> Bool)?
        func verify(_ trust: SecTrust) -> Bool {
            guard let bound = lock.withLock({ current }) else { return false }
            return bound.queue.sync { bound.verify(trust) }
        }
    }

    let parameters: NWParameters
    private let binding: Binding
    private let verifyQueue: DispatchQueue

    init(host: String, timeout: Double) {
        let binding = Binding()
        let verifyQueue = DispatchQueue(label: "inference-sdk-mobile.shared-tls-options")
        self.binding = binding
        self.verifyQueue = verifyQueue
        parameters = PinnedConnection.parameters(host: host, timeout: timeout, sessions: .offerResumption, queue: verifyQueue) { trust in
            binding.verify(trust)
        }
    }

    func bind(queue: DispatchQueue, verify: @escaping @Sendable (SecTrust) -> Bool) {
        binding.lock.withLock { binding.current = (queue, verify) }
    }
}
#endif
