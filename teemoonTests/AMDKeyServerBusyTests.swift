//
//  AMDKeyServerBusyTests.swift
//  teemoonTests
//
//  protects: AMD's key server rate-limiting a chip's VCEK (429) holds the send with its own line, never "couldn't
//  reach", never evidence and never "send anyway"; a real network failure keeps "couldn't reach" (the
//  maintainer's phone, 2026-12-19: one chip's certificate came back 429 and the send read "teemoon couldn't reach amd's
//  key server"). The busy wording is a draft awaiting the maintainer's sign-off.
//

import Foundation
import SEVSNPVerifier
import Testing
@testable import teemoon

@MainActor
@Suite("AMD's key server is busy (429): no send, its own words")
struct AMDKeyServerBusyTests {
    static let heldLine = "nothing is sent yet. teemoon couldn't check this hardware. AMD's server is busy."

    /// Through the SDK: a 429 for the chips' certificates is busy on every leg, and the record holds the send with that line.
    @Test func a429IsBusyAndHoldsTheSend() async throws {
        let c = try SNPCapture(SNPCapture.sevSNP[0])
        let verdicts = try await c.verdicts(try CapturedAMD(.throttled))
        #expect(verdicts.listed.count == 4)
        for verdict in verdicts.listed {
            guard case .amdBusy? = verdict else { Issue.record("\(String(describing: verdict))"); continue }
            #expect(verdict?.isUnchecked == true && verdict?.isVerified == false)
            #expect(verdict?.reasonLine == SNPDraftCopy.amdBusy)
            guard case .unchecked? = verdict?.asDCAP else { Issue.record("busy must never fill the slot as a failure"); continue }
        }
    }

    @Test func busyIsItsOwnVerdictAndNetworkFailureIsNot() {
        let busy = SNPVerification(.keyServerBusy("amd's certificates for this chip are not available"))
        guard case .amdBusy = busy else { Issue.record("\(busy)"); return }
        #expect(SNPVerification(.couldntCheck("amd's certificates for this chip are not available"))
                == .amdUnreachable("amd's certificates for this chip are not available"))
        // Typed, never read off the words ( review round 3, finding 8).
        #expect(SNPVerification(.couldntCheck("amd's key server is busy: amd's certificates for this chip are not available"))
                == .amdUnreachable("amd's key server is busy: amd's certificates for this chip are not available"))
        #expect(SNPReason.amdUnreachable == "teemoon couldn't reach AMD to check the hardware.")
        #expect(SNPDraftCopy.amdBusy == "teemoon couldn't check this hardware. AMD's server is busy.")
        let probe = TLSAttestationVerifier.withSNPCheck(busy)
        #expect(probe == .noSend(SNPDraftCopy.amdBusy) && probe.uncheckedNoSend && !probe.isHardFailure)
    }

    /// The header, the sheet, the ask and the copied summary all say busy; none says "couldn't reach".
    @Test(arguments: DSV41Captures.sevSNP)
    func theBusyLineIsTheSameEverywhere(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let busy = SNPVerification.amdBusy("x")
            let s = NoIntelQuoteEnclaveTests.session(c, verdicts: [.verified(NoIntelQuoteEnclaveTests.launch), busy,
                                                                    .verified(NoIntelQuoteEnclaveTests.launch), .verified(NoIntelQuoteEnclaveTests.launch)])
            #expect(s.attestationState == .degraded && !s.degradeIsHardFailure)
            #expect(s.hardwareUncheckedAsks && s.sendPolicy == .block && s.sendPolicyAfterConfirmations == .block)
            #expect(s.e2eeDegradedReason == SNPDraftCopy.amdBusy)
            let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: s.softButSealed, cause: s.e2eeDegradedReason,
                                   hardwareUnchecked: s.hardwareUncheckedAsks)
            #expect(ask.choices == E2EESendChoice.retryOrDontSend, "no send-anyway")
            #expect(ask.message == "\(SNPDraftCopy.amdBusy) nothing is sent until the check finishes. retry to check again.")
            let record = try #require(s.attestation)
            let summary = NoIntelQuoteEnclaveTests.summary(record, dcap: s.dcapVerification)
            let verdict = s.trustVerdict(summary: summary, audit: (.reviewed, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
            #expect(verdict.heroTitle == "sending blocked")
            #expect(verdict.heroSubtitle == Self.heldLine)
            #expect(summary.amdState == .unchecked && summary.amdDetail == SNPDraftCopy.amdBusy)
            let text = summary.shareText(verdictOk: false, e2eeMessageCount: 0, verifiedResponseCount: 0, mismatchedResponseCount: 0)
            #expect(text.contains("AMD SEV-SNP: \(SummaryDraftCopy.amdBusy)"))
            #expect(!text.contains("unreachable") && !verdict.heroSubtitle.contains("couldn't reach"))
            // Beside a chip AMD could not be reached for, the network failure's line wins: it is the one the user can act on.
            let both = NoIntelQuoteEnclaveTests.session(c, verdicts: [busy, .amdUnreachable("x"), busy, busy])
            #expect(both.e2eeDegradedReason == SNPReason.amdUnreachable)
        }
    }
}
