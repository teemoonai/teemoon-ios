//
//  CheckAgainTests.swift
//  teemoonTests
//
//  protects: a check that couldn't be done is made again by itself, a bounded number of times, and evidence is never asked
//  away (2026-12-24: a phone whose AMD or NVIDIA answer was missing stayed held until the person re-verified).
//

import Foundation
@testable import NearAITrust
import Testing
@testable import teemoon

@Suite("When a check runs again by itself")
struct CheckAgainRuleTests {
    @Test func theWaitIsNamedOrTenTwentyFortyAndThenNoMore() {
        func waits(_ busy: Duration?) -> [Duration?] { (0...3).map { CheckAgain.wait(Unreached(busy: busy), tried: $0) } }
        #expect(waits(.zero) == [.seconds(10), .seconds(20), .seconds(40), nil])
        #expect(waits(.seconds(30)) == [.seconds(30), .seconds(30), .seconds(40), nil])
        #expect(waits(.seconds(300)) == [.seconds(300), .seconds(300), .seconds(300), nil])
        #expect(waits(.seconds(301)) == [nil, nil, nil, nil], "a longer wait is not waited out")
        #expect(waits(nil) == [nil, nil, nil, nil], "a service that didn't answer has no timer: the network's return asks")
    }

    private func read(dcap: RecordDCAPVerification? = nil, gpu: NRASVerification? = .verified, tls: TLSAttestation? = .verified, managers: [DCAPVerification] = [],
                      noGateway: Bool = false, _ change: (inout AttestationRecord) -> Void = { _ in }) -> Unreached? {
        var record = AttestationRecord.preview
        change(&record)
        return Unreached.of(record, dcap: dcap, gpu: gpu, tls: tls, managers: managers, gatewayUnchecked: noGateway)
    }

    @Test func aServiceThatDidntAnswerIsNamedAndNothingElse() {
        let out = Unreached(busy: nil)
        #expect(read() == nil)
        #expect(read(dcap: .init(gpu: .unchecked("collateral: timeout"))) == out)
        #expect(read(dcap: .init(gpu: .held("collateral: HTTP 503 from intel", line: IntelCopy.unreachable))) == out)
        #expect(read(managers: [.held("collateral: timeout", line: IntelCopy.unreachable)]) == out)
        #expect(read(gpu: .inconclusive(NRASService.unreachable)) == out)
        #expect(read(gpu: .listedInconclusive(nvidia: NRASService.unreachable)) == out)
        #expect(read(tls: .inconclusive("TLS attestation request failed")) == out)
        #expect(read(tls: .noSend(SNPReason.amdUnreachable)) == out)
        #expect(read(noGateway: true) == out)
        #expect(read { $0.modelCandidatesListFailed = true } == out)
        // No wait and no network cures these.
        #expect(read(dcap: .init(gpu: .notCheckedHere("no module", modulesNotLoaded: true))) == nil)
        #expect(read(dcap: .init(gpu: .held("old list", line: DCAPDraftCopy.revocationListStale))) == nil)
        #expect(read(gpu: .inconclusive(NRASVerification.teemoonFault)) == nil)
        #expect(read(gpu: .inconclusive(NRASVerification.evidenceAbsent)) == nil)
        #expect(read(tls: .inconclusive(NRASVerification.teemoonFault)) == nil)
        #expect(read(tls: .noSend(SNPDraftCopy.notCheckedHere)) == nil)
    }

    @Test func aBusyServiceNamesItsWait() {
        #expect(read(tls: .noSend(SNPDraftCopy.amdBusy)) == Unreached(busy: .zero))
        #expect(read { $0.gatewayCheck = NearReportCheck(outcome: .cant, busyFor: .seconds(30)) } == Unreached(busy: .seconds(30)))
        #expect(read(gpu: .inconclusive(NRASService.unreachable)) { $0.gatewayCheck = NearReportCheck(outcome: .cant, busyFor: .zero) } == Unreached(busy: .zero))
    }
}

