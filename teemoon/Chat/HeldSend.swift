//
//  HeldSend.swift
//  teemoon
//
//  Questions sent while their phone model was still downloading ( 4a). The question is an ordinary saved Message;
//  this remembers, across launches, which ones wait for which model. Release is ChatViewModel.takeHeldRelease, then
//  the ordinary retry — never send from here. A stopped download ends its holds in HeldSendStops, wired at the app
//  entry. A held question is phone-only until a phone turn answers it (wireHistory). See HeldSendTests,
//  HeldSendReleaseAuditTests, HeldSendPhoneOnlyTests.
//

import Foundation
import SwiftData
import os

private let heldLog = Logger(subsystem: "ai.teemoon", category: "held-send")

/// Every key a stored entry may carry; anything else reads as unreadable.
protocol HeldSendShape { static var storedKeys: Set<String> { get } }
extension HeldSendStore.Held: HeldSendShape {
    static let storedKeys: Set<String> = ["threadID", "messageIDs", "modelID"]
}
extension HeldSendStore.PhoneOnly: HeldSendShape {
    static let storedKeys: Set<String> = ["threadID", "messageID", "ended", "modelID", "replies", "release", "kept"]
}

/// Main actor only: every read and write happens there (reads elsewhere are unreadable, writes elsewhere refused).
final class HeldSendStore {
    /// One chat's questions waiting for one phone model; a chat may hold for two models at once.
    struct Held: Codable, Equatable {
        var threadID: UUID
        /// Oldest first. Release asks the newest; the others are its context.
        var messageIDs: [UUID]
        var modelID: String
    }

    /// A question held for the phone that no phone turn has answered. Never on the wire to another place, whatever
    /// became of its hold. `ended`: no turn for it began ("not sent"). `modelID`: the phone model it was asked of;
    /// its retry goes only there (nil: saved before the field and in no hold to read it from; it shows no retry).
    /// `replies`: phone replies whose history carried it (they may paraphrase it); phone-only with it, cleared with it.
    struct PhoneOnly: Codable, Equatable {
        var threadID: UUID
        var messageID: UUID
        var ended: Bool
        var modelID: String?
        var replies: [UUID]? = nil
        /// The questions its release took together (one turn asks them all); set at the take, cleared when it ends.
        var release: [UUID]? = nil
        /// A completed phone turn sent it as history, so no release asks it: "kept on this phone", no retry, never
        /// "not sent". Still phone-only: only a turn that asks a question answers it. Phone-only for good, until the
        /// message is deleted (the maintainer's call, 2026-12-18): no tools in its chat, cloud turns omit it and its replies.
        var kept: Bool? = nil
    }

    /// Everything the store keeps, written as one atomic file: a hold and its marks land together or not at all.
    struct State: Codable, Equatable {
        var held: [Held] = []
        var phoneOnly: [PhoneOnly] = []

        /// A held question is phone-only even with no entry (a hold saved by a build before the set existed).
        func phoneOnlyIDs(in threadID: UUID) -> Set<UUID> {
            Set(phoneOnly.filter { $0.threadID == threadID }.map(\.messageID))
                .union(held.filter { $0.threadID == threadID }.flatMap(\.messageIDs))
        }

        /// See HeldSendStore.withheld.
        func withheld(in threadID: UUID, localModelID: String?) -> Set<UUID> {
            let ids = phoneOnlyIDs(in: threadID)
            var questions = ids
            if let localModelID {
                let elsewhere = held.filter { $0.threadID == threadID && $0.modelID != localModelID }.flatMap(\.messageIDs)
                questions = ids.intersection(elsewhere)
            }
            let replies = phoneOnly.filter { $0.threadID == threadID && questions.contains($0.messageID) }
                .flatMap { $0.replies ?? [] }
            return questions.union(replies)
        }
    }

    private let defaults: UserDefaults
    /// The state's own file, <directory>/<fileName>/state.json: one folder per store.
    let fileURL: URL
    /// The write-failed marker beside it. A file, not a defaults key: its existence reads while the phone is locked.
    let failedURL: URL

    /// The app's store, Application Support/HeldSends/state/state.json: the only init a Release build has.
    convenience init() { self.init(defaults: .standard, fileName: "state", directory: nil, read: nil, failMarker: false) }

    #if DEBUG || PLAY
    /// A test suite's own store: its file is named in its defaults, so a restart (a new instance) finds it.
    /// `directory`: a test's own folder in place of Application Support/HeldSends. `read`: a test's file read.
    convenience init(testDefaults defaults: UserDefaults, directory: URL? = nil,
                     read: ((URL) throws -> Data)? = nil, failMarker: Bool = false) {
        let name = defaults.string(forKey: UserDefaultsKey.heldSendStateFile) ?? {
            let name = UUID().uuidString
            defaults.set(name, forKey: UserDefaultsKey.heldSendStateFile)
            return name
        }()
        self.init(defaults: defaults, fileName: name, directory: directory, read: read, failMarker: failMarker)
    }
    #endif

    /// `directory`, `read` and `failMarker` are the test seams; init() passes none.
    private init(defaults: UserDefaults, fileName: String, directory: URL?, read: ((URL) throws -> Data)?,
                 failMarker: Bool) {
        self.defaults = defaults
        #if DEBUG || PLAY
        self.failMarker = failMarker
        #endif
        readData = read ?? { try Data(contentsOf: $0) }
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HeldSends", isDirectory: true)
        let folder = directory.appendingPathComponent(fileName, isDirectory: true)
        fileURL = folder.appendingPathComponent("state.json")
        failedURL = folder.appendingPathComponent("write-failed")
        dropAllURL = folder.appendingPathComponent("drop-all")
        // A new instance reads the file again (a test's restart), unless this process holds marks a failed write did
        // not put on disk: they are the newer state, and the store stays closed until a write lands.
        // A sealed one too: its first readable load must still run onBecameReadable.
        Self.shared.withValue {
            let kept = $0[fileURL]
            if kept?.failedHere != true, kept?.sealed != true, kept?.checksOwed != true { $0[fileURL] = nil }
        }
        load()
    }

