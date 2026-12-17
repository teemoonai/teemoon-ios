//
//  AttestLatencyTests.swift
//  teemoonTests
//
//  Backlog #52 (the maintainer 2026-12-12): near.ai verification took 5-10 s before a shared photo could go, because a record
//  older than 10 minutes was only refetched by the send itself, and the gate's legs ran one after another. These pin
//  that the same checks start earlier and overlap; the gate's decisions stay pinned by SendGateRuleTests
//  (every sendgate.json vector) and the formal model (formal/MAPPING.md "Head starts").
//

import Foundation
import Testing
@testable import teemoon

/// Records which requests have been asked, and lets one wait for another.
actor AttestAsked {
    private(set) var marks: [String] = []
    func note(_ mark: String) { marks.append(mark) }
    func count(_ mark: String) -> Int { marks.filter { $0 == mark }.count }
    /// True when `mark` was asked within `seconds`.
    func waitFor(_ mark: String, seconds: Double = 2) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !marks.contains(mark), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return marks.contains(mark)
    }
}

// MARK: - (c) Intel's collateral requests run at once, and once per FMSPC

@Suite("Intel PCS collateral is fetched in parallel")
struct CollateralParallelTests {
    /// The snapshot's answers; the TCB request waits until the QE identity and PCK CRL were asked.
    struct HoldsTCB: CollateralHTTPClient {
        let ok: CollateralServiceTests.StubHTTP
        let asked: AttestAsked
        func get(_ url: URL) async throws -> (body: Data, headers: [String: String]) {
            let s = url.absoluteString
            let mark = s.contains("/tcb?") ? "tcb" : s.contains("/qe/identity") ? "qe" : s.contains("/pckcrl?") ? "pckcrl" : "root"
            await asked.note(mark)
            if mark == "tcb" {
                let qe = await asked.waitFor("qe")
                let pckCRL = await asked.waitFor("pckcrl")
                let both = qe && pckCRL
                await asked.note(both ? "overlapped" : "serial")
            }
            return try await ok.get(url)
        }
    }

    @Test func theFourRequestsOverlapAndStillVerify() async throws {
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let asked = AttestAsked()
        let provider = IntelPCSCollateralProvider(http: HoldsTCB(ok: .init(responses: snapshot.responses), asked: asked))
        let result = await DCAPVerifier(collateral: provider).verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        #expect(await asked.count("overlapped") == 1)
        guard case .verified = result else { Issue.record("expected .verified, got \(result)"); return }
    }

    /// Two quotes of one FMSPC asking at once (a record's DCAP and its trust scope) cost Intel one set of requests.
    @Test func concurrentAsksShareOneFetch() async throws {
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let asked = AttestAsked()
        let provider = IntelPCSCollateralProvider(http: HoldsTCB(ok: .init(responses: snapshot.responses), asked: asked))
        let quote = try Data(hexString: snapshot.quoteHex)
        async let a = provider.collateralJSON(forQuote: quote)
        async let b = provider.collateralJSON(forQuote: quote)
        _ = try await (a, b)
        #expect(await asked.count("tcb") == 1)
        #expect(await asked.count("qe") == 1, "the root CRL reads the one QE identity answer")
        #expect(await asked.count("pckcrl") == 1)
    }

    /// When two requests fail, the error is the one the serial fetch threw (the TCB info's), so the class is the same.
    @Test func twoFailuresKeepTheSerialError() async throws {
        let snapshot = try CollateralServiceTests.loadSnapshot()
        struct TwoFail: CollateralHTTPClient {
            let ok: CollateralServiceTests.StubHTTP
            func get(_ url: URL) async throws -> (body: Data, headers: [String: String]) {
                if url.absoluteString.contains("/qe/identity") {
                    throw CollateralHTTPError(status: 503, host: url.host ?? "", path: url.path)
                }
                if url.absoluteString.contains("/tcb?") {
                    try await Task.sleep(for: .milliseconds(100)) // answers last, but is read first
                    throw CollateralHTTPError(status: 404, host: url.host ?? "", path: url.path)
                }
                return try await ok.get(url)
            }
        }
        let provider = IntelPCSCollateralProvider(http: TwoFail(ok: .init(responses: snapshot.responses)))
        do {
            _ = try await provider.collateralJSON(forQuote: try Data(hexString: snapshot.quoteHex))
            Issue.record("collateral assembled from two failed requests")
        } catch let error as CollateralHTTPError {
            #expect(error.path.hasSuffix("/tcb"))
            #expect(error.isEvidence, "a TCB 404 is evidence: the gate blocks, as with the serial fetch")
        }
    }
}

// MARK: - (d) the enclave list is asked the moment the model key arrives

@Suite("The enclave list is asked beside the gateway leg")
struct CandidateListHeadStartTests {
    private static let nearAI = URL(string: "https://cloud-api.near.ai/v1")!
    private static let model = "zai-org/GLM-5.1-FP8"
    private static let keyHex = String(repeating: "ab", count: 32)

    /// The gateway's own report waits until the list was asked: serial code asked the list only after it.
    struct HoldsGateway: HTTPClient {
        let asked: AttestAsked
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.value(forHTTPHeaderField: "x-no-aliasing") == "true" {
                await asked.note("list")
                return (CandidateListFetchTests.body(entries: 1), response)
            }
            if items.contains(where: { $0.name == "signing_algo" && $0.value == "ed25519" }) {
                await asked.note("model")
                let body = #"{"model_name":"\#(CandidateListHeadStartTests.model)","signing_public_key":"\#(CandidateListHeadStartTests.keyHex)"}"#
                return (Data(body.utf8), response)
            }
            await asked.note("gateway")
            let overlapped = await asked.waitFor("list")
            await asked.note(overlapped ? "overlapped" : "serial")
            return (Data(#"{"gateway_attestation":{"intel_quote":"","signing_address":"0xgateway"}}"#.utf8), response)
        }
    }

    @Test func theListIsAskedBeforeTheGatewayAnswers() async throws {
        let asked = AttestAsked()
        let record = try await AttestationService.fetch(baseURL: Self.nearAI, apiKey: "sk", model: Self.model,
                                                        providerID: UUID(), http: HoldsGateway(asked: asked))
        #expect(await asked.count("overlapped") == 1)
        #expect(await asked.count("list") == 1)
        #expect(record.modelEd25519PubKey != nil)
        #expect(record.modelCandidatesListFailed == (record.modelCandidates == nil), "adopted under the same rule")
    }
}
