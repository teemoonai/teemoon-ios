//
//  RefetchRuleTests.swift
//  teemoonTests
//
//  protects: a check is not repeated for each message (the maintainer's question, 2026-12-19): a send or a new chat
//  on the same model reuses the record while it counts, and there is no timer.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@MainActor
@Suite("When near.ai is asked for a new record")
struct RefetchRuleTests {
    /// When the pass runs: a send or a new chat on the same model reuses a record under an hour old; a re-verify
    /// and a record past its hour refetch. There is no timer.
    @Test func onlyARefetchRerunsThePass() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.refreshDirectory = {}
        let fetches = LockedBox(0)
        s.fetchRecord = { _, _, _ in fetches.value += 1; return .preview }
        s.now = { AttestationRecord.preview.fetchedAt.addingTimeInterval(60) }

        s.refreshAttestation() // the model becomes the active place, or a launch
        #expect(try await EnclaveListAskTests.until { fetches.value == 1 && !s.attestationFetchInFlight })
        #expect(s.attestation?.modelEd25519PubKey != nil, "precondition: a record with its key")

        s.refreshAttestationIfStale() // (b) a send: prepareTurn's first step
        s.refreshAttestationIfStale() // (c) a new chat's first send: same provider and model, same record
        s.refreshOnReturn()           // a foreground return with a fresh record
        try await Task.sleep(for: .milliseconds(200))
        #expect(fetches.value == 1, "a fresh record is reused")

        s.retryVerification() // (d) re-verify
        #expect(try await EnclaveListAskTests.until { fetches.value == 2 && !s.attestationFetchInFlight })

        s.now = { AttestationRecord.preview.fetchedAt.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
        s.refreshAttestationIfStale() // (f) a send past the hour
        #expect(try await EnclaveListAskTests.until { fetches.value == 3 && !s.attestationFetchInFlight })
        s.clearDerivedState(resetCounts: true)
    }

