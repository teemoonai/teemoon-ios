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
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("teemoon/Views/Chat/ChatView.swift"), encoding: .utf8)
        let call = try #require(source.components(separatedBy: "E2EETitleBlock(").dropFirst().first,
                                "ChatView builds the title block")
        let args = try #require(call.components(separatedBy: "\n        )").first)
        #expect(args.contains("heroSeverity: TrustHero.severity(confidentialSession"),
                "the title lock reads TrustHero.severity, the trust page hero's severity")
        // the maintainer 2026-12-12 (backlog #8): the near.ai incident is informational; it reaches neither the lock nor the hero
        // (this replaced audit 1.2.0 mutant 11's pin, `incidentEveryday: incidentOrange`).
        #expect(!args.lowercased().contains("incident"), "the title block takes no incident input")
        #expect(source.components(separatedBy: "E2EETitleBlock(").count == 2, "one title block call site in ChatView")
    }
}
