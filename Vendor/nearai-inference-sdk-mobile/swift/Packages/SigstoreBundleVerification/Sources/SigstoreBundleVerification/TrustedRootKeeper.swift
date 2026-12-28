import Foundation

/// Root metadata first: the targets may start again after a key was replaced.
struct TrustedRootVersion: Comparable, Sendable {
    var root: Int64, targets: Int64
    static func < (a: TrustedRootVersion, b: TrustedRootVersion) -> Bool { (a.root, a.targets) < (b.root, b.targets) }
}

struct BuiltInTrustedRoot: Sendable {
    let trustedRoot: TrustedRoot, version: TrustedRootVersion

    static let sigstore: BuiltInTrustedRoot = {
        guard let root = try? TrustedRoot(json: TrustedRoot.builtInJSON) else { preconditionFailure("the built-in Sigstore root does not parse") }
        return BuiltInTrustedRoot(trustedRoot: root, version: BuiltInRoot.version)
    }()
}

extension TrustedRoot {
    /// Goes stale. TrustedRootKeeper uses it until it has a newer one.
    public static let builtInJSON = Data(BuiltInRoot.json)
}

/// The root to check a bundle with now.
public struct CurrentTrustedRoot: Sendable {
    public enum Source: String, Sendable, CaseIterable {
        case updated
        case builtIn = "built_in"
    }

    public let trustedRoot: TrustedRoot
    public let source: Source
    /// The root is known to be behind. A withdrawn key may still be in it.
    public let isStale: Bool
    /// The store fails, so the root is not kept up to date.
    public internal(set) var isStoreFailing = false
    let version: TrustedRootVersion
}

extension CurrentTrustedRoot {
    init(_ builtIn: BuiltInTrustedRoot, isStale: Bool) { self.init(trustedRoot: builtIn.trustedRoot, source: .builtIn, isStale: isStale, version: builtIn.version) }
}

struct UpdateTimes: Equatable, Sendable {
    enum Occasion: Sendable { case due, unknownKey }

    var asked: Int64?, succeeded: Int64?, askedForUnknownKey: Int64?

    static let hour: Int64 = 3600, day = 24 * hour, week = 7 * day

    static func seconds(_ date: Date) -> Int64 { TrustedRootUpdater.nanoseconds(date) / 1_000_000_000 }

    private static func since(_ time: Int64?, _ now: Int64) -> Int64 {
        guard let time, time <= now else { return .max }
        let (gone, overflow) = now.subtractingReportingOverflow(time)
        return overflow ? .max : gone
    }

    /// Weekly after a success, daily after a failure, and once a day more for an unknown key.
    func allow(_ occasion: Occasion, _ date: Date) -> Bool {
        let now = Self.seconds(date), asked = Self.since(asked, now), succeeded = Self.since(succeeded, now), extra = Self.since(askedForUnknownKey, now)
        switch occasion {
        case .due: return succeeded >= Self.week && asked >= Self.day
        case .unknownKey: return extra >= Self.day && min(asked, succeeded) >= Self.hour
        }
    }

    func isOverdue(_ date: Date) -> Bool { Self.since(succeeded, Self.seconds(date)) >= Self.week }

    mutating func note(_ occasion: Occasion, _ date: Date) {
        switch occasion {
        case .due: asked = Self.seconds(date)
        case .unknownKey: askedForUnknownKey = Self.seconds(date)
        }
    }
}

extension UpdateTimes {
    func lacks(_ known: UpdateTimes) -> Bool {
        (known.asked ?? .min) > (asked ?? .min) || (known.askedForUnknownKey ?? .min) > (askedForUnknownKey ?? .min)
    }
}

struct UpdateMemory: Equatable, Sendable {
    enum StoreFailure { case read, write }

    var times = UpdateTimes()
    var storeFailure: StoreFailure?
    var storeHung: Int64?

    // Leave a store that hung alone for a minute.
    func isStoreResting(_ date: Date) -> Bool {
        let now = UpdateTimes.seconds(date)
        guard let storeHung, storeHung <= now else { return false }
        return now - storeHung < 60
    }
}

extension BundleRefusal {
    var mayNeedNewerRoot: Bool {
        switch self {
        case .logUnknown, .certificateUntrusted, .sctInvalid, .timestampInvalid: true
        default: false
        }
    }
}

