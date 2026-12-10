//
//  ExposureFilter.swift
//  teemoon
//
//  Where the exposure filter is drawn (IncidentExposure decides which messages): the chats list's chip and capsules,
//  the transcript divider, the expert row's reach after the warning. Ports android ExposureFilter.kt (picks 4A / D1 / Q1).
//

import Foundation
import SwiftData

enum ExposureFilter {

    /// The incident a chat or a divider names: its dates as published (or the first day while open) and its page.
    struct Named: Equatable {
        let dates: String
        let url: URL
        let open: Bool
        let incident: AuditIndex.Incident

        func qualifier(count: Int) -> String {
            count == 0 ? IncidentExposureCopy.emptyState(incident) : IncidentExposureCopy.qualifier(incident)
        }
        var divider: String { IncidentExposureCopy.divider(incident) }
    }

    /// D1: the rule sits after `afterID`; `named` is the incident that marked this chat.
    struct Divider: Equatable {
        let afterID: UUID
        let named: Named
        var dates: String { named.dates }
        var url: URL { named.url }
        var open: Bool { named.open }
    }

    struct State: Equatable {
        /// Thread id → the incident that marked it.
        let byChat: [UUID: Named]
        /// The latest of the incidents that marked a chat, else the latest published.
        let qualifier: Named?
        /// An incident is in its everyday period: the chip and capsules are on the list.
        let onList: Bool
        /// The expert view's incidents row offers the filter (any published incident).
        let reachableFromExpert: Bool
        /// near.ai is or was used here (`isNearAIUser`).
        var nearaiUser = false

        var marked: Set<UUID> { Set(byChat.keys) }
        var count: Int { byChat.count }
        var filter: IncidentExposure.Filter { byChat.isEmpty ? .qualifiedEmpty : .affected(count: byChat.count) }
        /// Any published incident and a near.ai user, at any count and after the everyday period: 0 marked is the
        /// qualified empty state. Never tie it back to `onList` or `count` (pm 2026-12-06).
        func chipsShown(filtering: Bool) -> Bool { (reachableFromExpert && nearaiUser) || filtering }
        /// Never on an unmarked chat, and gone with the warning (Q1).
        func badge(_ threadID: UUID, filtering: Bool) -> Bool { (onList || filtering) && byChat[threadID] != nil }

        /// The chats list's first ChatFilter (kit chatfilter.json): the marked chats, offered per `chipsShown`.
        func chatFilter() -> ChatFilter {
            let marked = marked
            return ChatFilter(id: ExposureFilter.chatFilterID, label: IncidentExposureCopy.filterLabel, keeps: { marked.contains($0) },
                              count: count, shownWhen: { chipsShown(filtering: $0) }, qualifier: qualifier?.qualifier(count: count),
                              link: qualifier.map { ChatFilter.Link(label: IncidentExposureCopy.dividerLink, url: $0.url) },
                              warn: true, offersDeleteAll: true)
        }

        static let none = State(byChat: [:], qualifier: nil, onList: false, reachableFromExpert: false)
    }

    static let chatFilterID = "exposed"

    /// The published records the filter may read, page → record: provider:nearai, open or closed.
    @MainActor
    static func incidents(_ audit: AuditIndex) -> [String: AuditIndex.Incident] {
        (audit.index?.incidents?.records ?? [:]).filter { IncidentExposure.matchesStoredHistory($0.value) }
    }

    /// The windows to ask the store about, each as the rule marks it (IncidentExposure.markingWindow).
    static func windows(_ incidents: [String: AuditIndex.Incident], now: Date) -> [Range<Date>] {
        incidents.sorted { $0.key < $1.key }.compactMap { IncidentExposure.markingWindow($0.value, now: now) }
    }

    private static func named(_ page: String, _ incident: AuditIndex.Incident) -> Named {
        Named(dates: IncidentNotice.dates(incident), url: IncidentNotice.url(page), open: IncidentNotice.isOpen(incident), incident: incident)
    }

    /// A near.ai place or key, a sealed message, or an imported near.ai chat (the maintainer, pm 2026-12-06 12:30).
    static func isNearAIUser(configured: Bool, sealedHistory: Bool, importedHistory: Bool) -> Bool {
        configured || sealedHistory || importedHistory
    }

