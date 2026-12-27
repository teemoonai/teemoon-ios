import Foundation
@_spi(BeforeFirstByte) import NearAIInferenceSDK

/// What a sealed near.ai message, and the fetch of its reply's signature, goes out on: the SDK's transport. The pin to the
/// gateway's attested key is in the TLS handshake, before a byte is written; no redirect is followed; a request is written
/// once, on a connection of its own, and never replayed. The system's trust and the host name are checked as before.
public struct NearWire: Sendable {
    /// The turn's gate, asked while nothing is written: throwing sends nothing, and its error is the caller's.
    public typealias LastLook = @Sendable () async throws -> Void

    private let transport: any NearAIInferenceSDK.HTTPTransport
    /// `transport` with a last look at the SDK's own door: the pinned connection is ready, no byte is written. nil: it has none.
    private let looking: (@Sendable (@escaping LastLook) -> any NearAIInferenceSDK.HTTPTransport)?

    public init(_ transport: any NearAIInferenceSDK.HTTPTransport) { self.init(transport, looking: nil) }
    init(_ transport: any NearAIInferenceSDK.HTTPTransport, looking: (@Sendable (@escaping LastLook) -> any NearAIInferenceSDK.HTTPTransport)?) {
        self.transport = transport; self.looking = looking
    }

    /// The app's own: the SDK's transport behind the key guard.
    public static func live() -> NearWire {
        NearWire(NearServices.freshTransport()) { look in NearKeyGuard(URLSessionTransport().lookingBeforeFirstByte { _ in try await look() }) }
    }

    /// The gateway's certificate is not the attested one. Nothing was written: the SDK opens no second connection for a request.
    public struct PinRefused: Error, Equatable { public init() {} }

    public struct Reply: Sendable {
        public let status: Int
        public let body: HTTPBodyStream
        private let headers: HTTPHeaders
        private let end: @Sendable () -> Void

        init(_ answer: TransportStreamingResponse) {
            status = answer.status; body = answer.body; headers = answer.headers
            end = { answer.close() }
        }

        public func header(_ name: String) -> String? { headers[name] }
        /// Ends the connection, and with it a read in progress.
        public func close() { end() }
    }

    /// `pin`: the attested key, hex; nil only when there is no gateway evidence and the person said "send anyway".
    /// `wait` is how long the answer's head may take, and then one read. `lastLook` runs once the pinned connection is ready.
    /// Without a pin there is no such moment, and the SDK's door refuses the request: the look the caller took right before
    /// this call is then the last one. Never call this without having asked.
    public func post(_ url: URL, headers: [String: String], body: Data, pin: String?, wait: Duration, lastLook: LastLook? = nil) async throws -> Reply {
        let request = try request("POST", url, headers, body, pin, wait, .inference, limit: .max)
        let out = request.pinnedSPKISHA256 == nil ? transport : lastLook.flatMap { look in looking.map { $0(look) } } ?? transport
        let answer = try await io { try await out.stream(request) }
        guard Self.answers(pin, answer.peerSPKISHA256) else { answer.close(); throw PinRefused() }
        return Reply(answer)
    }

    /// One small GET on the same terms.
    public func get(_ url: URL, headers: [String: String], pin: String?, wait: Duration = .seconds(30)) async throws -> (status: Int, body: Data) {
        let request = try request("GET", url, headers, nil, pin, wait, .signature, limit: 1 << 20)
        let answer = try await io { try await transport.send(request) }
        guard Self.answers(pin, answer.peerSPKISHA256) else { throw PinRefused() }
        return (answer.status, answer.body)
    }

    private func request(_ method: String, _ url: URL, _ headers: [String: String], _ body: Data?, _ pin: String?, _ wait: Duration,
                         _ purpose: RequestPurpose, limit: Int) throws -> TransportRequest {
        // A pin that is no key must never become "no pin".
        let key = try pin.map { text in
            guard let key = bytes(ofHex: text), key.count == 32 else { throw PinRefused() }
            return key
        }
        return try TransportRequest(method: method, url: url, headers: HTTPHeaders(headers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }), body: body,
                                    timeout: wait, maxResponseBytes: limit, pinnedSPKISHA256: key, purpose: purpose)
    }

    /// teemoon's own reading of whom the transport says it spoke to, beside the SDK's in the handshake: an answer from anyone else is never read.
    static func answers(_ pin: String?, _ peer: Data?) -> Bool { pin == nil || peer.map(lowerHex) == pin?.lowercased() }

    /// The network's own error as the app reads it; a refused pin as `PinRefused`.
    private func io<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as NearAIError {
            if NearSDK.outcome(error, on: .send) == .pinRefused { throw PinRefused() }
            throw Self.networkError(error)
        }
    }

    /// A transport failure as the network's own error; any other error as it is.
    public static func networkError(_ error: any Error) -> any Error {
        guard let failed = error as? NearAIError else { return error }
        return failed.cause ?? (failed.code == .apiTransportFailed ? URLError(.networkConnectionLost) : failed)
    }
}

/// Refuses an attestation request that carries a key on a connection no verified gateway's key holds. Every transport the
/// app hands near.ai's checks goes through one, so a new caller fails here instead of leaking the key.
public struct NearKeyGuard: NearAIInferenceSDK.HTTPTransport {
    private let base: any NearAIInferenceSDK.HTTPTransport
    public init(_ base: any NearAIInferenceSDK.HTTPTransport) { self.base = base }

    static let credentials = ["Authorization", "Api-Key", "X-Api-Key", "Proxy-Authorization", "Cookie"]

    static func allows(_ request: TransportRequest) -> Bool {
        // A sealed chat and its receipt may go unpinned after "send anyway"; nothing else may.
        [.inference, .signature].contains(request.purpose) || request.pinnedSPKISHA256 != nil || !credentials.contains { request.headers[$0] != nil }
    }

    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        guard Self.allows(request) else { throw NearAIError(.apiInvalidInput, details: ["reason": "key_without_pin"]) }
        return try await base.send(request)
    }

    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        guard Self.allows(request) else { throw NearAIError(.apiInvalidInput, details: ["reason": "key_without_pin"]) }
        return try await base.stream(request)
    }
}

extension NearServices {
    /// The app's own services: the SDK's transport behind the key guard.
    public static func live(folder: URL?, sigstore: SigstoreKeys? = nil) -> NearServices {
        NearServices(transport: NearKeyGuard(URLSessionTransport()), folder: folder, sigstore: sigstore)
    }

    /// A fresh set of connections to near.ai for one attestation fetch: a replica that stopped answering must not keep
    /// the connection every retry and re-verify rides.
    public static func freshTransport() -> any NearAIInferenceSDK.HTTPTransport { NearKeyGuard(URLSessionTransport()) }
}

/// Asks nobody: every request fails as a phone with no network does. For the host of a unit-test run.
public struct NearOffline: NearAIInferenceSDK.HTTPTransport {
    public init() {}
    public func send(_ request: TransportRequest) async throws -> TransportResponse { throw URLError(.notConnectedToInternet) }
    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.notConnectedToInternet) }
}
