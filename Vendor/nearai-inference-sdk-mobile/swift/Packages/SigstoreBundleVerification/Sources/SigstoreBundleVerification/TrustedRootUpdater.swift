import Foundation

/// Fetches one file. The app owns the connection.
public protocol TrustedRootTransport: Sendable {
    /// Returns nil for a 404 and throws for every other status but 200. Stop reading at `limit`.
    func contents(of url: URL, limit: Int) async throws -> Data?
}

/// Keeps public data between launches. Whoever can write to it can make the updater forget, not trust.
public protocol TrustedRootStore: Sendable {
    /// Unique to this store in the process, such as its file's path.
    var name: String { get }
    func load() async throws -> Data?
    /// Replaces everything or nothing.
    func save(_ state: Data) async throws
}

/// A TUF repository and the root metadata to begin from.
public struct TrustedRootRepository: Sendable {
    public static let sigstore = TrustedRootRepository(url: URL(string: "https://tuf-repo-cdn.sigstore.dev")!, startingRoot: StartingRoot.json)

    public let url: URL
    let startingRoot: [UInt8]

    public init(url: URL, startingRoot: Data) {
        self.url = url
        self.startingRoot = [UInt8](startingRoot)
    }
}

public struct UpdatedTrustedRoot: Sendable {
    public let trustedRoot: TrustedRoot
    public let json: Data
    public let expiration: Date
    /// Nobody vouches for the root any more. A withdrawn key may still be in it.
    public let isExpired: Bool
}

/// Why an update failed. The last good root is as it was.
public struct TrustedRootUpdateError: Error, Sendable {
    public enum Reason: String, Error, Sendable, CaseIterable {
        case transportFailed = "transport_failed"
        case storeFailed = "store_failed"
        case fileMissing = "file_missing"
        case fileTooLarge = "file_too_large"
        case metadataInvalid = "metadata_invalid"
        case signaturesInsufficient = "signatures_insufficient"
        case versionInvalid = "version_invalid"
        case contentMismatch = "content_mismatch"
        case metadataExpired = "metadata_expired"
        case trustedRootInvalid = "trusted_root_invalid"
    }

    public let reason: Reason
    public let file: String
    public let underlyingError: (any Error)?
}

/// Updates a trusted root over TUF, checking every signature from the root metadata it carries.
public struct TrustedRootUpdater: Sendable {
    private let repository: TrustedRootRepository
    private let transport: any TrustedRootTransport
    private let store: any TrustedRootStore
    private let timeLimit: Duration
    var storeLimit: Duration = .seconds(5)
    private let target = "trusted_root.json"

    public init(
        repository: TrustedRootRepository = .sigstore, transport: any TrustedRootTransport, store: any TrustedRootStore, timeLimit: Duration = .seconds(60)
    ) {
        (self.repository, self.transport, self.store, self.timeLimit) = (repository, transport, store, timeLimit)
    }

    private static let maxRootRotations = 256
    private static let maxRootBytes = 512_000
    private static let maxTimestampBytes = 16_384
    private static let maxSnapshotBytes = 2_000_000
    private static let maxTargetsBytes = 5_000_000

    /// Fetches and keeps the newest root. The last good one stays when this throws.
    public func update(at now: Date) async throws -> UpdatedTrustedRoot {
        try await inTurn { try await updateInTurn(now, keepsTime: false) }
    }

    func update(at now: Date, on occasion: UpdateTimes.Occasion, known: UpdateMemory) async -> UpdateMemory {
        var known = known
        if known.isStoreResting(now) { return known }
        var isWriting = false
        do {
            try await inTurn {
                var state = try await loadState()
                let hasLost = state.times.lacks(known.times)
                if hasLost { known.storeFailure = .write } else if known.storeFailure == .read { known.storeFailure = nil }
                guard state.times.allow(occasion, now), known.times.allow(occasion, now) else { return }
                state.times.note(occasion, now)
                let noted = try state.encoded
                isWriting = true
                try await inStore { try await store.save(noted) }
                known.storeFailure = hasLost ? .write : nil
                known.times.note(occasion, now)
                _ = try await updateInTurn(now, keepsTime: true)
                known.times.succeeded = UpdateTimes.seconds(now)
            }
        } catch let error as TrustedRootUpdateError where error.reason == .storeFailed {
            known.storeFailure = isWriting ? .write : .read
            if error.underlyingError is StoreHangs { known.storeHung = UpdateTimes.seconds(now) }
        } catch {}
        return known
    }

    private func inTurn<T>(_ step: () async throws -> T) async throws -> T {
        let turn = try await UpdateTurns.shared.begin(store.name)
        do {
            let result = try await step()
            await turn.end()
            return result
        } catch {
            await turn.end()
            throw error
        }
    }