@Suite("A check that couldn't be done runs again")
@MainActor struct CheckAgainTests {
    /// Every fetch gives `record`; the timer's waits are recorded and end at once.
    private func session(waits: LockedBox<[Duration]> = LockedBox([]), record: @escaping @Sendable () -> AttestationRecord) -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(), dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(services: .offline))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.refreshDirectory = {}
        s.fetchRecord = { _, _, _ in record() }
        s.again.sleep = { waits.value.append($0) }
        return s
    }

    private func ended(_ s: ConfidentialSession) async throws -> Bool {
        try await EnclaveListAskTests.until { !s.attestationFetchInFlight && s.again.end == nil && s.again.next == nil }
    }

    nonisolated private static func busy(_ wait: Duration) -> AttestationRecord {
        var record = AttestationRecord.preview
        record.gatewayCheck = NearReportCheck(outcome: .cant, busyFor: wait)
        return record
    }

    @Test func aBusyServiceIsAskedAgainThreeTimesThenOnAReturn() async throws {
        let waits = LockedBox<[Duration]>([]), fetches = LockedBox(0)
        let s = session(waits: waits) { fetches.value += 1; return Self.busy(.seconds(2)) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { fetches.value == 4 })
        #expect(try await ended(s))
        #expect(waits.value == [.seconds(10), .seconds(20), .seconds(40)])
        try await Task.sleep(for: .milliseconds(100))
        #expect(fetches.value == 4, "it polls")
        s.refetchUnavailable()
        #expect(try await EnclaveListAskTests.until { waits.value.count == 6 }, "a return starts the count over")
        #expect(try await ended(s))
        #expect(fetches.value == 8)
        s.clearDerivedState(resetCounts: true)
    }

    @Test func aCheckThatThenPassesIsNotAskedAgain() async throws {
        let fetches = LockedBox(0)
        let s = session { fetches.value += 1; return fetches.value == 1 ? Self.busy(.zero) : .preview }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { fetches.value == 2 })
        #expect(try await ended(s))
        #expect(s.unreached == nil && s.again.tried == 0)
        s.refetchUnavailable()
        s.refreshOnReturn()
        try await Task.sleep(for: .milliseconds(100))
        #expect(fetches.value == 2, "a check that passed is asked again on a return")
        s.clearDerivedState(resetCounts: true)
    }

    /// Never softer: while the check is made again the send stays held, and what it ends on decides.
    @Test func theSendStaysHeldUntilTheNewAnswerIsIn() async throws {
        let fetches = LockedBox(0)
        let s = session { fetches.value += 1; var record = AttestationRecord.preview; record.modelCandidatesListFailed = true; return record }
        s.refreshAttestation()
        #expect(try await ended(s))
        #expect(s.sendPolicy == .block)
        s.fetchRecord = { _, _, _ in fetches.value += 1; try await Task.sleep(for: .milliseconds(200)); return .preview }
        s.refetchUnavailable()
        #expect(s.attestationFetchInFlight && s.sendPolicy == .block, "the check that is made again opened the gate")
        #expect(try await ended(s))
        #expect(fetches.value == 2 && s.unreached == nil)
        s.clearDerivedState(resetCounts: true)
    }

    /// The network came back while the check ran: it was asked too early, so it is made once more at its end.
    @Test func aReturnDuringTheCheckIsNotLost() async throws {
        let fetches = LockedBox(0)
        let s = session { .preview }
        s.fetchRecord = { _, _, _ in
            fetches.value += 1
            try await Task.sleep(for: .milliseconds(150))
            if fetches.value == 1 { throw URLError(.notConnectedToInternet) }
            return .preview
        }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { fetches.value == 1 })
        s.refetchUnavailable()
        #expect(fetches.value == 1, "never on top of a fetch in flight")
        #expect(try await EnclaveListAskTests.until { s.attestation != nil })
        #expect(fetches.value == 2 && !s.attestationFetchFailed)
        s.clearDerivedState(resetCounts: true)
    }

    @Test func evidenceIsNeverAskedAway() async throws {
        let waits = LockedBox<[Duration]>([]), fetches = LockedBox(0)
        let s = session(waits: waits) {
            fetches.value += 1
            var record = Self.busy(.zero)
            record.composeDigest = ComposeDigest { _ in String(repeating: "c", count: 64) }   // a manifest the hardware didn't measure
            return record
        }
        s.refreshAttestation()
        #expect(try await ended(s))
        #expect(s.degradeIsHardFailure && s.unreached == nil)
        s.refetchUnavailable()
        s.refreshOnReturn()
        try await Task.sleep(for: .milliseconds(100))
        #expect(fetches.value == 1 && waits.value.isEmpty, "a refusal was asked away")
        s.clearDerivedState(resetCounts: true)
    }

    /// The person asked, or the place changed: the wait of the check before it is gone.
    @Test func anotherCheckEndsTheWait() async throws {
        let fetches = LockedBox(0)
        let s = session { fetches.value += 1; return fetches.value == 1 ? Self.busy(.zero) : .preview }
        s.again.sleep = { _ in try await Task.sleep(for: .seconds(60)) }
        s.refreshAttestation()
        #expect(try await EnclaveListAskTests.until { s.again.next != nil })
        s.refetchUnavailable()
        #expect(fetches.value == 1, "one waiting out a busy service stays on its wait")
        s.retryVerification()
        #expect(s.again.next == nil)
        #expect(try await ended(s))
        #expect(fetches.value == 2)
        s.clearDerivedState(resetCounts: true)
    }
}
