//
//  ConfirmationPastTheHourTests.swift
//  teemoonTests
//
//  protects: a check counts for one hour (the maintainer's call, 2026-12-22); past it a message is sealed to the old
//  record only when the person said "send anyway" to that. Security review, 2026-12-23: a "send anyway" given an hour
//  earlier, to the still-checking ask of the fresh record, was found again under the same key once the record's refetch
//  was out, so the send left with nothing asked, sealed to the record past its hour, and its later requests skipped the
//  age too. A refetch slower than the gap between two sends was also started over by each send and never landed.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("An earlier \"send anyway\" never covers a record past its hour")
struct ConfirmationPastTheHourTests {
    @Test func theAnswerGivenWithinTheHourIsNotFoundPastIt() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoVerifiedClaimTests.healthy()
            defer { s.clearDerivedState(resetCounts: true) }
            let record = try #require(s.attestation)
            s.now = { record.fetchedAt.addingTimeInterval(60) }
            for pending in [true, false] {
                let within = try #require(s.confirmationKey(pending: pending))
                s.confirmedDegrades.insert(within)
                #expect(s.hasConfirmed(pending: pending))
                #expect(!s.ageAccepted(pending: pending), "nothing about its age was asked")
            }
            s.now = { record.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
            for pending in [true, false] {
                #expect(!s.hasConfirmed(pending: pending))
                #expect(!s.ageAccepted(pending: pending))
            }
            // The same answer, given now, is this record's past its hour, and lets its turn go on.
            s.confirmedDegrades.insert(try #require(s.confirmationKey(pending: true)))
            #expect(s.hasConfirmed(pending: true) && s.ageAccepted(pending: true))
        }
    }

    @Test func aRefetchThatIsStillOutIsNotStartedOver() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline), nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.refreshDirectory = {}
        let fetches = LockedBox(0)
        s.fetchRecord = { _, _, _ in
            fetches.value += 1
            try? await Task.sleep(for: .seconds(3600))
            return .preview
        }
        s.attestationFetchInFlight = false
        s.attestationFetchFailed = false
        s.attestation = .preview
        s.now = { AttestationRecord.preview.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
        s.refreshAttestationIfStale()
        #expect(try await EnclaveListAskTests.until { fetches.value == 1 })
        let first = s.attestationTask
        s.refreshAttestationIfStale()
        s.refreshAttestationIfStale()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fetches.value == 1 && first?.isCancelled == false)
        s.attestationTask?.cancel()
        s.clearDerivedState(resetCounts: true)
    }
}
