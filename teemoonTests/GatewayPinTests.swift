//
//  GatewayPinTests.swift
//  teemoonTests
//
//  SDK track C1b (docs/NEARAI_SDK_C.md rules 4-5, formal/GatewayPin.tla): the chat connection is pinned to the
//  gateway's attested TLS key, and a refused pin sends nothing, never wedges, and refetches on the next send.
//

import Foundation
import TDXQuoteVerifier
import Testing
@testable import teemoon

@MainActor
@Suite("Gateway pin on the chat connection (C1b)")
struct GatewayPinTests {

    static let fp = String(repeating: "ab", count: 32)
    static let events = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in },
                                        onToolExecutionEnded: {}, onSuccess: { _ in })

    /// A record whose gateway leg is bound: the live capture, with the record's quote taken from it.
    static func boundRecord() async throws -> AttestationRecord {
        let c = try LiveGatewayTLS.load()
        return try await AttestationService.fetch(
            baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", model: "", providerID: UUID(),
            http: PlantedHTTP(body: c.body))
    }

    // MARK: the delegate's decision

    @Test func aPeerOutsideThePinIsRefusedBeforeAnyByte() {
        #expect(GatewayPin.decide(trustPassed: true, leafSPKI: String(repeating: "cd", count: 32), pins: [Self.fp])
                == .refuseOutsidePin)
        #expect(GatewayPin.decide(trustPassed: true, leafSPKI: nil, pins: [Self.fp]) == .refuseOutsidePin)
    }

    @Test func aPinnedKeyThatFailsTheSystemTrustIsStillRefused() {
        #expect(GatewayPin.decide(trustPassed: false, leafSPKI: Self.fp, pins: [Self.fp]) == .refuseUntrusted)
    }

    @Test func thePinnedKeyWithTheSystemTrustGoes() {
        #expect(GatewayPin.decide(trustPassed: true, leafSPKI: Self.fp.uppercased(), pins: [Self.fp]) == .accept)
    }

    // MARK: which session a request rides

    @Test func sealedRequestsUseThePinnedSession() async throws {
        let record = try await Self.boundRecord()
        let fp = try #require(record.gatewayTLS?.fingerprint)
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                             attestation: record, gpuNodeURL: nil, e2eePeer: nil)
        #expect(ctx.pinnedFingerprint == fp.lowercased())
        let model = ConfidentialLanguageModel(provider: .nearAI, apiKey: "", priorMessages: [], context: ctx, events: Self.events)
        #expect(model.urlSession === GatewayPin.session(for: fp))
        #expect(model.urlSession !== URLSession.chat)
        // One session per pin set, for the app's life.
        #expect(GatewayPin.session(for: fp.uppercased()) === GatewayPin.session(for: fp))
    }

    /// The Fireworks request path is unchanged: no TEE context, the shared chat session.
    @Test func aRequestWithNoTEEContextUsesTheChatSession() {
        let model = ConfidentialLanguageModel(provider: .nearAI, apiKey: "", priorMessages: [], context: nil, events: Self.events)
        #expect(model.urlSession === URLSession.chat)
    }

    /// A gateway binding that didn't hold gives no pin; the gate blocks that record anyway (SendGateRuleTests).
    @Test func anUnboundGatewayGivesNoPin() {
        var record = AttestationRecord.preview
        record.gatewayTLS = GatewayTLSEvidence(fingerprint: Self.fp, peerSPKI: Self.fp)
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                             attestation: record, gpuNodeURL: nil, e2eePeer: nil)
        #expect(ctx.pinnedFingerprint == nil)
    }

    /// Audit 1.2.0 whole-cut LOW (2026-12-09): the binding read report_data from a gateway quote that need not verify. The
    /// live capture with one byte of its quote's ECDSA signature flipped: report_data is unchanged, the quote no longer
    /// verifies, so the record gives no binding and no pin (rule 7's ask), as the signer and model-key bindings already do.
    @Test func anUnverifiedGatewayQuoteGivesNoBindingAndNoPin() async throws {
        let c = try LiveGatewayTLS.load()
        var report = try JSONSerialization.jsonObject(with: c.body) as! [String: Any]
        var leg = report["gateway_attestation"] as! [String: Any]
        var quote = Array(leg["intel_quote"] as! String)
        let at = 2 * 640   // 48-byte header + 584-byte body + 4-byte length: inside the 64-byte signature
        quote[at] = quote[at] == "0" ? "1" : "0"
        leg["intel_quote"] = String(quote)
        report["gateway_attestation"] = leg
        let record = try await AttestationService.fetch(
            baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", model: "", providerID: UUID(),
            http: PlantedHTTP(body: try JSONSerialization.data(withJSONObject: report)))
        #expect(record.quoteVerification?.isVerified == false, "the flipped byte must break the quote's signature")
        #expect(record.gatewayTLSBinding == nil)
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                             attestation: record, gpuNodeURL: nil, e2eePeer: nil)
        #expect(ctx.pinnedFingerprint == nil)
    }

    // MARK: a refusal at send time

    @Test func aRefusedPinBecomesTheNothingWasSentError() {
        let session = GatewayPin.session(for: Self.fp)
        let before = GatewayPin.refusals(of: session)
        GatewayPin.noteRefusal(on: session)
        let mapped = GatewayPin.transportError(URLError(.cancelled), session: session, refusalsBefore: before,
                                               provider: .nearAI, url: URL(string: "https://cloud-api.near.ai/v1"))
        let llm = try? #require(mapped as? LLMError)
        #expect(llm?.userMessage == GatewayPinRefused.userMessage)
        #expect(llm?.underlyingError is GatewayPinRefused)
        // A cancel with no refusal on the session is the user's stop, and passes through unchanged.
        let other = GatewayPin.transportError(URLError(.cancelled), session: session, refusalsBefore: GatewayPin.refusals(of: session),
                                              provider: .nearAI, url: nil)
        #expect((other as? URLError)?.code == .cancelled)
    }

    /// Audit INFO (android b378a0a0): the counter is per session, so a refusal on a concurrent request must not relabel
    /// an unrelated failure of this one. Only the error a cancelled TLS challenge produces counts.
    @Test func aConcurrentRefusalDoesNotRelabelAnUnrelatedFailure() {
        let session = GatewayPin.session(for: Self.fp)
        let before = GatewayPin.refusals(of: session)
        GatewayPin.noteRefusal(on: session)
        for code in [URLError.Code.timedOut, .networkConnectionLost, .notConnectedToInternet] {
            let mapped = GatewayPin.transportError(URLError(code), session: session, refusalsBefore: before,
                                                   provider: .nearAI, url: nil)
            #expect((mapped as? URLError)?.code == code)
        }
        let decode = GatewayPin.transportError(CocoaError(.coderReadCorrupt), session: session, refusalsBefore: before,
                                               provider: .nearAI, url: nil)
        #expect(!(decode is LLMError))
        for code in [URLError.Code.cancelled, .secureConnectionFailed, .serverCertificateUntrusted] {
            let mapped = GatewayPin.transportError(URLError(code), session: session, refusalsBefore: before,
                                                   provider: .nearAI, url: nil)
            #expect((mapped as? LLMError)?.underlyingError is GatewayPinRefused)
        }
    }

    /// pm's case: near.ai renewed its key between the fetch and the send. The send is refused once; the session is
    /// not hard and doesn't block; the next send refetches before it goes (formal RotationRecovers).
    @Test func aRenewedCertificateRefusesThenRefetches() {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        s.attestationTask?.cancel()
        // One record: `.preview` is built fresh (fetchedAt = now) on every read on this line.
        let record = AttestationRecord.preview
        s.attestation = record
        s.beginRequest(expectingE2EE: true)
        s.gatewayPinRefused()
        #expect(s.lastRequestUsedE2EE == nil)        // nothing went out: never "sent unsealed"
        #expect(!s.degradeIsHardFailure)
        #expect(s.sendPolicy != .block)
        #expect(s.recordNeedsRefetch(record))
        // A fresh record (a new fetch) is not the refused one.
        var fresh = record
        fresh.gatewayNonce = String(repeating: "f", count: 64)
        #expect(!s.recordNeedsRefetch(fresh))
    }

    // MARK: 1.2.0 amendment (docs/NEARAI_SDK_C.md, "1.2.0")

    /// Decision 1: the attestation leg's peer wasn't captured, so the record is bound on its quote alone, and the chat
    /// is still pinned: the send-time pin compares the chat connection's own leaf against the attested fingerprint.
    @Test func aBindingWithNoCapturedPeerStillPinsTheChat() async throws {
        var record = try await Self.boundRecord()
        let fp = try #require(record.gatewayTLS?.fingerprint)
        record.gatewayTLS = GatewayTLSEvidence(fingerprint: fp, peerSPKI: nil)
        #expect(record.gatewayTLSBinding == .bound)
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                             attestation: record, gpuNodeURL: nil, e2eePeer: nil)
        #expect(ctx.pinnedFingerprint == fp.lowercased())
    }

    /// Decision 3: /signature/{id} goes to the gateway host with the API key, so it rides the pinned session too.
    @Test func theSignatureFetchRidesThePinnedSession() async throws {
        let record = try await Self.boundRecord()
        let fp = try #require(record.gatewayTLS?.fingerprint)
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                             attestation: record, gpuNodeURL: nil, e2eePeer: nil)
        #expect(TEESignatureVerifier.session(for: ctx) === GatewayPin.session(for: fp))
        // No pin (no gateway evidence, rule 7): the session it always used.
        var unbound = AttestationRecord.preview
        unbound.gatewayTLS = nil
        let plain = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                               attestation: unbound, gpuNodeURL: nil, e2eePeer: nil)
        #expect(TEESignatureVerifier.session(for: plain) === URLSession.shared)
    }

    /// Decisions 4 and 5, through the transport: a sealed send whose pin is refused goes to the wire once (no retry, no
    /// unpinned fallback), arms its model before the pin decides (`noteSealedRequest`, android's B1), and the turn ends
    /// not sealed (`lastRequestUsedE2EE` nil) with the record marked for refetch.
    @Test func aRefusedSealedSendIsNotShownSealedAndKeepsTheModelArmed() async throws {
        let arming = SealedArmingTests()
        let sealed = TierDowngradeTests.sealedModels()
        let s = arming.sealedSession(sealed)
        let context = try #require(s.currentTEEContext())
        #expect(context.e2eePeer != nil, "precondition: sealed")
        #expect(context.pinnedFingerprint != nil, "precondition: pinned")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PinRefusalStub.self]
        let refusing = URLSession(configuration: config, delegate: GatewayPin.Delegate(pins: [Self.fp]), delegateQueue: nil)
        PinRefusalStub.seen.value = 0
        PinRefusalStub.onStart = { GatewayPin.noteRefusal(on: refusing) }
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, key, prior, ctx, events, _ in
            ConfidentialLanguageModel(provider: provider, apiKey: key, priorMessages: prior, context: ctx,
                                      events: events, urlSession: refusing)
        }
        s.beginRequest(expectingE2EE: true)
        _ = await llm.generate(provider: s.activeProvider!, thread: arming.thread(), systemPrompt: "",
                               groundingAPIKey: nil, apiKey: "k", teeContext: context)
        #expect(PinRefusalStub.seen.value == 1, "one attempt, never retried")
        #expect(llm.lastError?.underlyingError is GatewayPinRefused)
        #expect(sealed.ids == [arming.model.lowercased()], "the sealed promise stays armed")

        s.finishTurn(debugInfo: llm.lastRequestDebugInfo, error: llm.lastError)
        #expect(s.lastRequestUsedE2EE == nil, "nothing went out: never shown sealed, never 'sent unsealed'")
        #expect(!s.degradeIsHardFailure)
        #expect(s.recordNeedsRefetch(try #require(s.attestation)))
    }
}

/// Stands in for a pin refusal: the delegate notes it, then the load fails the way a cancelled challenge does.
final class PinRefusalStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var onStart: (@Sendable () -> Void)?
    static let seen = LockedBox(0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.value += 1
        Self.onStart?()
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}
