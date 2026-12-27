//
//  ReadyNotice.swift
//  teemoon
//
//  The local notification for a reply that ends while the app is in the background: whether one posts, what it says,
//  and when the in-chat offer to turn it on shows. Pure; ReadyNoticeCenter acts on it.
//

import Foundation

enum ReadyNotice {
    enum Kind: Equatable, Sendable {
        case ready
        case didntFinish
    }

    enum Permission: Equatable, Sendable {
        case notAsked
        case allowed
        case denied
    }

    enum Decision: Equatable, Sendable {
        case nothing
        case post(Kind)
        /// Permission was never asked: the chat offers it when the user is back.
        case offer
    }

    /// Never add the chat's title, a message's words or the model's name here: the lock screen shows all of it.
    struct Payload: Equatable, Sendable {
        let identifier: String
        let title: String
        let body: String
        let threadID: UUID
        var userInfo: [String: String] { [ReadyNotice.threadIDKey: threadID.uuidString] }
    }

    static let threadIDKey = "threadID"

    /// The user's own stop, and a turn that never became a reply (restored, discarded, returned), say nothing.
    static func kind(for ended: ReplyState) -> Kind? {
        switch ended {
        case .complete: .ready
        case .failed, .decryptFailed, .cutOff, .interrupted: .didntFinish
        default: nil
        }
    }

    static func decide(_ kind: Kind?, away: Bool, permission: Permission, turnedOff: Bool,
                       offerAnswered: Bool) -> Decision {
        guard away, let kind, !turnedOff else { return .nothing }
        switch permission {
        case .allowed: return .post(kind)
        case .notAsked: return offerAnswered ? .nothing : .offer
        case .denied: return .nothing
        }
    }

    /// One identifier per chat, so a newer notice replaces the older one.
    static func identifier(threadID: UUID) -> String { "reply-notice.\(threadID.uuidString)" }

    static func payload(_ kind: Kind, threadID: UUID) -> Payload {
        switch kind {
        case .ready:
            Payload(identifier: identifier(threadID: threadID), title: Words.readyTitle, body: "", threadID: threadID)
        case .didntFinish:
            Payload(identifier: identifier(threadID: threadID), title: Words.failedTitle, body: Words.failedBody,
                    threadID: threadID)
        }
    }

    static func threadID(fromUserInfo info: [AnyHashable: Any]) -> UUID? {
        (info[threadIDKey] as? String).flatMap(UUID.init(uuidString:))
    }

    /// In the chat whose reply ended while away, once the app is in front again, until answered.
    static func offerShows(due: UUID?, open: UUID?, sceneActive: Bool, permission: Permission,
                           answered: Bool) -> Bool {
        guard let due, due == open, sceneActive else { return false }
        return permission == .notAsked && !answered
    }

    enum TurnOnStep: Equatable, Sendable {
        case done
        case askSystem
        /// iOS asks once; after a no, only its Settings can turn notifications on.
        case openSystemSettings
    }

    static func turnOn(permission: Permission) -> TurnOnStep {
        switch permission {
        case .allowed: .done
        case .notAsked: .askSystem
        case .denied: .openSystemSettings
        }
    }

    /// The offer's line, the switch and its footers are approved (2026-12-26); the others are DRAFT wording (2026-12-19). The two notices are Android's
    /// (TurnNotification.Ready and the failure notice); keep them content-free.
    enum Words {
        /// DRAFT — notification title, reply finished.
        static let readyTitle = "your answer is ready"
        /// DRAFT — notification title, reply failed.
        static let failedTitle = "that turn didn't finish"
        /// DRAFT — notification body, reply failed.
        static let failedBody = "open to see why"
        /// The in-chat offer.
        static let offerLine = "get a notice when a reply finishes while you're away?"
        /// DRAFT — the offer's button that raises the system prompt.
        static let offerAllow = "allow"
        /// DRAFT — the offer's dismiss button.
        static let offerNotNow = "not now"
        /// Settings → chats switch.
        static let settingsToggle = "notify when a reply finishes"
        /// Settings → chats footer.
        static let settingsFooter = "only when teemoon is in the background. alerts hide message text."
        /// Settings → chats footer, notifications refused in iOS Settings.
        static let settingsFooterDenied = "notifications are off for teemoon. turning this on opens iOS settings."
    }
}
