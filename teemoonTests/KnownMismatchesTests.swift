//
//  KnownMismatchesTests.swift
//  teemoonTests
//
//  . Audit F1 (round 2): a block on a running-file or recipe mismatch was dropped at every record
//  refresh until GitHub answered again, and a `.fetchFailed` after a refresh forgot a recipe mismatch for good.
//  Round 3 audits (iOS F5, Android L3): the first rule could never end on a real log (more than ten sources are
//  never all read), and a record with no quote could end a mismatch found under a hardware-bound log.
//  Rule (the maintainer's call, 2026-12-16): a known mismatch ends only by evidence as strong as the finding: (a) that same file,
//  fetched now, matches; or (b) no log names it any more, no fetched row mismatches, and the logs are at least as
//  strongly bound as the one that found it. Rows past the pair cap neither end nor create a block.
//  UnboundRunningGateTests runs the rule through the session's tasks; this is the type's table.
//

import Foundation
import Testing
@testable import teemoon

@Suite("A known mismatch leaves only by evidence as strong as the finding")
struct KnownMismatchesTests {
    static func source(_ file: String) -> ActionLogReading.Source {
        .init(commit: String(repeating: "a1", count: 20), file: file, fileSHA256: "s")
    }
    static func row(_ file: String, _ outcome: RunningPairCheck.Outcome, bound: Bool = true) -> TrustScope.RunningRow {
        var row = TrustScope.RunningRow(service: .init(service: "proxy", source: source(file), tag: nil, since: nil), outcome: outcome)
        row.logConfirmed = bound
        return row
    }

    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func whileTheLogNamesItOnlyAMatchRemovesIt() {
        var known = KnownMismatches()
        known.settle([Self.row("a.yaml", .mismatch), Self.row("b.yaml", .verified)], everyLogSeen: true)
        #expect(known.hasRunning)
        // GitHub unreachable, a 404, past the cap: each leaves it known.
        for outcome in [RunningPairCheck.Outcome.inconclusive, .unpublished, .notFetched] {
            known.settle([Self.row("a.yaml", outcome), Self.row("b.yaml", .verified)], everyLogSeen: true)
            #expect(known.hasRunning, "\(outcome) cleared a known mismatch")
        }
        known.settle([], everyLogSeen: true)
        #expect(known.hasRunning, "a comparison with no rows is not a log that stopped naming it")
        known.settle([Self.row("a.yaml", .mismatch)], everyLogSeen: true)
        #expect(known.hasRunning)
        known.settle([Self.row("a.yaml", .verified), Self.row("b.yaml", .inconclusive)], everyLogSeen: true)
        #expect(!known.hasRunning, "the file itself now matches")
    }

    /// iOS F5: a real log names more than ten sources, so some rows are always past the cap. They neither end nor
    /// create a block: eleven sources, the known file gone from the log, one row not fetched.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func rowsPastTheCapNeitherEndNorCreateABlock() {
        let ten = (0..<10).map { Self.row("f\($0).yaml", .verified) }
        var known = KnownMismatches()
        known.settle(ten + [Self.row("f10.yaml", .notFetched)], everyLogSeen: true)
        #expect(!known.hasRunning, "a row past the cap created a block")
        known.note([Self.row("gone.yaml", .mismatch)])
        known.settle(ten + [Self.row("f10.yaml", .notFetched)], everyLogSeen: true)
        #expect(!known.hasRunning, "the log no longer names it and nothing fetched mismatches: a row past the cap kept the block")
        // Still named, but past the cap this time: unread is not a match.
        known.note([Self.row("f10.yaml", .mismatch)])
        known.settle(ten + [Self.row("f10.yaml", .notFetched)], everyLogSeen: true)
        #expect(known.hasRunning, "a row past the cap ended a block on that very file")
    }

    /// The log stopped naming it, but another fetched file mismatches: nothing ends.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aLogThatNoLongerNamesItEndsItOnlyWhenNothingFetchedMismatches() {
        var known = KnownMismatches()
        known.note([Self.row("a.yaml", .mismatch)])
        known.settle([Self.row("b.yaml", .mismatch), Self.row("c.yaml", .verified)], everyLogSeen: true)
        #expect(known.hasRunning)
        known.settle([Self.row("b.yaml", .verified), Self.row("c.yaml", .verified)], everyLogSeen: true)
        #expect(!known.hasRunning)
    }

    /// Android L3: a record with no quote never ends a mismatch found under a hardware-bound log.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aWeakerLogNeverEndsAMismatchFoundUnderABoundOne() {
        var known = KnownMismatches()
        known.note([Self.row("a.yaml", .mismatch, bound: true)])
        known.settle([Self.row("b.yaml", .verified, bound: false)], everyLogSeen: true)
        #expect(known.hasRunning, "an unbound log that doesn't name the file ended a bound log's finding")
        known.settle([Self.row("b.yaml", .verified, bound: true), Self.row("c.yaml", .verified, bound: false)], everyLogSeen: true)
        #expect(known.hasRunning, "one unbound log among them is still weaker")
        // The same file fetched and matching is proof whatever the log.
        known.settle([Self.row("a.yaml", .verified, bound: false)], everyLogSeen: true)
        #expect(!known.hasRunning)
        // Found under an unbound log: an unbound log that no longer names it is as strong.
        known.note([Self.row("a.yaml", .mismatch, bound: false)])
        known.settle([Self.row("b.yaml", .verified, bound: false)], everyLogSeen: true)
        #expect(!known.hasRunning)
    }

    /// The Mac's probe on round 3: when a log was skipped (the enclave list failed to load), "no log names it" proves
    /// nothing. Only the file itself matching ends it.
    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func rowsThatAreNotEveryLogNeverEndItByNotNamingIt() {
        var known = KnownMismatches()
        known.note([Self.row("a.yaml", .mismatch, bound: false)])
        known.settle([Self.row("b.yaml", .verified)], everyLogSeen: false)
        #expect(known.hasRunning, "rows from only some logs ended a mismatch by not naming it")
        known.settle([Self.row("a.yaml", .verified)], everyLogSeen: false)
        #expect(!known.hasRunning, "the file itself matches: that is proof whatever was skipped")
    }

    /// protects: one unbound-log rule on both platforms (the maintainer's ).
    @Test func aFetchFailureNeverForgetsARecipeMismatch() {
        var known = KnownMismatches()
        known.settleRecipe(.hashMismatch)
        #expect(known.recipe)
        known.settleRecipe(.fetchFailed)
        known.settleRecipe(nil)
        #expect(known.recipe, "a fetch failure or no verdict forgot the recipe mismatch")
        known.settleRecipe(.verified)
        #expect(!known.recipe)
    }
}
