//
//  ConformanceRowTitleVectors.swift
//  teemoonTests
//
//  A chat's row title (the maintainer 2026-11-24, review features/chat-titles.md): a stored title that is non-empty after trimming,
//  else the first user text anywhere in the chat, else "image" when the user sent only images. Since 1.1.0 an
//  image-first chat (first message content "") showed a blank row. Expected titles are written by hand from the rule.
//

import Foundation
import Testing
@testable import teemoon

struct RowTitleVectors: Encodable {
    struct Turn: Encodable { let role: String; let content: String }
    struct Case: Encodable {
        let name: String
        let note: String
        let storedTitle: String?
        let messages: [Turn]
        let expected: String
    }
    let rule: String
    let harness: String
    let cases: [Case]
}

enum ConformanceRowTitleVectors {
    static let rule = """
        Messages are in the chat's order. 1) A stored title that is non-empty after trimming whitespace and newlines \
        is the title, unchanged. 2) Else the first message with role "user" whose content is non-empty after trimming \
        whitespace and newlines; the title is that content trimmed. Assistant and system messages never supply it. \
        3) Else, when the chat has at least one user message (it sent only images), "image". 4) Else "untitled". \
        Never blank.
        """
    static let harness = "title(storedTitle, messages) must equal expected exactly."

    static func u(_ s: String) -> RowTitleVectors.Turn { .init(role: "user", content: s) }
    static func a(_ s: String) -> RowTitleVectors.Turn { .init(role: "assistant", content: s) }
    static func s(_ s: String) -> RowTitleVectors.Turn { .init(role: "system", content: s) }

    static let cases: [RowTitleVectors.Case] = [
        .init(name: "image-first-then-text", note: "the blank-row bug: an image-only first send, text later",
              storedTitle: nil, messages: [u(""), a("A red bicycle."), u("what colour is the bell?"), a("Silver.")],
              expected: "what colour is the bell?"),
        .init(name: "image-only-chat", note: "the user never typed: the owner's word, lowercase",
              storedTitle: nil, messages: [u(""), a("A red bicycle."), u(""), a("Another bicycle.")],
              expected: "image"),
        .init(name: "empty-stored-title", note: "an empty stored title falls through to the rule",
              storedTitle: "", messages: [u("Two days in Lisbon: what should I see?"), a("Start at Belém.")],
              expected: "Two days in Lisbon: what should I see?"),
        .init(name: "whitespace-first-user-text", note: "whitespace is not text; the first real text wins",
              storedTitle: nil, messages: [u(" \n\t "), a("?"), u("how far is the moon?")],
              expected: "how far is the moon?"),
        .init(name: "assistant-first-imported", note: "an imported chat that opens with the assistant: only user text names it",
              storedTitle: nil, messages: [s("You are helpful."), a("Hi! How can I help?"), u("plan a picnic")],
              expected: "plan a picnic"),
        .init(name: "normal-chat", note: "unchanged from 1.1.1: the first message",
              storedTitle: nil, messages: [u("What should I see?"), a("The castle.")],
              expected: "What should I see?"),
        .init(name: "stored-title-wins", note: "a non-empty stored title (imported near.ai chats) wins, unchanged",
              storedTitle: "Two days in Lisbon", messages: [u("What should I see?"), a("The castle.")],
              expected: "Two days in Lisbon"),
        .init(name: "whitespace-stored-title-image-first", note: "a whitespace title and an image first: the later text",
              storedTitle: "  \n", messages: [u(""), u("and this one?")],
              expected: "and this one?"),
        .init(name: "padded-user-text", note: "the title is the text trimmed, inner newlines kept",
              storedTitle: nil, messages: [u("\n  first line\nsecond line  \n")],
              expected: "first line\nsecond line"),
        .init(name: "no-user-message", note: "nothing from the user at all (an empty or assistant-only chat) is not an image",
              storedTitle: nil, messages: [a("Hello.")],
              expected: "untitled"),
        .init(name: "empty-chat", note: "no messages and no title",
              storedTitle: nil, messages: [],
              expected: "untitled"),
    ]

    static func rowTitle() -> RowTitleVectors {
        RowTitleVectors(rule: rule, harness: harness, cases: cases)
    }

    static func turns(_ c: RowTitleVectors.Case) -> [ThreadListTitle.Turn] {
        c.messages.map { (role: Role(rawValue: $0.role)!, content: $0.content) }
    }
}

struct ConformanceRowTitleTests {

    @Test(arguments: ConformanceRowTitleVectors.cases.indices)
    func everyCaseTitlesAsTheRuleSays(_ index: Int) {
        let c = ConformanceRowTitleVectors.cases[index]
        #expect(ThreadListTitle.text(title: c.storedTitle, messages: ConformanceRowTitleVectors.turns(c)) == c.expected,
                "\(c.name)")
    }

    @Test func noCaseIsBlank() {
        for c in ConformanceRowTitleVectors.cases {
            #expect(!c.expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(c.name)")
        }
    }

    @Test func itsKitVersion() {
        #expect(ConformanceVectors.kitVersion(for: "rowtitle") == "0.1.0")
    }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("rowtitle.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "rowtitle"), fixtureClass: "rowtitle",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceRowTitleVectors.rowTitle()))
        #expect(committed == fresh, "conformance/rowtitle.json is stale: run make conformance")
    }
}