    private func updateInTurn(_ now: Date, keepsTime: Bool) async throws -> UpdatedTrustedRoot {
        let deadline = ContinuousClock.now + timeLimit
        return try await keeping { state in
            let trusted = try await refresh(&state, now, deadline)
            let json = try await fetch(target, trusted, have: state.good?.trustedRoot ?? [], deadline)
            guard let root = Self.usable(json) else { throw TrustedRootUpdateError(.trustedRootInvalid, target) }
            if let timestamp = trusted.timestamp, let snapshot = trusted.snapshot, let targets = trusted.targets {
                state.good = State.Good(timestamp: timestamp.bytes, snapshot: snapshot.bytes, targets: targets.bytes, trustedRoot: json)
            }
            if keepsTime { state.times.succeeded = UpdateTimes.seconds(now) }
            return UpdatedTrustedRoot(root, json, trusted.expires, now)
        }
    }

    func best(at now: Date, builtIn: BuiltInTrustedRoot) async throws -> CurrentTrustedRoot {
        let state = try await loadState(), chain = chain(state)
        guard let good = state.good, let newest = chain.last,
              let version = chain.lazy.compactMap({ Self.vouched(good, under: $0, target)?.version }).first, builtIn.version <= version
        else { return CurrentTrustedRoot(builtIn, isStale: false) }
        guard let expires = Self.vouched(good, under: newest, target)?.expires, let root = Self.usable(good.trustedRoot) else {
            // The last good root was withdrawn, so use the built-in one even if it is older.
            return CurrentTrustedRoot(builtIn, isStale: builtIn.version < version)
        }
        return CurrentTrustedRoot(trustedRoot: root, source: .updated, isStale: Self.nanoseconds(now) > expires && state.times.isOverdue(now), version: version)
    }

    /// The last good root without a request, unless its keys were withdrawn.
    public func lastGood(at now: Date) async throws -> UpdatedTrustedRoot? {
        let state = try await loadState()
        guard let good = state.good, let newest = chain(state).last, let vouched = Self.vouched(good, under: newest, target), let root = Self.usable(good.trustedRoot)
        else { return nil }
        return UpdatedTrustedRoot(root, good.trustedRoot, vouched.expires, now)
    }

    /// Newer metadata withdrew the last good root's keys. A root the app carries may be older still.
    public func isLastGoodWithdrawn() async throws -> Bool {
        let state = try await loadState(), roots = chain(state)
        guard let good = state.good, let newest = roots.last, Self.vouched(good, under: newest, target) == nil else { return false }
        return roots.dropLast().contains { Self.vouched(good, under: $0, target) != nil }
    }

    private func chain(_ state: State) -> [TrustedMetadata] {
        guard let starting = try? TrustedMetadata(starting: repository.startingRoot, now: 0) else { return [] }
        var chain = [starting]
        for bytes in state.roots {
            var next = chain[chain.count - 1]
            if (try? next.update(root: bytes)) != nil { chain.append(next) }
        }
        return chain
    }

    private static func vouched(_ good: State.Good, under root: TrustedMetadata, _ target: String) -> (expires: Int64, version: TrustedRootVersion)? {
        var trusted = root
        guard (try? trusted.update(timestamp: good.timestamp)) == true, (try? trusted.update(snapshot: good.snapshot, isStored: false)) != nil,
            (try? trusted.update(targets: good.targets)) != nil, let targets = trusted.targets, let entry = try? targets.target(target), entry.fits(good.trustedRoot)
        else { return nil }
        return (trusted.expires, TrustedRootVersion(root: trusted.root.version, targets: targets.version))
    }

    private static func usable(_ json: [UInt8]) -> TrustedRoot? { (try? TrustedRoot(json: Data(json))).flatMap { $0.data.isUsable ? $0 : nil } }

    func keeping<T>(_ step: (inout State) async throws -> T) async throws -> T {
        var state = try await loadState()
        let before = state
        let result: T
        do {
            result = try await step(&state)
        } catch {
            // Keep what was learned even when the caller has left.
            if state != before { await Task { [state] in try? await inStore { try await store.save(state.encoded) } }.value }
            throw error
        }
        if state != before { try await inStore { [state] in try await store.save(state.encoded) } }
        return result
    }