    /// A delete all asked for while the file was sealed: it survives a kill and runs once the file opens.
    let dropAllURL: URL

    /// The file read (tests replace it to simulate a sealed file).
    private let readData: (URL) throws -> Data

    /// The app wires this: HeldSendStops.sweep and endUnreplied, run again on the first load that reads the file after
    /// one that could not (a launch before the first unlock).
    nonisolated(unsafe) static var onBecameReadable: (() -> Void)?

    // MARK: The snapshot

    /// One snapshot per file, shared by every instance in the process: every decision reads the same state, and a
    /// write updates it. `state` nil: not loaded, or unreadable. `failedHere`: a write in this process threw; `state`
    /// holds the marks it did not put on disk and the store reads unreadable until a write lands. `sealed`: the last
    /// load found the file but could not open it (before the first unlock).
    private struct Snapshot {
        var loaded = false
        var state: State?
        var failedHere = false
        var sealed = false
        /// Delete all ran while the file was sealed: it runs once the file opens.
        var dropAllQueued = false
        /// A load was cut short (the file sealed, or the flat files not yet brought in): the next one that completes
        /// runs the launch's checks again (onBecameReadable).
        var checksOwed = false
        /// A move of the flat files failed: not tried again before this (or the next foreground, or launch).
        var moveRetryAfter: Date?
    }
    private static let shared = LockedBox<[URL: Snapshot]>([:])

    private var snapshot: Snapshot {
        get { Self.shared.value[fileURL] ?? Snapshot() }
        set { Self.shared.withValue { $0[fileURL] = newValue } }
    }

    private enum FileRead {
        case missing, sealed, unreadable
        case read(State)
    }

