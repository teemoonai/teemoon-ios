//
//  KnownMismatches.swift
//  teemoon
//
//  What the running comparison and the recipe check already found against one provider and model, kept across
//  record refreshes, and how a block that rests on it is worded (docs/UNBOUND_RUNNING.md).
//

import Foundation
import os

/// How a hard block is worded on every surface: the ask, the title chip, the hero, the refusal, the trust sheet.
/// Never a policy: the send is blocked under all of them.
enum BlockFraming: Equatable, Sendable {
    /// Hardware-established or failed evidence: "verification failed".
    case failed
    /// Only a running file or recipe against a log no hardware confirms. Never "verification failed", never tampering.
    case unconfirmed
    /// The same evidence while the read scope is still out: say nothing about the log's binding yet.
    case checking
    /// A known mismatch on a model near.ai no longer serves attested: no comparison can run, so no retry is offered
    /// and the line names the way out, another model.
    case cannotRecheck
    /// Nothing was found against the enclaves: a hardware check couldn't be done, and nothing may be sealed without it. Never "verification failed".
    case couldntCheck
}

/// How the recipe's row is worded on the trust sheet and in the re-check run. Words only.
struct RecipeWording: Equatable, Sendable {
    /// `ConfidentialSession.blockFraming`.
    var framing: BlockFraming? = nil
    /// A mismatch from before this record that the fresh check has not re-read as matching: it is its own row.
    var known = false
}

/// Mismatches found for this provider and model. A fetch failure, a timeout, a spent budget, a row past the pair
/// cap, a new record, a relaunch or a switch to another model never removes one: only a matching comparison in
/// this context does. Stored (`KnownMismatchStore`): a field added later must be optional, or every stored entry
/// stops decoding.
struct KnownMismatches: Equatable, Sendable, Codable {
    /// "commit|file|sha" of each mismatching file, and whether the log that pinned it was bound to hardware.
    private(set) var running: [String: Bool] = [:]
    private(set) var recipe = false
    /// More mismatching files than `maxRunning` were found: the rest are not listed, but the block stays (the value
    /// is whether any of them sat under a bound log). Never drop files to make room: that would end a block.
    private(set) var overflow: Bool? = nil

    /// The log supplies the keys, so the list is bounded.
    static let maxRunning = 64

    var hasRunning: Bool { !running.isEmpty || overflow != nil }
    /// Found under a hardware-bound log: the failed wording. The rest are unconfirmed.
    var hasConfirmedRunning: Bool { running.values.contains(true) || overflow == true }
    var isEmpty: Bool { !hasRunning && !recipe }

    static func key(_ s: ActionLogReading.Source) -> String { "\(s.commit)|\(s.file)|\(s.fileSHA256)" }

    /// Rows as they land: a mismatch is known from now on. Never removes, never weakens a confirmed finding.
    mutating func note(_ rows: [TrustScope.RunningRow]) {
        for row in rows where row.outcome == .mismatch {
            let key = Self.key(row.service.source)
            if running[key] == nil, running.count >= Self.maxRunning {
                overflow = (overflow ?? false) || row.logConfirmed
            } else {
                running[key] = (running[key] ?? false) || row.logConfirmed
            }
        }
    }

    /// A finished comparison's rows, the read scope's and every listed one's together. A known file leaves only by
    /// evidence as strong as the finding: (a) that same file, fetched now, matches; or (b) no log names it any more,
    /// no fetched row mismatches, and, if it was found under a bound log, every log here is bound too.
    /// A row past the pair cap is named but unread: it neither ends nor creates a block.
    /// `everyLogSeen` false (near.ai's enclave list failed to load or is absent, or the read enclave gave no log):
    /// the rows are not every log, so (b) never applies. Never pass true for a comparison that skipped a log.
    mutating func settle(_ rows: [TrustScope.RunningRow], everyLogSeen: Bool) {
        note(rows)
        let mismatched = Set(rows.filter { $0.outcome == .mismatch }.map { Self.key($0.service.source) })
        let verified = Set(rows.filter { $0.outcome == .verified }.map { Self.key($0.service.source) }).subtracting(mismatched)
        let named = Set(rows.map { Self.key($0.service.source) })
        let allConfirmed = rows.allSatisfy(\.logConfirmed)
        running = running.filter { key, confirmed in
            if verified.contains(key) { return false }
            if named.contains(key) || rows.isEmpty || !mismatched.isEmpty || !everyLogSeen { return true }
            return confirmed && !allConfirmed
        }
        // The unlisted rest can't be matched file by file: only every log seen and every row read and matching ends it.
        if let confirmed = overflow, everyLogSeen, !rows.isEmpty, rows.allSatisfy({ $0.outcome == .verified }),
           !confirmed || allConfirmed { overflow = nil }
    }

    /// The recipe check's verdict for the current record. Only a fetched recipe that matches ends it.
    mutating func settleRecipe(_ verdict: ModelLayerVerification?) {
        switch verdict {
        case .hashMismatch: recipe = true
        case .verified: recipe = false
        case .fetchFailed, .tooLarge, nil: break
        }
    }
}

/// `KnownMismatches` on disk, per provider id and model, so a relaunch cannot forget a block. Outside SwiftData:
/// one small UserDefaults entry. Never store anything of the user's here.
struct KnownMismatchStore: Sendable {
    struct Entry: Codable { var known: KnownMismatches; var savedAt: Double }
    static let key = "trust.knownMismatches"
    /// A stored value this build could not decode, kept as it was: the next save must never overwrite it.
    static let undecodableKey = "trust.knownMismatches.undecodable"
    /// Contexts kept. Past it the oldest OTHER context goes; the one being saved never does.
    static let maxContexts = 200
    /// nil: memory only (the host of a unit-test run), so one test's block is not the next test's.
    let defaults: UserDefaults?
    private let memory = LockedBox<[String: Entry]>([:])

    /// Computed: in a unit-test host each session gets its own memory, so one test's block is not the next one's.
    static var app: KnownMismatchStore { KnownMismatchStore(defaults: HostedTestRun.isActive ? nil : .standard) }

    init(defaults: UserDefaults?) { self.defaults = defaults }

    private func all() -> [String: Entry] {
        guard let defaults else { return memory.value }
        guard let data = defaults.data(forKey: Self.key) else { return [:] }
        if let entries = try? JSONDecoder().decode([String: Entry].self, from: data) { return entries }
        // A later build's shape, or a damaged value: keep the first such value for whoever can read it.
        if defaults.data(forKey: Self.undecodableKey) == nil {
            defaults.set(data, forKey: Self.undecodableKey)
            Logger(subsystem: "ai.teemoon", category: "confidential")
                .error("[known-mismatch] the stored entries did not decode; kept under the backup key")
        }
        return [:]
    }

    func load(_ context: String) -> KnownMismatches { all()[context]?.known ?? KnownMismatches() }

    /// An empty set removes the context's entry.
    func save(_ known: KnownMismatches, for context: String, now: Date = Date()) {
        var entries = all()
        entries[context] = known.isEmpty ? nil : Entry(known: known, savedAt: now.timeIntervalSince1970)
        while entries.count > Self.maxContexts,
              let oldest = entries.filter({ $0.key != context }).min(by: { $0.value.savedAt < $1.value.savedAt }) {
            entries.removeValue(forKey: oldest.key)
        }
        guard let defaults else { memory.value = entries; return }
        if entries.isEmpty { defaults.removeObject(forKey: Self.key) } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