    func refresh(_ state: inout State, _ now: Date, _ deadline: ContinuousClock.Instant? = nil) async throws -> TrustedMetadata {
        var trusted = try at("root.json") { () throws(Reason) in try TrustedMetadata(starting: repository.startingRoot, now: Self.nanoseconds(now)) }

        var roots: [[UInt8]] = []
        for bytes in state.roots where (try? trusted.update(root: bytes)) != nil { roots.append(bytes) }
        state.roots = roots
        for _ in 0..<Self.maxRootRotations {
            let file = "\(trusted.root.version + 1).root.json"
            guard let bytes = try await fetch(file, Self.maxRootBytes, deadline) else { break }
            try at(file) { () throws(Reason) in try trusted.update(root: bytes) }
            state.roots.append(bytes)
        }
        try at("root.json") { () throws(Reason) in try trusted.checkRoot() }

        // Replaced keys invalidate the stored timestamp, which lets a repository recover from versions that ran ahead.
        if let stored = state.timestamp { _ = try? trusted.update(timestamp: stored) }
        var file = "timestamp.json"
        let timestamp = try await fetchRequired(file, Self.maxTimestampBytes, deadline)
        if try at(file, { () throws(Reason) in try trusted.update(timestamp: timestamp) }) { state.timestamp = timestamp }

        let isVersioned = trusted.root.isConsistentSnapshot
        if try !uses(state.snapshot, { (bytes: [UInt8]) throws(Reason) in try trusted.update(snapshot: bytes, isStored: true) }) {
            let entry = try at(file) { () throws(Reason) in try trusted.snapshotEntry() }
            file = isVersioned ? "\(entry.version).snapshot.json" : "snapshot.json"
            let bytes = try await fetchRequired(file, Self.limit(entry, Self.maxSnapshotBytes), deadline)
            try at(file) { () throws(Reason) in try trusted.update(snapshot: bytes, isStored: false) }
            state.snapshot = bytes
        }

        if state.targets.map({ (try? trusted.update(targets: $0)) == nil }) ?? true {
            let entry = try at("snapshot.json") { () throws(Reason) in try trusted.targetsEntry() }
            file = isVersioned ? "\(entry.version).targets.json" : "targets.json"
            let bytes = try await fetchRequired(file, Self.limit(entry, Self.maxTargetsBytes), deadline)
            try at(file) { () throws(Reason) in try trusted.update(targets: bytes) }
            state.targets = bytes
        }

        return trusted
    }

    func fetch(_ name: String, _ trusted: TrustedMetadata, have: [UInt8], _ deadline: ContinuousClock.Instant? = nil) async throws -> [UInt8] {
        guard let entry = try at("targets.json", { () throws(Reason) in try trusted.targets?.target(name) }) else { throw TrustedRootUpdateError(.fileMissing, name) }
        guard let length = entry.length, length <= Int64(TrustedRootData.maxBytes) else { throw TrustedRootUpdateError(.fileTooLarge, name) }
        if entry.fits(have) { return have }
        let bytes = try await fetchRequired("targets/" + (trusted.root.isConsistentSnapshot ? Self.hashed(name, entry) : name), Int(length), deadline)
        guard entry.fits(bytes) else { throw TrustedRootUpdateError(.contentMismatch, name) }
        return bytes
    }

    private static func hashed(_ name: String, _ entry: TUFFile.Entry) -> String {
        let hash = entry.hashes.first { $0.name == "sha256" } ?? entry.hashes.first { $0.name == "sha512" }
        var parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        parts[parts.count - 1] = Hex.encode(hash?.value ?? []) + "." + parts[parts.count - 1]
        return parts.joined(separator: "/")
    }

    private static func limit(_ entry: TUFFile.Entry, _ most: Int) -> Int { entry.length.flatMap { $0 > 0 && $0 < Int64(most) ? Int($0) : nil } ?? most }

    static func nanoseconds(_ date: Date) -> Int64 {
        let seconds = date.timeIntervalSince1970
        return seconds >= 9_223_372_036 ? .max : seconds <= -9_223_372_036 ? .min : Int64(seconds * 1_000_000_000)
    }

    private typealias Reason = TrustedRootUpdateError.Reason

    private func uses(_ stored: [UInt8]?, _ step: ([UInt8]) throws(Reason) -> Void) throws(TrustedRootUpdateError) -> Bool {
        guard let stored else { return false }
        do {
            try step(stored)
            return true
        } catch {
            if error == .contentMismatch { throw TrustedRootUpdateError(error, "snapshot.json") }
            return false
        }
    }

    private func at<T>(_ file: String, _ step: () throws(Reason) -> T) throws(TrustedRootUpdateError) -> T {
        do { return try step() } catch { throw TrustedRootUpdateError(error, file) }
    }

    private func fetch(_ file: String, _ limit: Int, _ deadline: ContinuousClock.Instant?) async throws -> [UInt8]? {
        try Task.checkCancellation()
        let body: Data?
        do {
            let url = repository.url.appending(path: file)
            if let deadline {
                guard let answer = try await firstOf(until: deadline, { [transport] in try await transport.contents(of: url, limit: limit) }) else { throw URLError(.timedOut) }
                body = answer
            } else {
                body = try await transport.contents(of: url, limit: limit)
            }
        } catch {
            try Task.checkCancellation()
            throw error is CancellationError ? error : TrustedRootUpdateError(.transportFailed, file, error)
        }
        if let body, body.count > limit { throw TrustedRootUpdateError(.fileTooLarge, file) }
        return body.map { [UInt8]($0) }
    }