    /// The file is complete-until-first-unlock: a read that fails for want of permission while the file exists is the
    /// phone before its first unlock (UserDefaults reads empty then too). A missing file is never that case.
    /// The store's folder without its file is never a state this code leaves: the folder appears only by a rename with
    /// its file already in it, and delete all leaves an empty file or no folder. So it reads unreadable, never "nothing
    /// held"; no folder reads as a fresh install. (Builds of rounds 37-39 kept the file flat in HeldSends/, moved in by
    /// moveFlatFiles. Dev builds before them kept their state in UserDefaults, which reads empty before the first
    /// unlock: with no folder that launch reads empty. No TestFlight build has either.)
    private func readFile() -> FileRead {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            let folder = fileURL.deletingLastPathComponent().path
            return FileManager.default.fileExists(atPath: folder) ? .unreadable : .missing
        }
        do {
            return Self.decodeState(try readData(fileURL)).map(FileRead.read) ?? .unreadable
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            Self.logSealed(error)
            return .sealed
        } catch let error as POSIXError where error.code == .EPERM || error.code == .EACCES {
            Self.logSealed(error)
            return .sealed
        } catch {
            return .unreadable
        }
    }

    /// Once per process: what the sealed read threw, so a device run can confirm the before-first-unlock signal.
    nonisolated(unsafe) private static var loggedSealed = false
    private static func logSealed(_ error: Error) {
        guard !loggedSealed else { return }
        loggedSealed = true
        let ns = error as NSError
        let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { "\($0.domain) \($0.code)" } ?? "none"
        heldLog.notice("held-send file sealed: \(ns.domain, privacy: .public) \(ns.code, privacy: .public), underlying \(posix, privacy: .public)")
    }

    /// Loads once, and again at the first read after a load that found the file sealed: migration first, never while
    /// sealed (nothing is read, migrated, written or removed then).
    private func load() {
        guard Foundation.Thread.isMainThread, !snapshot.loaded else { return }   // main actor only
        // During a failed move's back-off: no read, no decode, no listing, unless a delete all waits (it runs regardless).
        if let after = snapshot.moveRetryAfter, now() < after, !dropAllWaiting { return }
        // Readability first: nothing is moved, migrated, written or removed while either file is sealed.
        if case .sealed = readFile() {
            markSealed()
            return
        }
        if isSealed(flatFileURL) {
            markSealed()
            return
        }
        // Readable now: delete all may run (also if the move below fails), and the next completed load owes the checks.
        var opened = snapshot
        if opened.sealed {
            opened.sealed = false
            opened.checksOwed = true
        }
        snapshot = opened
        // A waiting delete all runs before any move: the flat state it deletes is never brought in.
        if dropAllWaiting {
            let owed = snapshot.checksOwed
            performDropAll()
            if owed { runBecameReadable() }
            return
        }
        sweepStagingFolders()
        // Flat files that can't be brought in yet: unreadable now (not loaded), tried again after a back-off.
        guard moveFlatFiles() else {
            var failed = snapshot
            failed.checksOwed = true
            failed.moveRetryAfter = now().addingTimeInterval(Self.moveBackoff)
            snapshot = failed
            return
        }
        let wasSealed = snapshot.checksOwed
        migrate()
        var next = snapshot
        next.loaded = true
        next.sealed = false
        next.checksOwed = false
        next.moveRetryAfter = nil
        if !next.failedHere {
            switch readFile() {
            case .missing: next.state = State()
            case .read(let state): next.state = state
            case .sealed, .unreadable: next.state = nil
            }
        }
        snapshot = next
        backfill()
        if wasSealed { runBecameReadable() }
    }

    /// After a failed move: not before this much time (or the next foreground, or launch).
    static let moveBackoff: TimeInterval = 60

    /// The next foreground: a move that failed is tried again now.
    func retryMoveNow() {
        var next = snapshot
        next.moveRetryAfter = nil
        snapshot = next
        load()
    }

    /// Staging folders a kill left (.<name>-<UUID>): never the store's folder; they go at load.
    private func sweepStagingFolders() {
        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        let base = folder.deletingLastPathComponent()
        let prefix = ".\(folder.lastPathComponent)-"
        for name in (try? manager.contentsOfDirectory(atPath: base.path)) ?? [] where name.hasPrefix(prefix) {
            try? manager.removeItem(at: base.appendingPathComponent(name, isDirectory: true))
        }
    }

    private func markSealed() {
        var next = snapshot
        next.sealed = true
        snapshot = next
    }

    /// A file that exists and refuses its read for want of permission (complete-until-first-unlock, still locked).
    private func isSealed(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            _ = try readData(url)
            return false
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            return true
        } catch let error as POSIXError where error.code == .EPERM || error.code == .EACCES {
            return true
        } catch {
            return false
        }
    }

    /// The flat HeldSends/<name>.json and <name>.failed of rounds 37-39.
    private var flatFileURL: URL {
        let folder = fileURL.deletingLastPathComponent()
        return folder.deletingLastPathComponent().appendingPathComponent("\(folder.lastPathComponent).json")
    }
    private var flatMarkerURL: URL {
        let folder = fileURL.deletingLastPathComponent()
        return folder.deletingLastPathComponent().appendingPathComponent("\(folder.lastPathComponent).failed")
    }

    /// Brings the flat files of rounds 37-39 into the store's folder, so their marks are never read as a fresh
    /// install. Copies go into a staging folder, the staging folder is renamed into place, and only then do the flat
    /// files go: a kill at any point leaves the flat files, the folder, or both. Both: the folder wins; a flat file is
    /// removed only when it matches the folder's (a kill after the rename), and otherwise nothing is touched and the
    /// store reads unreadable. A flat marker sets the folder's. False: not done (nothing removed); unreadable for now.
    private func moveFlatFiles() -> Bool {
        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        let flatFile = flatFileURL, flatMarker = flatMarkerURL
        let hasFile = manager.fileExists(atPath: flatFile.path), hasMarker = manager.fileExists(atPath: flatMarker.path)
        guard hasFile || hasMarker else { return true }
        if injectedMoveFailure { return false }
        if !manager.fileExists(atPath: folder.path) {
            let staging = folder.deletingLastPathComponent()
                .appendingPathComponent(".\(folder.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
            do {
                try manager.createDirectory(at: staging, withIntermediateDirectories: true)
                excludeFromBackup(staging)
                if hasFile {
                    let copy = staging.appendingPathComponent(fileURL.lastPathComponent)
                    try manager.copyItem(at: flatFile, to: copy)
                    // Set, not inherited: the copy is protected as every write of the file is.
                    try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: copy.path)
                }
                if hasMarker { try manager.copyItem(at: flatMarker, to: staging.appendingPathComponent(failedURL.lastPathComponent)) }
                try manager.moveItem(at: staging, to: folder)
            } catch {
                // Only copies are in staging: the flat originals stand untouched.
                try? manager.removeItem(at: staging)
                return false
            }
        }
        // The folder is there (this call's rename, or an earlier one a kill interrupted before the removal).
        // Each flat file goes only once it is in the folder; one that can't be removed leaves the move not done.
        if hasMarker {
            guard markFailed() else { return false }
            guard (try? manager.removeItem(at: flatMarker)) != nil else { return false }
        }
        if hasFile {
            guard let flat = try? readData(flatFile), let flatState = Self.decodeState(flat),
                  case .read(let folderState) = readFile(), flatState == folderState,
                  (try? manager.removeItem(at: flatFile)) != nil else { return false }
        }
        return true
    }

    /// Holds saved before the phone-only set existed join it once: their questions are phone-only too.
    /// An entry saved before `modelID` existed takes its hold's model, or its retry could only end it again.
    private func backfill() {
        commit { state in
            let known = Set(state.phoneOnly.map(\.messageID))
            let missing = state.held.flatMap { held in
                held.messageIDs.map { PhoneOnly(threadID: held.threadID, messageID: $0, ended: false, modelID: held.modelID) }
            }.filter { !known.contains($0.messageID) }
            let modelOf = Dictionary(state.held.flatMap { held in held.messageIDs.map { ($0, held.modelID) } },
                                     uniquingKeysWith: { first, _ in first })
            state.phoneOnly = (state.phoneOnly + missing).map { entry in
                var entry = entry
                if entry.modelID == nil { entry.modelID = modelOf[entry.messageID] }
                return entry
            }
        }
    }

    // MARK: Migration

    /// What the builds before the file kept in UserDefaults. No TestFlight build (tf/ tags through 1.2.1-74) ever
    /// wrote any of them, so removing them after the migration strands no installed build. Each is read once into the
    /// file and removed; one left beside the file goes only if it equals the file's matching part (a kill between the
    /// file's write and the removal), and otherwise reads as unreadable (an older build ran since).
    private enum Leftover: CaseIterable {
        case state, held, phoneOnly
        var key: String {
            switch self {
            case .state: UserDefaultsKey.heldSendState
            case .held: UserDefaultsKey.heldSends
            case .phoneOnly: UserDefaultsKey.heldSendsPhoneOnly
            }
        }
    }

    private func leftoverMatches(_ leftover: Leftover, _ state: State) -> Bool {
        switch leftover {
        case .state:
            guard let data = defaults.data(forKey: leftover.key) else { return false }
            return Self.decodeState(data) == state
        case .held:
            return (Self.rows(defaults, leftover.key) as [Held]?) == state.held
        case .phoneOnly:
            return (Self.rows(defaults, leftover.key) as [PhoneOnly]?) == state.phoneOnly
        }
    }

    /// Only once the file is known not sealed (before the first unlock UserDefaults reads empty).
    private func migrate() {
        // The old flag: a set flag stays set, as the marker; a marker that can't be made keeps the store closed here.
        if defaults.bool(forKey: UserDefaultsKey.heldSendsWriteFailed) {
            guard markFailed() else {
                var next = snapshot
                next.failedHere = true
                snapshot = next
                return
            }
            defaults.removeObject(forKey: UserDefaultsKey.heldSendsWriteFailed)
        }
        let present = Leftover.allCases.filter { defaults.object(forKey: $0.key) != nil }
        guard !present.isEmpty, !writeFailed else { return }
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            // The newest shape first: heldSendState, then the two keys before it. Any of them unreadable writes nothing.
            let source: State?
            if present.contains(.state) {
                source = defaults.data(forKey: UserDefaultsKey.heldSendState).flatMap(Self.decodeState)
            } else if let held: [Held] = Self.rows(defaults, UserDefaultsKey.heldSends),
                      let phoneOnly: [PhoneOnly] = Self.rows(defaults, UserDefaultsKey.heldSendsPhoneOnly) {
                source = State(held: held, phoneOnly: phoneOnly)
            } else {
                source = nil
            }
            guard let source, (try? writeFile(source)) != nil else { return }
        }
        guard case .read(let state) = readFile() else { return }
        for leftover in present where leftoverMatches(leftover, state) {
            defaults.removeObject(forKey: leftover.key)
        }
    }

    // MARK: Reading and writing the file

    /// Nil when the rows hold bytes this build cannot read, a key it does not know included (a newer build's field
    /// would be dropped on the next write): never read that as "nothing is held".
    private static func rows<T: Decodable & HeldSendShape>(_ defaults: UserDefaults, _ key: String) -> [T]? {
        guard defaults.object(forKey: key) != nil else { return [] }
        guard let data = defaults.data(forKey: key),
              let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return rows(value)
    }

    /// Only an array of objects is read; anything else (a string, a number, null) is unreadable. Checked before any
    /// re-serialization: JSONSerialization raises, not throws, on a value that is not a container.
    private static func rows<T: Decodable & HeldSendShape>(_ value: Any) -> [T]? {
        guard let rows = value as? [[String: Any]], rows.allSatisfy({ Set($0.keys).isSubset(of: T.storedKeys) }),
              let data = try? JSONSerialization.data(withJSONObject: rows) else { return nil }
        return try? JSONDecoder().decode([T].self, from: data)
    }

    private static func decodeState(_ data: Data) -> State? {
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(top.keys).isSubset(of: ["held", "phoneOnly"]) else { return nil }
        var held: [Held]? = []
        if let value = top["held"] { held = rows(value) }
        var phoneOnly: [PhoneOnly]? = []
        if let value = top["phoneOnly"] { phoneOnly = rows(value) }
        guard let held, let phoneOnly else { return nil }
        return State(held: held, phoneOnly: phoneOnly)
    }

    /// Excluded from backup like the chat store: it names the user's messages and is no use without them.
    private func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// The folder for the marker (a failed write may come before any file).
    private func makeDirectory() throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        excludeFromBackup(directory)
    }

    /// Atomic (a temporary file renamed over the old one) and protected until first unlock: it lands whole or not at
    /// all, and a failure throws. A first write makes the folder by renaming a staged one with the file already in it,
    /// so a kill never leaves the folder without its file.
    private func writeFile(_ state: State) throws {
        let data = try JSONEncoder().encode(state)
        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        if !manager.fileExists(atPath: folder.path) {
            let base = folder.deletingLastPathComponent()
            let staging = base.appendingPathComponent(".\(folder.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
            do {
                try manager.createDirectory(at: staging, withIntermediateDirectories: true)
                excludeFromBackup(staging)
                try data.write(to: staging.appendingPathComponent(fileURL.lastPathComponent),
                               options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                try manager.moveItem(at: staging, to: folder)
                return
            } catch {
                try? manager.removeItem(at: staging)
                // Another write made the folder meanwhile: write into it below. Otherwise the failure stands.
                guard manager.fileExists(atPath: folder.path) else { throw error }
            }
        }
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The marker, unprotected so its existence reads while locked. Whether it is there now.
    @discardableResult
    private func markFailed() -> Bool {
        if injectedMarkerFailure { return false }
        try? makeDirectory()
        _ = FileManager.default.createFile(atPath: failedURL.path, contents: Data(),
                                           attributes: [.protectionKey: FileProtectionType.none])
        return FileManager.default.fileExists(atPath: failedURL.path)
    }

    #if DEBUG || PLAY
    /// Tests: the file's bytes, to check a failed write left them as they were.
    var storedData: Data? { try? Data(contentsOf: fileURL) }
    #endif

    // MARK: State

    /// The state every decision reads, or nil: read off the main thread, the file sealed (before the first unlock), a
    /// key of an older build beside it, or a file that can't be read. Never empty for any of these.
    private var state: State? {
        guard Foundation.Thread.isMainThread else { return nil }
        load()
        guard snapshot.loaded,
              Leftover.allCases.allSatisfy({ defaults.object(forKey: $0.key) == nil }) else { return nil }
        return snapshot.state
    }

    /// One read of the state for a turn: every decision of that turn (withheld, carried) comes from it.
    func read() -> State? { unreadable ? nil : state }

    /// The saved state cannot be read, or a write of it failed. Nothing but "delete all chats" or (in the same
    /// process) a later write that lands clears it; until then turns fail closed (ChatViewModel.turnWithheld) and
    /// nothing new is held.
    var unreadable: Bool {
        let state = state   // first: loading may turn an old flag into the marker
        return writeFailed || state == nil
    }

    var all: [Held] { state?.held ?? [] }

    var phoneOnly: [PhoneOnly] { state?.phoneOnly ?? [] }

    /// A write threw in this process, or the marker file is there (read by every instance and every later launch,
    /// also while locked). The store fails closed as unreadable does. A write that lands later in this process clears
    /// it (it put every mark the failed one held on disk); a marker found at launch clears only with delete all.
    var writeFailed: Bool { snapshot.failedHere || FileManager.default.fileExists(atPath: failedURL.path) }
    #if DEBUG || PLAY
    // Test hooks: in the Debug and Play builds the tests run in, never in Release.
    /// Writes that succeed before every later one fails; nil: none fails.
    var writesBeforeFailure: Int?
    /// Every write fails.
    var failWrites: Bool {
        get { writesBeforeFailure == 0 }
        set { writesBeforeFailure = newValue ? 0 : nil }
    }
    /// The marker file can't be made either (a full disk).
    var failMarker = false
    /// The flat files of rounds 37-39 can't be brought in.
    var failFlatMove = false
    /// The process dies at the next write; nothing is written and nothing reports.
    var killAtNextWrite = false
    /// The clock for the move's back-off.
    var now: () -> Date = Date.init
    /// In place of onBecameReadable, for this store only.
    var becameReadable: (() -> Void)?

    private func injectedWriteFailure() throws {
        guard let n = writesBeforeFailure else { return }
        if n <= 0 { throw InjectedWriteFailure() }
        writesBeforeFailure = n - 1
    }
    private func takeInjectedKill() -> Bool {
        defer { killAtNextWrite = false }
        return killAtNextWrite
    }
    private var injectedMarkerFailure: Bool { failMarker }
    private var injectedMoveFailure: Bool { failFlatMove }
    private func runBecameReadable() { (becameReadable ?? Self.onBecameReadable)?() }
    #else
    private func injectedWriteFailure() throws {}
    private func takeInjectedKill() -> Bool { false }
    private var injectedMarkerFailure: Bool { false }
    private var injectedMoveFailure: Bool { false }
    private func now() -> Date { Date() }
    private func runBecameReadable() { Self.onBecameReadable?() }
    #endif

    /// Tests: a new process (a restart): this process's snapshot and failed-write memory for the file go.
    #if DEBUG || PLAY
    static func forgetProcessState(for store: HeldSendStore) {
        shared.withValue { $0[store.fileURL] = nil }
    }
    #endif

    private struct InjectedWriteFailure: Error {}

    /// The one write: the snapshot's state changed by `change`, the whole of it, one atomic file. It lands, or the
    /// intended state stays in memory with failedHere set (the store reads unreadable): never dropped silently. With
    /// no readable state there is nothing to change: it writes nothing (the store is already unreadable).
    @discardableResult
    private func commit(_ change: (inout State) -> Void) -> Bool {
        guard Foundation.Thread.isMainThread else { return false }   // main actor only
        load()
        var current = snapshot
        // A marker found at launch (not this process's) stays until delete all.
        if FileManager.default.fileExists(atPath: failedURL.path), !current.failedHere { return false }
        guard current.loaded, Leftover.allCases.allSatisfy({ defaults.object(forKey: $0.key) == nil }),
              var next = current.state else { return false }
        change(&next)
        guard next != current.state || current.failedHere else { return true }
        if takeInjectedKill() { return false }
        current.state = next
        do {
            try injectedWriteFailure()
            try writeFile(next)
        } catch {
            current.failedHere = true   // whether or not the marker below lands
            markFailed()
            snapshot = current
            return false
        }
        if current.failedHere {
            // The whole current state is on disk now, the failed write's marks with it.
            try? FileManager.default.removeItem(at: failedURL)
            current.failedHere = false
        }
        snapshot = current
        return true
    }

    /// After a write failed in this process: one write of the whole state (the app calls it on returning to the
    /// foreground and after each turn), so freed space heals the store without waiting for another change.
    /// Whether it healed the store.
    @discardableResult
    func retryFailedWrite() -> Bool {
        guard snapshot.failedHere else { return false }
        guard commit({ _ in }) else { return false }
        // Every screen redraws, and a release a failed clear held back is tried again by itself.
        NotificationCenter.default.post(name: .heldSendsChanged, object: nil)
        return true
    }

    /// The view model refused a hold whose write failed: the question is not held, so the hold leaves the memory too
    /// (a later write that lands must not put it on disk).
    func forgetRefusedHold(messageID: UUID) {
        var current = snapshot
        guard current.failedHere, var state = current.state else { return }
        state.held = state.held.compactMap { entry in
            var entry = entry
            entry.messageIDs.removeAll { $0 == messageID }
            return entry.messageIDs.isEmpty ? nil : entry
        }
        state.phoneOnly.removeAll { $0.messageID == messageID }
        current.state = state
        snapshot = current
    }

    func hold(messageID: UUID, threadID: UUID, modelID: String) {
        // The hold and its mark in one write: both land or neither does.
        commit { state in
            if let i = state.held.firstIndex(where: { $0.threadID == threadID && $0.modelID == modelID }) {
                if !state.held[i].messageIDs.contains(messageID) { state.held[i].messageIDs.append(messageID) }
            } else {
                state.held.append(Held(threadID: threadID, messageIDs: [messageID], modelID: modelID))
            }
            // Held again, it keeps the phone replies that carried it: they stay off every other place with it.
            let carriedBy = state.phoneOnly.last { $0.messageID == messageID }?.replies
            state.phoneOnly.removeAll { $0.messageID == messageID }
            state.phoneOnly.append(PhoneOnly(threadID: threadID, messageID: messageID, ended: false, modelID: modelID,
                                             replies: carriedBy))
        }
    }

    /// The chat's hold for `modelID` if given, else its oldest.
    func held(in threadID: UUID, modelID: String? = nil) -> Held? {
        all.first { $0.threadID == threadID && (modelID == nil || $0.modelID == modelID) }
    }

    /// The release took the chat's questions held for `modelID`. Never an answer: only `answered` ends phone-only.
    /// Whether it landed.
    @discardableResult
    func clear(threadID: UUID, modelID: String) -> Bool {
        commit { state in
            let taken = state.held.filter { $0.threadID == threadID && $0.modelID == modelID }.flatMap(\.messageIDs)
            let group = Set(taken)
            state.held.removeAll { $0.threadID == threadID && $0.modelID == modelID }
            state.phoneOnly = state.phoneOnly.map { entry in
                var entry = entry
                if group.contains(entry.messageID) { entry.release = taken }
                return entry
            }
        }
    }

    /// The model's download stopped (cancelled, failed, weights deleted): its questions wait for nothing and show
    /// "not sent" on their rows. They stay phone-only. Returns whether anything was held for it.
    @discardableResult
    func clear(modelID: String) -> Bool {
        let stopped = all.filter { $0.modelID == modelID }.flatMap(\.messageIDs)
        guard !stopped.isEmpty else { return false }
        end(stopped)
        return true
    }

    /// A release that did not reach its model holds again; a question held meanwhile for it stays newest.
    func restore(_ released: Held) {
        commit { state in
            if let i = state.held.firstIndex(where: { $0.threadID == released.threadID && $0.modelID == released.modelID }) {
                state.held[i].messageIDs = released.messageIDs + state.held[i].messageIDs
            } else {
                state.held.append(released)
            }
        }
    }

    /// Deleted messages leave their holds and the phone-only set now; a hold with none left is gone.
    func drop(messageIDs: [UUID]) {
        let gone = Set(messageIDs)
        commit { state in
            state.held = state.held.compactMap { entry in
                var entry = entry
                entry.messageIDs.removeAll { gone.contains($0) }
                return entry.messageIDs.isEmpty ? nil : entry
            }
            state.phoneOnly = state.phoneOnly.filter { !gone.contains($0.messageID) }.map { entry in
                var entry = entry
                entry.replies = entry.replies.map { ids in ids.filter { !gone.contains($0) } }
                return entry
            }
        }
    }

    /// A phone turn's history carried these unanswered questions: its reply stays off every other place with them.
    /// Whether the mark is on disk.
    @discardableResult
    func carried(_ questionIDs: Set<UUID>, by replyID: UUID) -> Bool {
        commit { state in
            state.phoneOnly = state.phoneOnly.map { entry in
                var entry = entry
                if questionIDs.contains(entry.messageID), !(entry.replies ?? []).contains(replyID) {
                    entry.replies = (entry.replies ?? []) + [replyID]
                }
                return entry
            }
        }
    }

    /// Messages whose delete has saved: their holds and marks go, on the main actor with every other write of the store.
    @MainActor
    static func dropDeleted(_ messageIDs: [UUID], in store: HeldSendStore = HeldSendStore()) {
        guard !messageIDs.isEmpty else { return }
        store.drop(messageIDs: messageIDs)
        NotificationCenter.default.post(name: .heldSendsChanged, object: nil)
    }

    /// Every chat was deleted: nothing is held or phone-only any more.
    /// The one write an unreadable state takes: with every chat gone there is nothing left for it to protect.
    /// `chatStoreOpen`: false on the empty stand-in store (TeemoonApp.storeOpenFailure): its "delete all" deleted no
    /// real chat, so nothing here goes either, now or queued.
    func dropAll(chatStoreOpen: Bool? = nil) {
        guard Foundation.Thread.isMainThread,
              chatStoreOpen ?? (TeemoonApp.storeOpenFailure == nil) else { return }
        load()   // the old flag becomes the marker first, never lost
        let manager = FileManager.default
        guard !snapshot.sealed else {
            // Sealed (before the first unlock): it runs when the file opens (load), also after a kill (the file).
            var next = snapshot
            next.dropAllQueued = true
            snapshot = next
            _ = manager.createFile(atPath: dropAllURL.path, contents: Data(), attributes: [.protectionKey: FileProtectionType.none])
            return
        }
        performDropAll()
    }

    /// Delete all's work, once the files are known readable (dropAll, or a queued one at load).
    private func performDropAll() {
        let manager = FileManager.default
        // The old keys and the flat files of rounds 37-39 first: a kill after them leaves nothing to migrate again.
        Leftover.allCases.forEach { defaults.removeObject(forKey: $0.key) }
        try? manager.removeItem(at: flatFileURL)
        try? manager.removeItem(at: flatMarkerURL)
        // A flat file left behind would be brought in again at the next load: delete all is not done while one stays,
        // and a marker beside it in the parent makes the next load finish it rather than move the flat file in.
        let flatGone = !manager.fileExists(atPath: flatFileURL.path) && !manager.fileExists(atPath: flatMarkerURL.path)
        if !flatGone {
            _ = manager.createFile(atPath: parentDropAllURL.path, contents: Data(),
                                   attributes: [.protectionKey: FileProtectionType.none])
        }
        // An empty file, not none: a store's folder without its file reads unreadable (readFile). If even that can't
        // be written (a full disk), the whole folder goes: no folder reads as a fresh install.
        var emptied = false
        do {
            try injectedWriteFailure()
            try writeFile(State())
            emptied = true
        } catch {
            try? manager.removeItem(at: fileURL.deletingLastPathComponent())
            emptied = !manager.fileExists(atPath: fileURL.deletingLastPathComponent().path)
        }
        emptied = emptied && flatGone
        // Last, and only once the file is emptied or gone: one that could not be either keeps the store closed.
        guard emptied else {
            snapshot = Snapshot(loaded: true, state: nil, failedHere: false)
            return
        }
        defaults.removeObject(forKey: UserDefaultsKey.heldSendsWriteFailed)
        try? manager.removeItem(at: failedURL)
        try? manager.removeItem(at: dropAllURL)
        try? manager.removeItem(at: parentDropAllURL)
        // A marker that stays would run delete all again at the next launch, over marks made since: closed instead.
        let markersGone = !manager.fileExists(atPath: dropAllURL.path) && !manager.fileExists(atPath: parentDropAllURL.path)
        snapshot = Snapshot(loaded: true, state: markersGone ? State() : nil, failedHere: false)
    }

    /// A delete all that could not remove a flat file: beside it in the parent, so the folder's removal can't take it.
    private var parentDropAllURL: URL {
        let folder = fileURL.deletingLastPathComponent()
        return folder.deletingLastPathComponent().appendingPathComponent("\(folder.lastPathComponent).drop-all")
    }

    /// A delete all is waiting: asked for while sealed, or one that could not finish.
    private var dropAllWaiting: Bool {
        snapshot.dropAllQueued || FileManager.default.fileExists(atPath: dropAllURL.path)
            || FileManager.default.fileExists(atPath: parentDropAllURL.path)
    }

    /// The question's phone-only entry, if it is one (held, ended or asked and not yet answered).
    func entry(for messageID: UUID) -> PhoneOnly? {
        phoneOnly.last { $0.messageID == messageID }
    }

    /// A turn for these went out: they are no longer "not sent" (still phone-only until answered).
    func asking(_ messageIDs: Set<UUID>) {
        commit { state in
            state.phoneOnly = state.phoneOnly.map { entry in
                var entry = entry
                if messageIDs.contains(entry.messageID) { entry.ended = false }
                return entry
            }
        }
    }

    /// A phone turn answered these: they may leave the phone as ordinary history from now on.
    func answered(_ messageIDs: Set<UUID>) {
        guard !messageIDs.isEmpty else { return }
        commit { state in state.phoneOnly.removeAll { messageIDs.contains($0.messageID) } }
    }

    /// A completed phone turn on `modelID` in this chat sent these questions as history: held, or taken by a release
    /// not yet asked. Their hold ends so no release asks them again; they stay phone-only, kept. Never call this for a
    /// failed or stopped turn, or with ids the request did not carry after its trims.
    func keptByTurn(threadID: UUID, modelID: String, sent: Set<UUID>) {
        commit { state in
            let heldIDs = Set(state.held.filter { $0.threadID == threadID && $0.modelID == modelID }.flatMap(\.messageIDs))
            // Taken by a release not yet asked, or "not sent" (a release's sibling a trim left out): a completed phone
            // turn that carried it keeps it.
            let taken = Set(state.phoneOnly.filter {
                $0.threadID == threadID && $0.modelID == modelID && ($0.release != nil || $0.ended)
            }.map(\.messageID))
            let kept = heldIDs.union(taken).intersection(sent)
            guard !kept.isEmpty else { return }
            // The marks and the hold's end in one write.
            let marked = Set(state.phoneOnly.map(\.messageID))
            let missing = kept.subtracting(marked).map {
                PhoneOnly(threadID: threadID, messageID: $0, ended: false, modelID: modelID, kept: true)
            }
            state.held = state.held.compactMap { entry in
                guard entry.threadID == threadID, entry.modelID == modelID else { return entry }
                var entry = entry
                entry.messageIDs.removeAll { kept.contains($0) }
                return entry.messageIDs.isEmpty ? nil : entry
            }
            state.phoneOnly = state.phoneOnly.map { entry in
                var entry = entry
                if kept.contains(entry.messageID) {
                    entry.kept = true
                    entry.ended = false
                    entry.release = nil
                }
                return entry
            } + missing
        }
    }

    /// Whether a completed phone turn kept this question (keptByTurn): nothing may ask it again by itself.
    func isKept(_ messageID: UUID) -> Bool { entry(for: messageID)?.kept == true }

    /// No turn for these began: no hold, and their rows say "not sent". Still phone-only.
    func end(_ messageIDs: [UUID]) {
        let ending = Set(messageIDs)
        commit { state in
            state.held = state.held.compactMap { entry in
                var entry = entry
                entry.messageIDs.removeAll { ending.contains($0) }
                return entry.messageIDs.isEmpty ? nil : entry
            }
            state.phoneOnly = state.phoneOnly.map { entry in
                var entry = entry
                // Kept wins: a question a completed phone turn sent is never "not sent".
                if ending.contains(entry.messageID), entry.kept != true {
                    entry.ended = true
                    entry.release = nil
                }
                return entry
            }
        }
    }

    /// A held question is phone-only even with no entry (a hold saved by a build before the set existed).
    func phoneOnlyIDs(in threadID: UUID) -> Set<UUID> {
        state?.phoneOnlyIDs(in: threadID) ?? []
    }

    /// What a turn asking `questionID` answers: it, and its release's own hold (`release`: same chat, same model).
    /// Never a neighbour by position: an adjacent phone-only question, even for the same model, waits for its own retry.
    static func answeredBy(_ questionID: UUID, release: Held?) -> Set<UUID> {
        Set([questionID] + (release?.messageIDs ?? []))
    }

    /// At launch nothing is live: an un-held phone-only question with no reply after it never reached its model (a kill
    /// between a release's take and its request). It ends "not sent", or it would sit with no retry. `hasReply`'s second
    /// argument: the questions that may stand between it and its reply (its release's own, asked in the same turn).
    /// `live`: questions whose turn or release is in flight or queued (a run deferred past the first unlock): never
    /// "not sent".
    func endUnreplied(hasReply: (UUID, Set<UUID>) -> Bool, live: Set<UUID> = []) {
        let held = Set(all.flatMap(\.messageIDs))
        // A kept question has its reply's turn after it, not a reply: it was sent, never "not sent".
        let open = phoneOnly.filter {
            !$0.ended && $0.kept != true && !held.contains($0.messageID) && !live.contains($0.messageID)
        }
        let ending = open.filter { entry in
            !hasReply(entry.messageID, Set(entry.release ?? []).subtracting([entry.messageID]))
        }.map(\.messageID)
        if !ending.isEmpty { end(ending) }
    }

    /// Whether a reply (any status) follows the question, past only rows in `joined` (a release's newer questions: its
    /// turn answers them all, so the older ones are followed by a question). A question not in the store has none.
    @MainActor
    static func hasReply(_ messageID: UUID, in context: ModelContext, joined: Set<UUID> = []) -> Bool {
        var fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == messageID })
        fetch.fetchLimit = 1
        guard let question = (try? context.fetch(fetch))?.first, let thread = question.thread else { return false }
        let sorted = thread.sortedMessages
        guard let i = sorted.firstIndex(where: { $0.id == messageID }) else { return false }
        for row in sorted[(i + 1)...] {
            if row.role == .assistant { return true }
            if !joined.contains(row.id) { return false }
        }
        return false
    }

    /// Moves `rows` (in order) to the end of the chat, before any row a turn creates after this call.
    static func moveToEnd(_ rows: [Message], in thread: Thread, now: Date = Date()) {
        guard !rows.isEmpty else { return }
        let moving = Set(rows.map(\.id))
        let step = 0.001
        var base = now.addingTimeInterval(-step * Double(rows.count - 1))
        if let newest = thread.sortedMessages.last(where: { !moving.contains($0.id) })?.timestamp, newest >= base {
            base = newest.addingTimeInterval(step)
        }
        for (i, row) in rows.enumerated() { row.timestamp = base.addingTimeInterval(step * Double(i)) }
        thread.invalidateSortedMessages()
    }

    /// What a turn in this chat must not carry: every phone-only question, and every reply that carried one, on any place
    /// but the phone; on phone model `localModelID`, the ones still held for another phone model (they wait for their own).
    func withheld(in threadID: UUID, localModelID: String?) -> Set<UUID> {
        state?.withheld(in: threadID, localModelID: localModelID) ?? []
    }

    /// A turn's wire history: a withheld question goes, and so do the replies that follow it (they answer it), and any
    /// withheld reply wherever it sits.
    static func wireHistory(_ messages: [Message], withheld: Set<UUID>) -> [Message] {
        guard !withheld.isEmpty else { return messages }
        var dropping = false
        return messages.filter { message in
            if message.role == .user { dropping = withheld.contains(message.id) }
            return !dropping && !withheld.contains(message.id)
        }
    }

    /// Only a phone download that is running holds: a stopped one, or a home pull, refuses as before.
    static func canHold(_ arrival: ChatViewModel.Arrival?, offered: Bool = FirstRunRedesign.isOn) -> Bool {
        guard offered, let arrival, case .phone = arrival.kind, arrival.fraction != nil else { return false }
        return true
    }

    /// "gemma" for "Gemma 4 E2B": the family the copy names.
    static func shortName(of model: LocalModel) -> String {
        model.displayName.split(separator: " ").first.map { $0.lowercased() } ?? model.displayName.lowercased()
    }

    static func shortName(ofModelID id: String) -> String {
        LocalModelCatalog.model(id: id).map(shortName(of:)) ?? "the model"
    }

    /// DRAFT copy.
    enum Copy {
        static func waiting(name: String, fraction: Double?) -> String {
            let line = "sends when \(name) is ready"
            return fraction.map { "\(line) · \(Int($0 * 100))%" } ?? line
        }
        static func sending(name: String) -> String { "\(name) is ready — sending" }
        /// PENDING: the maintainer's wording. On the row of a phone-only question no turn carried.
        static let notSent = "not sent"
        /// DRAFT: a phone-only question's retry names the one model it goes to.
        static func retry(on modelName: String) -> String { "retry on \(modelName)" }
        /// PENDING: the maintainer's wording. Under a phone reply that no other place is sent.
        static let keptOnPhone = "kept on this phone"
        /// PENDING: the maintainer's wording. Under a question whose phone model this phone can never run.
        static func cannotRun(name: String) -> String { "\(name) can't run on this phone" }
        /// DRAFT: removes a phone-only question that can go nowhere, and its own replies.
        static let remove = "remove"
        static let removeConfirm = "remove this question and its replies?"
        /// PENDING: the maintainer's wording. The composer line while the saved held questions can't be read: a refused
        /// hold, or a chat with a question that may not leave (ChatViewModel.questionsThatMayNotLeave).
        static let heldUnreadable = "held questions couldn't be read · ask a new question, or delete all chats to clear this"
        /// Under a phone-only question: "not sent · retry on gemma 4 e2b", "not sent", the retry alone, or nothing.
        static func rowNote(notSent: Bool, retryLabel: String?) -> String? {
            switch (notSent, retryLabel) {
            case (true, let label?): "\(Copy.notSent) · \(label)"
            case (true, nil): Copy.notSent
            case (false, let label?): label
            case (false, nil): nil
            }
        }
    }
}

