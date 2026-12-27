//
//  StreamPublishGateTests.swift
//  teemoonTests
//
//  The chat stuttered under scrolling during a near.ai reply only. near.ai's E2EE stream lands many small events per
//  network read, and the transport told the chat about each one as the whole reply so far: one main-actor update
//  per event, and (String's copy-on-write, with the published snapshot alive) one full copy of the reply per event.
//  The gate tells the chat at most once per frame and accumulates by appending.
//
//  The copy counts below are MODELLED by `CopyLedger` (a test-only model of copy-on-write on the reply buffer), not
//  measured: "before" is one publish per piece (the old path), "after" is one read inside one frame. They say
//  nothing about speed; that needs a Release trace on a device.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Stream publish gate")
struct StreamPublishGateTests {

    /// 400 characters in 60 pieces: 40 of 7, then 20 of 6.
    static let pieces: [String] = (0..<60).map { i in
        String(repeating: Character(UnicodeScalar(UInt8(97 + i % 26))), count: i < 40 ? 7 : 6)
    }

    /// A frame timer the test fires by hand: no frame passes unless the test says so.
    final class ManualTimer: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [@Sendable () -> Void] = []
        private var _armed = 0
        private var _cancelled = 0
        var armed: Int { lock.withLock { _armed } }
        var cancelled: Int { lock.withLock { _cancelled } }
        var schedule: StreamPublishGate.Schedule {
            { [self] _, fire in
                lock.withLock {
                    waiting.append(fire)
                    _armed += 1
                }
                return { [self] in lock.withLock { _cancelled += 1 } }
            }
        }
        func fireAll() {
            let due = lock.withLock { () -> [@Sendable () -> Void] in
                defer { waiting = [] }
                return waiting
            }
            due.forEach { $0() }
        }
    }

    /// Test-only model of the reply buffer under copy-on-write: each delta is written once, and the first append
    /// after a publish copies the whole buffer, because the published snapshot still shares its storage.
    final class CopyLedger: @unchecked Sendable {
        private let lock = NSLock()
        private var length = 0
        private var shared = false
        private var _copied = 0
        private var _publishes = 0
        var copied: Int { lock.withLock { _copied } }
        var publishes: Int { lock.withLock { _publishes } }
        func appended(_ delta: String) {
            lock.withLock {
                if shared { _copied += length; shared = false }
                length += delta.utf8.count
                _copied += delta.utf8.count
            }
        }
        func published() { lock.withLock { shared = true; _publishes += 1 } }
    }

    struct Rig {
        let gate: StreamPublishGate
        let seen: LockedBox<[String]>
        let ledger: CopyLedger
        func feed(_ pieces: [String]) {
            for piece in pieces {
                ledger.appended(piece)
                gate.append(piece)
            }
        }
    }

    static func rig(_ schedule: @escaping StreamPublishGate.Schedule, link: StreamGateLink? = nil) -> Rig {
        let seen = LockedBox<[String]>([])
        let ledger = CopyLedger()
        let gate = StreamPublishGate(schedule: schedule, link: link) { text in
            seen.withValue { $0.append(text) }
            link?.noteShown(text)
            ledger.published()
        }
        return Rig(gate: gate, seen: seen, ledger: ledger)
    }

    static let everyPiece: StreamPublishGate.Schedule = { _, fire in
        fire()
        return {}
    }

    @Test func piecesOfOneReadPublishOnceNotPerPiece() {
        let timer = ManualTimer()
        let rig = Self.rig(timer.schedule)
        rig.feed(Self.pieces)
        #expect(rig.seen.value.isEmpty, "nothing publishes inside the read")
        timer.fireAll()
        #expect(rig.seen.value == [Self.pieces.joined()])
        rig.gate.finish()
        #expect(rig.seen.value.count == 1, "finish has nothing new to say")
    }

    @Test func modelledCopiesFor400CharactersIn60Pieces() {
        let before = Self.rig(Self.everyPiece)
        before.feed(Self.pieces)
        before.gate.finish()
        #expect(before.ledger.publishes == 60)
        #expect(before.ledger.copied == 12_600)
        #expect(before.seen.value.last == Self.pieces.joined())

        let timer = ManualTimer()
        let after = Self.rig(timer.schedule)
        after.feed(Self.pieces)
        after.gate.finish()
        #expect(after.ledger.publishes == 1)
        #expect(after.ledger.copied == 400)
        #expect(after.seen.value == [Self.pieces.joined()])
    }

    @Test func modelledCopiesOfOneReadEqualTheReplyLengthAtTwiceTheSize() {
        let timer = ManualTimer()
        let after = Self.rig(timer.schedule)
        after.feed(Self.pieces + Self.pieces)
        after.gate.finish()
        #expect(after.ledger.copied == 800)

        let before = Self.rig(Self.everyPiece)
        before.feed(Self.pieces + Self.pieces)
        #expect(before.ledger.copied == 49_200, "one publish per piece: about four times the 400-character count")
    }

    @Test func aLateFrameNeverPublishesAfterTheStreamEnds() {
        let timer = ManualTimer()
        let rig = Self.rig(timer.schedule)
        rig.feed(["Hel", "lo"])
        rig.gate.finish()
        timer.fireAll()
        #expect(rig.seen.value == ["Hello"])
    }

    @Test func aFailedTurnDropsWhatIsPending() {
        let timer = ManualTimer()
        let rig = Self.rig(timer.schedule)
        rig.feed(["Hel"])
        rig.gate.cancel()
        timer.fireAll()
        rig.gate.finish()
        #expect(rig.seen.value.isEmpty)
    }

    @Test func eachFrameSaysOnlyTheTextSoFar() {
        let timer = ManualTimer()
        let rig = Self.rig(timer.schedule)
        rig.feed(["Hel"])
        timer.fireAll()
        rig.feed(["lo", ", "])
        timer.fireAll()
        rig.feed(["world"])
        rig.gate.finish()
        #expect(rig.seen.value == ["Hel", "Hello, ", "Hello, world"])
    }

    // MARK: - The link: a stop keeps what arrived; the card knows an answer started

    @Test func theLinkKnowsTextArrivedBeforeAnythingIsPublished() {
        let link = StreamGateLink()
        let rig = Self.rig(ManualTimer().schedule, link: link)
        link.attach(rig.gate)
        #expect(!link.hasReceivedText)
        rig.feed(["Hel"])
        #expect(link.hasReceivedText, "a stall now reads as an answer that started")
        #expect(rig.seen.value.isEmpty)
    }

    @Test func aStopPublishesWhatIsPendingAndKeepsIt() {
        let link = StreamGateLink()
        let timer = ManualTimer()
        let rig = Self.rig(timer.schedule, link: link)
        link.attach(rig.gate)
        rig.feed(["Hel"])
        timer.fireAll()
        rig.feed(["lo"])
        #expect(link.flushForStop() == "Hello")
        #expect(rig.seen.value == ["Hel", "Hello"])
        rig.feed([" more"])
        timer.fireAll()
        #expect(rig.seen.value == ["Hel", "Hello"], "nothing after the stop")
    }

    @Test func aStopAfterTheGateDetachedKeepsTheLastShownText() {
        let link = StreamGateLink()
        let rig = Self.rig(ManualTimer().schedule, link: link)
        link.attach(rig.gate)
        rig.feed(["Hi"])
        rig.gate.finish()
        link.detach(rig.gate)
        #expect(link.flushForStop() == "Hi")
    }

    // MARK: - The production timer

    @Test(.timeLimit(.minutes(1))) func theRealFrameTimerRacingAppendsPublishesInOrderAndStopsAtFinish() async throws {
        let seen = LockedBox<[String]>([])
        let gate = StreamPublishGate(interval: .milliseconds(1)) { text in seen.withValue { $0.append(text) } }
        for piece in Self.pieces {
            gate.append(piece)
            try await Task.sleep(for: .microseconds(300))
        }
        gate.finish()
        let atFinish = seen.value
        try await Task.sleep(for: .milliseconds(30))
        #expect(seen.value == atFinish, "nothing publishes after finish")
        #expect(atFinish.last == Self.pieces.joined())
        #expect(atFinish.count > 1, "the timer fired while pieces were still arriving")
        for (earlier, later) in zip(atFinish, atFinish.dropFirst()) {
            #expect(later.hasPrefix(earlier) && later.utf8.count > earlier.utf8.count)
        }
    }

    /// Counts what the production timer is asked to do; every timer it arms ends fired or cancelled.
    final class TimerLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _armed = 0, _fired = 0, _cancelled = 0
        var armed: Int { lock.withLock { _armed } }
        var fired: Int { lock.withLock { _fired } }
        var cancelled: Int { lock.withLock { _cancelled } }
        var schedule: StreamPublishGate.Schedule {
            { [self] after, fire in
                lock.withLock { _armed += 1 }
                let cancel = StreamPublishGate.sleepThenFire(after) { [self] in
                    lock.withLock { _fired += 1 }
                    fire()
                }
                return { [self] in
                    lock.withLock { _cancelled += 1 }
                    cancel()
                }
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func finishCancelsTheSleepingTimer() async throws {
        let log = TimerLog()
        let seen = LockedBox<[String]>([])
        let gate = StreamPublishGate(interval: .seconds(30), schedule: log.schedule) { text in
            seen.withValue { $0.append(text) }
        }
        gate.append("Hi")
        gate.finish()
        #expect(log.armed == 1)
        #expect(log.cancelled == 1)
        try await Task.sleep(for: .milliseconds(20))
        #expect(log.fired == 0)
        #expect(seen.value == ["Hi"])
    }
}
