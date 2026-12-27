//
//  TitleLockHeroSourceTests.swift
//  teemoonTests
//
//  Audit 1.2.0 (2026-12-09): the title lock reads the trust page hero's severity (TrustHero.severity). The title block's
//  `heroSeverity` defaults to .ok, so dropping the argument compiles and turns the lock green under an orange hero.
//  ChatView can't be hosted here, so the call site is read from source.
//

import Foundation
import Testing

struct TitleLockHeroSourceTests {
    @Test func chatViewPassesTheHerosSeverityToTheTitleBlock() throws {
        //  round 2: the title block is ChatTitleHost's, so a check that changes redraws it and not ChatView.
        let chat = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views/Chat")
        let source = try String(contentsOf: chat.appendingPathComponent("ChatTitleHost.swift"), encoding: .utf8)
        let view = try String(contentsOf: chat.appendingPathComponent("ChatView.swift"), encoding: .utf8)
        #expect(!view.contains("E2EETitleBlock("), "ChatView builds no title block of its own")
        #expect(view.contains("ChatTitleHost("), "ChatView shows the title host")
        let call = try #require(source.components(separatedBy: "E2EETitleBlock(").dropFirst().first,
                                "ChatTitleHost builds the title block")
        let args = try #require(call.components(separatedBy: "\n        )").first)
        #expect(args.contains("heroSeverity: TrustHero.severity(confidentialSession"),
                "the title lock reads TrustHero.severity, the trust page hero's severity")
        // The maintainer 2026-12-12: the near.ai incident is informational; it reaches neither the lock nor the hero
        // (this replaced audit 1.2.0 mutant 11's pin, `incidentEveryday: incidentOrange`).
        #expect(!args.lowercased().contains("incident"), "the title block takes no incident input")
        #expect(source.components(separatedBy: "E2EETitleBlock(").count == 2, "one title block call site in ChatTitleHost")
    }

    /// protects: the review of 2026-12-23. round 2 moved the held send's settle and the incident sheet's rule out
    /// of ChatView.body into watcher views. Dropping either `.background(…)` compiles, and no other test noticed: a
    /// send that went out while its record was checked kept its pending mark for good, or the sheet never came.
    @Test func chatViewKeepsTheWatchersThatReadTheCheckForIt() throws {
        let chat = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views/Chat")
        let view = try String(contentsOf: chat.appendingPathComponent("ChatView.swift"), encoding: .utf8)
        let watchers = try String(contentsOf: chat.appendingPathComponent("ChatSessionWatchers.swift"), encoding: .utf8)
        /// The text that follows `call` in ChatView, as far as `reach` characters.
        func after(_ call: String, reach: Int) throws -> String {
            let found = try #require(view.range(of: call), "ChatView no longer has \(call)")
            return String(view[found.upperBound...].prefix(reach))
        }
        #expect(try after(".background(SendPendingWatch {", reach: 200).contains("viewModel.settleSentBeforeConfirmed("),
                "nothing settles a send that went out before its record was confirmed")
        #expect(try after(".background(IncidentSheetTrigger(blocked:", reach: 500).contains("incidentSheet = due"),
                "the incident's sheet is never raised")
        #expect(watchers.contains(".onChange(of: confidentialSession.sendPending) { changed() }"))
        #expect(watchers.contains(".onChange(of: due, initial: true) { _, due in onDue(due) }"))
    }
}
