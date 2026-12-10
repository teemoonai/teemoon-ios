//
//  IncidentExposureCopy.swift
//  teemoon
//
//  Final wording (the maintainer 2026-11-26): change only with his go. Every user-visible string of the exposure
//  filter lives here, and IncidentExposureCopyTests scans this file: nothing may say an unmarked chat was not exposed.
//

import Foundation

enum IncidentExposureCopy {
    static let filterLabel = "may have been exposed"
    static let badge = "may have been exposed"
    static let dividerLink = "what happened"
    static let modelScopeOnly = "this incident affected one near.ai model. teemoon doesn't record which model each message used, so it can't mark chats."
    static let unreadableRecord = "teemoon couldn't read this incident's details. see near.ai's incident page."

    static func qualifier(dates: String) -> String {
        "encrypted near.ai messages sent during the \(dates) incident. teemoon can't tell which unencrypted near.ai messages were sent then, so other chats may also have been seen."
    }

    /// Followed by `dividerLink`, which opens the incident page and its summary.
    static func divider(dates: String) -> String {
        "messages above may have been seen during the \(dates) near.ai incident"
    }

    /// Reworded (the maintainer, pm 2026-11-28, "Reword now"; audit LOW, pm incident-exposure-filter.md): "teemoon found",
    /// because a re-asked reply restamps and a row written while the record loads reads unencrypted.
    static func emptyState(dates: String) -> String {
        "teemoon found no encrypted near.ai messages from \(dates). that doesn't mean nothing else was seen."
    }

    /// An incident still open (window.to null): the maintainer's wording, typed in ios 2026-11-26.
    static func openQualifier(from: String) -> String {
        "encrypted near.ai messages sent since the incident began on \(from). it isn't over, so new near.ai messages may be seen too. teemoon can't tell which unencrypted near.ai messages were sent, so other chats may also have been seen."
    }

    static func openDivider(from: String) -> String {
        "messages above may have been seen during the near.ai incident that began \(from) and isn't over"
    }

    static func openEmptyState(from: String) -> String {
        "no encrypted near.ai messages since \(from), when the incident began. that doesn't mean nothing else was seen."
    }

    /// Open: not closed, or no end date (index_page.py lets an open record carry both dates).
    static func isOpen(_ incident: AuditIndex.Incident) -> Bool {
        IncidentExposure.isOpen(incident)
    }

    /// The one entry point for views: an open incident never gets the dated wording (it would read as over).
    static func qualifier(_ incident: AuditIndex.Incident) -> String {
        isOpen(incident) ? openQualifier(from: firstDay(incident)) : qualifier(dates: dates(incident.window))
    }

    static func divider(_ incident: AuditIndex.Incident) -> String {
        isOpen(incident) ? openDivider(from: firstDay(incident)) : divider(dates: dates(incident.window))
    }

    static func emptyState(_ incident: AuditIndex.Incident) -> String {
        // Short months on this line only: the maintainer's approved text reads "6–8 nov." (android 22ce016f; pm 2026-11-29).
        isOpen(incident) ? openEmptyState(from: firstDay(incident))
            : emptyState(dates: IncidentDates.format(incident.window, short: true))
    }

    private static func firstDay(_ incident: AuditIndex.Incident) -> String {
        dates(.init(from: incident.window.from, to: nil))
    }

    /// The incident's own window as published ("6–8 november"), read in UTC; an open one reads as its first day.
    static func dates(_ window: AuditIndex.Incident.Window) -> String { IncidentDates.format(window) }

    /// Every string a view can show, rendered for the guard test with a sample window.
    static let sampleDates = "6\u{2013}8 november"
    static let sampleFrom = "6 november"
    static let all = [filterLabel, badge, dividerLink, modelScopeOnly, unreadableRecord,
                      qualifier(dates: sampleDates), divider(dates: sampleDates), emptyState(dates: sampleDates),
                      openQualifier(from: sampleFrom), openDivider(from: sampleFrom), openEmptyState(from: sampleFrom)] + IncidentDates.months
}
