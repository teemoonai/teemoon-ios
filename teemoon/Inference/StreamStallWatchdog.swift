//
//  StreamStallWatchdog.swift
//  teemoon
//
//  The waits on a chat request. Before headers, a free-tier queue (NVIDIA held glm-5.3-flash 253–282 s) is still a live
//  request, so the request timeout is long. After headers there are three (conformance/turnends.json, which Android reads too):
//  no byte before the first word, no progress after it, and no end after finish_reason. A server that only keeps the line
//  alive held a finished reply open for minutes (2026-12-27).
//

import Foundation

final class StreamStallWatchdog: @unchecked Sendable {
    /// `URLRequest.timeoutInterval` for chat: the longest wait for headers.
    static let headerWait: TimeInterval = 600
    /// The longest gap between bytes until the first word.
    static let streamIdle: TimeInterval = 240

    struct Limits: Equatable, Sendable {
        /// Any byte starts it again, until the first word.
        var beforeText: TimeInterval = StreamStallWatchdog.streamIdle
        /// From the first word on. Only progress starts it again: text, reasoning, a call whose arguments grow.
        var afterText: TimeInterval = 60
        /// From finish_reason on, for a sealed reply's own end, which ends it at once, and elsewhere for [DONE] and usage. Nothing
        /// starts it again.
        var afterFinish: TimeInterval = 5
        static let chat = Limits()
    }

    /// Which limit ended the stream.
    enum Fired: Equatable, Sendable { case beforeText, afterText, afterFinish }

    private let lock = NSLock()
    private var lastByte: Date
    private var lastProgress: Date?
    private var finishedAt: Date?
    private var firedBy: Fired?
    private let limits: Limits
    private let now: @Sendable () -> Date

    init(limits: Limits = .chat, now: @escaping @Sendable () -> Date = { Date() }) {
        self.limits = limits
        self.now = now
        self.lastByte = now()
    }

    /// Bytes arrived, whatever they were.
    func touch() { lock.withLock { lastByte = now() } }

    /// The user got something. `hasText`: words are among all they got so far.
    func progressed(hasText: Bool) {
        lock.withLock { if hasText || lastProgress != nil { lastProgress = now() } }
    }

    /// finish_reason arrived.
    func finished() { lock.withLock { if finishedAt == nil { finishedAt = now() } } }

    var fired: Fired? { lock.withLock { firedBy } }
    var didFire: Bool { fired != nil }

    /// The limit that is up, once one is.
    @discardableResult
    func check() -> Fired? {
        lock.withLock {
            if firedBy == nil {
                let now = now()
                func isUp(_ since: Date, _ limit: TimeInterval) -> Bool { now.timeIntervalSince(since) >= limit }
                if let finishedAt {
                    if isUp(finishedAt, limits.afterFinish) { firedBy = .afterFinish }
                } else if let lastProgress {
                    if isUp(lastProgress, limits.afterText) { firedBy = .afterText }
                } else if isUp(lastByte, limits.beforeText) {
                    firedBy = .beforeText
                }
            }
            return firedBy
        }
    }

    /// Polls until cancelled; calls `cancel` once when a limit is up.
    func watch(cancel: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        let shortest = min(limits.beforeText, limits.afterText, limits.afterFinish)
        let poll = Duration.milliseconds(Int(min(0.5, shortest / 4) * 1000))
        return Task { [self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: poll)
                if Task.isCancelled { return }
                if check() != nil { cancel(); return }
            }
        }
    }
}

/// How a stream that did not run to its own end ends the request (conformance/turnends.json).
enum StreamEnding: Equatable, Sendable {
    /// By its finish_reason, only [DONE] is missing.
    case finished
    /// The text stays, as one cut short: no tool runs, nothing is verified.
    case cutShort
    /// A sealed chunk did not open, or nothing of a sealed reply came: nothing is kept.
    case undecryptable
    case timedOut
    /// The error is the network's: thrown on.
    case failed

    /// `isFinished`: its finish_reason had come. `opened`: every sealed chunk that came was authenticated, and what is missing is the end.
    static func of(sealed: Bool, fired: StreamStallWatchdog.Fired?, isFinished: Bool, hasText: Bool, opened: Bool, isNetworkError: Bool) -> StreamEnding {
        if sealed, !opened { return .undecryptable }
        if !sealed, isFinished { return .finished }
        if hasText, fired != nil || sealed { return .cutShort }
        if fired != nil { return .timedOut }
        return sealed && !isNetworkError ? .undecryptable : .failed
    }
}
