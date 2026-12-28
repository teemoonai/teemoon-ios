//
//  FirstRunMotionTests.swift
//  teemoonTests
//
//   polish (the maintainer's call, 2026-12-15: "as polished as apple's own apps"). Motion explains what just happened:
//  springs only, nothing over ~1.2 s, interruptible; Reduce Motion gets crossfades of the same states; haptics are
//  sparing — .selection for a choice, ONE .success when a step completes, .error on rejection, never two at once;
//  VoiceOver hears each result in one sentence. What is decidable without a screen is pinned here; the moments
//  themselves are listed in docs/design/65-onboarding-ios/MOTION-first-run.md.
//

import Foundation
import Testing
@testable import teemoon

struct FirstRunMotionTests {
    // MARK: Arrival of the card

    @Test func rowsArriveStaggeredAndFinishWithinTheBudget() {
        #expect(FirstRunMotion.rowDelay(index: 0, reduceMotion: false) == FirstRunMotion.moonSettle)
        #expect(FirstRunMotion.rowDelay(index: 2, reduceMotion: false) == FirstRunMotion.moonSettle + 0.10)
        #expect(FirstRunMotion.arrivalEnds(rows: 3) <= FirstRunMotion.longest)
        #expect(FirstRunMotion.longest <= 1.2)
    }

    @Test func reduceMotionCrossfadesWithNoStaggerAndNoMovement() {
        #expect(FirstRunMotion.rowDelay(index: 2, reduceMotion: true) == 0)
        #expect(FirstRunMotion.insertion(reduceMotion: true) == .crossfade)
        #expect(FirstRunMotion.insertion(reduceMotion: false) == .riseAndFade)
        #expect(FirstRunMotion.moonStartScale(reduceMotion: true) == 1, "no scale under Reduce Motion")
        #expect(FirstRunMotion.moonStartScale(reduceMotion: false) < 1)
    }

    // MARK: Haptics on the computer form

    private typealias Conn = AddEditProviderModel.ConnState

    @Test func aProbeThatConnectsSucceedsOnce() {
        #expect(FirstRunMotion.probeHaptic(from: .testing, to: .connected) == .success)
        #expect(FirstRunMotion.probeHaptic(from: .connected, to: .connected) == nil, "no second success")
        #expect(FirstRunMotion.probeHaptic(from: .idle, to: .connected) == nil, "only an answer to a question asked")
    }

    @Test func aProbeThatFailsErrorsOnce() {
        #expect(FirstRunMotion.probeHaptic(from: .testing, to: .failed(.nothingListening)) == .error)
        #expect(FirstRunMotion.probeHaptic(from: .testing, to: .failed(.unauthorized)) == .error)
        #expect(FirstRunMotion.probeHaptic(from: .failed(.nothingListening), to: .failed(.nothingListening)) == nil)
    }

    @Test func askingAndResettingAreSilent() {
        #expect(FirstRunMotion.probeHaptic(from: .idle, to: .testing) == nil)
        #expect(FirstRunMotion.probeHaptic(from: .failed(.offline), to: .testing) == nil)
        #expect(FirstRunMotion.probeHaptic(from: .connected, to: .idle) == nil)
    }

    /// The form also probes by itself while typing settles; those answers are silent, or typing would buzz.
    @Test func onlyAProbeTheUserAskedForIsFelt() {
        #expect(FirstRunMotion.probeHaptic(from: .testing, to: .failed(.nothingListening), asked: false) == nil)
        #expect(FirstRunMotion.probeHaptic(from: .testing, to: .connected, asked: false) == nil)
        #expect(FirstRunMotion.probeHaptic(from: .testing, to: .connected, asked: true) == .success)
    }

    @MainActor @Test func theFormRemembersWhetherTheLastProbeWasAsked() async {
        let form = AddEditProviderModel(mode: .add, startsCustom: true, customStart: .computer)
        form.endpointHost = "192.168.1.20:11434"
        form.probeCatalog = EndpointProbe.Catalog(
            detectKind: { _ in .unknown },
            listOllama: { _ in .failed(.nothingListening) },
            listLMStudio: { _ in .failed(.nothingListening) },
            liveCatalog: { _, _, _, _ in .failed(.nothingListening) },
            loadedOllama: { _ in [] },
            loadedLMStudio: { _ in [] },
            validateKey: { _, _ in .otherFailure }
        )
        await form.probe(userInitiated: true)
        #expect(form.lastProbeWasAsked)
        await form.probe()
        #expect(!form.lastProbeWasAsked)
    }

    // MARK: The download landing

    @Test func theLandingIsOneSuccess() {
        let gemma = LocalModelCatalog.all[0]
        let arriving = FirstRunCard.Arriving(model: gemma, fraction: 0.99, waiting: nil)
        #expect(FirstRunMotion.landed(before: arriving, after: nil, installed: true))
        #expect(!FirstRunMotion.landed(before: nil, after: nil, installed: true), "nothing was arriving")
        #expect(!FirstRunMotion.landed(before: arriving, after: nil, installed: false), "cancelled, not landed")
        #expect(!FirstRunMotion.landed(before: arriving, after: arriving, installed: false))
    }

    @Test func theHeldBadgeMorphsFromClockToCheckmark() {
        #expect(FirstRunMotion.heldSymbol(sending: false) == "clock")
        #expect(FirstRunMotion.heldSymbol(sending: true) == "checkmark.circle.fill")
    }

    // MARK: VoiceOver: one sentence per result

    @Test func eachResultIsOneSentence() {
        let all = [
            FirstRunMotion.announceConnected(address: "192.168.1.20:11434", kind: .ollama),
            FirstRunMotion.announceNothingAnswered(address: "192.168.1.20:11434"),
            FirstRunMotion.announceLanded(name: "gemma 4 e2b"),
        ]
        #expect(all == ["connected to ollama at 192.168.1.20:11434.",
                        "no reply from 192.168.1.20:11434. a checklist follows.",
                        "gemma 4 e2b is ready."])
        for line in all { #expect(line.hasSuffix(".")) }
    }
}
