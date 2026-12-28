import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

final class OneReplyTransport: HTTPTransport {
    enum Outcome: Sendable {
        case reply(status: Int, headers: HTTPHeaders, body: @Sendable (TransportRequest) -> Data, peer: Data?)
        case failure(any Error)
    }

    private let outcome: Outcome
    private let seen = Mutex<[TransportRequest]>([])
    init(_ outcome: Outcome) { self.outcome = outcome }

    convenience init(status: Int = 200, headers: HTTPHeaders = [:], peer: Data? = nil, body: @escaping @Sendable (TransportRequest) -> Data) {
        self.init(.reply(status: status, headers: headers, body: body, peer: peer))
    }

    var requests: [TransportRequest] { seen.withLock { $0 } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        seen.withLock { $0.append(request) }
        switch outcome {
        case .failure(let error): throw error
        case .reply(let status, let headers, let body, let peer):
            return TransportResponse(status: status, headers: headers, body: body(request), peerSPKISHA256: peer)
        }
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        throw NearAIError(.apiInvalidInput)
    }
}

final class TogetherTransport: HTTPTransport {
    struct NoAnswer: Error {}

    private struct State {
        var requests: [TransportRequest] = []
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let expected: Int
    private let state = Mutex(State())
    init(expected: Int) { self.expected = expected }
    var requests: [TransportRequest] { state.withLock { $0.requests } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let release: [CheckedContinuation<Void, Never>] = state.withLock { state in
                state.requests.append(request)
                state.waiting.append(continuation)
                guard state.requests.count >= expected else { return [] }
                defer { state.waiting = [] }
                return state.waiting
            }
            for waiter in release { waiter.resume() }
        }
        throw NoAnswer()
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        throw NearAIError(.apiInvalidInput)
    }
}

func attestationRecord(_ a: AttestationReport) -> [String: Any] {
    func log(_ log: EventLog?) -> Any {
        guard let entries = log?.entries else { return NSNull() }
        return entries.map { e -> [String: Any] in
            [
                "imr": e.imr.map { $0 as Any } ?? NSNull(), "event_type": e.eventType, "event": e.event, "event_payload": e.eventPayload,
                "digest": e.digest.map { $0 as Any } ?? NSNull(),
            ]
        }
    }
    var manager: Any = NSNull()
    if let m = a.composeManagerAttestation {
        manager = [
            "actions": (m.actions ?? []).map { action -> [String: Any] in
                action.fields.mapValues { value -> Any in
                    switch value {
                    case .string(let text): text
                    case .strings(let list): list
                    }
                }
            }, "actions_hash": m.actionsHash, "nonce": m.nonce, "intel_quote": m.intelQuote, "event_log": log(m.eventLog),
            "reported_quote_data": m.reportedQuoteData,
        ]
    }
    return [
        "vm_config": a.vmConfig, "nonce": a.nonce,
        "signer": ["signing_algo": a.signer?.signingAlgorithm.rawValue ?? "", "signing_address": a.signer?.signingAddress ?? ""],
        "dstack_attestation": a.dstackAttestation, "intel_quote": a.intelQuote, "event_log": log(a.eventLog), "app_compose": a.appCompose,
        "reported_quote_data": a.reportedQuoteData, "signing_public_key": a.signingPublicKey,
        "nvidia_payload": a.nvidiaPayload.map { $0 as Any } ?? NSNull(), "spki_fingerprint": a.spkiFingerprint, "model_name": a.modelName,
        "key_mode": a.keyMode, "instance_id": a.instanceID, "compose_manager": manager,
    ]
}

@Suite struct AttestationClientTests {
    static let base = "https://gateway.test/v1"
    static let entropy = [UInt8](0..<32)
    static let nonce = hex(entropy)

