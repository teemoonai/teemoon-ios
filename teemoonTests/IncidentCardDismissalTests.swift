//
//  IncidentCardDismissalTests.swift
//  teemoonTests
//
//  Backlog #60 (the maintainer 2026-12-13: "shouldnt the near incident card have an X button?"). The card has been information
//  only since 2026-12-12 (#8), so its X hides the card and nothing else: the incident stays in the trust sheet's
//  incidents list and its own sheet, and no lock, verdict or send gate reads the dismissal.
//
//  Dismissal is per incident revision: the record's page (its id in index.json) plus its last update. The index
//  publishes no per-record `updated` today, so until it does the revision is what an update changes: status, window
//  end and summary (FNV-1a 64 of the summary's UTF-8). Stored in UserDefaults, never SwiftData.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
struct IncidentCardDismissalTests {
    static let now = "2026-11-26T12:00:00Z"
    static let page = "incidents/2026-11-06-nearai-sglang.md"

    static func freshSuite() -> String { "IncidentCardDismissalTests.\(UUID().uuidString)" }
    static func dismissal(_ suite: String) -> IncidentCardDismissal {
        IncidentCardDismissal(store: UserDefaults(suiteName: suite)!)
    }
    static func notices(_ records: [String: AuditIndex.Incident]) throws -> [IncidentNotice.Notice] {
        IncidentNoticeTests.shown(try IncidentNoticeTests.audit(records), now)
    }
    static func closed(summary: String = "s", to: String = "2026-11-08", updated: String? = nil) -> AuditIndex.Incident {
        var i = IncidentNoticeTests.incident("closed", "2026-11-06", to, summary: summary)
        i.updated = updated
        return i
    }

    // 1
    @Test func dismissingHidesTheCard() throws {
        let d = Self.dismissal(Self.freshSuite())
        let notices = try Self.notices([Self.page: Self.closed()])
        let card = try #require(d.card(notices), "an everyday incident shows its card before the X")
        d.dismiss(card)
        #expect(d.card(notices) == nil)
    }

    // 2
    @Test func theSameIncidentStaysDismissedOnAFreshStore() throws {
        let suite = Self.freshSuite()
        let notices = try Self.notices([Self.page: Self.closed()])
        Self.dismissal(suite).dismiss(try #require(Self.dismissal(suite).card(notices)))
        let relaunched = Self.dismissal(suite)
        #expect(relaunched.card(notices) == nil, "a relaunch (a fresh store instance) keeps the card dismissed")
    }

    // 3
    @Test func anUpdateBringsTheCardBack() throws {
        let d = Self.dismissal(Self.freshSuite())
        d.dismiss(try #require(d.card(try Self.notices([Self.page: Self.closed()]))))
        #expect(d.card(try Self.notices([Self.page: Self.closed(summary: "s, and near.ai has posted more")])) != nil,
                "a new summary is an update")
        #expect(d.card(try Self.notices([Self.page: Self.closed(to: "2026-11-09")])) != nil, "a moved end is an update")

        let stamped = Self.dismissal(Self.freshSuite())
        stamped.dismiss(try #require(stamped.card(try Self.notices([Self.page: Self.closed(updated: "2026-11-20T10:00:00Z")]))))
        #expect(stamped.card(try Self.notices([Self.page: Self.closed(updated: "2026-11-20T10:00:00Z")])) == nil)
        #expect(stamped.card(try Self.notices([Self.page: Self.closed(updated: "2026-11-22T09:00:00Z")])) != nil,
                "a published update time that changes brings the card back")
    }

    // 4
    @Test func aNewIncidentShows() throws {
        let d = Self.dismissal(Self.freshSuite())
        d.dismiss(try #require(d.card(try Self.notices([Self.page: Self.closed()]))))
        let other = "incidents/2026-11-20-nearai-other.md"
        let card = try #require(d.card(try Self.notices([Self.page: Self.closed(), other: Self.closed()])))
        #expect(card.page == other, "another incident id has its own card")
    }

    // 5
    @Test func theTrustSheetStillListsTheIncidentAfterDismissal() throws {
        let d = Self.dismissal(Self.freshSuite())
        let audit = try IncidentNoticeTests.audit([Self.page: Self.closed()])
        let before = IncidentNoticeTests.shown(audit, Self.now)
        d.dismiss(try #require(d.card(before)))
        // The trust sheet's incidents rows and the one-time sheet read these, never the dismissal.
        let after = IncidentNoticeTests.shown(audit, Self.now)
        #expect(after == before)
        #expect(after.contains { $0.page == Self.page && $0.everyday })
        #expect(IncidentNotice.all(audit, now: IncidentNoticeTests.date(Self.now), firstSeen: { _ in .distantPast })
            .contains { $0.page == Self.page })
    }

    @Test func theKeyIsThePageAndTheRevision() throws {
        let stamped = try #require(try Self.notices([Self.page: Self.closed(updated: "2026-11-20T10:00:00Z")]).first)
        #expect(IncidentCardDismissal.key(stamped) == "incidentCardDismissed.\(Self.page)|2026-11-20T10:00:00Z")
        let unstamped = try #require(try Self.notices([Self.page: Self.closed(summary: "s")]).first)
        // FNV-1a 64 of "s": Android computes the same key.
        #expect(IncidentCardDismissal.key(unstamped) == "incidentCardDismissed.\(Self.page)|closed|2026-11-08|af63ee4c86020b22")
        #expect(IncidentCardDismissal.fnv1a64("") == "cbf29ce484222325")
    }

    @Test func theXSaysDismiss() {
        #expect(IncidentNoticeCopy.dismiss == "dismiss")
        #expect(IncidentCardDismissal.target == 44)
    }

    /// Display only: every reader of the dismissal is the card's view or a call site that places it. A lock, verdict,
    /// tint or send gate that named it would let an X change what the trust screen claims.
    @Test func nothingInTheTrustOrSendPathReadsTheDismissal() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let allowed: Set<String> = ["teemoon/Confidential/IncidentCardDismissal.swift",
                                    "teemoon/Views/Chat/TrustUi112Views.swift",
                                    "teemoon/Views/Chat/TrustLadderView.swift",
                                    "teemoon/Views/Chat/TrustLadderView+None.swift"]
        let base = root.appendingPathComponent("teemoon").resolvingSymlinksInPath()
        let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!files.isEmpty)
        for url in files {
            let rel = "teemoon/" + url.resolvingSymlinksInPath().path.replacingOccurrences(of: base.path + "/", with: "")
            let source = try String(contentsOf: url, encoding: .utf8)
            if source.contains("IncidentCardDismissal") || source.contains("incidentCardDismissed") {
                #expect(allowed.contains(rel), "\(rel) reads the incident card's dismissal")
            }
        }
    }
}