/// Decides when to ask Sigstore for a newer root and which root to use. Make one per process and store.
public final class TrustedRootKeeper: Sendable {
    struct Limits { var wait: Duration = .seconds(7), store: Duration = .seconds(1), storeInUpdate: Duration = .seconds(5), update: Duration = .seconds(60) }

    private let updater: TrustedRootUpdater
    private let builtIn: BuiltInTrustedRoot
    private let limits: Limits
    private let running = RunningUpdate()

    public convenience init(transport: any TrustedRootTransport, store: any TrustedRootStore) {
        self.init(repository: .sigstore, transport: transport, store: store, builtIn: .sigstore, limits: Limits())
    }

    init(repository: TrustedRootRepository, transport: any TrustedRootTransport, store: any TrustedRootStore, builtIn: BuiltInTrustedRoot, limits: Limits) {
        var updater = TrustedRootUpdater(repository: repository, transport: transport, store: store, timeLimit: limits.update)
        updater.storeLimit = limits.storeInUpdate
        self.updater = updater
        (self.builtIn, self.limits) = (builtIn, limits)
    }

    /// Runs `check` with the best root, and again with a newer one when a key was missing.
    public func withRoot<T: Sendable>(at now: Date, _ check: @Sendable (CurrentTrustedRoot) throws -> T) async throws -> T {
        let deadline = ContinuousClock.now + limits.wait
        try await update(now, .due, deadline)
        let root = try await best(now, deadline)
        do { return try check(root) } catch let refusal as BundleRefusal where refusal.mayNeedNewerRoot {
            try await update(now, .unknownKey, deadline)
            let other = try await best(now, deadline)
            if other.source == root.source, other.version == root.version { throw refusal }
            return try check(other)
        }
    }

    private func update(_ now: Date, _ occasion: UpdateTimes.Occasion, _ deadline: ContinuousClock.Instant) async throws {
        let (task, began) = await running.join { [updater] in await updater.update(at: now, on: occasion, known: $0) }
        _ = try await firstOf(until: min(deadline, began + limits.wait)) { await task.value }
    }

    private func best(_ now: Date, _ deadline: ContinuousClock.Instant) async throws -> CurrentTrustedRoot {
        var memory = await running.memory
        let found = memory.isStoreResting(now) ? nil : try await firstOf(until: min(deadline, .now) + limits.store) { [updater, builtIn] in try? await updater.best(at: now, builtIn: builtIn) }
        memory = await running.memory
        if var root = found ?? nil {
            root.isStoreFailing = memory.storeFailure != nil
            await running.remember(root)
            return root
        }
        // The store cannot be read now, as on a locked device.
        var root = await running.last ?? CurrentTrustedRoot(builtIn, isStale: false)
        root.isStoreFailing = true
        return root
    }
}

private actor RunningUpdate {
    private var current: (id: UUID, task: Task<Void, Never>, began: ContinuousClock.Instant)?
    private(set) var memory = UpdateMemory()
    private(set) var last: CurrentTrustedRoot?

    func remember(_ root: CurrentTrustedRoot) { last = root }

    func join(_ update: @escaping @Sendable (UpdateMemory) async -> UpdateMemory) -> (Task<Void, Never>, ContinuousClock.Instant) {
        if let current { return (current.task, current.began) }
        let id = UUID(), began = ContinuousClock.now, memory = memory
        let task = Task.detached {
            await self.end(id, update(memory))
        }
        current = (id, task, began)
        return (task, began)
    }

    private func end(_ id: UUID, _ memory: UpdateMemory) {
        self.memory = memory
        if current?.id == id { current = nil }
    }
}

func firstOf<T: Sendable>(until deadline: ContinuousClock.Instant, _ body: @escaping @Sendable () async throws -> T) async throws -> T? {
    let (stream, answers) = AsyncThrowingStream<T?, any Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let work = Task {
        do { answers.yield(try await body()) } catch { answers.finish(throwing: error) }
    }
    let timer = Task {
        try await Task.sleep(until: deadline, clock: .continuous)
        answers.yield(nil)
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    for try await answer in stream { return answer }
    throw CancellationError()
}
