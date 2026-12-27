//
//  ReadyNoticeCenter.swift
//  teemoon
//
//  Posts ReadyNotice's local notification when a turn ends while the app is away, holds the in-chat offer, and backs
//  the Settings switch. Local notifications only: no server, no remote push, no analytics.
//

import Foundation
import Observation
import UserNotifications
#if os(iOS)
import UIKit
#endif

/// The system notification APIs, as the center sees them. Tests pass a fake; nothing else calls them for a reply.
@MainActor
protocol ReadyNoticePosting: AnyObject {
    func permission() async -> ReadyNotice.Permission
    /// Raises the system prompt; true when notices are allowed after it.
    func requestPermission() async -> Bool
    func post(_ payload: ReadyNotice.Payload)
}

@Observable
@MainActor
final class ReadyNoticeCenter {
    static let shared = ReadyNoticeCenter(poster: SystemReadyNoticePoster(), defaults: .standard,
                                          isInBackground: ReadyNoticeCenter.appIsInBackground)

    /// Last read from the system; refreshed on each turn's end, on return to the app and on Settings' appear.
    private(set) var permission: ReadyNotice.Permission = .notAsked
    /// The chat whose reply ended while away and that should offer the heads-up. In memory: a relaunch drops it.
    private(set) var offerThreadID: UUID?
    /// The chat a tapped notice asks to open; ContentView opens it and clears this.
    var openRequest: UUID?
    private(set) var turnedOff: Bool {
        didSet { defaults.set(turnedOff, forKey: UserDefaultsKey.readyNoticeTurnedOff) }
    }
    private(set) var offerAnswered: Bool {
        didSet { defaults.set(offerAnswered, forKey: UserDefaultsKey.readyNoticeOfferAnswered) }
    }
    /// The latest turn end's check (it reads the system's permission first). Tests await it.
    @ObservationIgnored private(set) var lastSettle: Task<Void, Never>?

    @ObservationIgnored private let poster: any ReadyNoticePosting
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let isInBackground: @MainActor () -> Bool

    init(poster: any ReadyNoticePosting, defaults: UserDefaults, isInBackground: @escaping @MainActor () -> Bool) {
        self.poster = poster
        self.defaults = defaults
        self.isInBackground = isInBackground
        turnedOff = defaults.bool(forKey: UserDefaultsKey.readyNoticeTurnedOff)
        offerAnswered = defaults.bool(forKey: UserDefaultsKey.readyNoticeOfferAnswered)
    }

    /// The Settings switch: on only while iOS allows notices and the user has not turned them off here.
    var isOn: Bool { permission == .allowed && !turnedOff }

    /// Call when a live turn reaches its terminal state. Whether the app is away is read now, not after the await.
    func turnEnded(_ state: ReplyState, in threadID: UUID) {
        let away = isInBackground()
        let kind = ReadyNotice.kind(for: state)
        guard away, kind != nil else { return }
        lastSettle = Task { [weak self] in
            guard let self else { return }
            permission = await poster.permission()
            switch ReadyNotice.decide(kind, away: away, permission: permission, turnedOff: turnedOff,
                                      offerAnswered: offerAnswered) {
            case .post(let kind): poster.post(ReadyNotice.payload(kind, threadID: threadID))
            case .offer: offerThreadID = threadID
            case .nothing: break
            }
        }
    }

    func offerShows(in threadID: UUID?, sceneActive: Bool) -> Bool {
        ReadyNotice.offerShows(due: offerThreadID, open: threadID, sceneActive: sceneActive, permission: permission,
                               answered: offerAnswered)
    }

    /// The offer's "allow": the only path from the chat to the system prompt.
    func allow() async {
        offerAnswered = true
        offerThreadID = nil
        turnedOff = false
        _ = await poster.requestPermission()
        permission = await poster.permission()
    }

    /// The offer's "not now": quiet for this install unless the user turns it on in Settings.
    func notNow() {
        offerAnswered = true
        offerThreadID = nil
    }

    func refresh() async {
        permission = await poster.permission()
    }

    /// The Settings switch. `.openSystemSettings`: the caller opens iOS Settings (a refused prompt never shows again).
    @discardableResult
    func setOn(_ on: Bool) async -> ReadyNotice.TurnOnStep {
        guard on else {
            turnedOff = true
            return .done
        }
        turnedOff = false
        offerAnswered = true
        offerThreadID = nil
        permission = await poster.permission()
        let step = ReadyNotice.turnOn(permission: permission)
        guard step == .askSystem else { return step }
        _ = await poster.requestPermission()
        permission = await poster.permission()
        return .done
    }

    func tapped(userInfo: [AnyHashable: Any]) {
        if let id = ReadyNotice.threadID(fromUserInfo: userInfo) { open(id) }
    }

    func open(_ threadID: UUID) { openRequest = threadID }

    private static func appIsInBackground() -> Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }
}

@MainActor
final class SystemReadyNoticePoster: ReadyNoticePosting {
    func permission() async -> ReadyNotice.Permission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ payload: ReadyNotice.Payload) {
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.userInfo = payload.userInfo
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: payload.identifier, content: content, trigger: nil))
    }
}

/// Opens the tapped notice's chat. Set as the notification center's delegate before launch finishes.
final class ReadyNoticeTapDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReadyNoticeTapDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = ReadyNotice.threadID(fromUserInfo: response.notification.request.content.userInfo)
        if let id { Task { @MainActor in ReadyNoticeCenter.shared.open(id) } }
        completionHandler()
    }

    /// Notices are posted only while the app is away; one that lands as it comes back is not shown over it.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([])
    }
}

