//
//  SendChoicesTests.swift
//  teemoonTests
//
//  The E2EE send confirmation and the mobile-data question are action sheets (2026-10-25: HIG puts choices
//  in an action sheet, not an alert). Same order on both platforms, the way out last; a hard break never offers send.
//  2026-10-30 (the maintainer, via review): on iOS 26.5 the E2EE sheet is a popover from the title and iOS hid its role-.cancel
//  button, leaving an unlabelled tap outside as the only safe exit. It now ends in a plain "don't send" that keeps
//  the draft, "send without encryption" is red, and the soft-degrade body is the maintainer's text, exact.
//

import Testing
@testable import teemoon

@Suite("Three-way questions")
struct SendChoicesTests {
    @Test func theE2EEQuestionKeepsItsOrderAndNeverOffersSendOnAHardBreak() {
        let hard = E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: "x")
        #expect(hard.choices.map(\.label) == ["retry check", "don't send"])
    }

    /// The maintainer, 2026-12-04 ("Remove it"): an attested near.ai model with no verified enclave key can never send
    /// (mustRefuseUnsealedSend), so its ask offers retry check or don't send, like the list-failed ask. Its
    /// title and body are unchanged.
    @Test func theNoKeyAskOffersNoPlainSend() {
        let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: "couldn't reach the attestation server.")
        #expect(ask.title == "couldn't lock this message")
        #expect(ask.message == "teemoon couldn't lock this message to the model's key. nothing was sent.")
        #expect(ask.choices == [.retryVerification, .dontSend])
        #expect(ask.choices.map(\.label) == ["retry check", "don't send"])
    }

    /// protects: at the largest text sizes the system's alert cut the question's own words (2026-12-24): there it has short ones, for every question
    /// but the downgrade's, and never a short word for a send without the seal.
    @Test func theQuestionsHaveShortWordsForTheLargestText() {
        // No `.couldntCheck` here: `blockFraming` says it only where nothing failed hard. Its ask is the last one below.
        var asks = [BlockFraming.failed, .unconfirmed, .checking, .cannotRecheck].map {
            E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: "x", framing: $0)
        }
        asks += [E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: true, cause: nil),
                 .make(hardFailure: false, pendingAsk: nil, softButSealed: true, cause: "x", checksEnded: true),
                 .make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: "x"),
                 .make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: "x", enclaveListFailed: true),
                 .make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: "x", keyRejected: true),
                 .make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: "x", hardwareUnchecked: true)]
        for ask in asks {
            #expect(ask.largeTextTitle != ask.title && ask.largeTextTitle.count <= 19, "\(ask.title)")
            #expect(ask.choices.allSatisfy { $0.largeTextLabel.count <= 11 }, "\(ask.title)")
        }
        #expect(asks.map(\.largeTextTitle) == ["check failed", "can't confirm code", "still checking", "sending blocked",
                                                "still checking", "couldn't check", "can't lock this", "list didn't load", "key rejected",
                                                "sending blocked"])
        #expect(E2EESendChoice.sendAnyway.largeTextLabel == "send without encryption")
    }

    /// Only "send without encryption" is red; the tier-downgrade ask is the one that still offers it.
    @Test func onlySendingUnsealedIsRed() {
        #expect(E2EESendChoice.sendAnyway.isDestructive)
        let others: [E2EESendChoice] = [.retryVerification, .dontSend, .sendSealedUnconfirmed, .wait, .fixKey]
        #expect(others.filter(\.isDestructive).isEmpty)
    }

    @Test func theE2EEQuestionSaysNothingWasSent() {
        #expect(E2EESendChoice.message(hardFailure: false, cause: "couldn't reach the attestation server.")
                == "teemoon couldn't lock this message to the model's key. nothing was sent.")
        #expect(E2EESendChoice.message(hardFailure: true, cause: "the hardware quote failed Intel DCAP verification.")
                .hasPrefix("the hardware quote failed Intel DCAP verification. the secure enclave may have been tampered with"))
    }

    /// 1.1.2: only the hardware kind is pending; a failed list outranks every soft ask and never offers a send.
    @Test func thePendingAndListAsks() {
        func ask(pending: ConfidentialSession.PendingKind? = nil, soft: Bool = true, hard: Bool = false,
                 list: Bool = false) -> E2EEAsk {
            E2EEAsk.make(hardFailure: hard, pendingAsk: pending, softButSealed: soft, cause: nil, enclaveListFailed: list)
        }
        #expect(ask(pending: .hardware).title == "still checking near.ai's hardware")
        #expect(ask(pending: .hardware).choices.map(\.label) == ["send anyway", "wait"])
        #expect(ask().title == "still checking near.ai's hardware", "a soft seal-holding state keeps its question")
        #expect(ask(pending: .hardware, hard: true).title == "check failed, sending blocked")
        #expect(ask(pending: .hardware, list: true).choices == [.retryVerification, .dontSend])
        #expect(ask(list: true).title == E2EESendChoice.listFailedTitle)
    }

    /// The owner's final body for the list-failed ask (copy yes, 2026-11-25), byte for byte, and its two buttons.
    @Test func theListFailedAskIsTheOwnersText() {
        let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: true, cause: nil, enclaveListFailed: true)
        #expect(ask.message == "teemoon couldn't load near.ai's list to check the other secure enclaves holding this key. nothing was sent. retry to ask near.ai again.")
        #expect(ask.choices.map(\.label) == ["retry check", "don't send"])
    }

    /// Past near.ai's tier deadline nothing is still checking and nothing reloads the list (design review 2026-11-14):
    /// its own title and body, and like the T2b provenance ask nothing to wait for, so no "wait".
    @Test func aTimedOutAskDoesNotSayStillChecking() {
        func ask(pending: ConfidentialSession.PendingKind? = nil, passed: Bool) -> E2EEAsk {
            E2EEAsk.make(hardFailure: false, pendingAsk: pending, softButSealed: true,
                         cause: nil, deadlinePassed: passed)
        }
        #expect(ask(passed: true).title == "couldn't check near.ai's hardware")
        #expect(ask(passed: true).message == "near.ai's model list didn't load, so teemoon couldn't confirm this model runs on its own hardware.")
        #expect(ask(passed: true).choices.map(\.label) == ["send anyway", "don't send"])
        let stillChecking = E2EEAsk(title: "still checking near.ai's hardware", message: E2EESendChoice.stillCheckingMessage,
                                    choices: E2EESendChoice.stillChecking)
        #expect(ask(passed: false) == stillChecking)
        #expect(ask(pending: .hardware, passed: false) == stillChecking)
        #expect(stillChecking.choices.map(\.label) == ["send anyway", "wait"])
    }

    @Test func theMobileDataQuestionKeepsItsOrder() {
        #expect(CellularDownloadChoice.allCases.map(\.label) == ["download now", "wait for wi-fi", "not now"])
    }
}
