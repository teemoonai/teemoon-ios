//
//  SNPLocalFailureTests.swift
//  teemoonTests
//
//  protects: a check this phone could not finish (near.ai's verifier did not load or run, or the AMD pass ran out of
//  time while computing) holds the send exactly as AMD being unreachable does, but never blames AMD's key server
//  ( round 2, L1 and M3). The wording is a draft awaiting the maintainer's sign-off.
//

import Foundation
import NearAITrust
import SEVSNPVerifier
import Testing
@testable import teemoon

@MainActor
@Suite("A check this phone could not finish: no send, and AMD is not blamed")
struct SNPLocalFailureTests {
    @Test func aLocalFailureIsUncheckedNeverAPassOrEvidence() {
        let verdict = SNPVerification(.couldntCheckHere("near.ai's verifier could not run here"))
        #expect(verdict == .notCheckedHere("near.ai's verifier could not run here"))
        #expect(verdict.isUnchecked && !verdict.isVerified)
        guard case .unchecked = verdict.asDCAP else { Issue.record("\(verdict.asDCAP)"); return }
        #expect(verdict.reasonLine == SNPDraftCopy.notCheckedHere)
        #expect(!SNPDraftCopy.notCheckedHere.contains("key server"))
    }

    /// AMD's documents have a shorter limit of their own, so a pass that ran out of time was this phone's.
    @Test func aPassThatRanOutOfTimeNamesThePhoneOnEveryLeg() throws {
        let leg = try #require(SNPEvidenceLegFixture.leg())
        let late = SNPVerification.notCheckedHere("this phone did not finish checking the report in time")
        let gone = SNPRecordCheck.unfinished(model: leg, node: nil, listed: [leg, nil, leg])
        #expect(gone.model == late && gone.node == nil && gone.listed == [late, nil, late])
    }

    @Test func theTLSProbesLocalFailureIsStillNoSend() {
        let probe = TLSAttestationVerifier.withSNPCheck(.notCheckedHere("x"))
        #expect(probe == .noSend(SNPDraftCopy.notCheckedHere))
        #expect(probe.uncheckedNoSend)
        #expect(TLSAttestationVerifier.withSNPCheck(.amdUnreachable("x")).uncheckedNoSend)
        #expect(!TLSAttestation.inconclusive("TLS attestation quote couldn't be checked").uncheckedNoSend)
    }

    /// Review round 7, L2: the copied summary says who fell short. Only AMD's key server reads "key server".
    @Test func theSummaryNamesThePhoneForALocalFailure() throws {
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        func line(_ verdict: SNPVerification) throws -> String {
            let s = NoIntelQuoteEnclaveTests.session(c, verdicts: Array(repeating: verdict, count: 4))
            let summary = NoIntelQuoteEnclaveTests.summary(try #require(s.attestation), dcap: s.dcapVerification)
            #expect(summary.amdState == .unchecked)
            let text = summary.shareText(verdictOk: false, e2eeMessageCount: 0, verifiedResponseCount: 0, mismatchedResponseCount: 0)
            return try #require(text.split(separator: "\n").first { $0.hasPrefix("AMD SEV-SNP: ") }.map(String.init))
        }
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let line1 = try line(.amdUnreachable("x"))
            #expect(line1 == "AMD SEV-SNP: Not checked (AMD's key server unreachable)")
            let line2 = try line(.notCheckedHere("near.ai's verifier could not run here"))
            #expect(line2 == "AMD SEV-SNP: \(SummaryDraftCopy.amdNotCheckedHere)")
            let line3 = try line(.listRefused("x"))
            #expect(line3 == "AMD SEV-SNP: \(SummaryDraftCopy.amdListRefused)")
            let line4 = try line(.notCheckedHere(ModuleLoadFailure(reason: "x").description))
            #expect(line4 == "AMD SEV-SNP: \(SummaryDraftCopy.restart)")
            #expect(!SummaryDraftCopy.amdNotCheckedHere.contains("key server"))
        }
    }