    /// `candidates`: thread id → its stored messages, for the chats the store found with a sealed message in a window.
    static func state(_ incidents: [String: AuditIndex.Incident], candidates: [UUID: [Message]], nearaiUser: Bool,
                      now: Date, firstSeen: IncidentNotice.FirstSeen = IncidentNotice.deviceFirstSeen) -> State {
        guard !incidents.isEmpty else { return .none }
        var byChat: [UUID: Named] = [:]
        for (id, rows) in candidates { if let d = divider(rows, incidents: incidents, now: now) { byChat[id] = d.named } }
        let sorted = incidents.sorted { $0.key < $1.key }
        let markers = sorted.filter { e in byChat.values.contains { $0.url == IncidentNotice.url(e.key) } }
        var latest: (key: String, value: AuditIndex.Incident)?
        for e in markers.isEmpty ? sorted : markers where latest.map({ e.value.window.from > $0.value.window.from }) ?? true { latest = e }
        return State(byChat: byChat, qualifier: latest.map { named($0.key, $0.value) },
                     onList: incidents.values.contains { IncidentWarning.level(of: $0, now: now, firstSeen: firstSeen($0)) == .everyday },
                     reachableFromExpert: true, nearaiUser: nearaiUser)
    }

    /// D1: after the LAST message the rule marks, in conversation order; it names the incident whose reach that is
    /// (the furthest, the later window on a tie). nil when nothing in this chat is marked.
    static func divider(_ messages: [Message], incidents: [String: AuditIndex.Incident], now: Date) -> Divider? {
        guard !incidents.isEmpty, !messages.isEmpty else { return nil }
        let ordered = IncidentExposure.conversationOrder(messages, id: \.id, timestamp: \.timestamp)
        let turns = ordered.map { IncidentExposure.Turn(role: $0.role, timestamp: $0.timestamp, isE2EE: $0.isE2EE) }
        var best: (page: String, incident: AuditIndex.Incident, last: Int)?
        for (page, incident) in incidents.sorted(by: { $0.key < $1.key }) {
            guard let last = IncidentExposure.exposure(of: turns, incidents: [incident], now: now).marked.last else { continue }
            if let b = best, (last, incident.window.from) <= (b.last, b.incident.window.from) { continue }
            best = (page, incident, last)
        }
        guard let best else { return nil }
        return Divider(afterID: ordered[best.last].id, named: named(best.page, best.incident))
    }
}

/// The store's first pass: reads only the chats holding a sealed message inside one window. No schema change.
enum ExposureCandidates {
    @MainActor
    static func fetch(windows: [Range<Date>], in context: ModelContext) throws -> [UUID: [Message]] {
        var threads: [UUID: Thread] = [:]
        let existing = try ThreadRows(in: context)
        for w in windows {
            let lo = w.lowerBound, hi = w.upperBound
            let rows = try context.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.isE2EE && $0.timestamp >= lo && $0.timestamp < hi }))
            for row in rows { if let t = existing.thread(of: row) { threads[t.id] = t } }
        }
        return threads.mapValues(\.messages)
    }
}

/// What the store says of near.ai use: any sealed message, any imported near.ai chat. No schema change, so an
/// untitled import (no title source) is not seen; near.ai is the only import source.
enum NearAIHistory {
    @MainActor
    static func read(in context: ModelContext) throws -> (sealed: Bool, imported: Bool) {
        var sealed = FetchDescriptor<Message>(predicate: #Predicate { $0.isE2EE })
        sealed.fetchLimit = 1
        return (try context.fetchCount(sealed) > 0, try imported(in: context))
    }

    @MainActor
    private static func imported(in context: ModelContext) throws -> Bool {
        let source: String? = ChatTitleSource.imported.rawValue
        var titled = FetchDescriptor<Thread>(predicate: #Predicate { $0.titleSourceRaw == source })
        titled.fetchLimit = 1
        if try context.fetchCount(titled) > 0 { return true }
        // A stored title with no source predates titles and came from the importer (ChatTitleWrite.effectiveSource).
        let legacy = try context.fetch(FetchDescriptor<Thread>(predicate: #Predicate { $0.titleSourceRaw == nil && $0.title != nil }))
        return legacy.contains { ChatTitleWrite.effectiveSource(title: $0.title, source: nil) == .imported }
    }
}

/// Approved: the maintainer 2026-11-27, typed in android ("go on the strings, orange for both"). Guarded with the exposure copy.
enum ExposureFilterCopy {
    static let allChats = "all"
    static let deleteThese = "delete these chats"
    static func deleteTitle(_ n: Int) -> String { n == 1 ? "delete 1 chat?" : "delete \(n) chats?" }
    static func deleteMessage(_ n: Int) -> String {
        (n == 1 ? "this chat is" : "these \(n) chats are") + " removed from this phone. it can't be undone. this doesn't delete any copy near.ai kept."
    }
    static let cancel = "cancel"
    static let delete = "delete"
    static let all = [allChats, deleteThese, deleteTitle(1), deleteTitle(3), deleteMessage(1), deleteMessage(3), cancel, delete]
}
