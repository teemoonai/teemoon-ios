//
//  KeyMotionTests.swift
//  teemoonTests
//
//   polish (the maintainer's call, 2026-12-15: "as polished as apple's own apps … animate that detection"). Motion explains what
//  happened and never blocks; docs/design/65-onboarding-ios/MOTION.md lists each moment. These pin what is testable:
//  the paste is redacted from the first frame (no non-key text survives into what is drawn), the timeline fits in
//  1.2 s with Reduce Motion as a straight crossfade, each haptic fires once, and VoiceOver hears one sentence.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Key detection — the redacted paste")
struct RedactedPasteTests {

    static let or1 = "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"
    static let xai = "xai-TESTxTESTxTESTxTEST0123456789abcdefABCDEF0123456789abcdefABCDEF0123456789"
    static let dump = """
        HOME=/Users/someone
        AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
        GITHUB_TOKEN=ghp_EXAMPLEexampleEXAMPLEexample012345
        OPENROUTER_API_KEY=\(or1)

        here is grok: \(xai) and again \(or1)
        """

    @Test func noTextButTheKeysSurvivesIntoTheDrawing() {
        let layout = KeyPaste.redact(Self.dump)
        let drawn = String(describing: layout.lines)
        for secret in ["Users", "wJalr", "EXAMPLEKEY", "ghp_", "GITHUB", "OPENROUTER_API_KEY", "here", "grok:"] {
            #expect(!drawn.contains(secret), "\(secret) would be readable")
        }
        #expect(layout.lines.count == 6, "one drawn line per pasted line, so the box doesn't jump")
        #expect(layout.lines[4].segments.isEmpty)
    }

    @Test func keysAreDrawnSharpAndOnlyTheirFirstSightingFlies() {
        let layout = KeyPaste.redact(Self.dump)
        let keys = layout.lines.flatMap(\.segments).compactMap { seg -> (String, Int?)? in
            if case .key(let k, let found) = seg { return (k, found) } else { return nil }
        }
        #expect(keys.map(\.0) == [Self.or1, Self.xai, Self.or1])
        #expect(keys.map(\.1) == [1, 2, nil], "row 0 is the github token, drawn as a bar; a repeat has no found row to fly into")
        #expect(layout.result == KeyPaste.parse(Self.dump))
    }

    @Test func otherTextBecomesBarsOfItsLength() {
        let layout = KeyPaste.redact("HOME=/Users/someone")
        #expect(layout.lines[0].segments == [.bar(19)])
        let two = KeyPaste.redact("a b")
        #expect(two.lines[0].segments == [.bar(1), .space, .bar(1)])
    }
}

@Suite("Key detection — the timeline")
struct KeyDetectionTimelineTests {

    @Test func fullMotionRunsRedactedSweepFlyList() {
        #expect(KeyDetectionTimeline.phases(reduceMotion: false) == [.redacted, .sweeping, .flying, .list])
    }

    @Test func reduceMotionCrossfadesStraightToTheList() {
        #expect(KeyDetectionTimeline.phases(reduceMotion: true) == [.redacted, .list])
        #expect(KeyDetectionTimeline.lightTicks(found: 4, reduceMotion: true) == 0)
    }

    @Test(arguments: [1, 2, 4, 10, 30, 80])
    func theWholeMomentFitsInOnePointTwoSeconds(found: Int) {
        let t = KeyDetectionTimeline(found: found, lines: max(found, 40))
        #expect(t.total <= 1.2 + 1e-9)
        #expect(t.flyDelay(found - 1) + KeyDetectionTimeline.flyDuration <= t.total + 1e-9)
    }

    @Test func rowsArriveInPasteOrderSixtyMillisecondsApart() {
        let t = KeyDetectionTimeline(found: 4, lines: 40)
        #expect(t.stagger == 0.06)
        let expected = [0, 0.06, 0.12, 0.18].map { $0 + KeyDetectionTimeline.sweepDuration }
        #expect(zip((0..<4).map(t.flyDelay), expected).allSatisfy { abs($0 - $1) < 1e-9 })
    }

    @Test func theSweepReachesEachLineInOrderWithinHalfASecond() {
        let t = KeyDetectionTimeline(found: 2, lines: 10)
        let delays = (0..<10).map(t.sweepDelay)
        #expect(delays == delays.sorted())
        #expect(delays.first == 0)
        #expect(delays.allSatisfy { $0 >= 0 && $0 <= KeyDetectionTimeline.sweepDuration })
    }

    @Test func oneLightTickPerFoundKey() {
        #expect(KeyDetectionTimeline.lightTicks(found: 4, reduceMotion: false) == 4)
    }
}

@MainActor
@Suite("Key detection — what the list says and when it is done")
struct AddKeysMotionStateTests {

