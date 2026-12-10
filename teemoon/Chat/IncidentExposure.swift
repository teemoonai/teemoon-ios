//
//  IncidentExposure.swift
//  teemoon
//
//  Which messages of a chat MAY have been seen during a published near.ai incident, from stored history and
//  index.json `incidents` only (1.1.2 spec INCIDENT_EXPOSURE_FILTER, audit-read 2026-11-25). Vectors: conformance/exposure.json.
//

import Foundation

enum IncidentExposure {

    /// One stored message, in conversation order (the order the request carried it), never re-sorted here.
    struct Turn: Equatable {
        let role: Role
        let timestamp: Date
        let isE2EE: Bool
    }

    struct Result: Equatable {
        let affected: Bool
        /// Conversation-order indices that may have been exposed.
        let marked: [Int]

        static let unmarked = Result(affected: false, marked: [])
    }

    /// The chats-list filter. There is no plain "none": an empty filter is always the sealed-only qualified state.
    enum Filter: Equatable {
        case qualifiedEmpty
        case affected(count: Int)

        var count: Int {
            if case .affected(let count) = self { return count }
            return 0
        }
        var qualifiedEmpty: Bool { self == .qualifiedEmpty }
    }

    static let providerID = "nearai"

    /// A record scoped only to a model or image can't be matched: no message stores either.
    static func matchesStoredHistory(_ incident: AuditIndex.Incident) -> Bool {
        incident.scope.contains { $0.kind == "provider" && $0.id == providerID }
    }

    /// A date-only bound widens to every time zone (from at UTC+14, to at UTC−12); an unreadable bound matches nothing.
    static func window(_ window: AuditIndex.Incident.Window, now: Date) -> Range<Date>? {
        guard let from = bound(window.from, dayStartOffset: 14 * 3600) else { return nil }
        let until: Date
        if let to = window.to {
            guard let end = bound(to, dayStartOffset: -12 * 3600, nextDay: true) else { return nil }
            until = end
        } else {
            until = Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.nextUp)
        }
        return from < until ? from..<until : nil
    }

    /// A date-only value is that day's start at the given zone offset (or the next day's, exclusive); an instant is exact.
    private static func bound(_ s: String, dayStartOffset: TimeInterval, nextDay: Bool = false) -> Date? {
        switch AuditIndex.Incident.Window.bound(s) {
        case .day(let midnightUTC): return midnightUTC.addingTimeInterval((nextDay ? 86400 : 0) - dayStartOffset)
        case .instant(let instant): return nextDay ? Date(timeIntervalSinceReferenceDate: instant.timeIntervalSinceReferenceDate.nextUp) : instant
        case nil: return nil
        }
    }

    /// A user row's reply is the first assistant row after it, over system rows; a user row first means no reply.
    static func reply(to index: Int, in turns: [Turn]) -> Int? {
        guard turns[index].role == .user,
              let next = turns.indices.dropFirst(index + 1).first(where: { turns[$0].role == .user || turns[$0].role == .assistant })
        else { return nil }
        return turns[next].role == .assistant ? next : nil
    }

    /// Open = not closed OR no end date; the copy and the marks both follow this one test.
    static func isOpen(_ incident: AuditIndex.Incident) -> Bool {
        incident.status != "closed" || incident.window.to == nil
    }

    /// An open record runs up to now whatever its `to` says: its copy tells the user new messages may be seen.
    /// The store's first pass (ExposureFilter.windows) reads this too, or it would skip a chat before the rule ran.
    static func markingWindow(_ incident: AuditIndex.Incident, now: Date) -> Range<Date>? {
        window(isOpen(incident) ? .init(from: incident.window.from, to: nil) : incident.window, now: now)
    }

    static func exposure(of turns: [Turn], incidents: [AuditIndex.Incident], now: Date) -> Result {
        var reach: Int?
        for incident in incidents where matchesStoredHistory(incident) {
            guard let window = markingWindow(incident, now: now),
                  let last = turns.indices.last(where: { turns[$0].isE2EE && window.contains(turns[$0].timestamp) })
            else { continue }
            reach = max(reach ?? 0, reply(to: last, in: turns) ?? last)
        }
        guard let reach else { return .unmarked }
        return Result(affected: true, marked: Array(0...reach))
    }

    static func filter(_ results: [Result]) -> Filter {
        let count = results.filter(\.affected).count
        return count == 0 ? .qualifiedEmpty : .affected(count: count)
    }

    /// Imported rows carry the import's name-based ids (`ImportKey`, version 5); teemoon writes random ones (version 4).
    static func wasImported(_ id: UUID) -> Bool {
        id.uuid.6 >> 4 == 5
    }

    /// The import created the chat, so its rows went first in every request, whatever near.ai times they carry.
    static func conversationOrder<Row>(_ rows: [Row], id: (Row) -> UUID, timestamp: (Row) -> Date) -> [Row] {
        rows.enumerated().sorted { a, b in
            let ia = wasImported(id(a.element)), ib = wasImported(id(b.element))
            if ia != ib { return ia }
            let ta = timestamp(a.element), tb = timestamp(b.element)
            return ta != tb ? ta < tb : a.offset < b.offset
        }.map(\.element)
    }

    static func turns(_ messages: [Message]) -> [Turn] {
        conversationOrder(messages, id: \.id, timestamp: \.timestamp)
            .map { Turn(role: $0.role, timestamp: $0.timestamp, isE2EE: $0.isE2EE) }
    }
}
