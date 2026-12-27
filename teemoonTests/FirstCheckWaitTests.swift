//
//  FirstCheckWaitTests.swift
//  teemoonTests
//
//  protects: the trust screens drew a check that was still running as stuck (the warning triangle, red steps, "retry")
//  once their own eight seconds had passed, and then turned green when the answer came. A check still out keeps the
//  running state however long it takes; stuck is only for a check that is no longer running and left no record.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@MainActor
@Suite("The trust screens call the first check stuck only when it has ended")
struct FirstCheckWaitTests {
    private func session() -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        return s
    }

    private func drawn(_ s: ConfidentialSession, waited: Bool) -> AttestationSummary {
        TrustHero.summary(s, provider: s.activeProvider, timedOut: s.firstCheckStuck(waited: waited))
    }

    @Test func aCheckStillOutIsDrawnAsRunningAfterTheScreensOwnWait() async throws {
        let s = session()
        s.fetchRecord = { _, _, _ in try await Task.sleep(for: .seconds(30)); return nil }
        s.refreshAttestation()
        defer { s.attestationTask?.cancel() }
        try #require(s.awaitsFirstRecord && s.attestationFetchInFlight, "the check never started")

        let summary = drawn(s, waited: true)
        #expect(summary.headerSeverity == .neutral, "a running check is drawn as a warning")
        #expect(summary.headerIcon != "exclamationmark.triangle.fill", "a running check wears the warning triangle")
        #expect(summary.resolveState(nil, ready: false, isLiveGroup: true, isFirst: true) == .live,
                "a running check's first step is drawn as failed")
    }

    @Test func aCheckThatEndedWithNoRecordIsDrawnAsStuckAfterTheWait() async throws {
        let s = session()
        s.fetchRecord = { _, _, _ in try await Task.sleep(for: .seconds(30)); return nil }
        s.refreshAttestation()
        // Stopped without an answer: nothing is running and nothing says why.
        s.attestationTask?.cancel()
        #expect(try await EnclaveListAskTests.until { !s.attestationFetchInFlight })
        try #require(s.awaitsFirstRecord, "a stopped check left the verifying state")

        #expect(drawn(s, waited: false).headerSeverity == .neutral, "stuck before the screen's own wait")
        let summary = drawn(s, waited: true)
        #expect(summary.headerSeverity == .advisory)
        #expect(summary.resolveState(nil, ready: false, isLiveGroup: true, isFirst: true) == .stuck)
    }

    @Test func aCheckThatFailedIsNotTheScreensToCallStuck() async throws {
        let s = session()
        s.fetchRecord = { _, _, _ in throw URLError(.timedOut) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed })
        #expect(!s.firstCheckStuck(waited: true), "a failed check has its own state and words")
    }
}
