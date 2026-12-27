//  A stand-in near.ai, Intel, AMD and NVIDIA for the adapter's tests. The answers are the services' own, recorded, and
//  near.ai's SDK decodes and checks them for real, at the nonces they were recorded with. One thing is stood in where
//  Intel's documents for a quote were not recorded: Intel's verdict (`NearKit.intel`). Nothing here touches the network.

import Foundation
@testable import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
// The one type: the core has an `unhex` of its own.
@testable import struct NearAIVerifier.TDXBootMeasurements
@testable import NearAITrust
import SEVSNPVerifier
import Synchronization

typealias SNPVerdict = SNPEnclavePolicy.Verdict

/// A transport that answers from a closure and keeps every request it saw.
final class Scripted: NearAIInferenceSDK.HTTPTransport {
    typealias Answer = @Sendable (TransportRequest, _ before: Int) async throws -> TransportResponse
    private let answer: Answer
    private let seen = Mutex<[TransportRequest]>([])
    init(_ answer: @escaping Answer) { self.answer = answer }

    var requests: [TransportRequest] { seen.withLock { $0 } }
    var urls: [String] { requests.map(\.url.absoluteString) }
    func count(_ part: String) -> Int { urls.count { $0.contains(part) } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        let before = seen.withLock { all in
            defer { all.append(request) }
            return all.count { $0.url.path == request.url.path && $0.url.host == request.url.host }
        }
        return try await answer(request, before)
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let whole = try await send(request)
        return TransportStreamingResponse(status: whole.status, headers: whole.headers, body: AsyncThrowingStream { $0.yield(whole.body); $0.finish() }, peerSPKISHA256: whole.peerSPKISHA256)
    }
}

/// The two clocks, moved by hand.
final class TestClock: Sendable {
    private let state = Mutex((wall: Date(timeIntervalSince1970: 1_797_000_000), boot: Duration.seconds(100)))
    func advance(wall: Double = 0, boot: Double = 0) { state.withLock { $0.wall += wall; $0.boot += .seconds(boot) } }
    var near: NearClock { NearClock { self.state.withLock { NearClock.Reading(wall: $0.wall, boot: $0.boot) } } }
}

struct FixedEntropy: Entropy {
    let hex: String
    func bytes(_ count: Int) -> [UInt8] { Array(unhex(hex).prefix(count)) }
}

enum NearKit {
    struct Capture: @unchecked Sendable {
        let nonce: String
        let report: [String: Any]
        let peer: String?
        var body: Data { try! JSONSerialization.data(withJSONObject: report) }
        var entries: [[String: Any]] { report["model_attestations"] as? [[String: Any]] ?? [] }
    }

    static let base = URL(string: "https://cloud-api.near.ai/v1")!
    static let model = "z-ai/glm-5.3-flash"
    static let gateway = load("nearai_live_gateway_tls_20261119.json"), list = load("nearai_live_glm53flash_candidates_20261119.json")
    /// The day's SEV-SNP list, with AMD's documents for its chips.
    static let amdList = load("nearai_live_dsv41_1214_candidates_20261217.json")
    static let amdModel = "deepseek-ai/DeepSeek-V4.1-Flash-1214"
    static let amdDay = Date(timeIntervalSince1970: 1_797_465_600)

    static func load(_ name: String) -> Capture {
        let root = try! JSONSerialization.jsonObject(with: Repo.data("teemoonTests/Fixtures/" + name)) as! [String: Any]
        return Capture(nonce: root["nonce"] as! String, report: root["report"] as! [String: Any], peer: root["peerSPKISHA256"] as? String)
    }

    // MARK: Intel's verdict, stood in

    /// The quote's own fields, "up to date".
    static func intel(_ quoteHex: String) throws -> FixedIntelQuote {
        let quote = [UInt8](unhex(quoteHex)), body = 48
        func field(_ at: Int, _ count: Int) -> [UInt8] { Array(quote[(body + at)..<(body + at + count)]) }
        return FixedIntelQuote(tcbStatus: "UpToDate", advisoryIDs: [], debugEnabled: false, reportData: field(520, 64), mrConfigID: field(184, 48), rtmr3: field(472, 48),
                               bootMeasurements: boot(quoteHex))
    }

