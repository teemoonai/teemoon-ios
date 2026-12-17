//
//  IncidentNotice.swift
//  teemoon
//
//  What the screens may show of a provider incident (IncidentWarning): the summary verbatim, its audits page, the
//  level. Ports android IncidentNotice.kt (1.1.2 trust UI, picks 3A / Q1). An open incident warns on every view.
//

import Foundation

enum IncidentNotice {
    struct Notice: Equatable {
        /// The audits repo page path (index.json `incidents` key).
        let page: String
        let incident: AuditIndex.Incident
        /// The window as published ("6–8 november"); while open, its first day alone.
        let dates: String
        /// index.json's summary, verbatim; nil when the record carries none.
        let summary: String?
        /// What "what happened" opens.
        let url: URL
        /// everyday: card, the chat's one-time sheet and the warning slot; expertOnly: the expert view's incidents row alone (Q1).
        let level: IncidentWarning.Level

        var everyday: Bool { level == .everyday }
        var open: Bool { IncidentNotice.isOpen(incident) }
        /// `dates` with three-letter months, "6–8 nov" (or "6 nov" while open): the one-time sheet's title.
        var shortDates: String { IncidentNotice.dates(incident, short: true) }
    }

    static func isOpen(_ incident: AuditIndex.Incident) -> Bool { IncidentExposure.isOpen(incident) }

    /// Open: window.from's day alone, even when an open record sets an end. Marking still reads window.to (IncidentExposure).
    static func dates(_ incident: AuditIndex.Incident, short: Bool = false) -> String {
        isOpen(incident) ? IncidentDates.format(.init(from: incident.window.from, to: nil), short: short)
            : IncidentDates.format(incident.window, short: short)
    }

    /// The same base every audit link uses: no new host.
    static func url(_ page: String) -> URL { URL(string: "\(AuditIndex.webBase)/\(page)")! }

    typealias FirstSeen = (AuditIndex.Incident) -> Date?
    static let deviceFirstSeen: FirstSeen = { IncidentFirstSeen.date(for: $0, in: IncidentFirstSeen.store) }

    private static func notice(_ page: String, _ incident: AuditIndex.Incident, now: Date, firstSeen: FirstSeen) -> Notice {
        Notice(page: page, incident: incident, dates: dates(incident),
               summary: incident.summary.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
               url: url(page), level: IncidentWarning.level(of: incident, now: now, firstSeen: firstSeen(incident)))
    }

    private static func strongestFirst(_ notices: [Notice]) -> [Notice] {
        notices.enumerated().sorted { $0.element.level != $1.element.level ? $0.element.level > $1.element.level : $0.offset < $1.offset }
            .map(\.element)
    }

    /// The notices a chat shows, strongest first, open ones included; a match with no page (a bare list) is dropped.
    static func shown(_ result: IncidentWarning.Result, now: Date, firstSeen: FirstSeen = deviceFirstSeen) -> [Notice] {
        strongestFirst(result.matching.compactMap { m in m.page.map { notice($0, m.incident, now: now, firstSeen: firstSeen) } })
    }

    /// Every published incident, open or closed, for views that are not about one chat's path.
    @MainActor
    static func all(_ audit: AuditIndex, now: Date, firstSeen: FirstSeen = deviceFirstSeen) -> [Notice] {
        let records = (audit.index?.incidents?.records ?? [:]).sorted { $0.key < $1.key }
        return strongestFirst(records.map { notice($0.key, $0.value, now: now, firstSeen: firstSeen) })
    }
}

/// An incident window as published, "6–8 november", read in UTC, no year. The one formatter: the exposure copy delegates.
enum IncidentDates {
    /// `short`: three-letter months ("6–8 nov"), the one-time sheet's title; the same window, the same rules.
    static func format(_ window: AuditIndex.Incident.Window, short: Bool = false) -> String {
        guard let from = day(window.from, short: short) else { return "" }
        guard let toBound = window.to, let to = day(toBound, short: short) else { return "\(from.day) \(from.month)" }
        if from == to { return "\(from.day) \(from.month)" }
        if from.month == to.month { return "\(from.day)\u{2013}\(to.day) \(from.month)" }
        return "\(from.day) \(from.month)\u{2013}\(to.day) \(to.month)"
    }

    private struct Day: Equatable { let day: Int; let month: String }

    private static let utc: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    private static func day(_ bound: String, short: Bool) -> Day? {
        let date: Date
        switch AuditIndex.Incident.Window.bound(bound) {
        case .day(let d)?, .instant(let d)?: date = d
        case nil: return nil
        }
        let c = utc.dateComponents([.day, .month], from: date)
        guard let d = c.day, let m = c.month, (1...12).contains(m) else { return nil }
        return Day(day: d, month: short ? String(months[m - 1].prefix(3)) : months[m - 1])
    }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august",
                         "september", "october", "november", "december"]
}

/// Approved: the maintainer 2026-11-27, typed in android ("go on the strings, orange for both"). Nothing here may imply an unmarked chat wasn't exposed.
enum IncidentNoticeCopy {
    static func title(dates: String) -> String { "near.ai incident, \(dates)" }
    static func titleOpen(since: String) -> String { "near.ai incident, since \(since)" }
    static func title(_ n: IncidentNotice.Notice) -> String { n.open ? titleOpen(since: n.dates) : title(dates: n.dates) }
    static let expertSection = "incidents"
    static let showAffected = "show chats that may have been exposed"
    /// The card's X, read by VoiceOver only (#60).
    static let dismiss = "dismiss"

    static let sampleDates = "6\u{2013}8 november"
    static let all = [title(dates: sampleDates), titleOpen(since: "6 november"), expertSection, showAffected, dismiss]
}

/// The one-time incident sheet. Approved: the maintainer 2026-11-27 in pm ("Approve").
/// The summary, "what happened" and showAffected are approved elsewhere. A change here is a new go.
enum IncidentSheetCopy {
    static func title(dates: String) -> String { "near.ai had a security incident, \(dates)" }
    static func titleOpen(began: String) -> String { "near.ai has a security incident that began \(began)" }
    static let gotIt = "got it"
    /// The open form while the incident is open (no end, or not closed), else the dated one.
    static func title(_ n: IncidentNotice.Notice) -> String { n.open ? titleOpen(began: n.shortDates) : title(dates: n.shortDates) }

    static let all = [title(dates: "6\u{2013}8 nov"), titleOpen(began: "6 nov"), gotIt]

    /// For drawing only: the dates never break across lines. Never pin or compare this form; the copy above is the approved text.
    static func drawn(_ title: String) -> String {
        title.replacingOccurrences(of: "\u{2013}", with: "\u{2013}\u{2060}")
            .replacingOccurrences(of: #"(\d) ([a-z]+)$"#, with: "$1\u{00A0}$2", options: .regularExpression)
    }
}
