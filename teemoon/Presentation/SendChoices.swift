//
//  SendChoices.swift
//  teemoon
//
//  The three-way questions, in order, the way out last. Shown as action sheets on iOS and bottom sheets on Android
//  (UI audit, 2026-10-25); SendChoicesTests pins the order and the words.
//

import Foundation

enum E2EESendChoice: Equatable {
    case retryVerification
    /// Sends without the seal: only where the gate can send plain (the tier-downgrade ask), never with no key.
    case sendAnyway
    /// A plain button, never role .cancel: iOS 26 hides the cancel button when the sheet is a popover.
    case dontSend
    /// The hardware isn't confirmed but the seal holds (near-send-gate-rule, the maintainer 2026-11-06).
    case sendSealedUnconfirmed
    case wait
    /// near.ai rejected the key: opens the setup's key form. Nothing is sent, and there is no retry with the same key.
    case fixKey

    var label: String {
        switch self {
        case .retryVerification: "retry check"
        case .sendAnyway: "send without encryption"
        case .dontSend: "don't send"
        case .sendSealedUnconfirmed: "send anyway"
        case .wait: "wait"
        case .fixKey: KeyRejectedCopy.fixKey
        }
    }

    /// At the accessibility text sizes the system's alert cuts a button's words. DRAFT. Never shorter for a send without the seal.
    var largeTextLabel: String { self == .retryVerification ? "retry" : label }

    /// Red: the message leaves without the seal.
    var isDestructive: Bool { self == .sendAnyway }

    /// A hard break, or no verified key (mustRefuseUnsealedSend): nothing can be sent, so never "send without encryption".
    static let retryOrDontSend: [E2EESendChoice] = [.retryVerification, .dontSend]

    static let stillChecking: [E2EESendChoice] = [.sendSealedUnconfirmed, .wait]
    static let stillCheckingTitle = "still checking near.ai's hardware"
    static let stillCheckingMessage = "some checks haven't finished. if you send now, your message is locked to the model's key, but the hardware behind that key isn't confirmed yet."

    /// Approved 2026-12-26: near.ai is being asked and there is no record yet, so no key and no "send anyway".
    static let noRecordYetMessage = "checks haven't finished, so nothing was sent. try again in a moment."

    /// Approved 2026-12-26: near.ai's tier list never came. Nothing reloads it, so no "wait".
    static let tierUncheckedTitle = "couldn't check near.ai's hardware"
    /// The maintainer approved this body as written (card near-verify-deadline, 2026-11-14); don't lengthen it without him.
    static let tierUncheckedMessage = VerdictDeadline.tierReason
    static let tierUnchecked: [E2EESendChoice] = [.sendSealedUnconfirmed, .dontSend]
    /// A failed list is no sealed send (1.1.2), so no "send anyway" and no "wait". Title and body approved 2026-12-26.
    static let listFailedTitle = "couldn't load near.ai's enclave list"
    static let listFailedMessage = "teemoon couldn't load near.ai's list to check the other secure enclaves holding this key. nothing was sent. retry to ask near.ai again."
    static let listFailed: [E2EESendChoice] = retryOrDontSend

    static let keyRejected: [E2EESendChoice] = [.fixKey, .dontSend]

    static let unavailableTitle = "couldn't lock this message"
    static let unavailableMessage = "teemoon couldn't lock this message to the model's key. nothing was sent."

    /// Approved 2026-12-26: a block on evidence no hardware confirms. Never "check failed", never tampering: nothing proved either.
    static let unconfirmedTitle = "can't confirm running code"
    static func unconfirmedMessage(cause: String?) -> String {
        "\(cause ?? TrustScopeText.runningMismatchUnsignedBanner) retry to check again."
    }
    /// DRAFT. The read scope is still out: the still-checking title over a block, so no "send anyway".
    static func checkingMessage(cause: String?) -> String {
        "\(cause ?? TrustScopeText.runningMismatchCheckingBanner) try again in a moment."
    }
    /// Approved 2026-12-26. No retry is offered with it: nothing can be re-checked.
    static let cannotRecheckTitle = "can't check this model again"
    static let cannotRecheck: [E2EESendChoice] = [.dontSend]

