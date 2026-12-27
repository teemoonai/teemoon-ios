//
//  SendQuestionPresenterTests.swift
//  teemoonTests
//
//  protects: the question on screen gives way to the one asked now (2026-12-24), on a made-up screen whose alerts take a few looks to come and go.
//  The words iOS draws are SendQuestionUITests's.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("The send's question gives way to the next")
struct SendQuestionPresenterTests {
    /// An alert follows what the presenter shows, `lag` looks behind; one asked for while another is up is dropped, as iOS drops it.
    @MainActor final class FakeScreen {
        var up: E2EEAsk?, looks = 0, lag = 5, inFront = true, covered = false, neverComesUp = false
        var raised: [E2EEAsk] = []
        private var wanted: E2EEAsk?, since = 0
        weak var presenter: SendQuestionPresenter?

        func look() {
            looks += 1
            let now = presenter?.shown
            if now != wanted {
                if now != nil, up != nil { return }   // dropped
                wanted = now
                since = looks
            }
            guard looks - since >= lag else { return }
            if wanted == nil { up = nil } else if up == nil, !neverComesUp, let wanted { up = wanted; raised.append(wanted) }
        }
    }

    private func presenter(_ screen: FakeScreen) -> SendQuestionPresenter {
        let p = SendQuestionPresenter(screen: .init(alertIsUp: { screen.up != nil }, covered: { screen.covered }, inFront: { screen.inFront },
                                                    tick: { screen.look(); await Task.yield() }))
        screen.presenter = p
        return p
    }

    private func looks(_ screen: FakeScreen, _ n: Int = 60) async { for _ in 0..<n { screen.look(); await Task.yield() } }

    private let checking = E2EEAsk(title: "checking", message: "", choices: E2EESendChoice.stillChecking)
    private let ended = E2EEAsk(title: "ended", message: "", choices: E2EESendChoice.tierUnchecked)
    private let blocked = E2EEAsk(title: "blocked", message: "", choices: E2EESendChoice.retryOrDontSend)

    @Test func newWordsComeUpOnceTheOldAlertHasGone() async {
        let screen = FakeScreen(), p = presenter(screen)
        p.follow(checking)
        #expect(p.shown == checking, "the first question waits for nothing")
        await looks(screen)
        p.follow(ended)
        #expect(p.shown == nil && screen.up == checking, "raised over the old one")
        #expect(!p.closed(), "coming down for new words read as the user's dismissal")
        await looks(screen, 200)
        #expect(screen.raised == [checking, ended] && p.shown == ended)
        #expect(p.closed(), "a tap on the new question closes it")
    }

    /// Several changes while no question is up: only the last is asked. Green, or another chat (nothing due): none.
    @Test func onlyWhatIsDueThenComesUp() async {
        for last in [blocked, checking, nil] {
            let screen = FakeScreen(), p = presenter(screen)
            p.follow(checking)
            await looks(screen)
            p.follow(ended)
            await looks(screen, 2)
            p.follow(last)
            await looks(screen, 300)
            #expect(screen.up == last && screen.raised == [checking] + [last].compactMap { $0 }, "\(last?.title ?? "none"): \(screen.raised.map(\.title))")
        }
    }

    @Test func inTheBackgroundItWaits() async {
        let screen = FakeScreen(), p = presenter(screen)
        p.follow(checking)
        await looks(screen)
        screen.inFront = false
        p.follow(ended)
        await looks(screen, 200)
        #expect(screen.up == nil && p.shown == nil)
        screen.inFront = true
        await looks(screen, 200)
        #expect(screen.up == ended)
    }

    /// A question asked again right after a tap closed one waits for that one to go.
    @Test func askedAgainAfterATap() async {
        let screen = FakeScreen(), p = presenter(screen)
        p.follow(checking)
        await looks(screen)
        #expect(p.closed())
        p.follow(blocked)
        await looks(screen, 200)
        #expect(screen.raised == [checking, blocked])
    }

    /// A sheet came up in between, or the system never shows it: nobody could answer, so nothing waits on it.
    @Test(arguments: [true, false]) func aQuestionThatCantComeUpIsGivenUp(covered: Bool) async {
        let screen = FakeScreen(), p = presenter(screen)
        var givenUp = 0
        p.onUnaskable = { givenUp += 1 }
        p.follow(checking)
        await looks(screen)
        if covered { screen.covered = true } else { screen.neverComesUp = true }
        p.follow(ended)
        await looks(screen, 1500)
        #expect(givenUp == 1 && p.shown == nil && screen.up == nil)
    }
}
