//
//  StreamPublishGate.swift
//  teemoon
//
//  How often a streaming turn tells the chat about new text, and the buffer
//  that text accumulates in. StreamPublishGateTests pins both.
//

import Foundation

/// Coalesces a turn's visible text: deltas append to one buffer, and the
/// cumulative text is published at most once per `interval`, never per delta.
/// Display only — it never sees ciphertext and never gates a check.
final class StreamPublishGate: @unchecked Sendable {
    /// Runs `fire` once, `after` from now, on any thread; returns what cancels it.
    typealias Schedule = @Sendable (_ after: Duration, _ fire: @escaping @Sendable () -> Void) -> @Sendable () -> Void

    /// One 60 Hz frame. The pacer samples at up to 120; text arriving faster than this is not seen sooner.
    static let frame: Duration = .milliseconds(16)

    static let sleepThenFire: Schedule = { after, fire in
        let task = Task.detached {
            try? await Task.sleep(for: after)
            if !Task.isCancelled { fire() }
        }
        return { task.cancel() }
    }

    /// Guards the state below. Never held while publishing.
    private let lock = NSLock()
    /// One publish at a time, snapshot and callback together, so a late frame can't overtake `finish()`.
    private let publishing = NSLock()
    private let interval: Duration
    private let schedule: Schedule
    private let link: StreamGateLink?
    private let publish: @Sendable (String) -> Void

    private var buffer = ""
    private var dirty = false
    private var armed = false
    private var closed = false
    private var received = false
    private var cancelTimer: (@Sendable () -> Void)?

    init(interval: Duration = StreamPublishGate.frame,
         schedule: @escaping Schedule = StreamPublishGate.sleepThenFire,
         link: StreamGateLink? = nil,
         publish: @escaping @Sendable (String) -> Void) {
        self.interval = interval
        self.schedule = schedule
        self.link = link
        self.publish = publish
    }

    /// Appends newly visible text. Publishes later — on the next frame, or at `finish()`.
    func append(_ delta: String) {
        guard !delta.isEmpty else { return }
        let (arm, first): (Bool, Bool) = lock.withLock {
            guard !closed else { return (false, false) }
            let first = !received
            received = true
            buffer += delta
            dirty = true
            guard !armed else { return (false, first) }
            armed = true
            return (true, first)
        }
        if first { link?.noteReceived() }
        guard arm else { return }
        let cancel = schedule(interval) { [weak self] in self?.fire() }
        let lateForClose: Bool = lock.withLock {
            if closed { return true }
            cancelTimer = cancel
            return false
        }
        if lateForClose { cancel() }
    }

    /// End of the stream, or a stop: what is pending shows now; nothing publishes after.
    func finish() {
        publishPending(closing: true)
    }

    /// A failed turn: pending text is dropped and nothing publishes after.
    func cancel() {
        let stop: (@Sendable () -> Void)? = lock.withLock {
            closed = true
            dirty = false
            defer { cancelTimer = nil }
            return cancelTimer
        }
        stop?()
    }

    private func fire() {
        lock.withLock { armed = false }
        publishPending(closing: false)
    }

    private func publishPending(closing: Bool) {
        publishing.lock()
        defer { publishing.unlock() }
        let (text, stop): (String?, (@Sendable () -> Void)?) = lock.withLock {
            guard !closed else { return (nil, nil) }
            var text: String?
            if dirty {
                dirty = false
                text = buffer
            }
            guard closing else { return (text, nil) }
            closed = true
            defer { cancelTimer = nil }
            return (text, cancelTimer)
        }
        stop?()
        if let text { publish(text) }
    }
}

/// One turn's view of its transport's gate, for the chat: whether any text arrived, and on a stop, what to keep.
final class StreamGateLink: @unchecked Sendable {
    private let lock = NSLock()
    private var gate: StreamPublishGate?
    private var received = false
    private var shown: String?
    private var atStop: (@Sendable () -> String)?

    /// Text reached the gate this turn, shown yet or not. The error card's "answer started" reads this.
    var hasReceivedText: Bool { lock.withLock { received } }

    func attach(_ gate: StreamPublishGate) { lock.withLock { self.gate = gate } }
    func detach(_ gate: StreamPublishGate) { lock.withLock { if self.gate === gate { self.gate = nil } } }
    func noteReceived() { lock.withLock { received = true } }
    /// The newest text the turn handed to the chat (the engine's, prefix included). `atStop`: what stays if the turn is stopped
    /// here, when that is more: words held back because they could still become a provider's markup.
    func noteShown(_ text: String, atStop: (@Sendable () -> String)? = nil) {
        lock.withLock { shown = text; self.atStop = atStop }
    }

    /// A stop: the gate publishes what it holds and closes; returns the newest text shown, and what was held back of it, which the chat keeps.
    func flushForStop() -> String? {
        let gate = lock.withLock { self.gate }
        gate?.finish()
        let (shown, atStop): (String?, (@Sendable () -> String)?) = lock.withLock { (self.shown, self.atStop) }
        return atStop?() ?? shown
    }
}
