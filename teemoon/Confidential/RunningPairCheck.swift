//
//  RunningPairCheck.swift
//  teemoon
//
//  Trust scope (c), option A (audit 2026-11-04): fetch each (commit, file) the action log names as
//  running from near.ai's compose-files repo and check SHA256(body) == file_sha256. A mismatch is hard;
//  a 404 at the pinned commit is "unpublished"; network trouble or a body over the size cap is inconclusive.
//  Answers are cached by (commit, file, sha) for 30 days, at most 2000 of them: the log supplies the keys.
//

import CryptoKit
import Foundation

actor RunningPairCheck {
    enum Outcome: String, Equatable, Sendable {
        case verified
        case mismatch
        /// 404 at the pinned commit.
        case unpublished
        /// Network or rate limit: no evidence either way; never cached.
        case inconclusive
        /// Past the cap.
        case notFetched
    }

    static let repo = "nearai/cvm-compose-files"
    /// GitHub fetches one action log may make (one `TrustScope.run`): about twice the 99 compose files the largest
    /// live log named (2026-11-20 capture, RunningPairBudgetTests). Over it a file is couldn't-check, never a pass.
    static let fetchBudget = 200
    /// One compose file's body, at most. A larger one is not read: couldn't-check, never a pass and never a mismatch.
    static let maxBodyBytes = 512 * 1024
    /// A cached outcome is asked again after this long, and the cache keeps at most `maxCached` (the log supplies the keys).
    static let cacheLifetime: TimeInterval = 30 * 24 * 3600
    static let maxCached = 2000

    /// Fetches left for one action log; its concurrent fetches share it.
    final class Budget: Sendable {
        private let left: LockedBox<Int>
        init(_ fetches: Int = RunningPairCheck.fetchBudget) { left = LockedBox(fetches) }
        /// One fetch, or false once spent.
        func take() -> Bool {
            left.withValue { n in
                guard n > 0 else { return false }
                n -= 1
                return true
            }
        }
    }

    private let session: URLSession
    private let defaults: UserDefaults
    /// Per fetch, whole request: the pairs run in parallel inside the send gate's 15 s settle, so a slow or
    /// black-holed GitHub ends as inconclusive instead of holding every send.
    private let timeout: Duration
    private let now: @Sendable () -> Date
    private let limits: HostLimits
    /// The model's recipe is one of these files, and the provenance check has often just read it.
    private let recipes: KeptRecipes?
    /// "outcome@seconds since 1970". An entry with no time (written before the expiry existed) reads as expired.
    private static let cacheKey = "runningPairCheck.outcomes"

    init(session: URLSession = SessionNetwork.publicHostSession, defaults: UserDefaults = .standard,
         timeout: Duration = .seconds(5), now: @escaping @Sendable () -> Date = { Date() }, limits: HostLimits? = nil,
         recipes: KeptRecipes? = nil) {
        self.session = session
        self.defaults = defaults
        self.timeout = timeout
        self.now = now
        self.limits = limits ?? .of(session)
        self.recipes = recipes ?? .of(session)
    }

    private func cachedOutcome(_ key: String) -> Outcome? {
        guard let entry = (defaults.dictionary(forKey: Self.cacheKey) as? [String: String])?[key] else { return nil }
        let parts = entry.split(separator: "@", maxSplits: 1).map(String.init)
        guard parts.count == 2, let at = TimeInterval(parts[1]),
              now().timeIntervalSince1970 - at < Self.cacheLifetime else { return nil }
        return Outcome(rawValue: parts[0])
    }

    private func remember(_ outcome: Outcome, for key: String) {
        let stamp = now().timeIntervalSince1970
        func time(_ entry: String) -> TimeInterval { entry.split(separator: "@").last.flatMap { TimeInterval($0) } ?? 0 }
        var cache = (defaults.dictionary(forKey: Self.cacheKey) as? [String: String] ?? [:])
            .filter { entry in entry.value.contains("@") && stamp - time(entry.value) < Self.cacheLifetime }
        cache[key] = "\(outcome.rawValue)@\(Int(stamp))"
        if cache.count > Self.maxCached {
            let oldest = cache.sorted { time($0.value) < time($1.value) }.prefix(cache.count - Self.maxCached).map(\.key)
            for old in oldest { cache.removeValue(forKey: old) }
        }
        defaults.set(cache, forKey: Self.cacheKey)
    }

    nonisolated static func url(for source: ActionLogReading.Source) -> URL? {
        ActionLogReading.rawGitHubURL(repo: repo, commit: source.commit, file: source.file)
    }

    func check(_ source: ActionLogReading.Source, budget: Budget = Budget()) async -> Outcome {
        await resolve(source, needBody: false, budget: budget).outcome
    }

    /// A whole-file entry's services, read from the file at its commit once its hash checks. nil when it
    /// can't be read or doesn't match; the pair check then says which. The log pins no hash on a down, so a
    /// down's file is read at its commit unhashed, as audit's tool does: it only retires, never lists.
    func serviceNames(_ source: ActionLogReading.Source, budget: Budget = Budget()) async -> [String]? {
        let key = Self.key(source)
        if let names = (defaults.dictionary(forKey: Self.namesKey) as? [String: [String]])?[key] { return names }
        let body: Data
        if source.fileSHA256.isEmpty {
            guard let url = Self.url(for: source), let (data, status) = await fetch(url, budget: budget), status == 200 else { return nil }
            body = data
        } else {
            guard case (.verified, let data?) = await resolve(source, needBody: true, budget: budget) else { return nil }
            body = data
        }
        // The services of a file that isn't read are unknown, never none.
        guard let text = String(data: body, encoding: .utf8), ComposeText.refusal(text) == nil else { return nil }
        let names = ActionLogReading.serviceNames(inCompose: text)
        var cache = defaults.dictionary(forKey: Self.namesKey) as? [String: [String]] ?? [:]
        // No times here: past the cap the names start over, and each is one fetch to read again.
        if cache.count >= Self.maxCached { cache = [:] }
        cache[key] = names
        defaults.set(cache, forKey: Self.namesKey)
        return names
    }

    /// Every whole-file source at once, before the walk.
    func serviceNames(for sources: [ActionLogReading.Source], budget: Budget) async -> [ActionLogReading.Source: [String]] {
        await withTaskGroup(of: (ActionLogReading.Source, [String]?).self) { group in
            for source in sources { group.addTask { (source, await self.serviceNames(source, budget: budget)) } }
            var out: [ActionLogReading.Source: [String]] = [:]
            for await (source, names) in group { out[source] = names }
            return out
        }
    }

    /// Bodies fetched this launch, for the chat path. Memory only: a file at a commit never changes.
    private var bodies: [String: Data] = [:]
    private var heldBytes = 0
    static let maxHeldBytes = 32 * 1024 * 1024

    /// The running revisions' files, hash-checked, for the chat path. Missing entries couldn't be read.
    func bodies(for sources: [ActionLogReading.Source], budget: Budget) async -> [ActionLogReading.Source: String] {
        await withTaskGroup(of: (ActionLogReading.Source, String?).self) { group in
            for source in Set(sources) {
                group.addTask {
                    if let data = await self.cachedBody(source) { return (source, String(data: data, encoding: .utf8)) }
                    guard case (.verified, let data?) = await self.resolve(source, needBody: true, budget: budget) else { return (source, nil) }
                    return (source, String(data: data, encoding: .utf8))
                }
            }
            var out: [ActionLogReading.Source: String] = [:]
            // A body that isn't read is one that wasn't had: the path through it is unknown.
            for await (source, text) in group { if let text, ComposeText.refusal(text) == nil { out[source] = text } }
            return out
        }
    }

    private func cachedBody(_ source: ActionLogReading.Source) -> Data? { bodies[Self.key(source)] }

    /// Renamed when the reader changed (1.2.2, then the YAML library): names an earlier version read from a file it misread must not be used.
    private static let namesKey = "runningPairCheck.serviceNames.3"
    private static func key(_ s: ActionLogReading.Source) -> String { "\(s.commit)|\(s.file)|\(s.fileSHA256)" }

    /// The outcome, and the body when this call fetched it. A cached outcome comes back without one.
    private func resolve(_ source: ActionLogReading.Source, needBody: Bool, budget: Budget) async -> (outcome: Outcome, body: Data?) {
        let key = Self.key(source)
        if !needBody, let outcome = cachedOutcome(key) {
            return (outcome, nil)
        }
        // Another log's pass read it this launch.
        if needBody, let data = bodies[key] { return (.verified, data) }
        guard let url = Self.url(for: source) else { return (.inconclusive, nil) }
        let answer: (Data, Int)?
        if let kept = recipes?.recipe(commit: source.commit, path: source.file, sha256: source.fileSHA256) { answer = (kept, 200) }
        else { answer = await fetch(url, budget: budget) }
        guard let (data, status) = answer else { return (.inconclusive, nil) }
        let outcome: Outcome
        switch status {
        case 200:
            outcome = Data(SHA256.hash(data: data)).hexString == source.fileSHA256.lowercased() ? .verified : .mismatch
        case 404:
            outcome = .unpublished
        default:
            return (.inconclusive, nil)
        }
        remember(outcome, for: key)
        // Held for the chat path, up to a bound: the log names the files, so a long list must not pin memory.
        if outcome == .verified, bodies[key] == nil, heldBytes + data.count <= Self.maxHeldBytes {
            bodies[key] = data
            heldBytes += data.count
        }
        return (outcome, data)
    }

    /// One file on its way, and how many logs' passes wait for it.
    private struct Flight {
        let task: Task<(Data, Int)?, Never>
        var waiting: Int
    }
    private var flights: [URL: Flight] = [:]

    /// The body and status, or nil when the deadline passed first, the request failed or the log's budget is spent.
    /// near.ai's enclaves for one model run much the same files and their logs are read at once: whoever wants a file that
    /// is on its way waits for that request, which costs its own budget nothing. One every asker gave up on is cancelled.
    private func fetch(_ url: URL, budget: Budget) async -> (Data, Int)? {
        guard !Task.isCancelled else { return nil }
        let task: Task<(Data, Int)?, Never>
        if let flight = flights[url] {
            task = flight.task
            flights[url]?.waiting += 1
        } else {
            guard budget.take() else { return nil }
            let session = session, timeout = timeout, limits = limits
            task = Task { await Self.ask(url, session: session, timeout: timeout, limits: limits) }
            flights[url] = Flight(task: task, waiting: 1)
        }
        let answer = await withTaskCancellationHandler { await task.value } onCancel: { Task { await self.gaveUp(url, on: task) } }
        if flights[url]?.task == task { flights[url] = nil }
        return answer
    }

    private func gaveUp(_ url: URL, on task: Task<(Data, Int)?, Never>) {
        guard let flight = flights[url], flight.task == task else { return }
        guard flight.waiting <= 1 else { flights[url]?.waiting -= 1; return }
        flights[url] = nil
        task.cancel()
    }

    private static func ask(_ url: URL, session: URLSession, timeout: Duration, limits: HostLimits) async -> (Data, Int)? {
        // A body over the cap, or a 206 that isn't the whole file, is no answer: couldn't-check.
        guard case .body(let data, let status) = await CappedFetch.get(url, session: session, cap: maxBodyBytes, deadline: timeout, limits: limits)
        else { return nil }
        return (data, status)
    }

    /// Option A: every pair at once, each fetched once; past the cap, "not fetched". Order is kept.
    func check(pairs: (check: [ActionLogReading.Source], notFetched: [ActionLogReading.Source]), budget: Budget = Budget())
        async -> [(ActionLogReading.Source, Outcome)] {
        let outcomes = await withTaskGroup(of: (Int, Outcome).self) { group in
            for (i, source) in pairs.check.enumerated() {
                group.addTask { (i, await self.check(source, budget: budget)) }
            }
            var byIndex: [Int: Outcome] = [:]
            for await (i, outcome) in group { byIndex[i] = outcome }
            return byIndex
        }
        return pairs.check.enumerated().map { ($0.element, outcomes[$0.offset] ?? .inconclusive) }
            + pairs.notFetched.map { ($0, .notFetched) }
    }
}
