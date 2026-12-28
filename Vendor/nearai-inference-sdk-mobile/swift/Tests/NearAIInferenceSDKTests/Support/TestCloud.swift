import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

final class TestCloud: HTTPTransport, Sendable {
    static let base = "https://cloud.test/v1"
    static let model = "canonical/model"

    enum Failure: Sendable {
        case reset
        case timeout
        case certificate
        case other
    }

    struct Reply: Sendable {
        var status = 200
        var headers: [(String, String)] = []
        var body: [UInt8] = []
        var failure: Failure?
        var chunk = 0
        var dropAfter: Int?
        var gate: TestGate?
        var bodyGate: TestGate?
        var plain: [UInt8]?
        var id: String?
        var then: (@Sendable () -> Void)?
        static func json(_ text: String, status: Int = 200, headers: [(String, String)] = []) -> Reply {
            Reply(status: status, headers: [("Content-Type", "application/json")] + headers, body: Array(text.utf8))
        }
        static func events(_ text: String, chunk: Int = 7) -> Reply {
            Reply(headers: [("Content-Type", "text/event-stream")], body: Array(text.utf8), chunk: chunk)
        }
        static func failure(_ failure: Failure) -> Reply { Reply(failure: failure) }
    }

    struct Seen: Sendable {
        let method: String
        let path: String
        let query: [String: String]
        let headers: HTTPHeaders
        let body: [UInt8]
        let pin: Data?
        let purpose: RequestPurpose
    }