    /// The title chip and the hero's caption for a hard block, by its framing.
    static func blockedCaption(_ framing: BlockFraming?) -> String {
        switch framing {
        case .unconfirmed: unconfirmedTitle
        case .checking: stillCheckingTitle
        case .cannotRecheck: cannotRecheckTitle
        case .couldntCheck: SendRefusalDraftCopy.title
        case .failed, nil: "check failed, sending blocked"
        }
    }

    /// `cause` is the session's degrade reason; only a hard break names it.
    static func message(hardFailure: Bool, cause: String?) -> String {
        guard hardFailure else { return unavailableMessage }
        let cause = cause ?? "end-to-end encryption couldn't be set up for this provider."
        return "\(cause) the secure enclave may have been tampered with, or the connection intercepted. sending is blocked until this check passes."
    }
}

/// Approved 2026-12-26: a send the gate stops after its wait, with no evidence against near.ai.
enum SendRefusalDraftCopy {
    /// The title chip and the question of a hardware check that couldn't be done. Android's words.
    static let title = "couldn't finish the check"
    /// Asking again can't load a verifier that didn't load: its line says what to do.
    static func message(cause: String) -> String {
        "\(cause) nothing is sent until the check finishes." + (cause == NearAIVerifierDraftCopy.restart ? "" : " retry to check again.")
    }
    /// A new install, and near.ai's list of addresses doesn't answer.
    static let noAddress = "near.ai's address list didn't answer, so teemoon couldn't reach this model's secure enclave."
    /// The question once the checks ended without confirming the hardware: that end's own line, then what "send anyway" would do.
    static func ended(cause: String) -> String {
        "\(cause) if you send now, your message is locked to the model's key, but the hardware behind that key isn't confirmed."
    }
    /// Never "check failed": nothing did.
    static let couldntFinish = "teemoon couldn't finish its check, so nothing was sent. tap the lock icon to check again."
}

/// near.ai rejected the saved key (1.1.2). Final wording (`askMessage` 2026-12-26, the rest 2026-11-26): change only with the maintainer's go.
enum KeyRejectedCopy {
    static let reason = "near.ai rejected this key, so teemoon couldn't check its enclaves."
    static let askTitle = "near.ai rejected this key"
    static let askMessage = "near.ai rejected your saved API key. teemoon couldn't check near.ai's secure enclaves, so nothing was sent. update the key to check again."
    static let fixKey = "fix key"
}

/// The question the send gate shows, chosen in one place so the view only lays it out.
struct E2EEAsk: Equatable {
    /// Which question is on screen. Only `.tierDowngrade`'s answer is the downgrade consent (`SealedModels.accept`).
    enum Kind: Equatable { case verification, tierDowngrade }

    let title: String
    let message: String
    let choices: [E2EESendChoice]
    var kind: Kind = .verification

    /// At the accessibility text sizes the system's alert cuts a long title ("near.ai's ha…"), so the message below says the rest.
    /// DRAFT (2026-12-26; final wording is the maintainer's). A title that isn't here stays whole.
    var largeTextTitle: String {
        switch title {
        case E2EESendChoice.stillCheckingTitle: "still checking"
        case E2EESendChoice.tierUncheckedTitle: "couldn't check"
        case E2EESendChoice.listFailedTitle: "list didn't load"
        case E2EESendChoice.unavailableTitle: "can't lock this"
        case E2EESendChoice.unconfirmedTitle: "can't confirm code"
        case E2EESendChoice.cannotRecheckTitle, SendRefusalDraftCopy.title: "sending blocked"
        case E2EESendChoice.blockedCaption(.failed): "check failed"
        case KeyRejectedCopy.askTitle: "key rejected"
        default: title
        }
    }

    /// One of the buttons sends. The paused sheet promises a confirmation only when this is true.
    var offersSend: Bool { choices.contains(.sendAnyway) || choices.contains(.sendSealedUnconfirmed) }

