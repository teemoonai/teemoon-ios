//
//  SendChoices.swift
//  teemoon
//
//  The three-way questions, in order, the way out last. Shown as action sheets on iOS and bottom sheets on Android
//  (UI audit, pm 2026-10-25); SendChoicesTests pins the order and the words.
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
        case .retryVerification: "retry verification"
        case .sendAnyway: "send without encryption"
        case .dontSend: "don't send"
        case .sendSealedUnconfirmed: "send anyway"
        case .wait: "wait"
        case .fixKey: KeyRejectedCopy.fixKey
        }
    }

    /// Red: the message leaves without the seal.
    var isDestructive: Bool { self == .sendAnyway }

    /// A hard break, or no verified key (mustRefuseUnsealedSend): nothing can be sent, so never "send without encryption".
    static let retryOrDontSend: [E2EESendChoice] = [.retryVerification, .dontSend]

    static let stillChecking: [E2EESendChoice] = [.sendSealedUnconfirmed, .wait]
    static let stillCheckingTitle = "still checking near.ai's hardware"
    static let stillCheckingMessage = "some checks haven't finished. your message would still be sealed to the model's key, but the hardware behind that key isn't confirmed yet."

    /// DRAFT (verify-deadline, 2026-11-14): near.ai's tier list never came. Nothing reloads it, so no "wait".
    static let tierUncheckedTitle = "couldn't confirm near.ai's hardware"
    /// the maintainer approved this body as written (card near-verify-deadline, 2026-11-14); don't lengthen it without him.
    static let tierUncheckedMessage = VerdictDeadline.tierReason
    static let tierUnchecked: [E2EESendChoice] = [.sendSealedUnconfirmed, .dontSend]
    /// Title: card trust-copy-sweep-111 v4 (A8). A failed list is no sealed send (1.1.2), so no "send anyway" and no "wait".
    static let listFailedTitle = "couldn't load near.ai's list of enclaves"
    /// the maintainer approved this body as written (copy yes, 2026-11-25); don't change it without him.
    static let listFailedMessage = "teemoon couldn't check the other enclaves near.ai lists for this model, which hold the same key, so nothing is sent. retry verification to ask near.ai for the list again."
    static let listFailed: [E2EESendChoice] = retryOrDontSend

    static let keyRejected: [E2EESendChoice] = [.fixKey, .dontSend]

    static let unavailableTitle = "end-to-end encryption unavailable"
    static let unavailableMessage = "teemoon couldn't seal this message to the model's enclave key. nothing has been sent."

    /// `cause` is the session's degrade reason; only a hard break names it.
    static func message(hardFailure: Bool, cause: String?) -> String {
        guard hardFailure else { return unavailableMessage }
        let cause = cause ?? "end-to-end encryption couldn't be set up for this provider."
        return "\(cause) sending is blocked until this re-verifies. this could mean the enclave was tampered with or the connection was intercepted."
    }
}

/// near.ai rejected the saved key (1.1.2). Final wording (the maintainer, typed in ios 2026-11-26): change only with his go.
enum KeyRejectedCopy {
    static let reason = "near.ai rejected this key, so teemoon couldn't check its enclaves."
    static let askTitle = "near.ai rejected this key"
    static let askMessage = "near.ai didn't accept the api key saved for this setup, so teemoon couldn't check its enclaves and nothing is sent. fix the key and teemoon checks again."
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

    /// `pendingAsk`: the kind still pending when the settle timeout asked, nil when no pending ask is up.
    /// `deadlinePassed`: the checks gave up (`ConfidentialSession.deadlinePassed`), so nothing is "still checking".
    /// `enclaveListFailed`: `ConfidentialSession.enclaveListFailedAsks`; it outranks every soft ask, since nothing may send.
    /// `keyRejected`: `ConfidentialSession.keyRejectedAsks`; it outranks the list's ask, whose retry asks with the same key.
    /// `readNodeUnreached`: `ConfidentialSession.readNodeUnreachedAsks`; nothing may send, so never a still-checking ask.
    static func make(hardFailure: Bool, pendingAsk: ConfidentialSession.PendingKind?,
                     softButSealed: Bool, cause: String?,
                     deadlinePassed: Bool = false, enclaveListFailed: Bool = false, keyRejected: Bool = false,
                     readNodeUnreached: Bool = false) -> E2EEAsk {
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
        if !hardFailure, pendingAsk == nil, deadlinePassed, softButSealed {
            return E2EEAsk(title: E2EESendChoice.tierUncheckedTitle, message: E2EESendChoice.tierUncheckedMessage,
                           choices: E2EESendChoice.tierUnchecked)
        }
        if !hardFailure, pendingAsk != nil || softButSealed {
            return E2EEAsk(title: E2EESendChoice.stillCheckingTitle, message: E2EESendChoice.stillCheckingMessage,
                           choices: E2EESendChoice.stillChecking)
        }
        let title = hardFailure ? "verification failed — sending blocked" : E2EESendChoice.unavailableTitle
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
