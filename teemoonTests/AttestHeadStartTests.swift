//
//  AttestHeadStartTests.swift
//  teemoonTests
//
//  : the refetch a send would start, started on return to the app or a share; the TLS probe started
//  beside the record fetch. The gate still reads both only once their record is adopted (AttestLatencyTests).
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

// MARK: - (a) a return to the app starts the refetch the send would have started

@MainActor
@Suite("A stale record is refetched on return, not at the send")
struct RefreshOnReturnTests {
    private func session() async throws -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.fetchRecord = { _, _, _ in .preview }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestation != nil && !s.attestationFetchInFlight })
        return s
    }

    @Test func aStaleRecordIsRefetchedOnReturn() async throws {
        let s = try await session()
        let landed = s.attestationAttempt
        s.refreshOnReturn()
        #expect(s.attestationAttempt == landed, "a fresh record is not refetched")

        s.now = { Date().addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
        s.fetchRecord = { _, _, _ in try await Task.sleep(for: .milliseconds(300)); return .preview }
        s.refreshOnReturn()
        #expect(s.attestationAttempt == landed + 1, "the return asked near.ai, so the send need not")
        s.refreshOnReturn()
        #expect(s.attestationAttempt == landed + 1, "a fetch in flight is not asked again on top")
        s.attestationTask?.cancel()
        s.clearDerivedState(resetCounts: true)
    }

    /// A failed latest fetch is asked again on return, the cached record kept beside it or not (the record
    /// was fresh and keyed, so the stale rule never fired and the failure stood until a relaunch).
    @Test func noRecordKeepsTheFailedFetchRule() async throws {
        let s = try await session()
        s.fetchRecord = { _, _, _ in throw URLError(.cannotFindHost) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed && !s.attestationFetchInFlight })
        let failed = s.attestationAttempt
        s.fetchRecord = { _, _, _ in try await Task.sleep(for: .milliseconds(300)); return .preview }
        s.refreshOnReturn()
        #expect(s.attestationAttempt == failed + 1)
        s.attestationTask?.cancel()
        s.clearDerivedState(resetCounts: true)
    }

    /// near.ai's rejection of the key still waits out its interval on return, record kept or not (sendgate.json
    /// `sendRefetch`): the same key gets the same answer.
    @Test func aRejectedKeyWaitsOutItsIntervalOnReturn() async throws {
        let s = try await session()
        s.fetchRecord = { _, _, _ in throw AttestationKeyRejected(status: 401) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed && !s.attestationFetchInFlight })
        #expect(s.attestationKeyRejected && s.attestation != nil)
        let failed = s.attestationAttempt
        s.refreshOnReturn()
        #expect(s.attestationAttempt == failed, "a rejected key is not asked again inside its interval")
        s.clearDerivedState(resetCounts: true)
    }
}

// MARK: - (b) the TLS probe runs beside the record fetch

@MainActor
@Suite("The TLS probe starts beside the record fetch")
struct TLSHeadStartTests {
    private func session(probe: @escaping @Sendable (URL) async -> TLSAttestation) -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.tlsHeadStart.cancel()
        s.directBase = { _ in URL(string: "https://model-node.example/v1") }
        s.tlsProbeOverride = probe
        return s
    }

    @Test func theProbeStartsBeforeTheRecordLandsAndIsAdoptedOnce() async throws {
        let asked = AttestAsked()
        let s = session { _ in await asked.note("probe"); return .verified }
        s.fetchRecord = { _, _, _ in
            // The record is held until the probe has been asked: serial code would wait out the 2 s and fail below.
            let overlapped = await asked.waitFor("probe")
            await asked.note(overlapped ? "overlapped" : "serial")
            return .preview
        }
        s.refreshAttestation()
        #expect(s.tlsTask == nil, "nothing reads the probe before its record is adopted")
        #expect(try await EnclaveListAskTests.until { s.tlsAttestation != nil })
        #expect(await asked.count("overlapped") == 1)
        #expect(s.tlsAttestation == .verified)
        #expect(await asked.count("probe") == 1, "one probe per fetch: adopt takes the head start, it does not probe again")
        s.clearDerivedState(resetCounts: true)
    }

    /// A fetch that adopts no record writes no TLS verdict, as before: the head start answers nobody.
    @Test func aFailedFetchWritesNoTLSVerdict() async throws {
        let s = session { _ in try? await Task.sleep(for: .milliseconds(50)); return .verified }
        s.fetchRecord = { _, _, _ in throw URLError(.cannotFindHost) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        try await Task.sleep(for: .milliseconds(200))
        #expect(s.tlsTask == nil)
        #expect(s.tlsAttestation == nil)
        #expect(!s.tlsHeadStart.isRunning)
    }

    /// A refresh for another attempt never adopts the previous attempt's probe.
    @Test func anotherAttemptsProbeIsNotTaken() {
        let head = TLSHeadStart()
        head.start(context: "a", attempt: 1, model: "m", lookup: { _ in nil }, probe: { _ in .verified })
        #expect(head.take(context: "a", attempt: 2) == nil)
        head.start(context: "a", attempt: 2, model: "m", lookup: { _ in nil }, probe: { _ in .verified })
        #expect(head.take(context: "b", attempt: 2) == nil)
        head.start(context: "a", attempt: 3, model: "m", lookup: { _ in nil }, probe: { _ in .verified })
        #expect(head.take(context: "a", attempt: 3) != nil)
        #expect(!head.isRunning)
    }
}