    /// Review round 7, L3: a document of AMD's that near.ai's verifier refused, or its list out of date, is couldn't-check with its own words: no send,
    /// never evidence, and never the enclave's fault.
    @Test func aRefusedRevocationListHoldsTheSendWithoutBlamingTheEnclave() {
        let verdict = SNPVerification(.couldntCheck(NearAMDWords.unusable + "indirect AMD CRL"))
        #expect(verdict == .listRefused(NearAMDWords.unusable + "indirect AMD CRL"))
        #expect(verdict.isUnchecked && !verdict.isVerified)
        guard case .unchecked = verdict.asDCAP else { Issue.record("\(verdict.asDCAP)"); return }
        #expect(verdict.reasonLine == SNPDraftCopy.listRefused)
        for blame in ["enclave", "failed", "key server"] { #expect(!SNPDraftCopy.listRefused.contains(blame), "\(blame)") }
        #expect(SNPVerification(.couldntCheck("amd's certificates for this chip are not available")) == .amdUnreachable("amd's certificates for this chip are not available"))
        #expect(SNPVerification(.couldntCheck(NearAMDWords.outOfDate)).reasonLine == SNPDraftCopy.listRefused)
        let probe = TLSAttestationVerifier.withSNPCheck(verdict)
        #expect(probe == .noSend(SNPDraftCopy.listRefused) && probe.uncheckedNoSend && !probe.isHardFailure)
    }

    @Test(arguments: DSV41Captures.sevSNP)
    func aRefusedListIsNoSendButNeverEvidence(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = NoIntelQuoteEnclaveTests.session(c, verdicts: Array(repeating: .listRefused("x"), count: 4))
            #expect(!s.degradeIsHardFailure && s.hardwareUncheckedAsks && s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == SNPDraftCopy.listRefused)
        }
    }

    /// Review round 7, I7: modules that did not load stay unloaded until relaunch, so the line says restart.
    @Test func modulesThatDidNotLoadSayRestart() {
        let verdict = SNPVerification(.couldntCheckHere(ModuleLoadFailure(reason: "snp-tdx-verifier.wasm: hash mismatch").description))
        #expect(verdict.reasonLine == NearAIVerifierDraftCopy.restart)
        #expect(SNPVerification.notCheckedHere("near.ai's verifier could not run here: deadlineExceeded").reasonLine == SNPDraftCopy.notCheckedHere)
        let probe = TLSAttestationVerifier.withSNPCheck(verdict)
        #expect(probe == .noSend(NearAIVerifierDraftCopy.restart) && probe.uncheckedNoSend)
    }

    @Test func aListedGuestThisPhoneCouldNotCheckIsNoPassForItsLeg() throws {
        let launch = try #require(SNPEvidenceLegFixture.verifiedLaunch())
        let leg = SNPEnclavePolicy.leg(.verified(launch), among: [.couldntCheckHere("x")])
        #expect(leg == .couldntCheckHere("x"))
    }
}

/// One captured near.ai SEV-SNP leg and its verified launch, from the SEV-SNP package's fixtures.
enum SNPEvidenceLegFixture {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Packages/SEVSNPVerifier/Tests/SEVSNPVerifierTests/Fixtures")

    struct Entry: Decodable { let nonce: String, signing_public_key: String, dstack_attestation: String }
    struct File: Decodable { let entries: [Entry] }

    static func first() -> Entry? {
        guard let data = try? Data(contentsOf: fixtures.appendingPathComponent("nearai_dsv41_1214_snp_20261217.json")) else { return nil }
        return (try? JSONDecoder().decode(File.self, from: data))?.entries.first
    }

    static func compose() -> String? {
        (try? Data(contentsOf: fixtures.appendingPathComponent("nearai_dsv41_1214_app_compose.json"))).map { String(decoding: $0, as: UTF8.self) }
    }

    static func leg() -> SNPLeg? {
        guard let e = first() else { return nil }
        return SNPLeg(attestationHex: e.dstack_attestation, prefix: try? Data(hexString: e.signing_public_key), nonceHex: e.nonce,
                      appCompose: compose())
    }

    /// The leg's own launch as teemoon's parser reads it: enough for the list rule, which compares launches.
    static func verifiedLaunch() -> SNPLaunch? {
        guard let leg = leg(), let a = try? DstackSNPAttestation(leg.attestation), let r = try? SNPReport(a.report) else { return nil }
        return try? SNPLaunch(report: r, vmConfig: a.vmConfig)
    }
}