/// What runs once the held-send file opens after a launch that found it sealed: the stopped-download sweep always,
/// endUnreplied only with the chat store open (its rows are the evidence; a store that failed to open stays closed for
/// the process, so it runs at the next launch instead).
enum HeldSendLaunchChecks {
    static func becameReadable(chatStoreOpen: Bool, sweep: () -> Void, endUnreplied: () -> Void) {
        sweep()
        if chatStoreOpen { endUnreplied() }
    }
}

/// Ends holds when their phone model's download stops (a cancel, a failure, also one a relaunch delivers, deleted
/// weights). Wired at the app entry to `LocalModelDownloader.onStopped`: never move this into a view, a stop no screen
/// hears must still end its holds. Main actor only, like the downloader that calls it.
final class HeldSendStops {
    static let shared = HeldSendStops()

    private let store: HeldSendStore
    private var counts: [String: Int] = [:]

    init(store: HeldSendStore = HeldSendStore()) {
        self.store = store
    }

    /// Stops of the model's download in this process. A release taken at one count never runs or holds again at another.
    func count(for modelID: String) -> Int { counts[modelID, default: 0] }

    func stopped(modelID: String) {
        counts[modelID, default: 0] += 1
        if store.clear(modelID: modelID) {
            NotificationCenter.default.post(name: .heldSendsChanged, object: modelID)
        }
    }

