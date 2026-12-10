//
//  GatewayTLSBindingTests.swift
//  teemoonTests
//
//  SDK track C1/C2 (docs/NEARAI_SDK_C.md): the gateway's attested TLS key and boot log, against a live capture
//  of cloud-api.near.ai on 2026-11-19 (include_tls_fingerprint=true; the peer leaf was captured on the same connection).
//

import CryptoKit
import Foundation
import Testing
import TDXQuoteVerifier
@testable import teemoon

enum LiveGatewayTLS {
    struct Capture {
        let leg: [String: Any]
        let nonce: String
        let peerSPKI: String
        let peerLeafDER: Data
        let body: Data
    }

    static func load() throws -> Capture {
        let root = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_gateway_tls_20261119.json")) as! [String: Any]
        let report = root["report"] as! [String: Any]
        return Capture(leg: report["gateway_attestation"] as! [String: Any], nonce: root["nonce"] as! String,
                       peerSPKI: root["peerSPKISHA256"] as! String,
                       peerLeafDER: Data(base64Encoded: root["peerLeafDERBase64"] as! String)!,
                       body: try JSONSerialization.data(withJSONObject: report))
    }

    static func reportData(_ c: Capture) throws -> Data {
        try TDXQuoteVerifier.verify(quoteHex: c.leg["intel_quote"] as! String).measurements.reportData
    }

    static func check(_ c: Capture, reportData: Data? = nil, fingerprint: String?? = .none, peer: String?? = .none) throws -> GatewayTLSBinding {
        GatewayTLSBinding.check(reportData: try reportData ?? Self.reportData(c),
                                signingAddress: c.leg["signing_address"] as? String,
                                fingerprintHex: fingerprint ?? (c.leg["tls_cert_fingerprint"] as? String),
                                peerSPKIHex: peer ?? c.peerSPKI)
    }
}

@Suite("Gateway TLS binding (C1)")
struct GatewayTLSBindingTests {

    @Test func theLiveGatewayBindsItsCertificateToItsQuote() throws {
        let c = try LiveGatewayTLS.load()
        #expect(TLSAttestationVerifier.spkiSHA256(certDER: c.peerLeafDER) == c.peerSPKI)
        #expect(try LiveGatewayTLS.check(c) == .bound)
    }

    @Test func anotherPeerKeyIsAMismatch() throws {
        let c = try LiveGatewayTLS.load()
        #expect(try LiveGatewayTLS.check(c, peer: String(repeating: "ab", count: 32)) == .mismatch(.peerDiffers))
    }

    @Test func anAbsentFingerprintIsAMismatch() throws {
        let c = try LiveGatewayTLS.load()
        #expect(try LiveGatewayTLS.check(c, fingerprint: .some(nil)) == .mismatch(.fingerprintAbsent))
        #expect(try LiveGatewayTLS.check(c, fingerprint: "zz") == .mismatch(.fingerprintMalformed))
    }

    @Test func aFingerprintTheQuoteDoesNotCommitToIsAMismatch() throws {
        let c = try LiveGatewayTLS.load()
        var rd = try LiveGatewayTLS.reportData(c)
        rd[5] ^= 0x01
        #expect(try LiveGatewayTLS.check(c, reportData: rd) == .mismatch(.notInReportData))
        // A fingerprint that is the peer's but not the quote's: the peer check alone must never pass it.
        let other = String(repeating: "cd", count: 32)
        #expect(try LiveGatewayTLS.check(c, fingerprint: other, peer: other) == .mismatch(.notInReportData))
    }

    @Test func aPeerNotCapturedStillNeedsTheQuoteBinding() throws {
        let c = try LiveGatewayTLS.load()
        #expect(try LiveGatewayTLS.check(c, peer: .some(nil)) == .bound)
        var rd = try LiveGatewayTLS.reportData(c)
        rd[0] ^= 0x01
        #expect(try LiveGatewayTLS.check(c, reportData: rd, peer: .some(nil)) == .mismatch(.notInReportData))
    }

    @Test func theGatewayLegAsksForItsTLSFingerprint() throws {
        let (request, _) = try #require(AttestationService.makeAttestationRequest(
            baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", includeTLSFingerprint: true))
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "include_tls_fingerprint", value: "true")))
    }

    /// The live leg through fetch: the record keeps the fingerprint, and the signer stays bound under the TLS layout
    /// (report_data[0:32] = SHA256(signer ‖ fingerprint)), so reply signatures still verify against the gateway key.
    @Test func aFetchedTLSLegKeepsItsFingerprintAndItsSigner() async throws {
        let c = try LiveGatewayTLS.load()
        let record = try await AttestationService.fetch(
            baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", model: "", providerID: UUID(),
            http: PlantedHTTP(body: c.body))
        #expect(record.gatewayTLS?.fingerprint == (c.leg["tls_cert_fingerprint"] as? String))
        #expect(record.gatewayTLSBinding == .bound)
        #expect(record.signingKeyBoundToHardware == true)
    }

    /// tls.json 0.7.2 `gateway`: the kit cases android vendors, each production's own answer.
    @Test func theKitsGatewayCasesAreProductionsAnswers() throws {
        let g = try ConformanceAttestationVectors.gatewayTLS()
        #expect(g.cases.map(\.outcome) == ["bound", "mismatch:peerDiffers", "mismatch:fingerprintAbsent",
                                           "mismatch:fingerprintMalformed", "mismatch:notInReportData",
                                           "mismatch:notInReportData", "bound"])
        #expect(g.peerSpkiSha256 == g.tlsCertFingerprint.lowercased())
    }

    @Test func aRecordWithNoGatewayTLSEvidenceMakesNoBindingClaim() {
        var record = AttestationRecord.preview
        record.gatewayTLS = nil
        #expect(record.gatewayTLSBinding == nil)
        #expect(!record.gatewayEvidenceBroken)
    }
}

@Suite("Gateway boot log (C2)")
struct GatewayBootLogTests {

    @Test func theLiveGatewayBootLogReplaysToItsQuote() throws {
        let c = try LiveGatewayTLS.load()
        #expect(GatewayBootLog.check(leg: c.leg) == .matches)
    }

    @Test func aComposeTheLogDoesNotRecordIsAMismatch() throws {
        let c = try LiveGatewayTLS.load()
        var leg = c.leg
        var info = leg["info"] as! [String: Any]
        var tcb = info["tcb_info"] as! [String: Any]
        tcb["app_compose"] = (tcb["app_compose"] as! String) + " "
        info["tcb_info"] = tcb; leg["info"] = info
        #expect(GatewayBootLog.check(leg: leg) == .mismatch(.composeHash))
    }

    @Test func aDroppedEventIsAMismatch() throws {
        let c = try LiveGatewayTLS.load()
        var leg = c.leg
        var info = leg["info"] as! [String: Any]
        var tcb = info["tcb_info"] as! [String: Any]
        var events = tcb["event_log"] as! [[String: Any]]
        events.remove(at: events.firstIndex { ($0["event"] as? String) == "instance-id" }!)
        tcb["event_log"] = events; info["tcb_info"] = tcb; leg["info"] = info
        #expect(GatewayBootLog.check(leg: leg) == .mismatch(.rtmr3))
    }

    @Test func aFetchKeepsTheGatewayBootLogResult() async throws {
        let c = try LiveGatewayTLS.load()
        let record = try await AttestationService.fetch(
            baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", model: "", providerID: UUID(),
            http: PlantedHTTP(body: c.body))
        #expect(record.gatewayBootLog == .matches)
    }
}

/// Serves one planted body to every request.
struct PlantedHTTP: HTTPClient {
    let body: Data
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
