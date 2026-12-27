//
//  ApprovedIncidentSheet112Tests.swift
//  teemoonTests
//
//  The one-time incident sheet's wording, byte for byte android ApprovedIncidentSheet112Test. Approved: the maintainer 2026-11-27
//  in review ("Approve"). The dash is U+2013. A change is a new go.
//

import Foundation
import Testing
@testable import teemoon

struct ApprovedIncidentSheet112Tests {
    @Test func theNewStrings() {
        #expect(IncidentSheetCopy.title(dates: "6\u{2013}8 nov") == "near.ai had a security incident, 6\u{2013}8 nov")
        #expect(IncidentSheetCopy.titleOpen(began: "6 nov") == "near.ai has a security incident that began 6 nov")
        #expect(IncidentSheetCopy.gotIt == "got it")
        #expect(Array(IncidentSheetCopy.title(dates: "6\u{2013}8 nov").utf8)
                == Array("near.ai had a security incident, 6\u{2013}8 nov".utf8), "the en dash, not a hyphen")
    }

    /// Device 2026-11-28 (proof clip): the title broke after the en dash, "6–" over "8 nov". Drawn, the dates are one unit;
    /// the bytes the approval pins stay the copy's.
    @Test func theDatesNeverBreakAcrossLines() {
        let drawn = IncidentSheetCopy.drawn(IncidentSheetCopy.title(dates: "6\u{2013}8 nov"))
        #expect(drawn.hasSuffix("6\u{2013}\u{2060}8\u{00A0}nov"))
        #expect(drawn.replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{00A0}", with: " ")
                == "near.ai had a security incident, 6\u{2013}8 nov")
        #expect(IncidentSheetCopy.drawn(IncidentSheetCopy.titleOpen(began: "6 nov")).hasSuffix("began 6\u{00A0}nov"))
    }

    @Test func theReusedStrings() {
        #expect(IncidentExposureCopy.dividerLink == "what happened")
        #expect(IncidentNoticeCopy.showAffected == "show chats that may have been exposed")
    }
}