    private func fetchRequired(_ file: String, _ limit: Int, _ deadline: ContinuousClock.Instant?) async throws -> [UInt8] {
        guard let bytes = try await fetch(file, limit, deadline) else { throw TrustedRootUpdateError(.fileMissing, file) }
        return bytes
    }

    private struct StoreHangs: Error {}

    private func inStore<T: Sendable>(_ step: @escaping @Sendable () async throws -> T) async throws -> T {
        do {
            guard let answer = try await firstOf(until: .now + storeLimit, step) else { throw StoreHangs() }
            return answer
        } catch {
            try Task.checkCancellation()
            throw error is CancellationError ? error : TrustedRootUpdateError(.storeFailed, "", error)
        }
    }

    private func loadState() async throws -> State { State(try await inStore { try await store.load() }) }

    struct State: Equatable {
        struct Good: Equatable {
            var timestamp: [UInt8], snapshot: [UInt8], targets: [UInt8], trustedRoot: [UInt8]
        }

        var roots: [[UInt8]] = []
        var timestamp: [UInt8]?
        var snapshot: [UInt8]?
        var targets: [UInt8]?
        var good: Good?
        var times = UpdateTimes()

        private struct Encoded: Codable {
            var version = 1
            var roots: [Data], timestamp: Data?, snapshot: Data?, targets: Data?
            var goodTimestamp: Data?, goodSnapshot: Data?, goodTargets: Data?, trustedRoot: Data?
            var asked: Int64?, succeeded: Int64?, askedForUnknownKey: Int64?
        }

        init(_ data: Data?) {
            guard let data, let e = try? JSONDecoder().decode(Encoded.self, from: data), e.version == 1 else { return }
            func bytes(_ data: Data?) -> [UInt8]? { data.map { [UInt8]($0) } }
            roots = e.roots.map { [UInt8]($0) }
            (timestamp, snapshot, targets) = (bytes(e.timestamp), bytes(e.snapshot), bytes(e.targets))
            times = UpdateTimes(asked: e.asked, succeeded: e.succeeded, askedForUnknownKey: e.askedForUnknownKey)
            if let t = bytes(e.goodTimestamp), let s = bytes(e.goodSnapshot), let g = bytes(e.goodTargets), let r = bytes(e.trustedRoot) {
                good = Good(timestamp: t, snapshot: s, targets: g, trustedRoot: r)
            }
        }

        var encoded: Data {
            get throws {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                func data(_ bytes: [UInt8]?) -> Data? { bytes.map { Data($0) } }
                return try encoder.encode(
                    Encoded(
                        roots: roots.map { Data($0) }, timestamp: data(timestamp), snapshot: data(snapshot), targets: data(targets), goodTimestamp: data(good?.timestamp),
                        goodSnapshot: data(good?.snapshot), goodTargets: data(good?.targets), trustedRoot: data(good?.trustedRoot), asked: times.asked, succeeded: times.succeeded,
                        askedForUnknownKey: times.askedForUnknownKey))
            }
        }
    }
}

extension UpdatedTrustedRoot {
    fileprivate init(_ root: TrustedRoot, _ json: [UInt8], _ expires: Int64, _ now: Date) {
        self.init(
            trustedRoot: root, json: Data(json), expiration: Date(timeIntervalSince1970: Double(expires) / 1_000_000_000), isExpired: TrustedRootUpdater.nanoseconds(now) > expires)
    }
}

extension TrustedRootUpdateError {
    fileprivate init(_ reason: Reason, _ file: String, _ underlyingError: (any Error)? = nil) {
        self.init(reason: reason, file: file, underlyingError: underlyingError)
    }
}

private actor UpdateTurns {
    static let shared = UpdateTurns()

    struct Turn: Sendable {
        fileprivate let name: String
        func end() async { await UpdateTurns.shared.end(name) }
    }

    private var waiting: [String: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)]] = [:]

    func begin(_ name: String) async throws -> Turn {
        try Task.checkCancellation()
        guard waiting[name] != nil else {
            waiting[name] = []
            return Turn(name: name)
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
                waiting[name, default: []].append((id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(id, name) }
        }
        return Turn(name: name)
    }

    private func end(_ name: String) {
        if waiting[name]?.isEmpty ?? true { waiting[name] = nil } else { waiting[name]?.removeFirst().continuation.resume() }
    }

    private func cancel(_ id: UUID, _ name: String) {
        guard let at = waiting[name]?.firstIndex(where: { $0.id == id }) else { return }
        waiting[name]?.remove(at: at).continuation.resume(throwing: CancellationError())
    }
}
