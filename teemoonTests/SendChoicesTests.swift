//
//  SendChoicesTests.swift
//  teemoonTests
//
//  The E2EE send confirmation and the mobile-data question are action sheets (pm, 2026-10-25: HIG puts choices
//  in an action sheet, not an alert). Same order on both platforms, the way out last; a hard break never offers send.
//  2026-10-30 (the maintainer, via pm): on iOS 26.5 the E2EE sheet is a popover from the title and iOS hid its role-.cancel
//  button, leaving an unlabelled tap outside as the only safe exit. It now ends in a plain "don't send" that keeps
//  the draft, "send without encryption" is red, and the soft-degrade body is the maintainer's text, exact.
//

import Testing
@testable import teemoon

@Suite("Three-way questions")
struct SendChoicesTests {
    @Test func theE2EEQuestionKeepsItsOrderAndNeverOffersSendOnAHardBreak() {
        let hard = E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: "x")
        #expect(hard.choices.map(\.label) == ["retry verification", "don't send"])
    }

    /// The maintainer, 2026-12-04 ("Remove it"): an attested near.ai model with no verified enclave key can never send
    /// (mustRefuseUnsealedSend), so its ask offers retry verification or don't send, like the list-failed ask. Its
    /// title and body are unchanged.
    @Test func theNoKeyAskOffersNoPlainSend() {
        let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: false, cause: "couldn't reach the attestation server.")
        #expect(ask.title == "end-to-end encryption unavailable")
        #expect(ask.message == "teemoon couldn't seal this message to the model's enclave key. nothing has been sent.")
        #expect(ask.choices == [.retryVerification, .dontSend])
        #expect(ask.choices.map(\.label) == ["retry verification", "don't send"])
    }

    /// Only "send without encryption" is red; the tier-downgrade ask is the one that still offers it.
    @Test func onlySendingUnsealedIsRed() {
        #expect(E2EESendChoice.sendAnyway.isDestructive)
        let others: [E2EESendChoice] = [.retryVerification, .dontSend, .sendSealedUnconfirmed, .wait, .fixKey]
        #expect(others.filter(\.isDestructive).isEmpty)
    }

    @Test func theE2EEQuestionSaysNothingWasSent() {
        #expect(E2EESendChoice.message(hardFailure: false, cause: "couldn't reach the attestation server.")
                == "teemoon couldn't seal this message to the model's enclave key. nothing has been sent.")
        #expect(E2EESendChoice.message(hardFailure: true, cause: "the hardware quote failed intel dcap verification.")
                .hasPrefix("the hardware quote failed intel dcap verification. sending is blocked"))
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
        #expect(ask(pending: .hardware, hard: true).title == "verification failed — sending blocked")
        #expect(ask(pending: .hardware, list: true).choices == [.retryVerification, .dontSend])
        #expect(ask(list: true).title == E2EESendChoice.listFailedTitle)
    }

    /// The owner's final body for the list-failed ask (copy yes, 2026-11-25), byte for byte, and its two buttons.
    @Test func theListFailedAskIsTheOwnersText() {
        let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: true, cause: nil, enclaveListFailed: true)
        #expect(ask.message == "teemoon couldn't check the other enclaves near.ai lists for this model, which hold the same key, so nothing is sent. retry verification to ask near.ai for the list again.")
        #expect(ask.choices.map(\.label) == ["retry verification", "don't send"])
    }

    /// Past near.ai's tier deadline nothing is still checking and nothing reloads the list (design review 2026-11-14):
    /// its own title and body, and like the T2b provenance ask nothing to wait for, so no "wait".
    @Test func aTimedOutAskDoesNotSayStillChecking() {
        func ask(pending: ConfidentialSession.PendingKind? = nil, passed: Bool) -> E2EEAsk {
            E2EEAsk.make(hardFailure: false, pendingAsk: pending, softButSealed: true,
                         cause: nil, deadlinePassed: passed)
        }
        #expect(ask(passed: true).title == "couldn't confirm near.ai's hardware")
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
