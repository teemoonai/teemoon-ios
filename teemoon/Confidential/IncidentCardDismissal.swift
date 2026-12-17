//
//  IncidentCardDismissal.swift
//  teemoon
//
//  The incident card's X (#60). Display only: never read it from a lock, verdict, tint or send gate
//  (IncidentCardDismissalTests). UserDefaults, never the chat store.
//

import Foundation

struct IncidentCardDismissal {
    let store: UserDefaults
    nonisolated(unsafe) static var shared = IncidentCardDismissal(store: .standard)

    /// The X's hit target, points.
    static let target: CGFloat = 44

    /// "incidentCardDismissed.<page>|<revision>": an update or another page is a new key, so its card shows again.
    static func key(_ notice: IncidentNotice.Notice) -> String {
        "incidentCardDismissed.\(notice.page)|\(revision(notice.incident))"
    }

    /// The published update time; without one, what an update changes: status, window end, summary.
    static func revision(_ i: AuditIndex.Incident) -> String {
        i.updated ?? "\(i.status)|\(i.window.to ?? "open")|\(fnv1a64(i.summary ?? ""))"
    }

    /// FNV-1a 64 over UTF-8, 16 lowercase hex digits: stable across launches and platforms, unlike `hashValue`.
    static func fnv1a64(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let hex = String(h, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    func isDismissed(_ notice: IncidentNotice.Notice) -> Bool { store.bool(forKey: Self.key(notice)) }
    func dismiss(_ notice: IncidentNotice.Notice) { store.set(true, forKey: Self.key(notice)) }

    /// The card: the strongest everyday notice not dismissed. The incidents list and sheets keep reading every notice.
    func card(_ notices: [IncidentNotice.Notice]) -> IncidentNotice.Notice? {
        notices.first { $0.everyday && !isDismissed($0) }
    }
}
