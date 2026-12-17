//
//  ConformanceChatTitleVectors.swift
//  teemoonTests
//
//  Generated chat titles (docs/CHAT_TITLES.md; the maintainer 2026-11-30, pm features/chat-titles.md): the request's prompt, the
//  reply's sanitiser, when a request is sent and what a generated title may overwrite. Expected values are written by
//  hand from the rule.
//

import Foundation
import Testing
@testable import teemoon

struct ChatTitleVectors: Encodable {
    struct Prompt: Encodable {
        let system: String
        let maxTokens: Int
        let cut: Int
        let separator: String
        let imageOnly: String
        let examples: [PromptCase]
    }
    struct PromptCase: Encodable { let name: String; let firstUserText: String; let firstReply: String; let user: String }
    struct SanitiseCase: Encodable { let name: String; let reply: String; let title: String? }
    struct TriggerCase: Encodable {
        let name: String
        let turnEnd: String
        let completedReplies: Int
        let storedTitle: String?
        let source: String?
        let settingOn: Bool
        let sendClear: Bool
        let triedThisLaunch: Bool
        /// The thread's first reply completed this launch while the send was not clear.
        let owed: Bool
        let request: Bool
        /// Nothing is sent and the title is owed to the next clear complete reply.
        let owe: Bool
    }
    struct WriteCase: Encodable {
        let name: String
        let storedTitle: String?
        let source: String?
        let generated: String
        /// The stored title and source after; nil: unchanged.
        let resultTitle: String?
        let resultSource: String?
    }
    let rules: [String: String]
    let prompt: Prompt
    let sanitise: [SanitiseCase]
    let trigger: [TriggerCase]
    let write: [WriteCase]
}

enum ConformanceChatTitleVectors {
    static let rules: [String: String] = [
        "sanitise": "1) Drop <think>…</think>; a reply with no answer after it is no title (reasoning never becomes the title). 2) The first non-empty line, trimmed. 3) Drop a leading \"chat title:\", \"title:\" or \"subject:\" (any case), then leading #, -, *, > and spaces. 4) Trim surrounding \" ' “ ” ‘ ’ 「 」 « » ` * _ and whitespace. 5) Remove every scalar with the Unicode Emoji property above U+00FF, emoji modifiers, U+FE00–FE0F, U+200D and U+20E3. 6) Collapse whitespace to one space; drop trailing . ! ? : ; , … and spaces; trim step 4's set again. 7) Lowercase. 8) If it has no space and is longer than 60 characters: no title. 9) With spaces: the first 6 words; without: the first 20 characters. Then at most 60 characters: words up to the first that would pass 60. 10) No letter or digit, or exactly title / untitled / new chat / chat / image: no title.",
        "trigger": "Request a title only when the turn ended complete, it is the thread's first completed reply or its title is owed, the thread has no stored title text and no source (a title with no source reads as imported), the setting is on, the send policy would send without asking or blocking, and no title was tried for this thread since launch. When all of that holds but the send policy would ask or block, send nothing and owe the title (in memory, until relaunch): it is requested at the next complete reply whose send policy is clear, made from the first user text and the first reply.",
        "write": "A generated title is stored, with source generated, only when at write time the thread has no title text and no effective source. Otherwise nothing changes (manual and imported win, and so does an earlier generated title).",
        "prompt": "messages: [{system: prompt.system}, {user: firstUserText trimmed (\"[image]\" when empty), cut to prompt.cut characters, + prompt.separator + the first reply's answer with <think> removed, cut to prompt.cut characters}]. max_tokens prompt.maxTokens. No tools, no images, no user system prompt.",
    ]

    static func p(_ name: String, _ u: String, _ r: String, _ want: String) -> ChatTitleVectors.PromptCase {
        .init(name: name, firstUserText: u, firstReply: r, user: want)
    }
    static func s(_ name: String, _ reply: String, _ title: String?) -> ChatTitleVectors.SanitiseCase { .init(name: name, reply: reply, title: title) }

    static let promptCases = [
        p("text", "  two days in lisbon?  ", "Start in Alfama.", "two days in lisbon?\n\n---\n\nStart in Alfama."),
        p("image-only", "", "A red bicycle.", "[image]\n\n---\n\nA red bicycle."),
        p("reasoning-removed", "why is the sky blue", "<think>rayleigh</think>Rayleigh scattering.", "why is the sky blue\n\n---\n\nRayleigh scattering."),
        p("cut", String(repeating: "a", count: 1600), String(repeating: "b", count: 1600),
          String(repeating: "a", count: 1500) + "\n\n---\n\n" + String(repeating: "b", count: 1500)),
    ]