    /// The registers of the boot a quote names. `edited`: one of them of another boot.
    static func boot(_ quoteHex: String, edited: Int? = nil) -> TDXBootMeasurements {
        let quote = [UInt8](unhex(quoteHex))
        let registers = [136, 328, 376, 424].enumerated().map { i, at in lowerHex(Data(quote[(48 + at)..<(96 + at)]).map { i == edited ? $0 ^ 1 : $0 }) }
        return TDXBootMeasurements(mrTD: registers[0], rtmr0: registers[1], rtmr1: registers[2], rtmr2: registers[3])
    }

    static let intelUnreachable = NearAIError(.quoteCollateralUnavailable, details: ["service": "intel_pcs", "collateral": "tcb_info", "reason": "unreachable"], isRetryable: true)

    struct Verifier: ReportVerifier {
        let sdk: AttestationVerifier
        let own: SDKReportVerifier
        let intel: @Sendable (String) async throws -> FixedIntelQuote
        init(_ services: NearServices, intel: @escaping @Sendable (String) async throws -> FixedIntelQuote) {
            sdk = AttestationVerifier(environment: services.environment, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil, fixedIntel: intel, fixedEnvelope: nil)
            own = SDKReportVerifier(services: services)
            self.intel = intel
        }
        func carriesItsChain(_ quoteHex: String) async throws -> Set<String> { try await own.carriesItsChain(quoteHex) }
        func unlikeTeemoons(_ reading: NearAMDCheck.Reading, _ data: Data) async -> SNPVerdict? { await own.unlikeTeemoons(reading, data) }
        func verify(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg, documents: [String: Set<String>]) async throws -> NearVerified {
            // A fixed quote is the SDK's own seam and passes the callbacks by: what they would have seen is given beside it.
            func seen(_ verified: VerifiedAttestation) async throws -> NearVerified {
                let quote = try await intel(report.intelQuote)
                return NearVerified(report: verified, hardware: .tdx(reportData: Data(quote.reportData), mrConfigID: Data(quote.mrConfigID)))
            }
            if leg == .gateway { return try await seen(try await sdk.verifyGatewayAttestation(report, binding: binding, acceptedTCBStatuses: NearSDK.acceptedTCB)) }
            return try await seen(try NearGPUEvidence.unvouched(try await sdk.verifyModelAttestation(try NearGPUEvidence.takenOut(of: report, asked: binding.nonce), binding: binding, acceptedTCBStatuses: NearSDK.acceptedTCB)))
        }
    }

    // MARK: near.ai

    /// One request near.ai saw.
    struct Ask: Sendable, CustomStringConvertible {
        let isList: Bool
        let keyed: Bool
        let pinned: Bool
        let before: Int
        var description: String { (isList ? "list" : "gateway") + (keyed ? "+key" : "") + (pinned ? "+pin" : "") }
    }

    /// near.ai. A pin to another key than `peer` is refused before the request is seen, as the handshake does.
    final class Near: NearAIInferenceSDK.HTTPTransport {
        let peer = Mutex(NearKit.gateway.peer!)
        private let seen = Mutex<[Ask]>([])
        private let answer: @Sendable (Ask) async throws -> TransportResponse
        init(_ answer: @escaping @Sendable (Ask) async throws -> TransportResponse = { NearKit.answer($0) }) { self.answer = answer }

        var asks: [String] { seen.withLock { $0.map(\.description) } }

        func send(_ request: TransportRequest) async throws -> TransportResponse {
            let key = unhex(peer.withLock { $0 })
            if let pin = request.pinnedSPKISHA256, pin != key { throw NearAIError(.bindingSPKIFingerprintMismatch) }
            let isList = request.url.query?.contains("model=") == true
            let ask = seen.withLock { all in
                let ask = Ask(isList: isList, keyed: request.headers["Authorization"] != nil, pinned: request.pinnedSPKISHA256 != nil, before: all.count { $0.isList == isList })
                all.append(ask)
                return ask
            }
            var answer = try await answer(ask)
            answer.peerSPKISHA256 = key
            return answer
        }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
    }

    static func answer(_ ask: Ask) -> TransportResponse { TransportResponse(status: 200, body: ask.isList ? list.body : gateway.body) }

