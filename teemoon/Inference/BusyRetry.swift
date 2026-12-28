//
//  BusyRetry.swift
//  teemoon
//
//  near.ai answered a chat request 429 or 503 before a word of the reply: how often teemoon tries again, after what wait, and
//  what it says. teemoon holds the wait, never the SDK. Other providers get no automatic try.
//

import Foundation
import NearAITrust

/// One message's tries, over all its rounds. Never raise `tries` or `longest`: a busy service asked in a loop only gets busier.
struct BusyRetry: Equatable, Sendable {
    static let statuses: Set<Int> = [429, 503]
    /// Tries after the first busy answer.
    static let tries = 4
    /// All the waiting there is for one message.
    static let longest: Duration = .seconds(20)

    private(set) var used = 0
    private(set) var waited: Duration = .zero

    enum Named: Equatable, Sendable {
        case none, wait(Duration)
        /// near.ai named one teemoon can't read: it asked for something, so nothing is tried on a guess.
        case unreadable
    }

    /// The wait before the next try; nil: none is left, or near.ai asks for more than is left of `longest`. 1, 2, 4, 8 s, each
    /// shortened by up to a quarter (`shortening` in 0...1), unless near.ai `named` a wait: that one counts, whole.
    mutating func next(named: Named, shortening: Double) -> Duration? {
        guard used < Self.tries else { return nil }
        let wait: Duration
        switch named {
        case .none: wait = .milliseconds(Int64((1000 * Double(1 << used) * (1 - 0.25 * min(1, max(0, shortening)))).rounded()))
        case .wait(let asked): wait = asked
        case .unreadable: return nil
        }
        guard waited + wait <= Self.longest else { return nil }
        used += 1
        waited += wait
        return wait
    }

    /// The wait an answer names: `retry-after-ms`, then `retry-after`.
    static func named(_ header: (String) -> String?, now: Date = Date()) -> Named {
        let ms = header("retry-after-ms"), date = header("retry-after")
        if let wait = NearRetryAfter.read(milliseconds: ms, header: date, now: now) { return .wait(wait) }
        return ms == nil && date == nil ? .none : .unreadable
    }
}

/// Approved 2026-12-26, the words Android has: every line for a busy provider, in one place.
enum BusyCopy {
    /// The activity chip, from near.ai's first "busy" until it answers.
    static let waiting = "near.ai is busy. trying again."
    /// The wait ended because its place was switched, edited, deleted or given another key. An earlier request left, so never
    /// "nothing was sent".
    static let placeChanged = "near.ai was busy. your setup or key changed while waiting, so teemoon didn't retry."
    /// The wait ended because near.ai's checks no longer let a message out, or were still running. A hard failure says its own line.
    static let checksChanged = "near.ai was busy, and its hardware checks changed meanwhile, so teemoon didn't try again. retry to check and send."

    /// The card's first line for a "busy" answer; nil when it is none, or says something a wait won't fix: several providers answer 429
    /// for a used-up quota or balance, and only their own sentence names it.
    static func line(status: Int, body: String, provider: String, nearAI: Bool, named: BusyRetry.Named = .none) -> String? {
        guard [429, 503, 529].contains(status) else { return nil }
        let said = body.lowercased()
        guard !["quota", "billing", "credit", "balance"].contains(where: said.contains) else { return nil }
        // near.ai's 429 is the overloaded service's; another provider's may be the key's own limit, and nothing common to them tells which.
        let who = nearAI ? "near.ai is busy right now." : status == 429 ? "\(provider) isn't taking more requests right now." : "\(provider) is busy right now."
        return "\(who) try again in \(again(named, short: nearAI ? .seconds(60) : .seconds(1)))."
    }

    /// A named wait up to `short` reads "a minute". near.ai's do: teemoon has waited and tried by then, so "in 2 seconds" was wrong.
    private static func again(_ named: BusyRetry.Named, short: Duration) -> String {
        guard case .wait(let wait) = named, wait > short else { return "a minute" }
        let seconds = wait.components.seconds + (wait.components.attoseconds > 0 ? 1 : 0)
        return seconds > 120 ? "a few minutes" : seconds > 60 ? "\((seconds + 59) / 60) minutes" : "\(seconds) seconds"
    }
}

/// The clock of the wait and its odds; tests hold both.
struct BusyClock: Sendable {
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var shortening: @Sendable () -> Double = { Double.random(in: 0...1) }
    /// How often a wait looks whether its turn still has its place.
    static let look: Duration = .milliseconds(250)
}

/// One turn's side of the wait: what it shows, and what ends it before its time.
struct BusyTurn: Sendable {
    var clock = BusyClock()
    /// The turn shows `BusyCopy.waiting`, or no longer does.
    var waiting: @Sendable (Bool) -> Void = { _ in }
    /// The turn's place was left or changed: the wait ends now.
    var left: @Sendable () async -> Bool = { false }
    /// Everything a first send asks, asked again right before a try; it refreshes a check that ran out meanwhile. True: no try.
    var stops: @Sendable () async -> Bool = { false }

    /// The wait. Ends early, and nothing is sent, when the turn is stopped (it throws) or its place is left (`SendStopped`).
    func hold(_ wait: Duration) async throws {
        waiting(true)
        defer { if Task.isCancelled { waiting(false) } }
        var rest = wait
        while true {
            if await left() { waiting(false); _ = await stops(); throw SendStopped() }
            guard rest > .zero else { return }
            let step = min(rest, BusyClock.look)
            try await clock.sleep(step)
            rest -= step
        }
    }
}
