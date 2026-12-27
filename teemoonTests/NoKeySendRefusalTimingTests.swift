//
//  NoKeySendRefusalTimingTests.swift
//  teemoonTests
//
//  protects: a send with no E2EE key is refused when the key wait ends, not one verdict settle later.
//  Found on Android (1.2.2): on a fresh install near.ai's tier list has not been seen, so the tier is unknown and
//  `sendPending` holds; the key wait ran out and the settle then ran its full length for a send that can only be
//  refused. The user read "waiting for verification…" up to twice as long before "nothing was sent".
//  formal/ GateStep (the no-key branch), NoKeyNeverSends.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@Suite("A send with no key is refused when the key wait ends", .serialized)
@MainActor struct NoKeySendRefusalTimingTests {

    private static let model = "zai-org/NO-KEY-SETTLE-PROBE"

    /// near.ai selected, tier unknown (no list seen), and a record fetch that fails: no key is coming.
    private func sessionWithNoKey() async throws -> (ConfidentialSession, Provider) {
        var provider = Provider.nearAI
        provider.model = Self.model
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let s = ConfidentialSession(providers: store,
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.fetchRecord = { _, _, _ in throw URLError(.notConnectedToInternet) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        return (s, provider)
    }

    @Test func theSettleDoesNotRunWithoutAKey() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .seconds(4)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(false) {
            let (s, provider) = try await sessionWithNoKey()
            #expect(s.attestation == nil, "precondition: no record, so no key")
            #expect(s.sendPending, "precondition: the tier is unknown, so the settle has something to wait for")

            let started = ContinuousClock.now
            let context = await s.prepareTurn(for: ConfidentialSession.TurnPlace(provider))
            let waited = ContinuousClock.now - started

            #expect(waited < .seconds(2.5),
                    "the refusal waited \(waited) after the key wait had ended: the verdict settle ran with no key")
            // What the skipped settle relies on: with no key nothing is sealed, and that is always a refusal.
            #expect(context?.e2eePeer == nil)
            #expect(ChatViewModel.mustRefuseUnsealedSend(provider: provider, teeContext: context))
            for accepted in [false, true] {
                for policy in [TrustSendPolicy.allow, .confirm, .block] {
                    let gate = ChatViewModel.postPrepare(policy: policy, acceptedDegrade: accepted,
                                                         verdictsPending: s.sendPending, sealed: false,
                                                         framing: s.blockFraming)
                    if s.sendPending {
                        if case .refuse = gate {} else {
                            Issue.record("no key, verdicts pending, \(policy), accepted \(accepted): \(gate) is not a refusal")
                        }
                    }
                }
            }
            s.attestationTask?.cancel()
            s.clearDerivedState(resetCounts: true)
        }
    }

    /// A key that is there still gets the settle: a verdict in flight must be in before the gate is read.
    @Test func theSettleStillRunsWithAKey() async throws {
        let previous = ConfidentialSession.verifierSettleTimeout
        ConfidentialSession.verifierSettleTimeout = .milliseconds(600)
        defer { ConfidentialSession.verifierSettleTimeout = previous }
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.attestation = .preview
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { never.cancel() }
        s.tlsAttestation = nil
        s.tlsTask = never
        #expect(s.sendPending, "precondition: a verdict is in flight")
        let started = ContinuousClock.now
        _ = await s.prepareTurn()
        #expect(ContinuousClock.now - started >= .milliseconds(550), "the settle was skipped though the key was there")
    }
}
