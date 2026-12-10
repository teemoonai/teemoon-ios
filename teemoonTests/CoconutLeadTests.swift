//
//  CoconutLeadTests.swift
//  teemoonTests
//
//  1.2.0: the poster's lead line, one to one with android CoconutLeadTest at
//  b8da5ec0. Which words become the big line, that they are the reply's own words unchanged, and that the lead is at
//  most 3 lines at the panel's width (first sentence; else up to the first clause break; else none; pm 2026-11-30).
//

import Foundation
import Testing
@testable import teemoon

struct CoconutLeadTests {
    private let bread = "Bread goes stale because its starch recrystallises as it cools and slowly loses moisture, a process called retrogradation. " +
        "Fridge temperatures speed that up."
    private let sentence = "Bread goes stale because its starch recrystallises as it cools and slowly loses moisture, a process called retrogradation."
    private let clause = "Bread goes stale because its starch recrystallises as it cools and slowly loses moisture,"

    @Test func theFirstSentenceOfTheFirstParagraph() throws {
        let s = try #require(CanLead.split("Mostly water, with some potassium. It has about 45 kcal a cup.\n\nMore here."))
        #expect(s.lead == "Mostly water, with some potassium.")
        #expect(s.rest == "It has about 45 kcal a cup.\n\nMore here.")
    }

    @Test func aNumbersFullStopDoesNotEndIt() {
        #expect(CanLead.split("It runs at 4.5 volts, give or take! Then more.")?.lead == "It runs at 4.5 volts, give or take!")
    }

    @Test func theFirstLineWhenItIsShorter() throws {
        let s = try #require(CanLead.split("Short answer: yes\nbecause the lease allows it. More text."))
        #expect(s.lead == "Short answer: yes")
        #expect(s.rest == "because the lease allows it. More text.")
    }

    @Test func aWholeReplyWithNoFullStopIsItsOwnLead() throws {
        let s = try #require(CanLead.split("sure, saturday works"))
        #expect(s.lead == "sure, saturday works")
        #expect(s.rest == "")
    }