    static let sanitiseCases: [ChatTitleVectors.SanitiseCase] = [
        s("plain", "two days in lisbon", "two days in lisbon"),
        s("capitalised", "Two Days In Lisbon", "two days in lisbon"),
        s("quoted", "\"Lisbon Weekend Plan\"", "lisbon weekend plan"),
        s("label-and-period", "Title: Lisbon weekend plan.", "lisbon weekend plan"),
        s("chat-title-label", "CHAT TITLE: Lisbon weekend", "lisbon weekend"),
        s("heading", "## Lisbon weekend", "lisbon weekend"),
        s("list-mark", "- lisbon trip", "lisbon trip"),
        s("bold", "  **Lisbon weekend**  ", "lisbon weekend"),
        s("guillemets", "«Week-end à Lisbonne»", "week-end à lisbonne"),
        s("reasoning-then-title", "<think>the user wants lisbon</think>\nLisbon weekend", "lisbon weekend"),
        s("reasoning-only", "<think>still thinking about lisbon", nil),
        s("empty", "", nil),
        s("whitespace", "   \n  ", nil),
        s("flag-and-castle", "🇵🇹 Lisbon weekend 🏰", "lisbon weekend"),
        s("emoji-only", "😀😀", nil),
        s("keycap", "1️⃣ lisbon tips", "1 lisbon tips"),
        s("nine-words", "Planning a relaxed two day trip around Lisbon Portugal", "planning a relaxed two day trip"),
        s("cjk", "里斯本两日游", "里斯本两日游"),
        s("cjk-long", "关于里斯本两日游的详细行程安排和美食推荐以及交通", "关于里斯本两日游的详细行程安排和美食推荐"),
        s("url", "https://example.com/very/long/path/that/goes/on/and/on/forever/and/ever", nil),
        s("untitled", "Untitled", nil),
        s("new-chat", "New chat.", nil),
        s("first-line-only", "Lisbon weekend\nHere is why I chose this title.", "lisbon weekend"),
        s("bangs", "Lisbon weekend!!!", "lisbon weekend"),
        s("symbols-kept", "C++ vs Rust", "c++ vs rust"),
        s("digits", "1984", "1984"),
        s("punctuation-only", "...!!!", nil),
        s("sixty-cap", "supercalifragilistic expialidocious antidisestablishmentarianism pneumonoultramicroscopic word list",
          "supercalifragilistic expialidocious"),
    ]

    static func t(_ name: String, end: String = "complete", replies: Int = 1, title: String? = nil, source: String? = nil,
                  on: Bool = true, clear: Bool = true, tried: Bool = false, owed: Bool = false, _ request: Bool,
                  owe: Bool = false) -> ChatTitleVectors.TriggerCase {
        .init(name: name, turnEnd: end, completedReplies: replies, storedTitle: title, source: source, settingOn: on,
              sendClear: clear, triedThisLaunch: tried, owed: owed, request: request, owe: owe)
    }

    static let triggerCases = [
        t("first-reply", true),
        t("second-reply", replies: 2, false),
        t("failed", end: "failed", false),
        t("cancelled", end: "cancelled", false),
        t("imported-title-no-source", title: "Two days in Lisbon", false),
        t("manual", title: "my trip", source: "manual", false),
        t("manual-cleared", source: "manual", false),
        t("already-generated", title: "lisbon weekend", source: "generated", false),
        t("whitespace-title-no-source", title: "  ", true),
        t("setting-off", on: false, false),
        t("send-would-ask", clear: false, false, owe: true),
        t("tried-this-launch", tried: true, false),
        // Backlog #46 (the maintainer 2026-12-12): a first reply sent before verification settled owes its title.
        t("owed-next-clear-reply", replies: 2, owed: true, true),
        t("owed-still-not-clear", replies: 2, clear: false, owed: true, false, owe: true),
        t("owed-failed", end: "failed", replies: 2, owed: true, false),
        t("owed-cancelled", end: "cancelled", replies: 2, owed: true, false),
        t("owed-then-renamed", replies: 2, title: "my trip", source: "manual", owed: true, false),
        t("owed-setting-off", replies: 2, on: false, owed: true, false),
        t("not-clear-setting-off", on: false, clear: false, false),
        t("not-clear-failed", end: "failed", clear: false, false),
        t("second-reply-not-clear", replies: 2, clear: false, false),
    ]

