//
//  IncidentSheet.swift
//  teemoon
//
//  The near.ai incident's one-time sheet, as data (the lock's colour is the trust hero's: TrustHero). Ports android IncidentSheet.kt
//  (b253688a + e13abe87, the maintainer's pick "B + lock tweak", 2026-11-27). Views switch on these; nothing here draws.
//

import Foundation
import Observation

/// Which incident records' sheets this device has closed, across launches: a UserDefaults key per record, no SwiftData.
@Observable
@MainActor
final class IncidentSheetSeen {
    static let shared = IncidentSheetSeen()

    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped on every first markSeen, so a view reading isSeen re-reads it.
    private(set) var revision = 0

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func isSeen(_ n: IncidentNotice.Notice) -> Bool {
        _ = revision
        return defaults.bool(forKey: Self.key(n))
    }

    func markSeen(_ n: IncidentNotice.Notice) {
        guard !isSeen(n) else { return }
        defaults.set(true, forKey: Self.key(n))
        revision += 1
    }

    nonisolated static let keyPrefix = "incidentSheetSeen."
    /// The record as it was: a page reopened, or given another window, is a new notice. Never key on the page alone.
    nonisolated static func key(_ n: IncidentNotice.Notice) -> String {
        keyPrefix + [n.page, n.incident.status, n.incident.window.from, n.incident.window.to ?? ""].joined(separator: "|")
    }
}

/// The sheet and the lock. Reads every everyday notice, not the first: `shown` sorts by level alone.
enum IncidentSheetRule {
    /// The first everyday record this device hasn't seen, an open one before a closed one.
    static func sheet(_ notices: [IncidentNotice.Notice], seen: (IncidentNotice.Notice) -> Bool) -> IncidentNotice.Notice? {
        let due = notices.filter { $0.everyday && !seen($0) }
        return due.first(where: \.open) ?? due.first
    }

    // The lock has no rule of its own: it is the hero's colour, and TrustHero.incidentDemotes feeds both.
}

/// The sheet is presented by its notice; one record, one sheet.
extension IncidentNotice.Notice: Identifiable {
    var id: String { IncidentSheetSeen.key(self) }
}