    @Test func markupIsDroppedNotRewritten() {
        #expect(CanLead.split("Book the **10:40** train from `Santa Apolónia`, and see [the timetable](https://example.org).\n\nRest.")?.lead
                == "Book the 10:40 train from Santa Apolónia, and see the timetable.")
    }

    @Test func aReplyThatOpensWithAListOrHeadingHasNoLead() {
        for md in ["- one\n- two", "* one", "1. first", "# title\ntext", "> quote", "```\ncode\n```", "| a | b |"] {
            #expect(CanLead.split(md) == nil, "\(md)")
        }
    }

    // MARK: - at most 3 lines, measured

    @Test func aSentenceThatFitsIsTheLead() { #expect(CanLead.split(bread) { _ in true }?.lead == sentence) }

    @Test func aSentenceTooLongGivesItsFirstClauseKeepingTheComma() throws {
        let s = try #require(CanLead.split(bread) { $0.count <= clause.count })
        #expect(s.lead == clause)
        #expect(s.rest == "a process called retrogradation. Fridge temperatures speed that up.")
    }

    @Test func neitherFitsMeansNoLead() { #expect(CanLead.split(bread) { _ in false } == nil) }

    @Test func everyClauseBreakCounts() {
        for (text, lead) in [("Short part — then a much longer tail that runs on.\n\nMore.", "Short part —"),
                             ("Short part – then a much longer tail that runs on.", "Short part –"),
                             ("Short part - then a much longer tail that runs on.", "Short part -")] {
            #expect(CanLead.split(text) { $0.count <= lead.count }?.lead == lead, "\(text)")
        }
    }

    @Test func theWordsNeverChange() throws {
        let clauseCount = clause.count
        let fitsList: [(String) -> Bool] = [{ _ in true }, { $0.count <= clauseCount }]
        for fits in fitsList {
            let s = try #require(CanLead.split(bread, fits: fits))
            #expect((s.lead + " " + s.rest).trimmingCharacters(in: .whitespaces) == bread)
        }
    }

    /// pm's sentence, measured with the real face at the chat panel's width (a 402 pt phone less 2 × 24 for the columns
    /// and 2 × 10 for the panel's padding = 334 pt) at 1.0× and 2.0× the lead's size.
    @Test func pmsSentenceMeasuredAtEachScale() {
        ThemeFont.registerBundled()
        let poster = PosterStyle.can, width: CGFloat = 334
        for scale: CGFloat in [1, 2] {
            let size = 17 * poster.leadScale * scale
            let sentenceLines = PosterMeasure.lines(sentence, font: poster.font, size: size, width: width)
            let clauseLines = PosterMeasure.lines(clause, font: poster.font, size: size, width: width)
            let split = PosterMeasure.lead(bread, font: poster.font, size: size, width: width)
            print("LEAD \(scale)×: sentence \(sentenceLines) lines, clause \(clauseLines) lines -> \(split?.lead ?? "(no lead)")")
            let expected: String? = sentenceLines <= 3 ? sentence : clauseLines <= 3 ? clause : nil
            #expect(split?.lead == expected, "\(scale)×")
            #expect(sentenceLines > 1, "measured in the real face, not a zero-width fallback")
        }
    }

    // MARK: - while it streams (pm 2026-11-30; android CanLead.ready / Held at eb4e3d65)

    @Test func readyOnceTheFirstSentenceOrLineIsWhole() {
        #expect(!CanLead.ready(""))
        #expect(!CanLead.ready("It runs at 4."))
        #expect(!CanLead.ready("It runs at 4.5 volts"))
        #expect(CanLead.ready("It runs at 4.5 volts. "))
        #expect(CanLead.ready("Short answer: yes\n"))
        #expect(CanLead.ready("  Really? Yes"))
    }

    /// Every prefix the stream decides on holds the landed reply's lead, and its rest grows into the landed rest.
    @Test func aLeadDecidedMidStreamIsTheLandedLead() {
        let clauseCount = clause.count
        let fitsList: [(String) -> Bool] = [{ _ in true }, { $0.count <= clauseCount }, { _ in false }]
        let replies = [bread, "Mostly water, with some potassium. It has about 45 kcal a cup.\n\nMore here.",
                       "Short answer: yes\nbecause the lease allows it. More text.", "It runs at 4.5 volts, give or take! Then more.",
                       "Paris.\n\n- the capital\n- on the Seine", "1. first\n2. second", "  Book the **10:40** train. Then walk."]
        for full in replies {
            for fits in fitsList {
                let landed = CanLead.split(full, fits: fits)
                var held: CanLead.Held?
                for n in 1...full.count {
                    let prefix = String(full.prefix(n))
                    if held == nil, CanLead.ready(prefix) { held = CanLead.Held(prefix, split: CanLead.split(prefix, fits: fits)) }
                    guard let held else { continue }
                    #expect(held.holds(prefix), "\(full) at \(n)")
                    #expect(held.lead == landed?.lead, "\(full) at \(n)")
                    if let landed { #expect(landed.rest.hasPrefix(held.rest(of: prefix)), "\(full) at \(n)") }
                }
                #expect(held != nil, "\(full): decided before landing")
                if let held, let landed { #expect(held.rest(of: full) == landed.rest) }
            }
        }
    }

    @Test func aDifferentReplyInTheSamePlaceDecidesAgain() {
        let held = CanLead.Held("Yes. It is.", split: CanLead.split("Yes. It is."))
        #expect(held.holds("Yes. It is. And more"))
        #expect(!held.holds("No. Not today."))
        let none = CanLead.Held("- one\n", split: nil)
        #expect(none.holds("- one\n- two"))
        #expect(!none.holds("Sure. Here."))
    }

    /// A reply that never finishes a sentence decides at landing, as on android: the one case the lead appears late.
    @Test func aReplyWithNoSentenceEndDecidesOnlyAtLanding() {
        #expect(!CanLead.ready("sure, saturday works"))
        #expect(CanLead.split("sure, saturday works")?.lead == "sure, saturday works")
    }

    @Test func theStreamTakesThePanelItLandsOn() {
        let q1 = Message(role: .user, content: "a"), a1 = Message(role: .assistant, content: "b")
        let q2 = Message(role: .user, content: "c"), old = Message(role: .assistant, content: "d")
        #expect(CanPanelIndex.streaming([q1, a1, q2], superseded: []) == 1)
        #expect(CanPanelIndex.streaming([q1, a1, q2, old], superseded: [old.id]) == 1)
        #expect(CanPanelIndex.streaming([], superseded: []) == 0)
    }
}
