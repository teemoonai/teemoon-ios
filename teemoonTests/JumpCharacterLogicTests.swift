//
//  JumpCharacterLogicTests.swift
//  teemoonTests
//
//  The jump character as data and pure motion (android JumpCharacterLogicTest at a dev commit): a mascot theme's character
//  is its mascot; it idles at all times and beckons (motion only) while the jump is available (the maintainer 2026-12-02 via review,
//  "Original idle everywhere", "Keep the original face"); every tap reacts and jumps to the latest message (2026-12-20,
//  matching Android), a hold opens the theme row; Reduce Motion holds a still cue; VoiceOver offers "jump to latest" only
//  while scrolled up and at the end its activation opens and closes the row; no reaction
//  goes below the edge it stands on; the switch saves as the appearance page does (the long press's row: ThemeRowPickerTests).
//  The screen is JumpCharacterChatTests's.
//

import Foundation
import SwiftUI
import Testing
@testable import teemoon

@MainActor
struct JumpCharacterLogicTests {
    private let samples = (0...200).map { CGFloat($0) / 200 }

    // MARK: - data

    /// Every theme's character and reaction (android line/112: 980df11d; the round-2 cute themes 6e60748d, kit 0.2.0
    /// proposal "Round 2"); every reaction is a shipping theme's, and the mascots are 62.
    @Test func eachThemesCharacterAndReaction() {
        let reactions = Dictionary(uniqueKeysWithValues: Themes.all.compactMap { t in t.jumpCharacter.map { (t.id.rawValue, "\($0.reaction)") } })
        #expect(reactions == ["teemoon": "tipAndDrop", "mochi": "squishHop", "napCat": "wakeHopPat", "pond": "leap",
                              "slowSloth": "slowSway", "axolotl": "wiggle", "shiba": "earFlickHop"])
        #expect(Set(reactions.values) == Set(JumpReaction.allCases.map { "\($0)" }), "a reaction no theme plays")
        let assets = Dictionary(uniqueKeysWithValues: Themes.all.compactMap { t in t.mascot.map { (t.id.rawValue, [$0.asset] + ($0.part.map { [$0] } ?? [])) } })
        #expect(assets == ["mochi": ["ThemeMascotMochi"], "napCat": ["ThemeMascotNapCat"], "pond": ["JumpPond"],
                           "slowSloth": ["JumpSlowSloth"], "axolotl": ["JumpAxolotl"], "shiba": ["JumpShiba", "JumpShibaEars"]])
        for t in Themes.all where t.mascot != nil { #expect(t.mascot?.peek == 62, "\(t.id.label)") }
    }

    /// A part the reaction poses moves in it (the shiba's ears), and a drawn-twice part covers its drawing at rest: shown,
    /// unmoved.
    @Test func everyPartMovesInItsReaction() {
        for t in Themes.all { guard let c = t.jumpCharacter, c.part != nil else { continue }
            let poses = samples.map { JumpReactions.pose(c.reaction, $0) }
            #expect(poses.contains { $0.partDy != 0 || $0.partAlpha != JumpReactions.rest(c.reaction).partAlpha || $0.partScale != 1 },
                    "\(t.id.label): the part never moves")
            #expect(JumpReactions.rest(c.reaction) == JumpPose(), "\(t.id.label): the part is not at rest")
        }
    }

    /// The tap area covers the drawing in every pose it stands in: rest, the idle bob's peak (6 pt up), the beckon's hop
    /// over it and Reduce
    /// Motion's cue (lifted 12% and leaning 8 degrees). Android missed both (the bob's peak, the cue's lean and lift).
    @Test(arguments: Themes.all.compactMap(\.jumpCharacter))
    func theTapAreaCoversEveryStandingPose(_ m: ThemeMascot) {
        for size: CGFloat in [40, 44, 62, 96] {
            let target = JumpCharacterGeometry.target(size), height = JumpCharacterGeometry.height(size, m)
            let area = JumpCharacterGeometry.hitArea(size: size, character: m)
            #expect(area.contains(CGRect(x: 0, y: 0, width: target, height: height)), "\(size): the target")
            for kind in JumpReaction.allCases {
                let poses = [("rest", JumpReactions.rest(kind), CGFloat(0)),
                             ("bob peak", JumpReactions.rest(kind), -2 * MascotMotion.bob),
                             ("beckon top", JumpReactions.beckon(kind, 0.1), -2 * MascotMotion.bob),
                             ("cue", JumpReactions.cue(kind), CGFloat(0))]
                for (name, pose, bob) in poses {
                    let drawn = JumpCharacterGeometry.drawn(pose, size: size, character: m, bob: bob)
                    #expect(area.insetBy(dx: -0.01, dy: -0.01).contains(drawn), "\(size) \(kind) \(name): drawn \(drawn), area \(area)")
                }
            }
        }
        // the poses do leave the bare target, so the check above is not vacuous
        let bare = CGRect(x: 0, y: 0, width: 62, height: 62)
        let stander = ThemeMascot(asset: "JumpMoon", reaction: .squishHop, seat: .stand)
        #expect(JumpCharacterGeometry.drawn(JumpReactions.rest(.squishHop), size: 62, character: stander, bob: -6).minY == -6)
        let cue = JumpCharacterGeometry.drawn(JumpReactions.cue(.squishHop), size: 62, character: stander)
        #expect(!bare.contains(cue) && cue.minX < -8 && cue.minY < -11, "cue \(cue)")
    }

    /// One touch: a quick release is the tap; a hold opens the row and its release is the row's, never a tap; a touch
    /// that travels before the hold is neither.
    @Test func aPressIsATapOrAHold() {
        let t0 = Date(timeIntervalSince1970: 0), o = CGPoint(x: 100, y: 100)
        var tap = JumpPress(start: t0, origin: o)
        tap.moved(to: CGPoint(x: 104, y: 103))
        let tapHeld = tap.held(at: t0.addingTimeInterval(0.18))
        #expect(!tapHeld)
        #expect(tap.released(at: t0.addingTimeInterval(0.15)) == .tap)

        var hold = JumpPress(start: t0, origin: o)
        let opens = hold.held(at: t0.addingTimeInterval(JumpPress.hold + 0.001)), again = hold.held(at: t0.addingTimeInterval(1))
        #expect(opens && !again, "the row opens once, at the hold")
        hold.moved(to: CGPoint(x: 200, y: 100))
        #expect(hold.released(at: t0.addingTimeInterval(2)) == .row)

        var swipe = JumpPress(start: t0, origin: o)
        swipe.moved(to: CGPoint(x: 100, y: 120))
        let swipeHeld = swipe.held(at: t0.addingTimeInterval(1))
        #expect(!swipeHeld)
        #expect(swipe.released(at: t0.addingTimeInterval(0.1)) == .nothing)

        // a scroll that starts on the character: 12 pt in its first 0.1 s (a slow flick is ~120 pt/s) never opens the row
        var scroll = JumpPress(start: t0, origin: o)
        scroll.moved(to: CGPoint(x: 101, y: 88))
        let scrollHeld = scroll.held(at: t0.addingTimeInterval(JumpPress.hold))
        #expect(!scrollHeld, "a scroll starting on the character opened the row")
        #expect(scroll.released(at: t0.addingTimeInterval(0.3)) == .nothing)

        let late = JumpPress(start: t0, origin: o)
        #expect(late.released(at: t0.addingTimeInterval(0.6)) == .nothing, "a release after the hold's moment is no tap")
    }

    /// A short window (landscape) shrinks a character, never under 44; one smaller than the tap target keeps its own size.
    @Test func aSmallCharacterKeepsItsOwnSize() {
        #expect(MascotPlacement.fit(band: 100, size: 40) == 40)
        #expect(MascotPlacement.fit(band: 100, size: 62) == 44)
        #expect(MascotPlacement.fit(band: 1000, size: 96) == 96)
    }

    /// Data, not code: the character's code names no theme, and draws no chevron or badge (the maintainer 2026-12-01: "there's
    /// also a chevron visible on the android next to the character that shouldnt be there").
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func theCharacterNamesNoThemeAndDrawsNoChevron() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for file in ["teemoon/Settings/JumpCharacter.swift", "teemoon/Views/Chat/JumpCharacterView.swift"] {
            let src = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let code = src.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            #expect(code.range(of: #"ThemeID\.[a-z]|Themes\.(teemoon|mochi|napCat|pond|slowSloth|axolotl|shiba)|isDefault"#,
                               options: .regularExpression) == nil, "\(file) names a theme")
            #expect(code.range(of: #"JumpChevron|chevron|Badge"#, options: .regularExpression) == nil, "\(file) draws a chevron")
        }
    }

    // MARK: - the beckon (the maintainer 2026-12-01)

    @Test func itBeckonsOnlyWhileTheJumpIsAvailable() {
        #expect(JumpBeckon.of(jumpAvailable: false, reduceMotion: false) == .none)
        #expect(JumpBeckon.of(jumpAvailable: true, reduceMotion: false) == .moving)
    }

    @Test func reduceMotionHoldsAStillCueInsteadOfTheBeckon() {
        #expect(JumpBeckon.of(jumpAvailable: true, reduceMotion: true) == .still)
        #expect(JumpBeckon.of(jumpAvailable: false, reduceMotion: true) == .none)
    }

    private func bobs(_ m: JumpCharacterModel, _ t0: Date, reduceMotion: Bool = false) -> [CGFloat] {
        stride(from: 0.0, through: MascotMotion.period, by: 0.05).map { m.bob(at: t0.addingTimeInterval($0), since: t0, reduceMotion: reduceMotion) }
    }

    private func poses(_ m: JumpCharacterModel, _ kind: JumpReaction, _ t0: Date, reduceMotion: Bool = false) -> [JumpPose] {
        stride(from: 0.0, through: MascotMotion.period, by: 0.02).map {
            m.pose(kind, at: t0.addingTimeInterval($0), since: t0, reduceMotion: reduceMotion)
        }
    }

    /// The maintainer 2026-12-02 via review, "Original idle everywhere" (superseding 2026-12-01's "still at the bottom"): at the bottom
    /// the first version's idle runs, the ±3 pt bob over 2.4 s (ThemeMascotView before an earlier commit), lifted to 0…−6 pt so the
    /// foot never goes below the edge; its first frame is the seat itself. Nothing else moves: the pose is rest.
    @Test func atTheBottomTheOriginalIdleRuns() {
        let m = JumpCharacterModel()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(JumpCharacterMotion.idles(reduceMotion: false))
        let b = bobs(m, t0)
        #expect(b.first == 0, "the idle starts on the seat")
        #expect(b.contains { $0 < -2 * MascotMotion.bob + 0.1 }, "at the bottom the idle reaches its peak: \(b.min()!)")
        #expect(b.allSatisfy { $0 <= 0 && $0 >= -2 * MascotMotion.bob - 1e-9 }, "the idle only rises")
        for k in JumpReaction.allCases { #expect(poses(m, k, t0).allSatisfy { $0 == JumpReactions.rest(k) }, "\(k): at the bottom only the bob moves") }
        // after the jump the beckon goes and the idle stays
        m.jumpAvailable = true; m.jumpAvailable = false
        #expect(bobs(m, t0) == b)
    }

    /// Scrolled up the idle keeps running and the beckon ADDS motion: the whole character hops up off its seat, never
    /// below it. Motion only: every beckon frame is rest moved up ("Keep the original face").
    @Test func scrolledUpTheBeckonAddsMotionOnly() {
        let m = JumpCharacterModel()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        m.jumpAvailable = true
        #expect(bobs(m, t0).contains { $0 < -2 * MascotMotion.bob + 0.1 }, "scrolled up the idle still runs")
        for k in JumpReaction.allCases {
            let ps = poses(m, k, t0)
            #expect(ps.contains { $0.dy < -0.05 }, "\(k): scrolled up the beckon adds no motion")
            for q in ps {
                #expect(q.dy <= 0, "\(k): the beckon goes below the seat (\(q.dy))")
                var r = q; r.dy = 0
                #expect(r == JumpReactions.rest(k), "\(k): the beckon is more than motion: \(q)")
            }
        }
    }

    /// "Keep the original face": the view draws the character's own asset (and its part) in every state; nothing picks
    /// another drawing for the bottom, the beckon, the cue or a reaction.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func theFaceIsTheCharactersOwnInEveryState() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let code = try String(contentsOf: root.appendingPathComponent("teemoon/Views/Chat/JumpCharacterView.swift"), encoding: .utf8)
        let drawn = code.matches(of: /drawing\(([^)]*)\)/).map { String($0.1) }.filter { $0 != "_ name: String" }
        #expect(Set(drawn) == ["character.asset", "part"], "drawings: \(drawn)")
        // drawing(_:) only picks the asset's bitmap or the asset itself (JumpArtRaster), never another face
        let images = code.matches(of: /Image\(([^)]*)\)/).map { String($0.1) }
        #expect(Set(images) == ["uiImage: bitmap", "name"], "images drawn: \(images)")
        #expect(code.contains("if let part = character.part"), "the part is the character's own")
    }

    /// Reduce Motion: no idle, no beckon; scrolled up the still cue, at the bottom rest.
    @Test func reduceMotionIsStill() {
        let m = JumpCharacterModel()
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        #expect(!JumpCharacterMotion.idles(reduceMotion: true))
        #expect(bobs(m, t0, reduceMotion: true).allSatisfy { $0 == 0 }, "at the bottom it idles under Reduce Motion")
        #expect(poses(m, .squishHop, t0, reduceMotion: true).allSatisfy { $0 == JumpReactions.rest(.squishHop) })
        m.jumpAvailable = true
        #expect(bobs(m, t0, reduceMotion: true).allSatisfy { $0 == 0 }, "scrolled up it moves under Reduce Motion")
        #expect(poses(m, .squishHop, t0, reduceMotion: true).allSatisfy { $0 == JumpReactions.cue(.squishHop) })
        m.jumpAvailable = false
        #expect(m.pose(.squishHop, at: t0, since: t0, reduceMotion: true) == JumpReactions.rest(.squishHop))
    }

    /// Reduce Motion's cue: a static pose that stands up a little and leans, never below the edge.
    @Test func theStillCueStandsUpALittle() {
        for k in JumpReaction.allCases {
            let c = JumpReactions.cue(k)
            #expect(c != JumpReactions.rest(k) && c.moves)
            #expect(c.dy < 0 && c.dy >= -0.15 && abs(c.rotation) <= 10)
            #expect(c.scaleX == 1 && c.scaleY == 1)
        }
    }

    // MARK: - the tap

    /// Every tap reacts and jumps (2026-12-20, the maintainer's "the click char to scroll down to last message"): at
    /// the end the transcript's jump lands where it is and resumes the follow; scrolled up, it brings the end back.
    @Test func everyTapReactsAndJumps() {
        let m = JumpCharacterModel()
        var jumps = 0
        m.performJump = { jumps += 1 }
        let t0 = Date()
        m.tap(reduceMotion: false, now: t0)
        #expect(jumps == 1, "at the end a tap still jumps (and resumes the follow)")
        #expect(m.isReacting(at: t0.addingTimeInterval(0.3)))
        #expect(m.pose(.squishHop, at: t0.addingTimeInterval(0.3), since: t0, reduceMotion: false).moves)
        #expect(!m.isReacting(at: t0.addingTimeInterval(0.61)))
        m.jumpAvailable = true
        m.tap(reduceMotion: false, now: t0)
        #expect(jumps == 2)
    }

    /// A 402 pt screen with the row's layout, the panel's top edge at 700.
    private let rowLayout = ThemeRowLayout(width: 370, panelMinX: 16, screenWidth: 402,
                                           characters: Themes.shown.compactMap(\.jumpCharacter),
                                           homeSizes: Themes.shown.compactMap { $0.jumpCharacter?.peek }, panelMinY: 700)

    /// A model with the row's layout (a row could open), `jumpAvailable` as given, and the jumps it took.
    private func rowModel(jumpAvailable: Bool) -> (JumpCharacterModel, () -> Int) {
        let m = JumpCharacterModel()
        m.rowLayout = rowLayout
        m.jumpAvailable = jumpAvailable
        var jumps = 0
        m.performJump = { jumps += 1 }
        return (m, { jumps })
    }

    private func rowSettings(_ suite: String) -> AppSettings {
        UserDefaults().removePersistentDomain(forName: suite)
        let s = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        s.appTheme = .teemoon
        return s
    }

    /// At the end (the jump not available) a tap jumps and plays the reaction; it opens no row (it did up to an earlier commit).
    @Test func aTapAtTheEndJumpsAndOpensNoRow() {
        let (m, jumps) = rowModel(jumpAvailable: false)
        let s = rowSettings("jump-logic-tap-end")
        let t0 = Date()
        let r = m.tapCharacter(current: .teemoon, character: rowLayout.characters[0], reduceMotion: false, now: t0,
                               switcher: ThemeSwitcher(settings: s))
        #expect(r == .jumped)
        #expect(jumps() == 1, "the tap at the end did not take the jump")
        #expect(m.row == nil && !m.stickyRowOpen, "the tap opened the theme row")
        #expect(m.isReacting(at: t0.addingTimeInterval(0.3)), "the character's reaction")
    }

    /// A little way up, short of the jump's threshold, `jumpAvailable` is still false: the tap jumps back to the end
    /// (the landing: JumpToLatestTranscriptTests.testATapALittleWayUpBelowTheThresholdLandsTheEnd).
    @Test func aTapALittleWayUpBelowTheThresholdJumpsBack() {
        let (m, jumps) = rowModel(jumpAvailable: false)
        let s = rowSettings("jump-logic-tap-little")
        let r = m.tapCharacter(current: .teemoon, character: rowLayout.characters[0], reduceMotion: false, now: Date(),
                               switcher: ThemeSwitcher(settings: s))
        #expect(r == .jumped && jumps() == 1, "below the threshold the tap did not jump back")
        #expect(m.row == nil)
    }

    @Test func aTapFarUpJumps() {
        let (m, jumps) = rowModel(jumpAvailable: true)
        let s = rowSettings("jump-logic-tap-far")
        let r = m.tapCharacter(current: .teemoon, character: rowLayout.characters[0], reduceMotion: false, now: Date(),
                               switcher: ThemeSwitcher(settings: s))
        #expect(r == .jumped && jumps() == 1)
        #expect(m.row == nil)
    }

    /// The hold is the row's only touch: it opens under the finger, at the end or scrolled up, and takes no jump.
    @Test func aHoldOpensTheRow() throws {
        for available in [false, true] {
            let (m, jumps) = rowModel(jumpAvailable: available)
            let s = rowSettings("jump-logic-hold")
            let t0 = Date(timeIntervalSinceReferenceDate: 0)
            let o = CGPoint(x: 16 + rowLayout.homeX(0), y: 680)
            var tracker = JumpTouchTracker()
            _ = tracker.began(at: o, time: t0)
            let due = tracker.holdDue(at: t0.addingTimeInterval(JumpPress.hold))
            let e = try #require(due, "the hold came no event")
            _ = m.touch(e, current: .teemoon, character: rowLayout.characters[0], reduceMotion: false, edgeY: 700,
                        composerTakesBelow: true, switcher: ThemeSwitcher(settings: s), now: t0.addingTimeInterval(JumpPress.hold))
            #expect(m.row != nil, "the hold did not open the row (jump available: \(available))")
            #expect(!m.stickyRowOpen, "a held row is the finger's, not sticky")
            #expect(jumps() == 0)
        }
    }

    /// VoiceOver (as Android's TalkBack): at the end the activation opens the row, sticky, and a second activation closes
    /// it, so the row stays reachable without a hold; scrolled up the activation jumps.
    @Test func voiceOverAtTheEndOpensTheRowAndAgainClosesIt() {
        let (m, jumps) = rowModel(jumpAvailable: false)
        let s = rowSettings("jump-logic-voiceover-end")
        let t0 = Date()
        let r = m.activateForVoiceOver(current: .teemoon, character: rowLayout.characters[0], reduceMotion: false, now: t0,
                                       switcher: ThemeSwitcher(settings: s))
        #expect(r == .openedRow)
        #expect(m.row != nil && m.stickyRowOpen)
        #expect(jumps() == 0)
        let r2 = m.activateForVoiceOver(current: .teemoon, character: rowLayout.characters[0], reduceMotion: false,
                                        now: t0.addingTimeInterval(2), switcher: ThemeSwitcher(settings: s))
        #expect(r2 == .closedRow && !m.stickyRowOpen)
        #expect(s.appTheme == .teemoon && jumps() == 0)
    }

    @Test func voiceOverScrolledUpJumps() {
        let (m, jumps) = rowModel(jumpAvailable: true)
        let s = rowSettings("jump-logic-voiceover-up")
        let r = m.activateForVoiceOver(current: .teemoon, character: rowLayout.characters[0], reduceMotion: false,
                                       now: Date(), switcher: ThemeSwitcher(settings: s))
        #expect(r == .jumped && jumps() == 1 && m.row == nil)
    }

    /// A far jump holds the screen ~130–180 ms while it builds (JumpBuildAhead); the reaction must already be running
    /// when the jump starts, so the hold reads as the character answering, not as lag (2026-12-04).
    @Test func theReactionStartsBeforeTheJump() {
        let m = JumpCharacterModel()
        let t0 = Date()
        var reactingWhenJumped = false
        m.performJump = { reactingWhenJumped = m.isReacting(at: t0) }
        m.jumpAvailable = true
        m.tap(reduceMotion: false, now: t0)
        #expect(reactingWhenJumped, "the jump began before the character's reaction")
    }

    @Test func reduceMotionTheTapJumpsWithoutMoving() {
        let m = JumpCharacterModel()
        var jumps = 0
        m.performJump = { jumps += 1 }
        m.jumpAvailable = true
        let t0 = Date()
        m.tap(reduceMotion: true, now: t0)
        #expect(jumps == 1)
        #expect(!m.isReacting(at: t0.addingTimeInterval(0.1)))
    }

    // MARK: - VoiceOver

    /// "jump to latest" is the jump button's approved label (JumpToLatestCopy, 2026-11-27), reused; offered only while
    /// scrolled up. At the bottom the element reads the theme's approved name and activation opens the theme row
    /// (ThemeRowStickyTests).
    @Test func voiceOverOffersTheJumpOnlyWhenNotAtTheBottom() {
        #expect(JumpCharacterAccess.label(jumpAvailable: true, theme: .mochi) == JumpToLatestCopy.label)
        #expect(JumpCharacterAccess.activates(jumpAvailable: true))
        #expect(JumpCharacterAccess.label(jumpAvailable: false, theme: .mochi) == "mochi")
        #expect(JumpCharacterAccess.activates(jumpAvailable: false))
    }

    // MARK: - the poses

    @Test func everyReactionStartsAndEndsAtRestWithin600ms() {
        #expect(JumpCharacterMotion.reaction == 0.6)
        for k in JumpReaction.allCases {
            #expect(JumpReactions.pose(k, 0) == JumpReactions.rest(k))
            #expect(JumpReactions.pose(k, 1) == JumpReactions.rest(k))
            #expect(samples.contains { JumpReactions.pose(k, $0).moves }, "\(k) moves")
            let near = JumpReactions.pose(k, 0.99)
            #expect(abs(near.dy) < 0.05 && abs(near.rotation) < 2, "\(k) ends with a jump")
        }
    }

    /// Drawn whole, in front of the composer, over the send button: no pose takes any corner of its box below its foot.
    @Test func noReactionGoesBelowTheEdge() {
        func lowest(_ q: JumpPose) -> CGFloat {
            let r = q.rotation * .pi / 180, c = cos(r), sn = sin(r)
            return [(0, 0), (1, 0), (0, 1), (1, 1)].map { (x: CGFloat, y: CGFloat) in
                let sx = (x - q.pivotX) * q.scaleX, sy = (y - q.pivotY) * q.scaleY
                return q.pivotY + sx * sn + sy * c + q.dy
            }.max()!
        }
        for k in JumpReaction.allCases {
            for p in samples { #expect(lowest(JumpReactions.pose(k, p)) <= 1 + 1e-4, "\(k) at \(p)") }
            #expect(lowest(JumpReactions.cue(k)) <= 1 + 1e-4, "\(k): the cue")
        }
    }

    // MARK: - geometry

    /// The maintainer via 2026-12-02: "animals peek, objects whole" ("It used to be half hidden by the composer which was nice").
    /// Every shipping character is a creature and peeks; the B3 moon rises (2026-12-03): it peeks too.
    @Test func eachCharacterHasItsSeat() throws {
        for t in Themes.all {
            let c = try #require(t.jumpCharacter)
            #expect(c.seat == .peek, "\(t.id.label): \(c.seat)")
        }
    }

    /// A stander's strip is all of it; a peeker's is its box down to the edge, which hides its `hides` share (the kit's
    /// 0.22 unless it names one) of its ink. The target is never under 44.
    @Test func theStripIsTheVisiblePartAndTheTargetAtLeast44() {
        for m in Themes.all.compactMap(\.jumpCharacter) {
            for size in [m.peek, MascotPlacement.minimum] {
                let hides = m.hides ?? 1 - MascotPlacement.peek
                let visible = m.seat == .peek ? (m.ink.lowerBound + (1 - hides) * (m.ink.upperBound - m.ink.lowerBound)) * size : size
                #expect(abs(MascotPlacement.reserve(size, m) - visible) < 1e-9, "\(m.asset) at \(size)")
                #expect(abs(JumpCharacterGeometry.visible(size, m) - visible) < 1e-9, "\(m.asset) at \(size)")
                #expect(JumpCharacterGeometry.target(size) >= 44)
                if m.seat == .stand { #expect(JumpCharacterGeometry.height(size, m) == JumpCharacterGeometry.target(size)) }
            }
        }
    }

    /// A peeker's lower part is behind the composer, which takes the taps there: what stays above the edge must still
    /// hold a 44 × 44 pt target, at every slot size and at the 44 pt minimum.
    @Test func aPeekersVisibleTapAreaIsAtLeast44() {
        for m in Themes.all.compactMap(\.jumpCharacter) where m.seat == .peek {
            for size in [m.peek, MascotPlacement.minimum] {
                let area = JumpCharacterGeometry.visibleHitArea(size: size, character: m)
                let edge = JumpCharacterGeometry.height(size, m) - JumpCharacterGeometry.sink(size, m)
                #expect(area.maxY <= edge + 1e-9, "\(m.asset) at \(size): the visible area runs below the edge")
                #expect(area.width >= 44 && edge - max(0, area.minY) >= 44,
                        "\(m.asset) at \(size): visible tap area \(area.width) × \(edge - max(0, area.minY))")
                // the art's foot is its sink below the edge
                let art = JumpCharacterGeometry.drawn(JumpPose(), size: size, character: m)
                #expect(abs(art.maxY - edge - JumpCharacterGeometry.sink(size, m)) < 1e-9, "\(m.asset) at \(size): foot \(art.maxY - edge)")
            }
        }
    }

    /// The B3 moon (2026-12-03): a 76 pt box, a peeker; 76 on the empty chat too (2026-12-05: one size, no 118).
    @Test func theMoonIsAPeekerAt76() throws {
        let m = try #require(Themes.teemoon.jumpCharacter)
        #expect(m.seat == .peek)
        #expect(MascotPlacement.size(m) == 76)
        #expect(MascotPlacement.shown(m, trustPresented: false, chat: 762, composer: 52) == 76)
    }

    /// 2026-12-03 (the maintainer: "Character shrinks when keyboard showing"; supersedes "the keyboard shrinks the mascot to
    /// 44 pt", an earlier commit): the keyboard never resizes a character. The chat's height at rest stays the band while the
    /// keyboard is up (read to the window's safe bottom), so every theme keeps its one size (2026-12-05: the empty
    /// chat's too), at default type and AX3 (a taller composer), on a 17 Pro and an SE-sized window. Its tap target stays
    /// at least 44.
    @Test func theKeyboardNeverResizesACharacter() {
        for t in Themes.all {
            guard let m = t.jumpCharacter else { Issue.record("\(t.id.label) has no character"); continue }
            for composer: CGFloat in [52, 140] {            // default type, AX3
                for (window, keyboard): (CGFloat, CGFloat) in [(874, 336), (667, 291)] {
                    // the chat from y 62 to the window's safe bottom; the keyboard shortens the frame, never the window
                    let safeBottom = window - 34
                    var rest = ChatRestHeight()
                    rest.measured(CGRect(x: 0, y: 62, width: 402, height: safeBottom - 62), safeBottom: safeBottom)
                    let down = MascotPlacement.shown(m, trustPresented: false, chat: rest.height, composer: composer)
                    rest.measured(CGRect(x: 0, y: 62, width: 402, height: safeBottom - 62 - keyboard), safeBottom: safeBottom)
                    let up = MascotPlacement.shown(m, trustPresented: false, chat: rest.height, composer: composer)
                    let label = "\(t.id.label) composer \(composer) window \(window)"
                    #expect(down == up && down == MascotPlacement.size(m), "\(label): \(String(describing: down)) at rest, \(String(describing: up)) with the keyboard")
                    if let up {
                        let area = JumpCharacterGeometry.visibleHitArea(size: up, character: m)
                        #expect(area.width >= 44 && area.height >= 44, "\(label) at \(up): visible tap area \(area.size)")
                    }
                }
            }
        }
        var rest = ChatRestHeight()
        rest.measured(CGRect(x: 0, y: 62, width: 402, height: 400), safeBottom: nil)
        #expect(rest.height == 400, "no window: the frame")
        rest.measured(CGRect(x: 0, y: 40, width: 874, height: 200), safeBottom: 381)
        #expect(rest.height == 341, "a rotation with the keyboard up: the new window's")
    }

    /// 2026-12-03 (the maintainer: "Is there too much vertical padding at the end?"): the transcript's end sits the character's
    /// drawing above the edge plus 12 over the panel (16 with none). The inset holds its 16 pt top, the strip (the box
    /// over the edge) and the last row's 16 pt padding; the trim takes back what is over that.
    @Test func theEndTrimLeavesTheDrawingPlus12() {
        #expect(MascotPlacement.endTrim(nil, nil) == 16)
        for t in Themes.all {
            guard let m = t.jumpCharacter else { continue }
            for size in [m.peek] {
                let gap = MascotPlacement.insetTop + MascotPlacement.reserve(size, m) + MascotPlacement.rowEnd - MascotPlacement.endTrim(size, m)
                let drawn = JumpCharacterGeometry.visible(size, m) - m.ink.lowerBound * size
                #expect(abs(gap - (drawn + 12)) < 1e-9, "\(t.id.label) at \(size): \(gap)")
                #expect(MascotPlacement.endClear > 2 * MascotMotion.bob, "the bob's peak reaches the text")
            }
        }
    }

    // MARK: - the quick theme switch

    private func settings() -> AppSettings {
        let suite = "jump-character-logic"
        UserDefaults().removePersistentDomain(forName: suite)
        return AppSettings(defaults: UserDefaults(suiteName: suite)!)
    }

    /// The switch previews without saving, and saves through `appTheme`, the setter the theme cards call.
    @Test func theSwitchPreviewsThenSavesAsTheAppearancePageDoes() {
        let s = settings()
        let sw = ThemeSwitcher(settings: s)
        #expect(s.shownTheme == .teemoon)
        sw.preview(.mochi)
        #expect(s.shownTheme == .mochi && s.appTheme == .teemoon)
        sw.preview(nil)
        #expect(s.shownTheme == .teemoon)
        sw.preview(.pond); sw.commit(.pond)
        #expect(s.appTheme == .pond && s.themePreview == nil && s.shownTheme == .pond)
    }

    /// VoiceOver's theme switch is two custom actions, Android's words (the maintainer's wording go 2026-11-30, themes-1.1.md):
    /// "next theme" steps forward through the appearance order, "previous theme" back.
    @Test func voiceOversThemeActionsAreNextAndPrevious() {
        #expect(JumpCharacterAccess.themeActions.map(\.name) == ["next theme", "previous theme"])
        #expect(JumpCharacterAccess.themeActions.map(\.delta) == [1, -1])
    }

    @Test func voiceOversAdjustStepsInTheAppearanceOrderAndWraps() {
        let s = settings()
        let sw = ThemeSwitcher(settings: s)
        #expect(sw.step(by: 1) == Themes.shown[1].id && s.appTheme == Themes.shown[1].id)
        #expect(sw.step(by: -1) == Themes.shown[0].id)
        #expect(sw.step(by: -1) == Themes.shown.last!.id && s.appTheme == Themes.shown.last!.id)
    }

    /// 2026-12-03: the Debug smoke sheet showed hidden themes in the picker. Every list a person sees offers only the
    /// shown ones, in every build.
    @Test func everyThemeListOffersOnlyTheShownThemes() {
        #expect(Themes.shown.map(\.id) == ThemeID.shown)
        #expect(Themes.shown.map(\.id) == [.teemoon, .mochi, .napCat, .pond, .slowSloth, .axolotl, .shiba])
        let s = settings()
        let sw = ThemeSwitcher(settings: s)
        var seen: [ThemeID] = []
        for _ in 0..<ThemeID.shown.count { seen.append(sw.step(by: 1)) }
        #expect(Set(seen) == Set(ThemeID.shown) && seen.count == 7)
    }
}