    struct Signer: Sendable {
        let seed: [UInt8]
        var fixedPublic: [UInt8]?
        var failsVerification = false
        var tcbStatus = "UpToDate"
        var gpuEvidence = false
        var instanceID = ""
        init(seed: [UInt8], fixedPublic: [UInt8]? = nil, failsVerification: Bool = false) {
            self.seed = seed
            self.fixedPublic = fixedPublic
            self.failsVerification = failsVerification
        }
        var publicKey: [UInt8] { fixedPublic ?? [UInt8](try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(seed)).publicKey.rawRepresentation) }
        var address: String { hex(publicKey) }
        func sign(_ text: String) -> String { sign(bytes: Array(text.utf8)) }
        func sign(bytes: [UInt8]) -> String { hex(try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(seed)).signature(for: Data(bytes))) }
    }

    struct Options: Sendable {
        var tee = false
        var signer = Signer(seed: [UInt8](repeating: 7, count: 32))
        var extraSigners: [Signer] = []
        var spki: [UInt8]? = [UInt8](repeating: 0x5a, count: 32)
        var authorization: String? = "Bearer test"
        var signatureKind: String?
        var signatureStatus = 0
        var signaturePending = false
        var tamperReceipt = false
        var receiptSigner: Signer?
        var debugGateway = false
        var missingModelKey = false
        var ohttp: OHTTPAttestation?
        var attestationGate: TestGate?
        var signatureGate: TestGate?
        var gatewayReportFailures = 0
        var emptyModels = false
        var receiptAddress: String?
        var signaturePendingCalls = 0
        var signatureStatuses: [Int] = []
        var receiptAlgorithm: String?
        var omitTLSFingerprint = false
    }

    private struct State: Sendable {
        var options: Options
        var replies: [String: [Reply]] = [:]
        var served: [String: Int] = [:]
        var seen: [Seen] = []
        var exchanged: [String: (request: [UInt8], response: [UInt8])] = [:]
        var gatewayReports = 0
        var modelReports = 0
        var metadata = 0
        var signatures = 0
        var problems: [String] = []
        var inFlight: [String: Int] = [:]
        var maxInFlight: [String: Int] = [:]
        var responders: [String: @Sendable (Seen) throws -> Reply] = [:]
        var lastModelReport: (spki: [UInt8]?, keys: [String])?
    }

    private let state: Mutex<State>

    init(_ options: Options = Options()) {
        state = Mutex(State(options: options))
    }

    var options: Options {
        get { state.withLock { $0.options } }
        set { state.withLock { $0.options = newValue } }
    }

    func script(_ endpoint: String, _ replies: [Reply]) {
        state.withLock {
            $0.replies[endpoint] = replies
            $0.served[endpoint] = 0
        }
    }

    func respond(_ endpoint: String, _ responder: @escaping @Sendable (Seen) throws -> Reply) {
        state.withLock { $0.responders[endpoint] = responder }
    }

    func note(id: String, request: [UInt8], response: [UInt8]) {
        state.withLock { $0.exchanged[id] = (request, response) }
    }

    var lastModelReport: (spki: [UInt8]?, keys: [String])? { state.withLock { $0.lastModelReport } }
    var requests: [Seen] { state.withLock { $0.seen } }
    func requests(to suffix: String) -> [Seen] { requests.filter { $0.path.hasSuffix(suffix) } }
    var gatewayReports: Int { state.withLock { $0.gatewayReports } }
    var modelReports: Int { state.withLock { $0.modelReports } }
    var signatureCalls: Int { state.withLock { $0.signatures } }
    var problems: [String] { state.withLock { $0.problems } }
    func maxInFlight(_ kind: String) -> Int { state.withLock { $0.maxInFlight[kind] ?? 0 } }
    static let appCompose = #"{"docker_compose_file":"services: {}"}"#
    static let readyDigest = Bytes.sha384([1, 0, 0, 8] + Array(":system-ready:".utf8))

    static var readyLog: [[String: Any]] {
        [["imr": 3, "event_type": 0x0800_0001, "event": "system-ready", "event_payload": "", "digest": hex(readyDigest)]]
    }

    static let fixedIntel: @Sendable (String) async throws -> FixedIntelQuote = { text in
        guard let q = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw NearAIError(.quoteVerificationFailed) }
        return FixedIntelQuote(
            tcbStatus: q["tcb_status"] as? String ?? "", advisoryIDs: [], debugEnabled: q["debug"] as? Bool ?? false,
            reportData: Hex.decode(q["report_data"] as? String ?? "") ?? [], mrConfigID: Hex.decode(q["mr_config_id"] as? String ?? "") ?? [],
            rtmr3: Hex.decode(q["rtmr3"] as? String ?? "") ?? [])
    }

    private static func report(signer: Signer, nonce: String, fingerprint: [UInt8]?, ephemeralModel: String?, debug: Bool, withKey: Bool) -> [String: Any] {
        var bound = signer.publicKey
        if let ephemeralModel {
            bound = EphemeralModelKey.binding(publicKey: signer.publicKey, model: ephemeralModel, algo: .ed25519)
        } else if let fingerprint {
            bound = Bytes.sha256(signer.publicKey + fingerprint)
        }
        let reportData = bound + (Hex.decode(nonce) ?? [])
        let quote: [String: Any] = [
            "tcb_status": fingerprint == nil ? signer.tcbStatus : "UpToDate", "debug": debug, "report_data": hex(reportData),
            "mr_config_id": hex([1] + Bytes.sha256(Array(appCompose.utf8)) + [UInt8](repeating: 0, count: 15)),
            "rtmr3": hex(Bytes.sha384([UInt8](repeating: 0, count: 48) + readyDigest)),
        ]
        var a: [String: Any] = [
            "request_nonce": nonce, "signing_algo": "ed25519", "signing_address": signer.address,
            "intel_quote": String(decoding: try! JSONSerialization.data(withJSONObject: quote, options: [.sortedKeys]), as: UTF8.self),
            "event_log": readyLog, "report_data": hex(reportData),
            "info": ["instance_id": signer.instanceID, "tcb_info": ["app_compose": appCompose]],
        ]
        if withKey { a["signing_public_key"] = hex(signer.publicKey) }
        if signer.gpuEvidence && fingerprint == nil { a["nvidia_payload"] = #"{"nonce":"\#(nonce)","evidence_list":[]}"# }
        if let fingerprint { a["tls_cert_fingerprint"] = hex(fingerprint) }
        if let ephemeralModel {
            a["key_mode"] = "ephemeral"
            a["model_name"] = ephemeralModel
        }
        return a
    }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        let response = try await stream(request)
        var body = Data()
        for try await piece in response.body { body.append(piece) }
        try Task.checkCancellation()
        return TransportResponse(status: response.status, headers: response.headers, body: body, peerSPKISHA256: response.peerSPKISHA256)
    }

    private func enter(_ kind: String) {
        state.withLock { s in
            s.inFlight[kind, default: 0] += 1
            s.maxInFlight[kind] = max(s.maxInFlight[kind] ?? 0, s.inFlight[kind] ?? 0)
        }
    }

    private func leave(_ kind: String) {
        state.withLock { $0.inFlight[kind, default: 0] -= 1 }
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let options = self.options
        let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let path = components.percentEncodedPath
        let seen = Seen(
            method: request.method, path: path, query: query, headers: request.headers, body: [UInt8](request.body ?? Data()),
            pin: request.pinnedSPKISHA256, purpose: request.purpose)
        state.withLock { $0.seen.append(seen) }
        if let pin = request.pinnedSPKISHA256, [UInt8](pin) != options.spki ?? [] { throw NearAIError(.bindingSPKIFingerprintMismatch) }
        func problem(_ text: String) { state.withLock { $0.problems.append(text) } }
        let gatewayReport = path.hasSuffix("/attestation/report") && query["model"] == nil
        if gatewayReport {
            for name in ["Authorization", "Api-Key", "X-Api-Key"] where request.headers[name] != nil { problem("the gateway report request sent \(name)") }
        } else if request.headers["Authorization"] != options.authorization {
            return reply(.json(#"{"error":"bad auth"}"#, status: 401), options)
        }
        if path.contains("/model/") {
            state.withLock { $0.metadata += 1 }
            return reply(.json(#"{"metadata":{"providerType":"\#(options.tee ? "vllm" : "proxy")","attestationSupported":\#(options.tee)}}"#), options)
        }
        if path.hasSuffix("/attestation/report") {
            let kind = gatewayReport ? "gateway-report" : "model-report:" + (query["model"] ?? "")
            enter(kind)
            defer { leave(kind) }
            if gatewayReport {
                let failures = state.withLock { s -> Bool in
                    s.gatewayReports += 1
                    if s.options.gatewayReportFailures > 0 {
                        s.options.gatewayReportFailures -= 1
                        return true
                    }
                    return false
                }
                if failures { return reply(.json("{}", status: 503), options) }
                if let gate = options.attestationGate { try await gate.wait() }
                try Task.checkCancellation()
            } else {
                state.withLock {
                    $0.modelReports += 1
                    $0.lastModelReport = (options.spki, (options.extraSigners + [options.signer]).map(\.address))
                }
            }
            let nonce = query["nonce"] ?? ""
            let object: [String: Any]
            if gatewayReport {
                let withFingerprint = query["include_tls_fingerprint"] == "true"
                var root: [String: Any] = [
                    "gateway_attestation": Self.report(
                        signer: options.signer, nonce: nonce, fingerprint: withFingerprint && !options.omitTLSFingerprint ? options.spki : nil, ephemeralModel: nil,
                        debug: options.debugGateway, withKey: true)
                ]
                if let ohttp = options.ohttp {
                    root["ohttp_attestation"] = [
                        "signing_algo": "ed25519", "signing_key": ohttp.signingKey, "key_config": ohttp.keyConfig, "signature": ohttp.signature,
                    ]
                }
                object = root
            } else {
                let ephemeral = query["key_mode"] == "ephemeral" ? query["model"] : nil
                let reports = (options.extraSigners + [options.signer]).map {
                    Self.report(
                        signer: $0, nonce: nonce, fingerprint: nil, ephemeralModel: ephemeral, debug: $0.failsVerification, withKey: !options.missingModelKey)
                }
                object = ["model_attestations": options.tee && !options.emptyModels ? reports : []]
            }
            return reply(Reply(headers: [("Content-Type", "application/json")], body: [UInt8](try! JSONSerialization.data(withJSONObject: object))), options)
        }
        if path.contains("/signature/") {
            let call = state.withLock { s -> Int in
                s.signatures += 1
                return s.signatures - 1
            }
            if let gate = options.signatureGate { try await gate.wait() }
            try Task.checkCancellation()
            if options.signaturePending || call < options.signaturePendingCalls {
                return reply(.json(#"{"error_code":"pending","message":"Try later"}"#), options)
            }
            if options.signatureStatus != 0 { return reply(.json("{}", status: options.signatureStatus), options) }
            let scripted = call - options.signaturePendingCalls
            if scripted < options.signatureStatuses.count, options.signatureStatuses[scripted] != 200 {
                return reply(.json("{}", status: options.signatureStatuses[scripted]), options)
            }
            let id = String(path[path.index(after: path.lastIndex(of: "/")!)...]).removingPercentEncoding ?? ""
            guard let exchange = state.withLock({ $0.exchanged[id] }) else { return reply(.json("{}", status: 404), options) }
            let kind = options.signatureKind ?? (options.tee ? "provider_tee" : "gateway")
            var text = hex(Bytes.sha256(exchange.request)) + ":" + hex(Bytes.sha256(options.tamperReceipt ? exchange.response + [0x20] : exchange.response))
            if kind == "provider_tee" { text = Self.model + ":" + text }
            let signer = options.receiptSigner ?? options.signer
            let object: [String: Any] = [
                "signature_kind": kind, "text": text, "signature": signer.sign(text), "signing_algo": options.receiptAlgorithm ?? "ed25519",
                "signing_address": options.receiptAddress ?? signer.address,
            ]
            return reply(Reply(headers: [("Content-Type", "application/json")], body: [UInt8](try! JSONSerialization.data(withJSONObject: object))), options)
        }
        for endpoint in ["chat/completions", "responses", "messages", "systemone"] where path == "/v1/" + endpoint {
            enter("inference")
            defer { leave("inference") }
            if request.headers["Accept-Encoding"] != "identity" { problem("\(endpoint) did not force identity encoding") }
            if request.headers["X-No-Aliasing"] != "true" { problem("\(endpoint) without X-No-Aliasing") }
            var scripted = state.withLock { s -> Reply? in
                guard let list = s.replies[endpoint], !list.isEmpty else { return nil }
                let index = s.served[endpoint] ?? 0
                s.served[endpoint] = index + 1
                return list[min(index, list.count - 1)]
            }
            if scripted == nil, let responder = state.withLock({ $0.responders[endpoint] }) { scripted = try responder(seen) }
            guard let scripted else { return reply(.json("{}", status: 404), options) }
            if let gate = scripted.gate { try await gate.wait() }
            try Task.checkCancellation()
            if let failure = scripted.failure {
                switch failure {
                case .reset: throw POSIXError(.ECONNRESET)
                case .timeout: throw URLError(.timedOut)
                case .certificate: throw URLError(.serverCertificateUntrusted)
                case .other: throw URLError(.badServerResponse)
                }
            }
            scripted.then?()
            if scripted.status >= 200 && scripted.status < 300 {
                let id = Self.receiptID(scripted, endpoint: endpoint)
                if !id.isEmpty { state.withLock { $0.exchanged[id] = (seen.body, scripted.plain ?? scripted.body) } }
            }
            return reply(scripted, options, limit: request.maxResponseBytes)
        }
        return reply(.json("{}", status: 404), options)
    }

    private static func receiptID(_ reply: Reply, endpoint: String) -> String {
        if let id = reply.id { return id }
        if let header = reply.headers.first(where: { $0.0.lowercased() == "x-generation-id" }) { return header.1 }
        let text = String(decoding: reply.plain ?? reply.body, as: UTF8.self)
        guard let range = text.range(of: #""id"\s*:\s*""#, options: .regularExpression) else { return "" }
        return String(text[range.upperBound...].prefix { $0 != "\"" })
    }

    private func reply(_ reply: Reply, _ options: Options, limit: Int = .max) -> TransportStreamingResponse {
        let pieces = Pieces(reply, limit: limit)
        return TransportStreamingResponse(
            status: reply.status, headers: HTTPHeaders(reply.headers), body: AsyncThrowingStream(unfolding: { try await pieces.next() }),
            peerSPKISHA256: options.spki.map { Data($0) }, onClose: { pieces.close() })
    }

    final class Pieces: Sendable {
        private let reply: Reply
        private let at = Mutex(0)
        private let closed = Mutex(false)
        private let limit: Int
        init(_ reply: Reply, limit: Int = .max) {
            self.reply = reply
            self.limit = limit
        }
        func close() {
            closed.withLock { $0 = true }
            reply.bodyGate?.open()
        }
        func next() async throws -> Data? {
            let start = at.withLock { $0 }
            if closed.withLock({ $0 }) { throw URLError(.cancelled) }
            if start > 0, let gate = reply.bodyGate {
                try await gate.wait()
                if closed.withLock({ $0 }) { throw URLError(.cancelled) }
                try Task.checkCancellation()
            }
            if let drop = reply.dropAfter, start >= drop { throw URLError(.networkConnectionLost) }
            if start >= reply.body.count { return nil }
            var end = reply.chunk > 0 ? min(start + reply.chunk, reply.body.count) : reply.body.count
            if let drop = reply.dropAfter { end = min(end, max(drop, start + 1)) }
            if end > limit { throw NearAIError(.apiBodyTooLarge) }
            at.withLock { $0 = end }
            return Data(reply.body[start..<end])
        }
    }
}

final class TestGate: Sendable {
    private struct State {
        var open = false
        var next = 0
        var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
    }

    private let state = Mutex(State())

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, any Error>] in
            s.open = true
            defer { s.waiters = [:] }
            return Array(s.waiters.values)
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async throws {
        let id = state.withLock { s -> Int in
            s.next += 1
            return s.next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let now = state.withLock { s -> Int in
                    if s.open { return 1 }
                    if Task.isCancelled { return 2 }
                    s.waiters[id] = continuation
                    return 0
                }
                if now == 1 { continuation.resume() }
                if now == 2 { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }
}

struct ClientWorld {
    let cloud: TestCloud
    let clock: FixedClock
    let environment: SDKEnvironment

    init(
        _ options: TestCloud.Options = TestCloud.Options(), transport: ((TestCloud) -> any HTTPTransport)? = nil,
        clock wrapped: ((FixedClock) -> any SDKClock)? = nil
    ) {
        cloud = TestCloud(options)
        clock = FixedClock()
        var timeouts = SDKTimeouts()
        timeouts.session = .seconds(120)
        environment = SDKEnvironment(transport: transport?(cloud) ?? cloud, clock: wrapped?(clock) ?? clock, timeouts: timeouts)
    }

    func config(_ change: (inout InferenceConfig) -> Void = { _ in }) -> InferenceConfig {
        var config = InferenceConfig(apiKey: "test", baseURL: TestCloud.base)
        change(&config)
        return config
    }

    func engine(
        entropy: any Entropy = SystemEntropy(), random: @escaping @Sendable () -> Double = { 0 }, choose: @escaping @Sendable (Int) -> Int = { _ in 0 },
        change: (inout InferenceConfig) -> Void = { _ in }
    ) throws -> InferenceEngine {
        try InferenceEngine(
            config: config(change), environment: environment,
            verifier: AttestationVerifier(
                environment: environment, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil, fixedIntel: TestCloud.fixedIntel, fixedEnvelope: nil),
            entropy: entropy, random: random, choose: choose)
    }

    func client(_ change: (inout InferenceConfig) -> Void = { _ in }) throws -> InferenceClient {
        InferenceClient(engine: try engine(change: change))
    }
}

func inferenceRequest(_ endpoint: String = "chat/completions", _ body: String = #"{"model":"canonical/model","messages":[{"role":"user","content":"review"}]}"#, headers: HTTPHeaders = [:]) -> TransportRequest {
    try! TransportRequest(method: "POST", url: URL(string: TestCloud.base + "/" + endpoint)!, headers: headers, body: Data(body.utf8), purpose: .inference)
}

extension TransportResponse {
    var text: String { String(decoding: body, as: UTF8.self) }
}

struct E2EEModel: Sendable {
    let signer: TestCloud.Signer
    private var key: E2EEKey { ModelSide.key(.ed25519, secretHex: hex(signer.seed), publicHex: signer.address) }

    func openV3(_ seen: TestCloud.Seen) throws -> String {
        let client = seen.headers["X-Client-Pub-Key"] ?? ""
        let body = json(text(seen.body))
        let content = body.members("messages")[0]["content"]?.stringOrNil ?? ""
        return try E2EECipher.decryptText(content, key: key, aad: E2EEv3.fieldAAD(try E2EEv3.requestAAD(.ed25519, replyPublic: client), "messages[].content"))
    }

    func sealV3(_ text: String, for seen: TestCloud.Seen) throws -> String {
        try E2EECipher.encryptText(
            text, key: E2EEModelKey(signingAlgorithm: .ed25519, publicKey: seen.headers["X-Client-Pub-Key"] ?? ""), aad: nil, entropy: SystemEntropy())
    }

    struct OpenedV4 {
        let inner: String
        let client: String
        let shared: [UInt8]
        let nonce: [UInt8]
        let stream: Bool
    }

    func openV4(_ seen: TestCloud.Seen) throws -> OpenedV4 {
        let client = seen.headers["X-Client-Pub-Key"] ?? ""
        let outer = json(text(seen.body))
        let stream = outer["stream"] == .bool(true)
        let aad = try E2EEv4.requestAAD(
            .ed25519, replyPublic: client, endpointPath: "/v1/chat/completions", outerModel: outer["model"]?.stringOrNil ?? "", outerStream: stream)
        let opened = try E2EECipher.decrypt(outer["encrypted_request"]?.stringOrNil ?? "", key: key, aad: aad)
        let frame = try ModelSide.decodeRequestFrame(opened.plaintext)
        return OpenedV4(inner: text(frame.inner), client: client, shared: opened.sharedSecret, nonce: frame.nonce, stream: stream)
    }

    private func seal(_ payload: String, _ o: OpenedV4, kind: UInt8, seq: UInt64, final: Bool) -> String {
        ModelSide.seal(
            payload, .ed25519, reply: o.client, shared: o.shared, requestNonce: o.nonce, salt: [UInt8](repeating: 0x33, count: 16),
            endpoint: "/v1/chat/completions", outerStream: o.stream, kind: kind, seq: seq, isFinal: final)
    }

    func replyV4(_ payload: String, to o: OpenedV4, id: String) -> TestCloud.Reply {
        var reply = TestCloud.Reply.json(#"{"id":"\#(id)","encrypted_response":"\#(seal(payload, o, kind: E2EEv4.frameKindResponse, seq: 0, final: true))"}"#)
        reply.id = id
        return reply
    }

    func streamV4(_ events: [String], to o: OpenedV4, id: String, truncated: Bool = false) -> TestCloud.Reply {
        var wire = ""
        for (i, event) in events.enumerated() {
            wire += #"data: {"id":"\#(id)","encrypted_event":"\#(seal(event, o, kind: E2EEv4.frameKindStreamEvent, seq: UInt64(i), final: false))"}"# + "\n\n"
        }
        if !truncated {
            wire += #"data: {"encrypted_end":"\#(seal(#"{"chunk_count":\#(events.count)}"#, o, kind: E2EEv4.frameKindStreamEnd, seq: UInt64(events.count), final: true))"}"# + "\n\n"
            wire += "data: [DONE]\n\n"
        }
        var reply = TestCloud.Reply.events(wire, chunk: 61)
        reply.id = id
        return reply
    }
}

struct StalledClock: SDKClock {
    let base: FixedClock
    private let never = TestGate()
    init(_ base: FixedClock) { self.base = base }
    func now() -> Date { base.now() }
    func monotonic() -> ContinuousClock.Instant { base.monotonic() }
    func sleep(for duration: Duration) async throws { try await base.sleep(for: duration) }
    func wait(until deadline: ContinuousClock.Instant) async throws { try await never.wait() }
}

final class QuietBodies: HTTPTransport, Sendable {
    let base: TestCloud
    private let count = Mutex(0)
    init(_ base: TestCloud) { self.base = base }
    var waiting: Int { count.withLock { $0 } }
    func send(_ request: TransportRequest) async throws -> TransportResponse { try await base.send(request) }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let response = try await base.stream(request)
        guard request.purpose == .inference, response.status == 200 else { return response }
        var whole = Data()
        for try await piece in response.body { whole.append(piece) }
        let half = whole.prefix(whole.count / 2)
        let step = Mutex(0)
        let hold = TestGate()
        return TransportStreamingResponse(
            status: response.status, headers: response.headers,
            body: AsyncThrowingStream(unfolding: {
                if step.withLock({ s -> Bool in s += 1; return s == 1 }) { return Data(half) }
                self.count.withLock { $0 += 1 }
                try? await hold.wait()
                return nil
            }), peerSPKISHA256: response.peerSPKISHA256, onClose: { hold.open() })
    }
}

final class ClockHook: Sendable {
    private let action = Mutex<(@Sendable () -> Void)?>(nil)
    func set(_ new: (@Sendable () -> Void)?) { action.withLock { $0 = new } }
    func fire() { action.withLock { $0 }?() }
}

struct HookedClock: SDKClock {
    let base: FixedClock
    let hook: ClockHook
    let monotonicHook: ClockHook?

    init(_ base: FixedClock, _ hook: ClockHook, monotonic: ClockHook? = nil) {
        self.base = base
        self.hook = hook
        self.monotonicHook = monotonic
    }

    func now() -> Date {
        hook.fire()
        return base.now()
    }

    func monotonic() -> ContinuousClock.Instant {
        monotonicHook?.fire()
        return base.monotonic()
    }

    func sleep(for duration: Duration) async throws { try await base.sleep(for: duration) }
    func wait(until deadline: ContinuousClock.Instant) async throws { try await base.wait(until: deadline) }
}

final class SelfCancelling: HTTPTransport, Sendable {
    let base: TestCloud
    let inTheBody: Bool

    init(_ base: TestCloud, inTheBody: Bool) {
        self.base = base
        self.inTheBody = inTheBody
    }

    func send(_ request: TransportRequest) async throws -> TransportResponse { try await base.send(request) }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        guard request.purpose == .inference else { return try await base.stream(request) }
        if !inTheBody { throw CancellationError() }
        let response = try await base.stream(request)
        var whole = Data()
        for try await piece in response.body { whole.append(piece) }
        let half = whole.prefix(whole.count / 2)
        let step = Mutex(0)
        return TransportStreamingResponse(
            status: response.status, headers: response.headers,
            body: AsyncThrowingStream(unfolding: {
                if step.withLock({ s -> Bool in s += 1; return s == 1 }) { return Data(half) }
                throw CancellationError()
            }), peerSPKISHA256: response.peerSPKISHA256)
    }
}

func eventually(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(30)
    var turns = 0
    while !condition() {
        if ContinuousClock.now > deadline { break }
        turns += 1
        if turns < 2_000 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(1)) }
    }
    if condition() { return }
    Issue.record("never happened: \(what)", sourceLocation: sourceLocation)
}

@discardableResult
func closed(_ client: InferenceClient, sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
    (try? await within("close() returned", sourceLocation: sourceLocation) { await client.close() }) != nil
}

func closed(_ engine: InferenceEngine, sourceLocation: SourceLocation = #_sourceLocation) async {
    _ = try? await within("close() returned", sourceLocation: sourceLocation) { await engine.close() }
}

struct NeverEnded: Error, CustomStringConvertible {
    let what: String
    var description: String { "never ended: \(what)" }
}

func within<T: Sendable>(
    _ what: String, seconds: Int = 20, sourceLocation: SourceLocation = #_sourceLocation, _ work: @escaping @Sendable () async throws -> T
) async throws -> T {
    let outcome = Mutex<(result: Result<T, any Error>?, waiter: CheckedContinuation<Result<T, any Error>, Never>?)>((nil, nil))
    @Sendable func settle(_ result: Result<T, any Error>) {
        let waiter = outcome.withLock { o -> CheckedContinuation<Result<T, any Error>, Never>? in
            if o.result != nil { return nil }
            o.result = result
            defer { o.waiter = nil }
            return o.waiter
        }
        waiter?.resume(returning: result)
    }
    let running = Task { do { settle(.success(try await work())) } catch { settle(.failure(error)) } }
    let timer = Task {
        for _ in 0..<(seconds * 100) where !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
            await Task.yield()
        }
        if !Task.isCancelled { settle(.failure(NeverEnded(what: what))) }
    }
    let result = await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, any Error>, Never>) in
            let ready = outcome.withLock { o -> Result<T, any Error>? in
                if let result = o.result { return result }
                o.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    } onCancel: {
        running.cancel()
    }
    timer.cancel()
    if case .failure(let error) = result, error is NeverEnded { Issue.record("never ended: \(what)", sourceLocation: sourceLocation) }
    return try result.get()
}

let chatJSON = #"{"id":"chat-1","choices":[{"message":{"content":"answer"}}]}"#

let chatEvents = "data: {\"id\":\"chat-1\",\"choices\":[{\"delta\":{\"content\":\"answer\"}}]}\r\n\r\ndata: [DONE]\r\n\r\n"