    static func client(_ transport: any HTTPTransport, apiKey: String? = nil, headers: HTTPHeaders = [:], entropy: any Entropy = FixedEntropy(entropy))
        throws -> AttestationClient
    {
        try AttestationClient(
            apiKey: apiKey, baseURL: base, headers: headers, environment: SDKEnvironment(transport: transport, clock: FixedClock()), entropy: entropy)
    }

    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/attestation-fetch.json"))) as! [String: Any]
        var results: [[String: Any]] = []
        let nonce = Self.nonce
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let args = c["args"] as? [String: Any] ?? [:]
            let settings = c["client"] as? [String: Any] ?? [:]
            let transport: OneReplyTransport
            if let reply = c["reply"] as? [String: Any] {
                var text: String
                if let raw = reply["body_text"] as? String {
                    text = raw
                } else if let body = reply["body"] {
                    text = String(decoding: try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed]), as: UTF8.self)
                } else {
                    text = ""
                }
                text = text.replacingOccurrences(of: "{nonce}", with: nonce).replacingOccurrences(of: "{NONCE_UPPER}", with: nonce.uppercased())
                let body = (reply["body_hex"] as? String).map { Data(Hex.decode($0)!) } ?? Data(text.utf8)
                let peer = (reply["peer_spki_hex"] as? String).map { Data(SDKDigest.sha256(Hex.decode($0)!)) }
                transport = OneReplyTransport(
                    status: reply["status"] as! Int, headers: HTTPHeaders((reply["headers"] as? [String: String] ?? [:]).map { ($0.key, $0.value) }),
                    peer: peer
                ) { _ in body }
            } else {
                struct Refused: Error {}
                transport = OneReplyTransport(.failure(Refused()))
            }
            let headers = HTTPHeaders((settings["headers"] as? [String: String] ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
            let client = try Self.client(transport, apiKey: settings["api_key"] as? String, headers: headers)
            let algorithm = (args["signing_algo"] as? String).flatMap(SigningAlgorithm.init(rawValue:))
            var result: [String: Any] = ["id": id]
            do {
                switch c["call"] as! String {
                case "fetch_gateway_attestation":
                    let fetched = try await client.fetchGatewayAttestation(
                        signingAlgorithm: algorithm, signingAddress: args["signing_address"] as? String, tlsBinding: args["tls_binding"] as? Bool ?? true)
                    result["result"] = [
                        "attestation": attestationRecord(fetched.attestation), "binding": Self.binding(fetched.clientBinding),
                        "ohttp": Self.ohttp(fetched.ohttpAttestation),
                    ]
                case "fetch_model_attestations":
                    let fetched = try await client.fetchModelAttestations(
                        model: args["model"] as? String ?? "", keyMode: (args["key_mode"] as? String).flatMap(E2EEKeyMode.init(rawValue:)),
                        signingAlgorithm: algorithm, signingAddress: args["signing_address"] as? String)
                    result["result"] = [
                        "attestations": fetched.attestations.map(attestationRecord), "binding": Self.binding(fetched.clientBinding),
                    ]
                case "fetch_model_metadata":
                    let metadata = try await client.fetchModelMetadata(model: args["model"] as? String ?? "")
                    result["result"] = [
                        "model_id": metadata.modelID, "provider_type": metadata.providerType, "attestation_supported": metadata.attestationSupported,
                        "supports_near_model_attestation": metadata.supportsNearModelAttestation,
                    ]
                case "fetch_completion_signature":
                    let signature = try await client.fetchCompletionSignature(id: args["id"] as? String ?? "", signingAlgorithm: try #require(algorithm))
                    result["result"] = [
                        "kind": signature.kind.rawValue, "signed_text": signature.signedText, "signature": signature.signature,
                        "signer": ["signing_algo": signature.signer.signingAlgorithm.rawValue, "signing_address": signature.signer.signingAddress],
                    ]
                default:
                    Issue.record("\(id): unknown call")
                }
                result["ok"] = true
            } catch let error as NearAIError {
                result["ok"] = false
                result["code"] = error.code.rawValue
                result["retryable"] = error.isRetryable
                result["details"] = error.details.mapValues { value -> Any in
                    switch value {
                    case .string(let s): s
                    case .int(let i): i
                    case .bool(let b): b
                    case .list: "list"
                    }
                }
            }
            #expect(transport.requests.count <= 1, "\(id): one attempt, never a retry")
            if let request = transport.requests.first {
                var fields: [String: String] = [:]
                for field in request.headers { fields[field.name.lowercased()] = field.value }
                result["request"] = ["method": request.method, "url": request.url.absoluteString, "headers": fields]
                #expect(request.maxResponseBytes == 16 << 20 && request.pinnedSPKISHA256 == nil, "\(id)")
                #expect(request.purpose == ((c["call"] as! String) == "fetch_completion_signature" ? .signature : .attestation), "\(id)")
            } else {
                result["request"] = NSNull()
            }
            let named = try canonicalJSON(result).replacingOccurrences(of: nonce.uppercased(), with: "{NONCE_UPPER}").replacingOccurrences(of: nonce, with: "{nonce}")
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            #expect(try named == canonicalJSON(expected), "\(id): \(named)")
            results.append(try JSONSerialization.jsonObject(with: Data(named.utf8)) as! [String: Any])
        }
        try writeCrossCheck("attestation-fetch", results)
    }

    static func binding(_ b: ClientBinding) -> [String: Any] {
        [
            "nonce": b.nonce, "spki_fingerprint": b.spkiFingerprint ?? "", "model_name": b.modelName ?? "", "key_mode": b.keyMode?.rawValue ?? "",
            "signing_algo": b.signingAlgorithm?.rawValue ?? "",
        ]
    }

    static func ohttp(_ a: OHTTPAttestation?) -> Any {
        guard let a else { return NSNull() }
        return ["signing_algo": a.signingAlgorithm?.rawValue ?? "", "signing_key": a.signingKey, "key_config": a.keyConfig, "signature": a.signature]
    }

    static func gatewayBody(_ request: TransportRequest) -> Data {
        let nonce = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "nonce" }!.value!
        let report: [String: Any] = [
            "request_nonce": nonce, "signing_algo": "ed25519", "signing_address": String(repeating: "aa", count: 32), "intel_quote": "ff",
            "event_log": [["imr": 3, "digest": "00"]], "info": ["tcb_info": ["app_compose": "{}"]],
            "report_data": String(repeating: "aa", count: 32) + nonce,
        ]
        return try! JSONSerialization.data(withJSONObject: ["gateway_attestation": report])
    }

    @Test func everyFetchHasAFreshNonce() async throws {
        let transport = OneReplyTransport(body: Self.gatewayBody)
        let client = try AttestationClient(baseURL: URL(string: Self.base)!, environment: SDKEnvironment(transport: transport, clock: FixedClock()))
        let first = try await client.fetchGatewayAttestation(tlsBinding: false)
        let second = try await client.fetchGatewayAttestation(tlsBinding: false)
        #expect(first.clientBinding.nonce.utf8.count == 64 && Hex.decode(first.clientBinding.nonce)?.count == 32)
        #expect(first.clientBinding.nonce != second.clientBinding.nonce)
        #expect(transport.requests.map(\.url.absoluteString).allSatisfy { $0.contains("nonce=") })
        #expect(transport.requests[0].url.absoluteString.contains("nonce=" + first.clientBinding.nonce))
    }

    @Test func theBindingHoldsTheObservedFingerprintNotTheReportedOne() async throws {
        let observed = Data(repeating: 7, count: 32)
        let transport = OneReplyTransport(peer: observed) { request in
            var reply = try! JSONSerialization.jsonObject(with: Self.gatewayBody(request)) as! [String: Any]
            var report = reply["gateway_attestation"] as! [String: Any]
            report["tls_cert_fingerprint"] = String(repeating: "11", count: 32)
            reply["gateway_attestation"] = report
            return try! JSONSerialization.data(withJSONObject: reply)
        }
        let fetched = try await Self.client(transport).fetchGatewayAttestation()
        #expect(fetched.clientBinding.spkiFingerprint == hex(observed))
        #expect(fetched.attestation.spkiFingerprint == String(repeating: "11", count: 32))
    }

    @Test func aBaseURLMustBePlainHTTPOrHTTPS() throws {
        for bad in ["", "ftp://host/v1", "https://user@host/v1", "https://user:pw@host/v1", "https://host/v1?x=1", "https://host/v1#f", "https:///v1", "/v1", "host/v1"] {
            #expect(throws: NearAIError.self, "\(bad)") {
                _ = try AttestationClient(apiKey: nil, baseURL: bad, headers: [:], environment: .default, entropy: SystemEntropy())
            }
        }
        let client = try AttestationClient(apiKey: nil, baseURL: "http://host:8080/a/b///", headers: [:], environment: .default, entropy: SystemEntropy())
        #expect(try client.endpoint("model/x", [:]).absoluteString == "http://host:8080/a/b/model/x")
        #expect(AttestationClient.defaultBaseURL.absoluteString == "https://cloud-api.near.ai/v1")
    }

    @Test func transportErrorsKeepTheirMeaning() async throws {
        let pinned = OneReplyTransport(.failure(NearAIError(.apiBodyTooLarge)))
        await #expect { try await Self.client(pinned).fetchModelMetadata(model: "m") } throws: { ($0 as? NearAIError)?.code == .apiBodyTooLarge }
        let cancelled = OneReplyTransport(.failure(CancellationError()))
        await #expect(throws: CancellationError.self) { try await Self.client(cancelled).fetchModelMetadata(model: "m") }
        struct Reset: Error {}
        let reset = OneReplyTransport(.failure(Reset()))
        await #expect { try await Self.client(reset).fetchModelMetadata(model: "m") } throws: {
            guard let e = $0 as? NearAIError else { return false }
            return e.code == .apiTransportFailed && e.isRetryable && e.cause is Reset
        }
    }

    @Test func aBodyPastSixteenMebibytesIsRefused() async throws {
        let big = Data(repeating: UInt8(ascii: " "), count: (16 << 20) + 1)
        let transport = OneReplyTransport { _ in big }
        await #expect { try await Self.client(transport).fetchModelMetadata(model: "m") } throws: { ($0 as? NearAIError)?.code == .apiBodyTooLarge }
    }

    @Test func aGzipBodyIsDecodedUpToItsBoundAndNoFurther() throws {
        let packed = Hex.decode("1f8b08000000000002ffedc5b1010030040030b4fc7fb2370cc992c87abf2724499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224499224dd6b0140ad150fa0860100")!
        let data = (0..<100_000).map { UInt8($0 % 7) }
        #expect(packed.count < 2_000 && Gzip.looksLikeGzip(packed))
        #expect(try Gzip.decode(packed, limit: 100_000) == data)
        #expect(try Gzip.decode(packed, limit: 1 << 30) == data)
        #expect(throws: Gzip.Failure.tooLarge) { try Gzip.decode(packed, limit: 99_999) }
        #expect(throws: Gzip.Failure.tooLarge) { try Gzip.decode(packed, limit: 0) }
        #expect(throws: Gzip.Failure.tooLarge) { try Gzip.decode(packed + packed, limit: 150_000) }
        #expect(try Gzip.decode(packed + packed, limit: 200_000).count == 200_000)
        let empty: [UInt8] = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 2, 0xff, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(try Gzip.decode(empty, limit: 0) == [])
        let malformed: [[UInt8]] = [[], [0x1f], [0x1f, 0x8b, 8], Array(packed.dropLast()), Array(packed.prefix(12)), packed + [0], [0x1f, 0x8b, 9] + packed.dropFirst(3)]
        for bad in malformed {
            #expect("\(bad.prefix(12))") { try Gzip.decode(bad, limit: 1 << 20) } throws: { error in
                if case Gzip.Failure.invalid = error { return true }
                return false
            }
        }
        for end in 0..<packed.count { #expect(throws: Gzip.Failure.self) { try Gzip.decode(Array(packed[..<end]), limit: 1 << 20) } }
        #expect(try AttestationClient.decoded(packed, encoding: " GZIP ") == data)
        #expect(try AttestationClient.decoded(packed, encoding: nil) == packed)
        #expect(try AttestationClient.decoded(packed, encoding: "br") == packed)
        #expect(try AttestationClient.decoded(Array("{}".utf8), encoding: "gzip") == Array("{}".utf8))
        #expect(Gzip.crc32(Array("123456789".utf8)) == 0xcbf4_3926)
    }

    @Test func theRequestUsesTheAttestationTimeLimit() async throws {
        let transport = OneReplyTransport(status: 500) { _ in Data() }
        var environment = SDKEnvironment(transport: transport, clock: FixedClock())
        environment.timeouts.attestation = .seconds(7)
        let client = try AttestationClient(apiKey: nil, baseURL: Self.base, headers: [:], environment: environment, entropy: FixedEntropy(Self.entropy))
        _ = try? await client.fetchModelMetadata(model: "m")
        #expect(transport.requests.first?.timeout == .seconds(7))
    }

    @Test func theGatewayAndModelFetchesCanRunTogetherAndTheModelRequestCarriesTheKeyUnverified() async throws {
        func bothAtOnce(_ client: AttestationClient) async {
            async let gateway: Void = { _ = try? await client.fetchGatewayAttestation() }()
            async let model: Void = { _ = try? await client.fetchModelAttestations(model: "m") }()
            _ = await (gateway, model)
        }
        func authorization(_ request: TransportRequest) -> String? { request.headers["Authorization"] }
        func isModel(_ request: TransportRequest) -> Bool { request.url.absoluteString.contains("model=m") }
        let open = TogetherTransport(expected: 2)
        await bothAtOnce(try Self.client(open, apiKey: "secret", entropy: SystemEntropy()))
        #expect(open.requests.count == 2)
        let gateway = try #require(open.requests.first { !isModel($0) })
        let model = try #require(open.requests.first { isModel($0) })
        #expect(authorization(gateway) == nil, "a gateway report request carried the key")
        #expect(authorization(model) == "Bearer secret", "the step-by-step layer sends the key with a model reports request")
        #expect(model.pinnedSPKISHA256 == nil, "nothing pinned that request: no gateway had been verified")
        let keyless = TogetherTransport(expected: 2)
        await bothAtOnce(try Self.client(keyless, entropy: SystemEntropy()))
        #expect(keyless.requests.count == 2 && keyless.requests.allSatisfy { authorization($0) == nil })
        let pin = Data(repeating: 9, count: 32)
        let after = TogetherTransport(expected: 1)
        let pinnedClient = try Self.client(try PinnedTransport(base: after, spkiSHA256: pin), apiKey: "secret", entropy: SystemEntropy())
        _ = try? await pinnedClient.fetchModelAttestations(model: "m")
        let pinned = try #require(after.requests.first)
        #expect(after.requests.count == 1 && authorization(pinned) == "Bearer secret" && pinned.pinnedSPKISHA256 == pin)
    }

    private static func raw(_ json: String) -> RawJSON? { GoJSON.read(Array(json.utf8)) }

    @Test func goStructRules() throws {
        func fields(_ json: String) throws -> [String: String] {
            var out: [String: String] = [:]
            try GoStruct.decode(Self.raw(json), fields: ["nonce", "Other"]) { field, value in out[field] = String(decoding: value.bytes, as: UTF8.self) }
            return out
        }
        #expect(try fields(#"{"NONCE":1,"nonce":2,"Nonce":3}"#) == ["nonce": "3"])
        #expect(try fields(#"{"other":1}"#) == ["Other": "1"])
        #expect(try fields(#"{"unknown":1}"#) == [:])
        #expect(GoStruct.fold("\u{212A}EY\u{17F}") == Array("keys".utf8))
        #expect(try fields("{\"N\u{130}once\":2,\"n\u{F6}nce\":3,\"\u{212A}nonce\":4}") == [:])
        var folded: [String: String] = [:]
        try GoStruct.decode(Self.raw("{\"\u{212A}ey\u{17F}\":1,\"a\u{17F}\":2,\"A\u{17F}\":3}"), fields: ["keys", "as"]) { field, value in
            folded[field] = String(decoding: value.bytes, as: UTF8.self)
        }
        #expect(folded == ["keys": "1", "as": "3"])
        #expect(try GoStruct.decode(Self.raw("null"), fields: []) { _, _ in } == false)
        for notAnObject in ["[]", "1", "\"x\"", "", "{", "{} {}"] {
            #expect(throws: GoStruct.Mismatch.self, "\(notAnObject)") { try GoStruct.decode(Self.raw(notAnObject), fields: []) { _, _ in } }
        }
        var number: UInt32 = 9
        for bad in ["-1", "1.0", "1e2", "4294967296", "\"3\"", "true", "99999999999999999999999"] {
            let raw = try #require(Self.raw(bad))
            #expect(throws: GoStruct.Mismatch.self, "\(bad)") { try GoStruct.uint32(raw, &number) }
        }
        try GoStruct.uint32(#require(Self.raw("4294967295")), &number)
        #expect(number == UInt32.max)
        try GoStruct.uint32(#require(Self.raw("null")), &number)
        #expect(number == UInt32.max)
        var optional: UInt32? = 1
        try GoStruct.optionalUInt32(#require(Self.raw("null")), &optional)
        #expect(optional == nil)
    }

    @Test func goEscapes() {
        #expect(AttestationClient.pathEscape("a/b c?&#%$+:=@~é") == "a%2Fb%20c%3F&%23%25$+:=@~%C3%A9")
        #expect(AttestationClient.queryEscape("a/b c?&#%$+:=@~é") == "a%2Fb+c%3F%26%23%25%24%2B%3A%3D%40~%C3%A9")
        #expect(AttestationClient.canonicalName("x-api-KEY") == "X-Api-Key")
        #expect(AttestationClient.canonicalName("bad name") == "bad name")
    }

    @Test func eventLogsAreReadByGoRules() {
        #expect(EventLog(json: Data("[]".utf8)).entries == [])
        #expect(EventLog(json: Data("null".utf8)).entries == nil)
        #expect(EventLog(json: Data("\"[]\"".utf8)).entries == [])
        #expect(EventLog(json: Data("\"null\"".utf8)).entries == nil)
        #expect(EventLog(json: Data("[{\"imr\":3,\"digest\":\"aa\",\"digest\":null}]".utf8)).entries == [EventLog.Entry(imr: 3)])
        #expect(EventLog(json: Data("[{\"imr\":3,\"event\":\"a\",\"event\":null}]".utf8)).entries == [EventLog.Entry(imr: 3, event: "a")])
        #expect(EventLog(json: Data("[1]".utf8)).entries == nil)
        #expect(EventLog(json: Data("[{\"event_type\":\"x\"}]".utf8)).entries == nil)
        #expect(EventLog(json: Data()).entries == nil)
    }
}

@Suite struct ReportReadingTests {
    private static let entropy = [UInt8](0..<32)
    private static let nonce = hex(entropy)
    private let tcb = #"{"app_compose":"{\"docker_compose_file\":\"services: {}\"}","event_log":[{"imr":0}]}"#
    private let log = #"[{"imr":3,"event_type":1,"event":"e","event_payload":"","digest":""# + String(repeating: "ab", count: 48) + #""}]"#
    private let managerLog = #"[{"imr":3,"event_type":1,"event":"manager","event_payload":"","digest":""# + String(repeating: "cd", count: 48) + #""}]"#
    private func quoted(_ text: String) -> String { String(decoding: GoJSON.encode(.string(text)), as: UTF8.self) }

    private func report(_ signer: String, manager: Bool = true) -> String {
        let nonce = Self.nonce
        let evidence =
            #","compose_manager_attestation":{"actions":[{"action":"a","timestamp":"t","services":["s"]}],"actions_hash":"00","nonce":"\#(nonce)","quote":"ff","#
            + #""event_log":\#(quoted(managerLog))}"#
        return #"{"model_name":"m","request_nonce":"\#(nonce)","signing_algo":"ecdsa","signing_address":"\#(String(repeating: signer, count: 20))","intel_quote":"ff","#
            + #""report_data":"00","nvidia_payload":\#(quoted(#"{"nonce":"\#(nonce)","evidence_list":[]}"#)),"unknown":{"deep":[[[[{"deeper":[1,2,3]}]]]]},"#
            + #""event_log":\#(quoted(log)),"info":{"vm_config":"{}","tcb_info":\#(quoted(tcb)),"instance_id":"i"}\#(manager ? evidence : "")}"#
    }

    private func read(_ body: String, _ fetch: (AttestationClient) async throws -> Void) async throws -> [Int] {
        let data = Data(body.utf8)
        let environment = SDKEnvironment(transport: OneReplyTransport { _ in data }, clock: FixedClock())
        let client = try AttestationClient(
            apiKey: nil, baseURL: "https://gateway.test/v1", headers: [:], environment: environment, entropy: FixedEntropy(Self.entropy))
        let texts = Mutex<[Int]>([])
        try await GoJSON.$onRead.withValue({ bytes in texts.withLock { $0.append(bytes) } }) { try await fetch(client) }
        return texts.withLock { $0.sorted(by: >) }
    }

    private func lengths(_ texts: [String]) -> [Int] { texts.map(\.utf8.count).sorted(by: >) }

    @Test func aListOfModelReportsIsReadOnce() async throws {
        let body = #"{"model_attestations":[\#(report("11")),\#(report("22")),\#(report("33"))]}"#
        let inside = [tcb, log, managerLog]
        let texts = try await read(body) { client in
            let fetched = try await client.fetchModelAttestations(model: "m")
            #expect(fetched.attestations.count == 3)
        }
        #expect(texts == lengths([body] + inside + inside + inside))
    }

    @Test func aGatewayReportIsReadOnce() async throws {
        let body =
            #"{"gateway_attestation":\#(report("11", manager: false)),"ohttp_attestation":{"signing_algo":"ecdsa","signing_key":"k","key_config":"c","signature":"s"}}"#
        let texts = try await read(body) { client in
            let fetched = try await client.fetchGatewayAttestation(tlsBinding: false)
            #expect(fetched.ohttpAttestation != nil)
        }
        #expect(texts == lengths([body, tcb, log]))
    }

    @Test func nestingAddsNoReading() async throws {
        let levels = 400
        let deep = String(repeating: "[", count: levels) + String(repeating: "]", count: levels)
        let body = #"{"model_attestations":[\#(report("11").dropLast()),"info":{"other":\#(deep)},"deep":\#(deep)}]}"#
        let texts = try await read(body) { _ = try await $0.fetchModelAttestations(model: "m") }
        #expect(texts == lengths([body, tcb, log, managerLog]))
    }
}
