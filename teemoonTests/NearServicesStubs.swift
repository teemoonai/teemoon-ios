//
//  NearServicesStubs.swift
//  teemoonTests
//
//  What the app asks near.ai's shared SDK through, for tests: nobody at all, or AMD's key server as it answered on
//  2026-12-17. The SDK's own checks run for real.
//

import Foundation
@testable import NearAIInferenceSDK
@testable import NearAITrust
import NearAIVerifier
import SEVSNPVerifier
import Synchronization
@testable import teemoon

extension NearServices {
    /// No request leaves: Intel, AMD and NVIDIA are out of reach.
    static let offline = NearServices(transport: NearOffline(), folder: nil)

    /// AMD's recorded documents, on their day.
    static func asking(_ amd: CapturedAMD, at day: Date = SNPCapture.now) -> NearServices { asking(amd, on: day) }

    static func asking(_ transport: any NearAIInferenceSDK.HTTPTransport, on day: Date) -> NearServices {
        let clock = StoppedClock(day: day)
        return NearServices(environment: SDKEnvironment(transport: transport, clock: clock, caches: VerifiedCaches(clock: clock), verifierLimits: NearAIModules.limits),
                            now: { day })
    }

    /// Intel's recorded answers for the snapshot's quote. `failing`: the part of the address that gets this status
    /// instead; below zero, no answer.
    static func intel(_ snapshot: CollateralSnapshot, failing: (mark: String, status: Int)? = nil, on day: Date? = nil) -> NearServices {
        asking(Answers { url in
            if let failing, url.absoluteString.contains(failing.mark) {
                if failing.status < 0 { throw URLError(.timedOut) }
                return (failing.status, [:], Data())
            }
            guard let one = snapshot.answer(url), let body = Data(base64Encoded: one.bodyB64) else { return (404, [:], Data()) }
            return (200, one.headers, body)
        }, on: day ?? snapshot.day)
    }

    /// NVIDIA's answer to the evidence, and its key set. nil: no answer.
    static func nvidia(response: Data?, jwks: Data?, on day: Date) -> NearServices {
        asking(Answers { url in
            guard let body = url.path.contains("jwks") ? jwks : response else { throw URLError(.cannotConnectToHost) }
            return (200, ["Content-Type": "application/json"], body)
        }, on: day)
    }
}

/// Answers by address, and every address asked.
final class Answers: NearAIInferenceSDK.HTTPTransport {
    typealias Answer = @Sendable (URL) async throws -> (status: Int, headers: [String: String], body: Data)
    private let answer: Answer
    private let asked = Mutex<[URL]>([])
    init(_ answer: @escaping Answer) { self.answer = answer }
    var urls: [URL] { asked.withLock { $0 } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        asked.withLock { $0.append(request.url) }
        let one = try await answer(request.url)
        return TransportResponse(status: one.status, headers: HTTPHeaders(one.headers.map { ($0.key, $0.value) }), body: one.body)
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
}

/// A day that does not move; waits are not slept.
struct StoppedClock: SDKClock {
    let day: Date
    func now() -> Date { day }
    func monotonic() -> ContinuousClock.Instant { .now }
    func sleep(for duration: Duration) async throws { try Task.checkCancellation() }
    func wait(until deadline: ContinuousClock.Instant) async throws { try await ContinuousClock().sleep(until: deadline) }
}

/// AMD's key server from the 2026-12-17 capture, and what it was asked.
final class CapturedAMD: NearAIInferenceSDK.HTTPTransport {
    struct Collateral: Decodable { let cert_chain_pem: String, crl: String, vcek: [String: String] }
    enum Mode { case up, down, throttled }

    private let asked = Mutex<[URL]>([])
    private let mode: Mode
    private let collateral: Collateral

    init(_ mode: Mode = .up) throws {
        self.mode = mode
        collateral = try JSONDecoder().decode(Collateral.self, from: TestFixture.data("amd_turin_collateral_20261217.json"))
    }

    var urls: [URL] { asked.withLock { $0 } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        asked.withLock { $0.append(request.url) }
        switch mode {
        case .down: throw URLError(.notConnectedToInternet)
        case .throttled: return TransportResponse(status: 429, headers: ["Retry-After": "120"])
        case .up: break
        }
        if request.url.path.hasSuffix("/cert_chain") { return TransportResponse(status: 200, body: Data(collateral.cert_chain_pem.utf8)) }
        if request.url.path.hasSuffix("/crl") { return TransportResponse(status: 200, body: try Data(hexString: collateral.crl)) }
        guard let vcek = collateral.vcek[request.url.lastPathComponent] else { return TransportResponse(status: 404) }
        return TransportResponse(status: 200, body: try Data(hexString: vcek))
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
}

/// near.ai's gateway report and list, planted. Nothing is verified: each check reads "not checked here" unless a test plants another.
final class PlantedReports: NearReportSource {
    let gatewayBody: Data?
    let listBody: Data?
    let listAnswer: NearReports.Listed?
    let gatewayNonce: String, listNonce: String
    private let peer: String?
    private let gatewayCheck: NearReportCheck
    private let check: @Sendable (Int) -> NearReportCheck
    private let delay: Duration
    private let asked = Mutex<[String]>([])
    static let unchecked = NearReportCheck(outcome: .cant, quote: .notCheckedHere("planted", modulesNotLoaded: false), why: .unchecked)

