//
//  ApprovedComposerPlaceholder120Tests.swift
//  teemoonTests
//
//  The composer's placeholder reads "ask anything" (was "message"): the maintainer's go 2026-11-30, his pick in an AskUserQuestion
//  in review, recorded in review features/design-system.md ~174 ("WORDING GO 2026-11-30 … both apps, all themes, lowercase"), review
//  aafa1a0. android ApprovedComposerPlaceholder120Test. A change here is a new go.
//

import Testing
@testable import teemoon

struct ApprovedComposerPlaceholder120Tests {
    @Test func theComposersPlaceholderIsAskAnything() { #expect(ChatComposer.placeholder == "ask anything") }
}
