//
//  FixtureSessionOfflineTests.swift
//  teemoonTests
//
//  A session with planted fixtures (`freezeAttestationFixtures`, as `previewSession` builds for screenshot tests) keeps
//  its planted verdicts when a record is adopted: no verifier replaces them with a live answer. 2026-12-03: the coconut
//  chat tests read "hardware not confirmed" because the live Intel PCS (revoked certificate since 2026-11-26) answered
//  the gateway quote over the planted pass; its orange line then counted as pin-up skin. Provenance already held.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct FixtureSessionOfflineTests {
    @Test func adoptingARecordKeepsAFrozenSessionsPlantedVerdicts() throws {
        let store = previewStore()
        let session = previewSession(store: store)
        let provider = try #require(store.activeProvider)
        let planted = session.dcapVerification
        #expect(planted != nil, "precondition: previewSession plants a DCAP pass")
        session.adopt(AttestationRecord.preview, for: provider)
        #expect(session.dcapTask == nil, "a frozen session started a live DCAP check")
        #expect(session.nrasTask == nil, "a frozen session started a live GPU check")
        #expect(session.tlsTask == nil, "a frozen session started a live TLS check")
        #expect(session.dcapVerification != nil && session.gpuAttestation != nil && session.tlsAttestation == .verified)
    }
}