    /// `list`: the body the gateway serves for the model; nil: `answer`, or no list.
    init(gateway: Data? = nil, list: Data? = nil, answer: NearReports.Listed? = nil, gatewayNonce: String = String(repeating: "0a", count: 32),
         listNonce: String = String(repeating: "0b", count: 32), peer: String? = nil, gatewayCheck: NearReportCheck = PlantedReports.unchecked, gatewayTakes: Duration = .zero,
         check: @escaping @Sendable (Int) -> NearReportCheck = { _ in PlantedReports.unchecked }) {
        gatewayBody = gateway; listBody = list; listAnswer = answer; self.gatewayNonce = gatewayNonce; self.listNonce = listNonce
        self.peer = peer; self.gatewayCheck = gatewayCheck; self.check = check; delay = gatewayTakes
    }

    /// "gateway", "list <model>", "list <model> +key", in the order asked.
    var asks: [String] { asked.withLock { $0 } }

    func gateway(_ base: URL) async -> NearReports.Gateway? {
        asked.withLock { $0.append("gateway") }
        try? await Task.sleep(for: delay)
        return gatewayBody.map { NearReports.Gateway(body: $0, nonce: gatewayNonce, peerSPKI: peer, check: gatewayCheck, pin: nil) }
    }

    func list(_ base: URL, model: String, apiKey: String, landed: (@Sendable (Data, String) -> Void)?,
              verifiedGateway: @escaping @concurrent @Sendable () async -> Data?) async -> NearReports.Listed {
        asked.withLock { $0.append("list \(model)" + (apiKey.isEmpty ? "" : " +key")) }
        guard let listBody else { return listAnswer ?? .none(unanswered: false) }
        landed?(listBody, listNonce)
        return .given(NearReports.List(body: listBody, reports: [], binding: ClientBinding(nonce: listNonce)))
    }

    func checks(_ list: NearReports.List) async -> [NearReportCheck] { ModelCandidates.list(fromGatewayReport: list.body).indices.map(check) }
}

extension E2EEPeer {
    /// Seals to a key the test holds, through the SDK.
    static func sealing(to key: Data) throws -> E2EEPeer {
        guard let key = NearModelKey(E2EEModelKey(signingAlgorithm: .ed25519, publicKey: key.hexString)) else { throw E2EEError.encryptionFailed }
        return E2EEPeer(testing: key)
    }
}

/// The SDK's way out over a test's own URLSession: the peer that answers holds the pinned key, unless named.
struct StubbedTransport: NearAIInferenceSDK.HTTPTransport {
    let session: URLSession
    var peer: Data? = nil

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        let (data, http) = try await answer(request)
        return TransportResponse(status: http.statusCode, headers: Self.headers(http), body: data, peerSPKISHA256: peer ?? request.pinnedSPKISHA256)
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let (data, http) = try await answer(request)
        return TransportStreamingResponse(status: http.statusCode, headers: Self.headers(http), body: AsyncThrowingStream { $0.yield(data); $0.finish() },
                                          peerSPKISHA256: peer ?? request.pinnedSPKISHA256)
    }

    private func answer(_ request: TransportRequest) async throws -> (Data, HTTPURLResponse) {
        var out = URLRequest(url: request.url)
        out.httpMethod = request.method
        for header in request.headers { out.setValue(header.value, forHTTPHeaderField: header.name) }
        out.httpBody = request.body
        let (data, response) = try await session.data(for: out)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private static func headers(_ http: HTTPURLResponse) -> HTTPHeaders {
        HTTPHeaders(http.allHeaderFields.compactMap { name, value in (name as? String).map { ($0, "\(value)") } })
    }
}

extension NearWire {
    static func stubbed(_ session: URLSession) -> NearWire { NearWire(StubbedTransport(session: session)) }
}

extension NearReportCheck {
    /// Read, never named: its type is another module's.
    private static func read<T: Decodable>(_ named: [String: String]) -> T { try! JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: named)) }

    /// A report "verified" to name `address` as its signer; what the SDK's own check gives for a real one.
    /// `measured`: what its boot log named (`os_image_hash`, `instance_id`, …).
    static func signing(_ address: String, _ algorithm: SigningAlgorithm, gateway: Bool = false, measured: [String: String] = [:]) -> NearReportCheck {
        NearReportCheck(verified: VerifiedAttestation(
            bootMeasurements: nil, report: AttestationReport(), signer: SigningIdentity(signingAlgorithm: algorithm, signingAddress: address), tcbStatus: .upToDate,
            advisoryIDs: [], deployment: MeasuredDeployment(composeManager: nil, composeManagerEvidence: .notProvided, appCompose: "", runtimeMeasurements: read(measured)), deploymentProvenance: .notChecked, gpuEvidence: nil, signingPublicKey: algorithm == .ed25519 ? address : nil,
            spkiFingerprint: nil, modelName: "m", instanceID: "", isGateway: gateway))
    }
}