    /// `pendingAsk`: the kind still pending when the settle timeout asked, nil when no pending ask is up.
    /// `deadlinePassed`: the checks gave up (`ConfidentialSession.deadlinePassed`), so nothing is "still checking".
    /// `enclaveListFailed`: `ConfidentialSession.enclaveListFailedAsks`; it outranks every soft ask, since nothing may send.
    /// `keyRejected`: `ConfidentialSession.keyRejectedAsks`; it outranks the list's ask, whose retry asks with the same key.
    /// `readNodeUnreached`: `ConfidentialSession.readNodeUnreachedAsks`; nothing may send, so never a still-checking ask.
    /// `hardwareUnchecked`: `ConfidentialSession.hardwareUncheckedAsks`; the same: re-verify or don't send, with `cause` as the message.
    /// `framing`: `ConfidentialSession.blockFraming`; the same block, worded as unconfirmed or still checking.
    /// `noRecordYet`: near.ai is being asked and nothing has come: still checking, never "unavailable", and never a send.
    /// `checksEnded`: no check is still out, so nothing is "still checking": a soft end says its `cause`, and there is nothing to wait for.
    static func make(hardFailure: Bool, pendingAsk: ConfidentialSession.PendingKind?,
                     softButSealed: Bool, cause: String?,
                     deadlinePassed: Bool = false, enclaveListFailed: Bool = false, keyRejected: Bool = false,
                     readNodeUnreached: Bool = false, hardwareUnchecked: Bool = false,
                     framing: BlockFraming? = nil, checksEnded: Bool = false, noRecordYet: Bool = false) -> E2EEAsk {
        if hardFailure, framing == .unconfirmed {
            return E2EEAsk(title: E2EESendChoice.unconfirmedTitle, message: E2EESendChoice.unconfirmedMessage(cause: cause),
                           choices: E2EESendChoice.retryOrDontSend)
        }
        if hardFailure, framing == .cannotRecheck {
            return E2EEAsk(title: E2EESendChoice.cannotRecheckTitle,
                           message: cause ?? TrustScopeText.runningMismatchCannotRecheckBanner, choices: E2EESendChoice.cannotRecheck)
        }
        if hardFailure, framing == .checking {
            return E2EEAsk(title: E2EESendChoice.stillCheckingTitle, message: E2EESendChoice.checkingMessage(cause: cause),
                           choices: E2EESendChoice.retryOrDontSend)
        }
        if !hardFailure, keyRejected {
            return E2EEAsk(title: KeyRejectedCopy.askTitle, message: KeyRejectedCopy.askMessage,
                           choices: E2EESendChoice.keyRejected)
        }
        if !hardFailure, enclaveListFailed {
            return E2EEAsk(title: E2EESendChoice.listFailedTitle, message: E2EESendChoice.listFailedMessage,
                           choices: E2EESendChoice.listFailed)
        }
        if !hardFailure, readNodeUnreached {
            return E2EEAsk(title: E2EESendChoice.unavailableTitle, message: E2EESendChoice.unavailableMessage,
                           choices: E2EESendChoice.retryOrDontSend)
        }
        if !hardFailure, hardwareUnchecked {
            return E2EEAsk(title: SendRefusalDraftCopy.title, message: SendRefusalDraftCopy.message(cause: cause ?? SNPReason.amdUnreachable),
                           choices: E2EESendChoice.retryOrDontSend)
        }
        if !hardFailure, noRecordYet {
            return E2EEAsk(title: E2EESendChoice.stillCheckingTitle, message: E2EESendChoice.noRecordYetMessage, choices: E2EESendChoice.retryOrDontSend)
        }
        if !hardFailure, pendingAsk == nil, deadlinePassed, softButSealed {
            return E2EEAsk(title: E2EESendChoice.tierUncheckedTitle, message: E2EESendChoice.tierUncheckedMessage,
                           choices: E2EESendChoice.tierUnchecked)
        }
        if !hardFailure, pendingAsk == nil, checksEnded, softButSealed, let cause {
            return E2EEAsk(title: E2EESendChoice.tierUncheckedTitle, message: SendRefusalDraftCopy.ended(cause: cause),
                           choices: E2EESendChoice.tierUnchecked)
        }
        if !hardFailure, pendingAsk != nil || softButSealed {
            return E2EEAsk(title: E2EESendChoice.stillCheckingTitle, message: E2EESendChoice.stillCheckingMessage,
                           choices: E2EESendChoice.stillChecking)
        }
        let title = hardFailure ? E2EESendChoice.blockedCaption(.failed) : E2EESendChoice.unavailableTitle
        return E2EEAsk(title: title, message: E2EESendChoice.message(hardFailure: hardFailure, cause: cause),
                       choices: E2EESendChoice.retryOrDontSend)
    }
}

enum CellularDownloadChoice: Equatable, CaseIterable {
    case downloadNow, waitForWiFi, notNow

    var label: String {
        switch self {
        case .downloadNow: "download now"
        case .waitForWiFi: "wait for wi-fi"
        case .notNow: "not now"
        }
    }
}