    /// After the launch's `reconnect()`: a hold whose model is neither installed nor downloading waits for nothing (a
    /// failure saved before the kill, a force-quit that took the transfer and left no result). With holding not offered
    /// every hold ends: an update must not send by itself a question an earlier build held.
    func sweep(offered: Bool = FirstRunRedesign.isOn, installed: (String) -> Bool, downloading: (String) -> Bool) {
        for modelID in Set(store.all.map(\.modelID)) where !offered || (!installed(modelID) && !downloading(modelID)) {
            stopped(modelID: modelID)
        }
    }

    /// At launch, before any turn: see HeldSendStore.endUnreplied.
    func endUnreplied(hasReply: (UUID, Set<UUID>) -> Bool) {
        store.endUnreplied(hasReply: hasReply, live: Set(Self.liveQuestions.value.keys))
        NotificationCenter.default.post(name: .heldSendsChanged, object: nil)
    }

    /// Questions whose turn (a retry, a release) is queued or in flight, in every view model of the process, with how
    /// many such turns: overlapping turns never clear each other.
    static let liveQuestions = LockedBox<[UUID: Int]>([:])
    static func markLive(_ ids: Set<UUID>) { liveQuestions.withValue { for id in ids { $0[id, default: 0] += 1 } } }
    static func markEnded(_ ids: Set<UUID>) {
        liveQuestions.withValue { live in
            for id in ids {
                let left = (live[id] ?? 0) - 1
                live[id] = left > 0 ? left : nil
            }
        }
    }
}

extension Notification.Name {
    /// Holds changed outside a view model (HeldSendStops): a screen redraws its held line. Object: the model id.
    static let heldSendsChanged = Notification.Name("ai.teemoon.heldSendsChanged")
}