    /// protects: a new install whose list of enclave addresses doesn't answer (2026-12-24): the title said "not end-to-end encrypted" and a tap on send
    /// asked nobody for a minute. Nothing may leave, the title and the question say why, and a tap on send, "retry check" and a return to the
    /// app each ask for the list again.
    @Test func aListOfAddressesThatDoesntAnswerIsSaidAndAskedForAgain() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline), nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.refreshDirectory = {}
        let asked = LockedBox(0), answers = LockedBox(false)
        s.askDirectoryAgain = { asked.withValue { $0 += 1 } }
        s.fetchRecord = { provider, base, key in
            try await ConfidentialSession.liveFetch(provider: provider, base: base, apiKey: key, lookup: { _ in nil }, saved: { _ in nil },
                                                    listAnswered: { answers.value })
        }
        func ended() async throws { #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed && !s.attestationFetchInFlight }) }
        s.refreshAttestation()
        try await ended()
        #expect(s.attestation == nil && s.sendPolicy == .block && !s.degradeIsHardFailure)
        #expect(TrustVerdict.chipCaption(mode: .softDegrade, state: s.attestationState, blockFraming: s.blockFraming) == "couldn't finish the check")
        let vm = ChatViewModel.offline(), ask = vm.e2eeAsk(session: s)
        #expect(ask.title == "couldn't finish the check" && !ask.offersSend)
        #expect(ask.message == "near.ai's address list didn't answer, so teemoon couldn't reach this model's secure enclave. nothing is sent until the check finishes. retry to check again.")
        #expect(asked.value == 0)
        #expect(await vm.refetchBeforeAsk(session: s) == .readAgain)   // a tap on send
        try await ended()
        #expect(asked.value == 1, "the tap asked nobody")
        s.refreshOnReturn()
        #expect(try await EnclaveListAskTests.until { asked.value == 2 }, "the return asked nobody")
        try await ended()
        await s.reverify()
        #expect(asked.value == 3, "retry check asked nobody")
        // The list answers without the model: another line, as before.
        answers.value = true
        s.refreshAttestation()
        try await ended()
        #expect(s.directHostMissing && !s.endpointListUnanswered && s.e2eeDegradedReason?.contains("no confidential host") == true)
        s.clearDerivedState(resetCounts: true)
    }

    /// protects: the address list's question is up and the list is asked for again, by a return to the app or a retry (2026-12-24): while there is no
    /// record yet it says "still checking" and offers no send. It said "end-to-end encryption unavailable" until the answer came.
    /// The words and buttons are the shared table's, Android's too.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()), arguments: [true, false])
    func theQuestionSaysStillCheckingWhileTheListIsAskedAgain(byReturning: Bool) async throws {
        struct Table: Decodable {
            struct Row: Decodable { let end: String, question: String, title: String?, message: String?, buttons: [String]? }
            let question: [Row]
        }
        let rows = try JSONDecoder().decode(Table.self, from: TestFixture.conformance("sendgate-legs.json")).question
        // The other four are the endings of a held message: ConfirmPendingSendAnywayTests.theStillCheckingQuestionEndsWithTheChecks.
        #expect(rows.map(\.end) == ["passed", "nvidia no answer", "nvidia refused", "nothing yet", "asked again, no record yet"])
        let row = try #require(rows.first { $0.end == "asked again, no record yet" })
        #expect(row.question == "says still checking")
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline), nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.refreshDirectory = {}
        let open = LockedBox(true), asked = LockedBox(0)
        s.askDirectoryAgain = {
            asked.withValue { $0 += 1 }
            while !open.value, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        }
        s.fetchRecord = { provider, base, key in
            try await ConfidentialSession.liveFetch(provider: provider, base: base, apiKey: key, lookup: { _ in nil }, saved: { _ in nil },
                                                    listAnswered: { false })
        }
        let blocked = "couldn't finish the check", vm = ChatViewModel.offline()
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed && !s.attestationFetchInFlight })
        #expect(vm.e2eeAsk(session: s).title == blocked, "precondition")
        open.value = false
        if byReturning { s.refreshOnReturn() } else { s.retryVerification() }
        #expect(try await EnclaveListAskTests.until { asked.value == 1 }, "precondition: the list is asked for again")
        #expect(s.attestation == nil && s.attestationFetchInFlight, "precondition")
        let ask = vm.e2eeAsk(session: s)
        #expect(ask.title == row.title && ask.message == row.message && ask.choices.map(\.label) == row.buttons, "\(ask)")
        #expect(!ask.offersSend)
        #expect(!s.checkedClean, "nothing closes the question before an answer")
        open.value = true
        #expect(try await EnclaveListAskTests.until { s.attestationFetchFailed && !s.attestationFetchInFlight })
        #expect(vm.e2eeAsk(session: s).title == blocked)
        s.clearDerivedState(resetCounts: true)
    }

    /// protects: the maintainer's call, 2026-12-22: a check counts for one hour on two clocks, one of which counts sleep. Coming back
    /// between 10 minutes and one hour asks nothing; past the hour on either clock near.ai is asked again.
    @Test(arguments: [(wall: 601.0, boot: 601.0, asks: false), (3599, 3599, false), (3601, 3601, true), (60, 3601, true), (3601, 60, true), (-7200, 3601, true)])
    func aReturnWithinTheHourAsksNothing(age: (wall: Double, boot: Double, asks: Bool)) async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(services: .offline), nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.refreshDirectory = {}
        let fetches = LockedBox(0)
        s.fetchRecord = { _, _, _ in fetches.value += 1; return .preview }
        s.attestationFetchInFlight = false
        s.attestationFetchFailed = false
        var record = AttestationRecord.preview
        record.askedAtBoot = .seconds(100)
        s.attestation = record
        try #require(record.modelEd25519PubKey != nil)
        s.now = { record.fetchedAt.addingTimeInterval(age.wall) }
        s.bootNow = { .seconds(100 + age.boot) }
        #expect(s.recordExpired(record) == age.asks)
        s.refreshOnReturn()
        for _ in 0..<20 where fetches.value == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fetches.value == (age.asks ? 1 : 0))
        s.attestationTask?.cancel()
    }
}
