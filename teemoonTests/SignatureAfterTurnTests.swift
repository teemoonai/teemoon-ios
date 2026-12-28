//
//  SignatureAfterTurnTests.swift
//  teemoonTests
//
//  A sealed reply's signature is asked for behind a turn that is over, up to minutes later (HTTPTransport.doneWait). What it may
//  say then, and for whom it is still asked. The cases are conformance/turnends.json `signature`, which Android reads too.
//

import CryptoKit
import Foundation
import NearAIInferenceSDK
import NearAITrust
import Testing
@testable import teemoon

@Suite("A reply's signature behind the turn", .serialized)
struct SignatureAfterTurnTests {
    private struct Table: Decodable { let signature: Part }
    private struct Part: Decodable { let mismatch: Mismatch, fetch: Fetch }
    private struct Mismatch: Decodable { struct Case: Decodable, Sendable { let plainTail: Bool, differs: String, counts: Bool }; let cases: [Case] }
    private struct Fetch: Decodable { struct Case: Decodable { let setup: String, asks: Bool }; let cases: [Case] }
    private static func shared() throws -> Part { try JSONDecoder().decode(Table.self, from: TestFixture.conformance("turnends.json")).signature }

    /// Answers near.ai's signature address with one signed text, and counts who asked.
    private struct Signs: NearAIInferenceSDK.HTTPTransport {
        let text: String, asked = LockedBox(0)
        func send(_ request: TransportRequest) async throws -> TransportResponse {
            asked.withValue { $0 += 1 }
            let body = try JSONSerialization.data(withJSONObject: ["text": text, "signature": "00", "signing_address": "ab", "signing_algo": "ed25519", "signature_kind": "provider_tee"])
            return TransportResponse(status: 200, body: body)
        }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.badURL) }
    }
    private static func context() throws -> TEEContext {
        let record = AttestationRecord(
            composeHash: "t", mrtd: "t", osImageHash: "t", intelQuote: "", composeManifest: nil, gpuArch: nil,
            gpuNodeComposeHash: nil, modelFileHash: nil, signingAddress: nil, gpuSigningAddress: nil,
            modelEd25519PubKey: Data(repeating: 1, count: 32), quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
            fetchedAt: Date(), providerID: UUID())
        return TEEContext(baseURL: try #require(URL(string: "https://cloud-api.near.ai/v1")), model: "m", apiKey: "k", attestation: record, gpuNodeURL: nil, e2eePeer: nil)
    }

    /// protects: one plain line put before [DONE] hid every mismatch, the request's too (2026-12-27). Only the response's hash may be
    /// explained by it.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()), .timeLimit(.minutes(1)))
    func aPlainLineExplainsOnlyTheResponsesHash() async throws {
        let shared = try Self.shared()
        #expect(shared.mismatch.cases.count == 8)
        func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
        let body = #"{"model":"m"}"#, exchange = SignedExchange(requestBodyCandidates: [Data(body.utf8)], responseText: "answer")
        try await withThrowingTaskGroup(of: Void.self) { group in   // each check waits 2 s first
            for c in shared.mismatch.cases {
                let model = c.differs == "model" ? "other" : "m"
                let request = hash(["request", "both"].contains(c.differs) ? "x" : body), response = hash(["response", "both"].contains(c.differs) ? "x" : "answer")
                let wire = NearWire(Signs(text: "\(model):\(request):\(response)")), ctx = try Self.context()
                group.addTask {
                    let verdict = await TEESignatureVerifier.verify(chatID: "c", ctx: ctx, exchange: exchange, plainTail: c.plainTail, over: wire)
                    let counts = if case .unverified(.contentMismatch) = verdict { true } else { false }
                    #expect(counts == c.counts, "\(c): \(verdict)")
                }
            }
            try await group.waitForAll()
        }
    }

    /// protects: the signature is asked for with the turn's key up to minutes later: never for a setup or a key that is gone by then.
    @MainActor @Test(.enabled(if: TestFixture.sourceTreeAvailable()), .timeLimit(.minutes(1)))
    func noSignatureIsAskedForASetupThatIsGone() async throws {
        for c in try Self.shared().fetch.cases {
            let store = ProviderStore(inMemory: true)
            var setup = Provider(name: "gone", endpoint: "https://gone.example.com/v1/chat/completions", model: "m")
            store.addProvider(setup)
            defer { try? store.setCredential("", forEndpoint: setup.endpoint, legacyID: setup.id) }
            try store.setCredential("the-turns-key", forProviderID: setup.id)
            let place = SendTap.Place(setup, key: "the-turns-key"), closed = LockedBox(false)
            // The reading behind the turn, which the same change ends.
            let tail = SealedTails.shared.began { closed.value = true }
            defer { SealedTails.shared.ended(tail) }
            switch c.setup {
            case "edited": setup.model = "another"; store.updateProvider(setup)
            case "re-keyed": try store.setCredential("another-key", forProviderID: setup.id)
            case "deleted": store.removeProvider(setup)
            default: break
            }
            if !c.asks { #expect(closed.value, "\(c.setup)") }
            let signs = Signs(text: "m:00:00")
            _ = await TEESignatureVerifier.verify(chatID: "c", ctx: try Self.context(), exchange: SignedExchange(requestBodyCandidates: [Data()], responseText: ""),
                                                  over: NearWire(signs), mayAsk: { await MainActor.run { place.stillSaved(in: store) != nil } })
            #expect(signs.asked.value == (c.asks ? 1 : 0), "\(c.setup)")
        }
    }
}
