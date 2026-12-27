//
//  FetchRefusalAtAdoptionTests.swift
//  teemoonTests
//
//  protects: the near.ai key and a sealed message go only on a record whose gateway and every listed enclave near.ai's
//  SDK verified, and Intel out of reach on a first check never offers "send anyway" (the maintainer's calls, 2026-12-22).
//  Security review, 2026-12-23: the fetch's own refusal of the gateway's report or of a listed enclave's reached the gate
//  only once Intel had answered for every other quote of the record. Until then the state read "still checking", and
//  after the settle wait that ask's "send anyway" sent: the key to a gateway the SDK had refused, or a message in an
//  Intel outage with nothing kept.
//

import Foundation
@testable import NearAITrust
import Testing
@testable import teemoon

@MainActor
@Suite("What the fetch refused holds the send before Intel answers for the rest")
struct FetchRefusalAtAdoptionTests {
    /// Intel answers for no quote while the test runs.
    private static let intelStillOut = DCAPService { _ in
        try? await Task.sleep(for: .seconds(3600))
        return .unchecked("never")
    }

    private func blocksAtOnce(_ plant: (inout AttestationRecord) -> Void, hard: Bool) throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            var record = try #require(s.attestation)
            Self.listed(&record) { _ in nil }
            plant(&record)
            s.attestation = record
            s.verifyDCAP(for: record, using: Self.intelStillOut)
            defer { s.dcapTask?.cancel(); s.clearDerivedState(resetCounts: true) }
            #expect(s.dcapVerification != nil, "the refusal is read now, not when the pass ends")
            #expect(s.attestationState == .degraded)
            #expect(s.degradeIsHardFailure == hard)
            #expect(s.sendPolicy == .block && s.sendPolicyAfterConfirmations == .block)
            #expect(!ChatViewModel().e2eeAsk(session: s).offersSend)
        }
    }

    @Test func aGatewayTheSDKRefusedBlocksWhileIntelIsOutForTheNode() throws {
        try blocksAtOnce({ $0.gatewayCheck = NearReportCheck(outcome: .hard, quote: .failed("planted"), why: .policy) }, hard: true)
    }

    @Test func aGatewayReportThatCouldNotBeCheckedSendsNothingEither() throws {
        try blocksAtOnce({ $0.gatewayCheck = PlantedReports.unchecked }, hard: false)
    }

    @Test func aListedEnclaveIntelCouldNotBeAskedAboutNeverOffersSendAnyway() throws {
        let held = NearReportCheck(outcome: .cant, quote: .unreachable("intel did not answer", blocks: true), why: .unchecked, unanswered: true)
        try blocksAtOnce({ Self.listed(&$0) { $0 == 1 ? held : nil } }, hard: false)
    }

    /// Every listed enclave with a quote of its own, and the fetch's check of it.
    private static func listed(_ record: inout AttestationRecord, check: (Int) -> NearReportCheck?) {
        guard let listed = record.modelCandidates else { return }
        record.modelCandidates = ModelCandidates.Listed(enclaves: listed.enclaves.enumerated().map { i, enclave in
            var enclave = enclave
            enclave.quoteHex = "ab0\(i)"
            enclave.check = check(i)
            return enclave
        }, nonce: listed.nonce)
    }

    /// The other half: with nothing refused the pass decides, and the send waits for it as before.
    @Test func aRecordNoCheckRefusedStaysPendingUntilThePassEnds() throws {
        #expect(DCAPService.refusedAtFetch(.preview) == nil)
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            let record = try #require(s.attestation)
            s.verifyDCAP(for: record, using: Self.intelStillOut)
            defer { s.dcapTask?.cancel(); s.clearDerivedState(resetCounts: true) }
            #expect(s.dcapVerification == nil && s.verdictsPending)
        }
    }
}
