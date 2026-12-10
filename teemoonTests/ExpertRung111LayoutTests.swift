//
//  ExpertRung111LayoutTests.swift
//  teemoonTests
//
//  The expert rung keeps 1.1.1's structure (the maintainer, pm 2026-11-28: "i didnt want attestation expert to
//  change"): the chain, known code, genuine hardware, the TLS probe card, disclosed limits, what you still trust and
//  the self-verify script, in that order, each drawn in full. The near.ai incidents card is the one section 1.1.2 adds
//  (the maintainer, "Yes to all three", 2026-11-25), after the chain and before known code, as android's PLAN.md places it. 1.1.2's 2A rung (near.ai's
//  checks, who can read your message, collapsed details, the copy button) was removed with its types; its env-gated
//  render (TrustUi112RenderTests.testRenderExpertRung) compares the two builds.
//

import Testing
@testable import teemoon

struct ExpertRung111LayoutTests {
    @Test func theSectionsAre111sOrderPlusIncidents() {
        #expect(TrustLadderSection.allCases == [.chain, .incidents, .knownCode, .hardware, .transport, .limits, .trust, .reverify])
    }

    @Test func theIncidentsCardKeepsItsApprovedTitle() {
        #expect(IncidentNoticeCopy.expertSection == "incidents")
        #expect(IncidentNoticeCopy.showAffected == "show chats that may have been exposed")
    }
}
