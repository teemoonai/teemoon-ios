//
//  GatewayPinTests.swift
//  teemoonTests
//
//  SDK track C1b (docs/NEARAI_SDK_C.md rules 4-5, formal/GatewayPin.tla): the chat connection is pinned to the
//  gateway's attested TLS key, and a refused pin sends nothing, never wedges, and refetches on the next send. The handshake's
//  own refusal is the SDK's, tested over real TLS there and in Packages/NearAITrust.
//

import CryptoKit
import Foundation
@testable import NearAIInferenceSDK
@testable import NearAITrust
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
    static func boundRecord() async throws -> AttestationRecord { try await LiveGatewayTLS.load().record() }

    // MARK: what a sealed request goes out under

    /// Every request the sealed path makes is pinned to the gateway's attested key: the message, and its reply's signature.
    @Test func theMessageAndItsSignatureArePinnedToTheAttestedKey() async throws {
        let record = try await Self.boundRecord()
        let fp = try #require(record.gatewayTLS?.fingerprint)
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "k",
                             attestation: record, gpuNodeURL: nil, e2eePeer: try E2EEPeer.sealing(to: key))
        #expect(ctx.pinnedFingerprint == fp.lowercased())
        let seen = Pins(), wire = NearWire(seen)
        let send = HTTPTransport(provider: .nearAI, apiKey: "k", teeContext: ctx, tools: [], urlSession: .chat, wire: wire)
        _ = try? await send.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false, onPartialContent: { _ in })
        let exchange = SignedExchange(requestBodyCandidates: [Data()], responseText: "")
        _ = await TEESignatureVerifier.verify(chatID: "c", ctx: ctx, exchange: exchange, over: wire)
        #expect(seen.asked.value.map(\.path) == ["/v1/chat/completions", "/v1/signature/c"], "\(seen.asked.value.map(\.path))")
        #expect(seen.asked.value.allSatisfy { $0.pin == fp.lowercased() })
    }

    /// The SDK's door, stood in: the look is taken with the connection ready, before the request is written.
    private struct Door: NearAIInferenceSDK.HTTPTransport {
        let look: NearWire.LastLook, out: Pins
        func send(_ request: TransportRequest) async throws -> TransportResponse { try await look(); return try await out.send(request) }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { try await look(); return try await out.stream(request) }
    }

    /// protects: nothing goes past a gate that changed while the connection was made. The gate was read before connecting
    /// alone, which can take 15 s (2026-12-24).
    @Test func aGateThatChangesWhileConnectingSendsNothing() async throws {
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "k", attestation: try await Self.boundRecord(), gpuNodeURL: nil,
                             e2eePeer: try E2EEPeer.sealing(to: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
        let written = Pins(), asked = LockedBox(0)
        var send = HTTPTransport(provider: .nearAI, apiKey: "k", teeContext: ctx, tools: [], urlSession: .chat, wire: NearWire(written) { Door(look: $0, out: written) })
        send.stopsBeforeFirst = { asked.withValue { $0 += 1; return $0 > 1 } }
        let configured = send
        await #expect(throws: SendWithdrawn.self) {
            _ = try await configured.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false, onPartialContent: { _ in })
        }
        #expect(asked.value == 2 && written.asked.value.isEmpty)
    }

    /// protects: a message is never written sealed to a record the turn has left: it is sealed again to the newer one.
    @Test func aRecordThatIsReplacedWhileConnectingIsSealedToAnew() async throws {
        let record = try await Self.boundRecord(), peer = try E2EEPeer.sealing(to: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        func context(_ record: AttestationRecord) -> TEEContext {
            TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "k", attestation: record, gpuNodeURL: nil, e2eePeer: peer)
        }
        var newer = record
        newer.gatewayNonce = String(repeating: "f", count: 64)
        let next = context(newer), written = Pins(), connections = LockedBox(0), asked = LockedBox(0)
        var send = HTTPTransport(provider: .nearAI, apiKey: "k", teeContext: context(record), tools: [], urlSession: .chat,
                                 wire: NearWire(written) { connections.withValue { $0 += 1 }; return Door(look: $0, out: written) })
        let seal = send.seal
        send.stopsBeforeFirst = {
            if asked.withValue({ $0 += 1; return $0 }) == 2 { seal.move(to: next) }
            return false
        }
        // The stand-in refuses every pin, so the one request that is written ends the turn.
        _ = try? await send.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false, onPartialContent: { _ in })
        #expect(connections.value == 2 && written.asked.value.count == 1)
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
        let record = try await LiveGatewayTLS.record(body: try JSONSerialization.data(withJSONObject: report), nonce: c.nonce, peer: c.peerSPKI)
        #expect(record.quoteVerification?.isVerified == false, "the flipped byte must break the quote's signature")
        #expect(record.gatewayTLSBinding == nil)
        let ctx = TEEContext(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, model: "m", apiKey: "",
                             attestation: record, gpuNodeURL: nil, e2eePeer: nil)
        #expect(ctx.pinnedFingerprint == nil)
    }

    // MARK: a refusal at send time

    /// The maintainer's case: near.ai renewed its key between the fetch and the send. The send is refused once; the session is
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

    /// Decisions 4 and 5, through the transport: a sealed send whose pin is refused goes to the wire once (no retry, no
    /// unpinned fallback), arms its model before the pin decides (`noteSealedRequest`, android's B1), and the turn ends
    /// not sealed (`lastRequestUsedE2EE` nil) with the record marked for refetch.
    @Test func aRefusedSealedSendIsNotShownSealedAndKeepsTheModelArmed() async throws {
        let arming = SealedArmingTests()
        let sealed = TierDowngradeTests.sealedModels()
        let s = arming.sealedSession(sealed)
        let modelKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        s.makePeer = { _ in try? .sealing(to: modelKey) }
        let context = try #require(s.currentTEEContext())
        #expect(context.e2eePeer != nil, "precondition: sealed")
        #expect(context.pinnedFingerprint != nil, "precondition: pinned")

        let refusing = Pins()
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, key, prior, ctx, events, _ in
            ConfidentialLanguageModel(provider: provider, apiKey: key, priorMessages: prior, context: ctx,
                                      events: events, wire: NearWire(refusing))
        }
        s.beginRequest(expectingE2EE: true)
        _ = await llm.generate(provider: s.activeProvider!, thread: arming.thread(), systemPrompt: "",
                               groundingAPIKey: nil, apiKey: "k", teeContext: context)
        #expect(refusing.asked.value.count == 1, "one attempt, never retried")
        #expect(llm.lastError?.underlyingError is GatewayPinRefused)
        #expect(llm.lastError?.userMessage == GatewayPinRefused.userMessage)
        #expect(sealed.ids == [arming.model.lowercased()], "the sealed promise stays armed")

        s.finishTurn(debugInfo: llm.lastRequestDebugInfo, error: llm.lastError)
        #expect(s.lastRequestUsedE2EE == nil, "nothing went out: never shown sealed, never 'sent unsealed'")
        #expect(!s.degradeIsHardFailure)
        #expect(s.recordNeedsRefetch(try #require(s.attestation)))
    }
}

/// Refuses every pin, as the SDK's transport does in the handshake, and remembers what was asked under which.
final class Pins: NearAIInferenceSDK.HTTPTransport {
    let asked = LockedBox<[(path: String, pin: String?)]>([])
    func send(_ request: TransportRequest) async throws -> TransportResponse { throw refuse(request) }
    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw refuse(request) }
    private func refuse(_ request: TransportRequest) -> any Error {
        asked.withValue { $0.append((request.url.path, request.pinnedSPKISHA256?.hexString)) }
        return NearAIError(.bindingSPKIFingerprintMismatch)
    }
}
