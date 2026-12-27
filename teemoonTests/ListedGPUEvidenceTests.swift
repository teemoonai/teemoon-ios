//
//  ListedGPUEvidenceTests.swift
//  teemoonTests
//
//  Audit 1.1.1 A3: every enclave near.ai lists holds the sealed key, so each one's GPU evidence goes to NRAS against
//  the list's nonce, through the session's own GPU check, and the record's GPU verdict is the worst of them.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@Suite("Every listed enclave's GPU evidence (A3)")
@MainActor
struct ListedGPUEvidenceTests {

    static func enclave(_ payload: String?) -> ModelCandidates.Enclave {
        ModelCandidates.Enclave(instanceID: SendGateRuleTests.iid("i"), composeHash: "c", appID: "a", keyProviderID: nil, mrKMS: nil,
                                result: .clean, nvidiaPayload: payload)
    }

    /// The model leg verified (real NVIDIA answer replayed), then `listed` checked against `listNonce`.
    func gpuVerdict(listed: [String?], listNonce: String?, modelPayload: Bool = true,
                    service: NRASService? = nil, readInstance: String? = nil) async throws -> NRASVerification? {
        let fixture = try NRASServiceTests.loadFixture()
        let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                          nrasService: service ?? fixture.service(response: fixture.responseData))
        session.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelIntelQuote = "04"
        record.nvidiaPayload = modelPayload ? fixture.nvidiaPayload : nil
        record.modelNonce = fixture.requestNonce
        record.modelCandidates = ModelCandidates.Listed(enclaves: listed.map(Self.enclave), nonce: listNonce)
        record.gpuNodeReportJSON = readInstance.map { SendGateRuleTests.readReport($0) }
        session.verifyGPU(for: record)
        await session.nrasTask?.value
        return session.gpuAttestation
    }

    @Test func listedEvidenceThatEchoesTheListsNonceVerifies() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            #expect(try await gpuVerdict(listed: [f.nvidiaPayload, f.nvidiaPayload], listNonce: f.requestNonce) == .verified)
        }
    }

    @Test func aListedEnclavesRejectedEvidenceFailsTheRecord() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            let verdict = try await gpuVerdict(listed: [f.nvidiaPayload, f.nvidiaPayload], listNonce: String(repeating: "00", count: 32))
            #expect(verdict?.isHardFailure == true, "\(String(describing: verdict))")
            // Audit 1.1.1 A10: the rejection names the listed enclave, in the GPU row and in the reason line.
            #expect(verdict?.reason == "an enclave near.ai lists for this model failed verification.")
            let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .clean]))
            s.gpuAttestation = verdict
            #expect(s.e2eeDegradedReason == "an enclave near.ai lists for this model failed verification.")
            s.gpuAttestation = .failed("NVIDIA rejected the evidence")
            #expect(s.e2eeDegradedReason == "NVIDIA GPU attestation failed verification.", "the read enclave's own line is unchanged")
        }
    }

    /// Audit trust1d: the read enclave's own listed entry is the read enclave: NVIDIA rejecting its evidence reads the
    /// read enclave's GPU line, never "another enclave", in the reason, the GPU row and the evidence line.
    @Test func theReadEnclavesListedEvidenceRejectedReadsItsOwnLine() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            let badNonce = String(repeating: "00", count: 32)
            let nvidia = await f.service(response: f.responseData).verify(payloadJSON: f.nvidiaPayload, expectedNonceHex: badNonce)
            let verdict = try #require(try await gpuVerdict(listed: [f.nvidiaPayload], listNonce: badNonce, readInstance: SendGateRuleTests.iid("i")))
            #expect(verdict == nvidia, "the read enclave's verdict, as its own leg gives it")
            let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean]))
            s.gpuAttestation = verdict
            #expect(s.e2eeDegradedReason == "NVIDIA GPU attestation failed verification.")
            let summary = AttestationSummary(
                attestation: .preview, state: .degraded, timedOut: false, provider: .nearAI,
                lastRequestUsedE2EE: true, lastE2EEFailReason: nil, verifiedResponseCount: 0, mismatchedResponseCount: 0,
                attestationFetchFailed: false, nrasVerification: verdict)
            for line in [verdict.reason, summary.gpuRowDetail, summary.nrasDetail, summary.nrasEvidence] {
                #expect(line?.contains("another enclave") != true, "\(line ?? "nil")")
            }
            let other = try #require(try await gpuVerdict(listed: [f.nvidiaPayload], listNonce: badNonce, readInstance: SendGateRuleTests.iid("j")))
            #expect(other.reason == "an enclave near.ai lists for this model failed verification.", "another instance keeps A10")
        }
    }

    /// Audit 1.1.1 A10: 976543da stored a listed enclave's NVIDIA rejection as the A10 line alone, so NVIDIA's own
    /// reason for that enclave was lost. Only the expert GPU row adds it back; every other line stays the A10 line.
    @Test func theExpertGPURowKeepsNVIDIAsReasonBesideAListedEnclavesLine() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            let badNonce = String(repeating: "00", count: 32)
            let nvidia = await f.service(response: f.responseData).verify(payloadJSON: f.nvidiaPayload, expectedNonceHex: badNonce)
            let nvidiaReason = try #require(nvidia.reason)
            #expect(nvidia.isHardFailure, "\(nvidia)")
            let a10 = "an enclave near.ai lists for this model failed verification."
            let verdict = try #require(try await gpuVerdict(listed: [f.nvidiaPayload], listNonce: badNonce))
            #expect(verdict.isHardFailure)
            #expect(verdict.reason == a10, "the verdict's reason stays the A10 line")

            let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean]))
            s.gpuAttestation = verdict
            #expect(s.e2eeDegradedReason == a10, "the everyday reason line is exactly the A10 line")

            var record = AttestationRecord.preview
            record.nvidiaPayload = "{}"
            func summary(_ nras: NRASVerification) -> AttestationSummary {
                AttestationSummary(
                    attestation: record, state: .degraded, timedOut: false, provider: .nearAI,
                    lastRequestUsedE2EE: true, lastE2EEFailReason: nil, verifiedResponseCount: 0, mismatchedResponseCount: 0,
                    attestationFetchFailed: false, nrasVerification: nras)
            }
            let listed = summary(verdict)
            #expect(listed.nrasState == .stuck)
            #expect(listed.gpuRowDetail.contains(a10), "\(listed.gpuRowDetail)")
            #expect(listed.gpuRowDetail.contains(nvidiaReason), "expert keeps NVIDIA's reason: \(listed.gpuRowDetail)")
            #expect(listed.nrasDetail == a10, "outside the expert GPU row the line is the A10 line alone")

            // The read enclave's own GPU failure is unchanged.
            let own = summary(nvidia)
            #expect(own.gpuRowDetail == nvidiaReason)
            s.gpuAttestation = nvidia
            #expect(s.e2eeDegradedReason == "NVIDIA GPU attestation failed verification.")
        }
    }

    @Test func aListedEnclaveWithNoEvidenceCouldNotBeChecked() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            let verdict = try await gpuVerdict(listed: [f.nvidiaPayload, nil], listNonce: f.requestNonce)
            #expect(verdict == .listedInconclusive(nvidia: NRASVerification.evidenceAbsent))
            #expect(verdict?.reason == Self.unfinished, "never the read enclave's evidence-absent line")
        }
    }

    static let unfinished = "teemoon couldn't finish checking the enclaves near.ai listed."
    static let unreachable = "NVIDIA attestation service unreachable"

    /// Audit 1.1.1 A10 (2026-11-20): a listed enclave's unreachable NVIDIA check read exactly like the read enclave's
    /// ("teemoon couldn't finish NVIDIA's GPU check."). It names the listed enclaves (A7's
    /// unfinished line), asks, and only the expert GPU row adds NVIDIA's reason.
    @Test func aListedEnclavesUnreachableNVIDIANamesTheListedEnclaves() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            // NVIDIA answers the read enclave's evidence and is unreachable for the listed one's (marked by a leading space).
            let service = NRASService(ask: { $0.hasPrefix(" ") ? .unreachable("no route") : .verified })
            let verdict = try #require(try await gpuVerdict(listed: [" " + f.nvidiaPayload], listNonce: f.requestNonce, service: service))
            #expect(!verdict.isHardFailure && !verdict.isVerified && verdict.isUnverified, "\(verdict)")
            #expect(verdict.reason == Self.unfinished, "\(verdict)")

            let s = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean]))
            s.gpuAttestation = verdict
            #expect(s.e2eeDegradedReason == Self.unfinished)
            #expect(s.sendPolicy == .confirm, "soft: asks, never blocks")
            #expect(!s.degradeIsHardFailure)

            var record = AttestationRecord.preview
            record.nvidiaPayload = "{}"
            let summary = AttestationSummary(
                attestation: record, state: .degraded, timedOut: false, provider: .nearAI,
                lastRequestUsedE2EE: true, lastE2EEFailReason: nil, verifiedResponseCount: 0, mismatchedResponseCount: 0,
                attestationFetchFailed: false, nrasVerification: verdict)
            #expect(summary.nrasState == .unchecked)
            #expect(summary.nrasDetail == Self.unfinished, "outside the expert GPU row the line is the A7 line alone")
            #expect(summary.gpuRowDetail == "\(Self.unfinished) \(Self.unreachable)", "\(summary.gpuRowDetail)")

            // The read enclave's own unreachable NVIDIA keeps its line, and wins a tie with a listed one's.
            s.gpuAttestation = .inconclusive(Self.unreachable)
            #expect(s.e2eeDegradedReason == "teemoon couldn't finish NVIDIA's GPU check.")
            #expect(s.sendPolicy == .confirm)
            #expect(try await gpuVerdict(listed: [f.nvidiaPayload], listNonce: f.requestNonce, service: f.service(response: nil))
                    == .inconclusive(Self.unreachable))
        }
    }

    @Test func listedEvidenceDoesNotStandInForTheModelLegs() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try NRASServiceTests.loadFixture()
            #expect(try await gpuVerdict(listed: [f.nvidiaPayload], listNonce: f.requestNonce, modelPayload: false)
                    == .inconclusive(NRASVerification.evidenceAbsent))
        }
    }

    @Test func theWorstVerdictWins() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            #expect(NRASVerification.worst([.verified, .inconclusive("a"), .failed("b")]) == .failed("b"))
            #expect(NRASVerification.worst([.verified, .inconclusive("a")]) == .inconclusive("a"))
            #expect(NRASVerification.worst([.verified, .verified]) == .verified)
            #expect(NRASVerification.worst([]) == nil)
            // A token that doesn't fit this phone's clock, or a check that broke off here: blocks with no "send anyway", is no evidence, and hides no refusal.
            #expect(NRASVerification(.clock) == .noSend(NVIDIADraftCopy.clock))
            for open in [NRASVerification(.clock), NRASVerification(.notChecked("x")), .listed(NRASVerification(.clock), readInstance: false)] {
                #expect(open.uncheckedNoSend && !open.isHardFailure && open.isUnverified, "\(open)")
                #expect(NRASVerification.worst([open, .listedFailed(nvidia: "y")]) == .listedFailed(nvidia: "y"))
                #expect(NRASVerification.worst([.inconclusive("a"), open]) == open, "a check that asks never hides one that blocks")
                let s = NoVerifiedClaimTests.healthy()
                s.gpuAttestation = open
                #expect(s.hardwareUncheckedAsks && !s.degradeIsHardFailure && s.sendPolicy == .block && s.sendPolicyAfterConfirmations == .block)
                #expect(s.e2eeDegradedReason == open.reason && s.verifyFailure?.kind == .checkUnfinished)
                let ask = ChatViewModel().e2eeAsk(session: s)
                #expect(!ask.offersSend && ask.title == SendRefusalDraftCopy.title && ask.message == SendRefusalDraftCopy.message(cause: open.reason ?? ""))
                #expect(TrustVerdict.chipCaption(mode: .softDegrade, state: s.attestationState, blockFraming: s.blockFraming) == ask.title, "the chip and the question are one line")
                s.clearDerivedState(resetCounts: true)
            }
            for no in [NearGPUVerdict.Rejection.verdict, .signature, .token, .response] { #expect(NRASVerification(.rejected(no)).isHardFailure, "\(no)") }
            // A listed couldn't-check is soft: any failure beats it, and the read enclave's own couldn't-check wins the tie.
            let listedSoft = NRASVerification.listedInconclusive(nvidia: "x")
            #expect(NRASVerification.worst([.verified, listedSoft]) == listedSoft)
            #expect(NRASVerification.worst([listedSoft, .listedFailed(nvidia: "y")]) == .listedFailed(nvidia: "y"))
            #expect(NRASVerification.worst([listedSoft, .failed("b")]) == .failed("b"))
            #expect(NRASVerification.worst([listedSoft, .inconclusive("a")]) == .inconclusive("a"))
        }
    }
}