    @Test func voiceOverHearsOneSentence() {
        let m = AddKeysModel(http: HostKeyWire([:]))
        m.paste("""
            OPENROUTER_API_KEY=\(AddKeysModelTests.or1)
            XAI_API_KEY=\(AddKeysModelTests.xai)
            BRAVE_SEARCH_API_KEY=\(AddKeysModelTests.bsa)
            \(AddKeysModelTests.nv)
            HOME=/x
            """)
        #expect(m.announcement == "found 4 keys: openrouter, grok, brave web search, nvidia. ignored 1 other line.")
    }

    @Test func oneSuccessWhenEveryCheckHasFinished() async {
        let store = ProviderStore(inMemory: true)
        let m = AddKeysModel(http: HostKeyWire(AddKeysModelTests.allWork))
        m.providerStore = store
        m.paste("\(AddKeysModelTests.or1)\n\(AddKeysModelTests.xai)\n\(AddKeysModelTests.nv)")
        #expect(m.checksFinished == 0)
        await m.checkAll()
        #expect(m.checksFinished == 1, "one success for the step, not one per key")
        await m.checkAll()
        #expect(m.checksFinished == 1, "nothing left to check is not a second success")
    }

    @Test func aRejectionIsItsOwnSignal() async {
        let m = AddKeysModel(http: HostKeyWire(["openrouter.ai": (401, "{}")]))
        m.providerStore = ProviderStore(inMemory: true)
        m.paste(AddKeysModelTests.or1)
        await m.checkAll()
        #expect(m.rejections == 1)
    }
}

@Suite("E2 — the star's pop")
struct StarPopTests {
    @Test func onlyStarringTicks() {
        #expect(ModelStars.ticks(from: false, to: true))
        #expect(!ModelStars.ticks(from: true, to: false), "unstar is quieter")
        #expect(!ModelStars.ticks(from: true, to: true))
    }
}

@MainActor
@Suite("Save check — the button is its own progress")
struct SaveButtonMotionTests {

    private func form(_ wire: any HTTPClient) -> (AddEditProviderModel, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        let form = AddEditProviderModel(mode: .add)
        form.providerStore = store
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown }, listOllama: { _ in .failed(.offline) }, listLMStudio: { _ in .failed(.offline) },
            liveCatalog: { _, _, _, _ in .failed(.offline) }, loadedOllama: { _ in [] }, loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure })
        form.keyCheckHTTP = wire
        form.apply(preset: .fireworks)
        if form.model.isEmpty { form.model = "some-model" }
        form.apiKey = "fw_TESTtestTESTtest0123456789ab"
        return (form, store)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers { try? store.setCredential("", forProviderID: p.id); store.removeProvider(p) }
    }

    @Test func aPassedCheckEndsOnTheCheckmarkThenDismisses() async {
        let (form, store) = form(SequencedKeyWire([200]))
        defer { cleanUp(store) }
        #expect(form.saveButton == .save)
        #expect(await form.saveChecked())
        #expect(form.saveButton == .saved)
        #expect(AddEditProviderModel.dismissAfterSaved == 0.6)
    }

    @Test func aRejectedCheckShakesOnceAndGoesBackToSave() async {
        let (form, store) = form(SequencedKeyWire([401]))
        defer { cleanUp(store) }
        let before = form.keyRejections
        #expect(await form.saveChecked() == false)
        #expect(form.saveButton == .save)
        #expect(form.keyRejections == before + 1)
    }

    /// Merge of keys + first run: a save check after a tapped probe must not also fire the connection row's
    /// haptic (FirstRunMotion.probeHaptic) on top of the save's own — never two at once.
    @Test func aSaveCheckAfterATappedProbeLeavesTheConnectionHapticSilent() async {
        let (form, store) = form(SequencedKeyWire([401]))
        defer { cleanUp(store) }
        await form.probe(userInitiated: true)
        #expect(form.lastProbeWasAsked)
        _ = await form.saveChecked()
        #expect(!form.lastProbeWasAsked)
    }
}

@MainActor
@Suite("F1/F2 — the card's signals")
struct KeyFixMotionTests {
    @Test func savedAndRejectedEachSignalOnce() async {
        let store = ProviderStore(inMemory: true)
        store.addProvider(.fireworks)
        defer { for p in store.providers { try? store.setCredential("", forProviderID: p.id); store.removeProvider(p) } }
        let bad = KeyFixModel(kind: .rejected, provider: .fireworks, http: KeyCheckWire(.status(401, "{}")))
        bad.key = "fw_BADtestTESTtest0123456789ab"
        _ = await bad.save(into: store)
        #expect(bad.rejections == 1)
        #expect(bad.saves == 0)
        let good = KeyFixModel(kind: .rejected, provider: .fireworks, http: KeyCheckWire(.status(200, "{}")))
        good.key = "fw_NEWtestTESTtest0123456789ab"
        _ = await good.save(into: store)
        #expect(good.saves == 1)
        #expect(good.rejections == 0)
    }
}