    static func w(_ name: String, title: String?, source: String?, _ gen: String, _ rt: String?, _ rs: String?) -> ChatTitleVectors.WriteCase {
        .init(name: name, storedTitle: title, source: source, generated: gen, resultTitle: rt, resultSource: rs)
    }

    static let writeCases = [
        w("untitled-chat", title: nil, source: nil, "lisbon weekend", "lisbon weekend", "generated"),
        w("manual-wins", title: "my trip", source: "manual", "lisbon weekend", nil, nil),
        w("manual-cleared-wins", title: nil, source: "manual", "lisbon weekend", nil, nil),
        w("imported-wins", title: "Two days in Lisbon", source: "imported", "lisbon weekend", nil, nil),
        w("legacy-import-wins", title: "Two days in Lisbon", source: nil, "lisbon weekend", nil, nil),
        w("first-generated-stays", title: "lisbon weekend", source: "generated", "lisbon trip", nil, nil),
        w("empty-title-no-source", title: "", source: nil, "lisbon weekend", "lisbon weekend", "generated"),
    ]

    static func chatTitles() -> ChatTitleVectors {
        .init(rules: rules,
              prompt: .init(system: ChatTitlePrompt.system, maxTokens: ChatTitlePrompt.maxTokens, cut: ChatTitlePrompt.cut,
                            separator: ChatTitlePrompt.separator, imageOnly: ChatTitlePrompt.imageOnly, examples: promptCases),
              sanitise: sanitiseCases, trigger: triggerCases, write: writeCases)
    }
}

struct ConformanceChatTitleTests {
    @Test(arguments: ConformanceChatTitleVectors.sanitiseCases.indices)
    func everyReplySanitisesAsTheRuleSays(_ i: Int) {
        let c = ConformanceChatTitleVectors.sanitiseCases[i]
        #expect(ChatTitleSanitiser.title(from: c.reply) == c.title, "\(c.name)")
    }

    @Test(arguments: ConformanceChatTitleVectors.promptCases.indices)
    func thePromptIsShapedAsTheRuleSays(_ i: Int) {
        let c = ConformanceChatTitleVectors.promptCases[i]
        #expect(ChatTitlePrompt.user(firstUserText: c.firstUserText, firstReply: c.firstReply) == c.user, "\(c.name)")
    }

    @Test(arguments: ConformanceChatTitleVectors.triggerCases.indices)
    func everyTriggerCaseDecidesAsTheRuleSays(_ i: Int) {
        let c = ConformanceChatTitleVectors.triggerCases[i]
        let state = ChatTitleTrigger.State(turnEnd: .init(rawValue: c.turnEnd)!, completedReplies: c.completedReplies,
                                           storedTitle: c.storedTitle, source: c.source.flatMap(ChatTitleSource.init(rawValue:)),
                                           settingOn: c.settingOn, sendClear: c.sendClear, triedThisLaunch: c.triedThisLaunch,
                                           owed: c.owed)
        #expect(ChatTitleTrigger.shouldRequest(state) == c.request, "\(c.name)")
        #expect(ChatTitleTrigger.shouldOwe(state) == c.owe, "\(c.name): owe")
        #expect(!(c.request && c.owe), "\(c.name): a title is never both sent and owed")
    }

    @Test(arguments: ConformanceChatTitleVectors.writeCases.indices)
    func everyWriteCaseStoresAsTheRuleSays(_ i: Int) {
        let c = ConformanceChatTitleVectors.writeCases[i]
        let r = ChatTitleWrite.apply(generated: c.generated, storedTitle: c.storedTitle,
                                     source: c.source.flatMap(ChatTitleSource.init(rawValue:)))
        #expect(r?.title == c.resultTitle && r?.source.rawValue == c.resultSource, "\(c.name)")
    }

    @Test func itsKitVersion() { #expect(ConformanceVectors.kitVersion(for: "chattitles") == "0.2.0") }

    @Test func theCommittedFixtureMatchesTheTable() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let url = ConformanceEmitTests.outputDirectory().appendingPathComponent("chattitles.json")
        let committed = try Data(contentsOf: url)
        let fresh = try ConformanceEncoder.encode(ConformanceDocument(
            kitVersion: ConformanceVectors.kitVersion(for: "chattitles"), fixtureClass: "chattitles",
            sourceOfTruth: "teemoon-ios", vectors: ConformanceChatTitleVectors.chatTitles()))
        #expect(committed == fresh, "conformance/chattitles.json is stale: run make conformance")
    }
}
