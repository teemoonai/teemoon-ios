//
//  CoconutV4TrustTests.swift
//  teemoonTests
//
//  1.2.0: the poster's trust rules, one to one with android CoconutV4TrustTest and
//  CoconutV3CaptionTest at b8da5ec0. The starburst shows only on a VERIFIED chip with no incident; the caption sits on
//  the banner only while verified or checking; the empty chat's verdict line follows the starburst; the fine print shows
//  only stats the reply has; in the banner's right end the peek never meets the starburst, the starburst is ≥56 pt, its
//  foot stays on the banner (never over the date cell) and clear of the trailing control. Also: the title is one colour.
//

import CoreGraphics
import Foundation
import Testing
@testable import teemoon

struct CoconutV4TrustTests {
    @Test func theStarburstShowsOnlyOnAVerifiedChat() {
        for mode in TrustChipMode.allCases {
            #expect(CanStamp.shows(mode, incidentOrange: false) == (mode == .verified), "\(mode)")
        }
        #expect(!CanStamp.shows(nil, incidentOrange: false))
        #expect(TrustChipMode.allCases.count == 8)
    }

    @Test func anIncidentHidesTheStarburstEvenWhenVerified() {
        for mode in TrustChipMode.allCases { #expect(!CanStamp.shows(mode, incidentOrange: true), "\(mode) with the incident's lock") }
    }

    @Test func onlyVerifiedAndCheckingSitInTheBanner() {
        for mode in TrustChipMode.allCases {
            #expect(CanCaption.inBanner(mode, incidentOrange: false) == (mode == .verified || mode == .verifying), "\(mode)")
        }
        for mode in TrustChipMode.allCases { #expect(!CanCaption.inBanner(mode, incidentOrange: true), "\(mode)") }
        #expect(!CanCaption.inBanner(nil, incidentOrange: false))
    }

    /// The can face's verdict line is the chip's own caption, only where the starburst would show.
    @Test func theFaceCaptionFollowsTheStarburst() {
        for mode in TrustChipMode.allCases {
            for incident in [false, true] {
                let line = CanFaceCaption.of(mode, incidentOrange: incident, label: "end-to-end encrypted")
                #expect((line != nil) == CanStamp.shows(mode, incidentOrange: incident), "\(mode) incident=\(incident)")
                if let line { #expect(line == "end-to-end encrypted") }
            }
        }
        #expect(CanFaceCaption.of(.verified, incidentOrange: false, label: nil) == nil)
    }

    /// The title block's verdict is the plain title's: a degraded or hard-failed session never reads verified.
    @Test func thePosterReadsThePlainTitlesVerdict() {
        #expect(PosterTrust.chipMode(state: .degraded, provider: nil, isHardFailure: false, hardwareUnconfirmedButSealed: false,
                                     mismatchCount: 0) != .verified)
        #expect(PosterTrust.chipMode(state: .degraded, provider: nil, isHardFailure: true, hardwareUnconfirmedButSealed: false,
                                     mismatchCount: 0) == .hardBlock)
        #expect(PosterTrust.chipMode(state: .ok, provider: nil, isHardFailure: false, hardwareUnconfirmedButSealed: false,
                                     mismatchCount: 1) == .mismatch)
        #expect(PosterTrust.chipMode(state: .verifying, provider: nil, isHardFailure: false, hardwareUnconfirmedButSealed: false,
                                     mismatchCount: 0) == .verifying)
    }

    @Test func theFinePrintShowsOnlyWhatTheReplyHas() {
        let utc = TimeZone(identifier: "UTC")!
        let ten = ISO8601DateFormatter().date(from: "2026-11-30T10:00:00Z")!
        #expect(CanFinePrint.of(generatingTime: 4.3, sources: 2, arrivedAt: ten, timeZone: utc) == "4.3 s · 2 sources · 10:00")
        #expect(CanFinePrint.of(generatingTime: nil, sources: 1, arrivedAt: nil, timeZone: utc) == "1 source")
        #expect(CanFinePrint.of(generatingTime: nil, sources: 0, arrivedAt: nil, timeZone: utc) == nil)
        #expect(CanFinePrint.of(generatingTime: 0, sources: 0, arrivedAt: Date(timeIntervalSince1970: 0), timeZone: utc) == nil)
    }

    @Test func theFactsAreTheChatsOwn() {
        let utc = TimeZone(identifier: "UTC")!
        let d = ISO8601DateFormatter().date(from: "2026-11-26T10:00:00Z")!
        #expect(CanFacts.date(d, timeZone: utc) == "26 nov")
        #expect(CanFacts.date(nil) == nil)
        #expect(CanFacts.left(replies: 1, hasMessages: true, place: "near.ai", date: "26 nov") == "1 reply · near.ai · 26 nov")
        #expect(CanFacts.left(replies: 3, hasMessages: true, place: nil, date: nil) == "3 replies")
        #expect(CanFacts.left(replies: 0, hasMessages: false, place: "Near.AI", date: nil) == "near.ai")
    }

    // MARK: - the banner's right end

    /// The starburst's word is never smaller than the cells strip's caption, and the starburst never under 56 pt.
    @Test func theStarburstsWordIsAtLeastTheCaptionsSize() {
        #expect(CanTitleLayout.stampText >= CanTitleLayout.captionText && CanTitleLayout.stamp >= 56)
    }

    /// At 1.0×, 1.5× and 2.0× text, a short and a long (wrapped) title, for every chip mode with and without the
    /// incident: the peek never meets the starburst; the starburst is ≥56 pt, its foot on the banner's foot (so never
    /// over the cells strip and its date cell), no higher than the controls row, and clear of the trailing control.
    @Test func thePeekNeverCoversTheStarburstOrTheDate() {
        let width: CGFloat = 390
        for scale: CGFloat in [1, 1.5, 2] {
            for banner in [44 * scale, 120 * scale] {     // one line; a wrapped long title
                for mode in TrustChipMode.allCases {
                    for incident in [false, true] {
                        let stamp = CanStamp.shows(mode, incidentOrange: incident)
                        let f = CanTitleLayout.frames(width: width, banner: banner, scale: scale, stamp: stamp)
                        let at = "\(scale)× banner \(banner) \(mode) incident=\(incident)"
                        #expect((f.stamp != nil) == stamp, "\(at)")
                        #expect(f.peek.maxY <= banner && f.peek.minY >= 0 && f.peek.height <= CanTitleLayout.peekMax, "\(at)")
                        #expect(f.peek.maxX <= width, "\(at)")
                        if let s = f.stamp {
                            #expect(!s.intersects(f.peek), "\(at): \(s) meets the peek \(f.peek)")
                            #expect(s.width >= CanTitleLayout.stampMin && s.width == s.height, "\(at)")
                            #expect(abs(s.maxY - banner) < 0.001, "\(at): the foot sits on the banner's foot")
                            #expect(s.minY >= -CanTitleLayout.controlsRow - 0.001, "\(at): never above the title block")
                            #expect(s.maxX <= width - CanTitleLayout.controlColumn + 0.001, "\(at): clear of the trailing control")
                        }
                    }
                }
            }
        }
    }

    @Test func theStarburstGrowsWithTheTextUpToItsRoom() {
        #expect(CanTitleLayout.stampSide(scale: 1, banner: 44) == 58)
        #expect(CanTitleLayout.stampSide(scale: 2, banner: 200) == 116)
        #expect(CanTitleLayout.stampSide(scale: 2, banner: 44) == 88)       // capped at the banner plus the controls row
        #expect(CanTitleLayout.stampSide(scale: 1, banner: 0) == 56)        // never below 56
    }

    // MARK: - the title

    @Test func theTitleShrinksBeforeItWraps() {
        // a fake face: 10 pt of width per point of size
        let short = CanTitleFit.fit(room: 300, max: 30, min: 20) { $0 * 10 }
        #expect(short == .init(size: 30, lineLimit: 1))
        let mid = CanTitleFit.fit(room: 250, max: 30, min: 20) { $0 * 10 }
        #expect(mid == .init(size: 25, lineLimit: 1))
        let atMin = CanTitleFit.fit(room: 200, max: 30, min: 20) { $0 * 10 }
        #expect(atMin == .init(size: 20, lineLimit: 1))
    }

    /// pm 2026-11-30: 30 pt down to 20 pt first, then at most 2 lines, then "…".
    @Test func pastTheSmallestSizeTheTitleWrapsToTwoLinesThenTruncates() {
        let long = CanTitleFit.fit(room: 150, max: 30, min: 20) { $0 * 10 }
        #expect(long == .init(size: 20, lineLimit: 2))
        let veryLong = CanTitleFit.fit(room: 20, max: 30, min: 20) { $0 * 10 }
        #expect(veryLong == .init(size: 20, lineLimit: 2))
    }

    /// the maintainer: "the coconut can doesnt color its characters like you do. Its not a rainbow effect". The poster's title is
    /// one colour (black on the yellow banner) in both appearances, and no place draws the can's word-art.
    @Test func theCoconutTitleIsOneColour() {
        let can = Themes.coconutCan
        #expect(can.poster == .can)
        #expect(can.poster?.title == PosterInk(fill: PosterStyle.yellow, ink: PosterStyle.black))
        for dark in [false, true] {
            for place in [TitlePlace.chat, .settings, .appearance, .chatsList, .trust] {
                #expect(WordArt.cycle(can, dark: dark, place: place).isEmpty, "dark=\(dark) \(place)")
            }
        }
        #expect(Themes.all.filter { $0.poster != nil }.map(\.id) == [.coconutCan])
        #expect(ThemeTokens.default.poster == nil, "opt-in: never the default")
    }

    @Test func thePosterSquaresEverything() {
        #expect(Themes.coconutCan.drawnShape.bubbleRadius == 0 && Themes.coconutCan.drawnShape.panelRadius == 0)
        #expect(Themes.mochi.drawnShape == Themes.mochi.shape)
    }

    /// Only the maintainer's approved lines (pm themes-1.1.md, WORDING GO 2026-11-30).
    @Test func thePostersLinesAreTheApprovedOnes() {
        let p = PosterStyle.can
        #expect(p.sideLine == "there is no teemoon server")
        #expect(p.faceClaims.map(\.text) == ["no account · no analytics", "chats are saved on this phone"])
        #expect(p.stampWord == "sealed")
    }

    /// The figure stands in the ground: its head never above the ground's top, so it never covers a claim line (the
    /// first iOS render put a 488 pt figure over "no account · no analytics" and "chats are saved on this phone").
    @Test func theFigureNeverRisesOverTheClaimLines() {
        for ground in stride(from: 0.0, through: 600.0, by: 25.0) {
            let h = CanTitleLayout.figureHeight(ground: ground)
            #expect(ground + CanTitleLayout.figureDrop - h >= 0, "ground \(ground): head above the ground's top")
            #expect(h <= CanTitleLayout.figure)
        }
        #expect(CanTitleLayout.figureHeight(ground: 400) == CanTitleLayout.figure)
    }
}