    /// The recorded list with `edit` made to its entries.
    static func listBody(_ edit: (inout [[String: Any]]) -> Void) -> Data {
        var entries = list.entries
        edit(&entries)
        return try! JSONSerialization.data(withJSONObject: ["model_attestations": entries])
    }

    /// teemoon's `NearReports`, asking with the recorded nonces; `waits` hears each wait instead of sleeping it.
    static func reports(_ environment: SDKEnvironment = SDKEnvironment(transport: Scripted { _, _ in throw URLError(.notConnectedToInternet) }, caches: VerifiedCaches()),
                        listNonce: String = list.nonce, clock: TestClock = TestClock(), waits: @escaping @Sendable (Duration) -> Void = { _ in },
                        attemptLimit: Duration = NearReports.callLimit,
                        appTakes: @escaping NearReports.AppTakes = { _, _ in true },
                        intel: @escaping @Sendable (String) async throws -> FixedIntelQuote = { try intel($0) }) -> NearReports {
        let services = NearServices(environment: environment)
        return NearReports(services: services, clock: clock.near, sleep: { waits($0) }, verifier: Verifier(services, intel: intel), attemptLimit: attemptLimit, appTakes: appTakes) { leg, key, base, environment in
            try AttestationClient(apiKey: key, baseURL: base.absoluteString, headers: [:], environment: environment, entropy: FixedEntropy(hex: leg == .gateway ? gateway.nonce : listNonce))
        }
    }

    // MARK: The services

    /// Intel's own answers for the conformance quote, recorded 2026-07-11, at a time inside all of them.
    enum Intel {
        struct File: Decodable {
            struct Vectors: Decodable { let quoteHex: String, nowSecs: Double, responses: [Response] }
            struct Response: Decodable { let url: String, bodyB64: String, headers: [String: String] }
            let vectors: Vectors
        }
        static let vectors = try! JSONDecoder().decode(File.self, from: Repo.data("conformance/collateral.json")).vectors
        static var quote: Data { unhex(vectors.quoteHex) }
        static let day = Date(timeIntervalSince1970: vectors.nowSecs)

        static func answer(_ request: TransportRequest) throws -> TransportResponse {
            func path(_ url: String) -> String { url.components(separatedBy: "?")[0] }
            guard let found = vectors.responses.first(where: { path($0.url) == path(request.url.absoluteString) }) else { return TransportResponse(status: 404) }
            return TransportResponse(status: 200, headers: HTTPHeaders(found.headers.map { ($0.key, $0.value) }), body: Data(base64Encoded: found.bodyB64)!)
        }
    }

    /// AMD's key server on 2026-12-17, for the four 1214 chips.
    enum AMD {
        nonisolated(unsafe) static let documents = try! JSONSerialization.jsonObject(with: Repo.data("teemoonTests/Fixtures/amd_turin_collateral_20261217.json")) as! [String: Any]
        static let crl = unhex(documents["crl"] as! String), chain = Data((documents["cert_chain_pem"] as! String).utf8)
        static func answer(_ request: TransportRequest) -> TransportResponse {
            let name = request.url.lastPathComponent
            if name == "crl" { return TransportResponse(status: 200, body: crl) }
            if name == "cert_chain" { return TransportResponse(status: 200, body: chain) }
            guard let vcek = (documents["vcek"] as! [String: String])[name] else { return TransportResponse(status: 404) }
            return TransportResponse(status: 200, body: unhex(vcek))
        }
    }

    /// One launch of the app at a day, over `transport`: the SDK's memory empty, and the documents `shelf` kept.
    static func services(_ transport: any NearAIInferenceSDK.HTTPTransport, at clock: FixedClock, shelf: any KeptDocuments.Shelf = KeptInMemory()) -> NearServices {
        NearServices(environment: SDKEnvironment(transport: transport, clock: clock, caches: VerifiedCaches(clock: clock), verifierLimits: NearAIModules.limits), shelf: shelf, now: { clock.now() })
    }
}

extension NearKit {
    static let nothingDeployed: MeasuredDeployment = {
        // Only a verified report makes one: the recorded gateway's, checked over the stood-in Intel.
        nonisolated(unsafe) var out: MeasuredDeployment?
        let done = DispatchSemaphore(value: 0)
        Task.detached { out = await reports().gateway(base, over: Near())?.check.verified?.deployment; done.signal() }
        done.wait()
        return out!
    }()
}
