//  protects: a verify pass that timed out or was abandoned does not hold a place in near.ai's verifier queue (review round 7, L4).
//  `NearAIWorker` runs module calls on a queue of its own, four at once, where the SDK's own `Task.isCancelled` check never sees the
//  caller: before this, one stuck leg could keep its place for up to 15 s per module call, three calls per leg,
//  and enough of them made every later verify wait. The tests ask for one place, so a second call has to wait.

import Foundation
import NearAIInferenceSDK
import Synchronization
import Testing
@testable import NearAITrust

@Suite("A cancelled verify never waits on the verifier queue")
struct WorkerCancellationTests {
    /// Counts the fake verifier's runs from the queue.
    final class Runs: Sendable {
        let count = Atomic(0)
        func add() { count.add(1, ordering: .relaxed) }
        var value: Int { count.load(ordering: .relaxed) }
    }

    /// A fake slow verifier: holds the queue for `seconds`, or until its caller gives up, checking as a leg does
    /// between module calls.
    static func slowCall(_ seconds: Double, runs: Runs) -> @Sendable (@escaping @Sendable () -> Bool) -> String {
        { isCancelled in
            runs.add()
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if isCancelled() { return "stopped" }
                Thread.sleep(forTimeInterval: 0.01)
            }
            return "finished"
        }
    }

    @Test func aCallCancelledWhileQueuedNeverRunsAndAnswersAtOnce() async {
        let worker = NearAIWorker(label: "test.cancel-queued", atOnce: 1)
        let runs = Runs()
        let stuck = Task { await worker.run(cancelled: { "cancelled" }, Self.slowCall(1.5, runs: runs)) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let queued = Task { await worker.run(cancelled: { "cancelled" }, Self.slowCall(1.5, runs: runs)) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let start = Date()
        queued.cancel()
        #expect(await queued.value == "cancelled")
        #expect(Date().timeIntervalSince(start) < 1.0, "a cancelled call must not wait behind the stuck one")
        stuck.cancel()
        _ = await stuck.value
        #expect(runs.value == 1, "the cancelled call's body never ran")
    }

    @Test func aRunningCallSeesItsCallerGiveUpAndFreesTheQueue() async {
        let worker = NearAIWorker(label: "test.cancel-running", atOnce: 1)
        let runs = Runs()
        let abandoned = Task { await worker.run(cancelled: { "cancelled" }, Self.slowCall(10, runs: runs)) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        abandoned.cancel()
        #expect(await abandoned.value == "cancelled", "the caller is answered at once, never with the body's result")
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(runs.value == 1)
        let start = Date()
        let next = await worker.run(cancelled: { "cancelled" }, Self.slowCall(0.05, runs: runs))
        #expect(next == "finished")
        #expect(Date().timeIntervalSince(start) < 2.0, "the next verify must not wait out the abandoned one")
    }

    /// Review round 8: a caller that gives up while its call runs is answered at once, not when the queue lets go.
    @Test func aCallerCancelledMidCallIsAnsweredAtOnce() async {
        let worker = NearAIWorker(label: "test.cancel-mid-call", atOnce: 1)
        let runs = Runs()
        // A module call that never looks at the flag, as the SDK's own call does.
        let deaf: @Sendable (@escaping @Sendable () -> Bool) -> String = { _ in runs.add(); Thread.sleep(forTimeInterval: 1.5); return "finished" }
        let caller = Task { await worker.run(cancelled: { "cancelled" }, deaf) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let start = Date()
        caller.cancel()
        #expect(await caller.value == "cancelled")
        #expect(Date().timeIntervalSince(start) < 1.0, "never waits out a call the SDK can't interrupt")
    }

    @Test func aTaskCancelledBeforeItAsksIsAnsweredAndRunsNothing() async {
        let worker = NearAIWorker(label: "test.cancel-before", atOnce: 1)
        let runs = Runs()
        let caller = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await worker.run(cancelled: { "cancelled" }, Self.slowCall(0.05, runs: runs))
        }
        #expect(await caller.value == "cancelled")
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(runs.value == 0)
    }

    @Test func anUncancelledCallRunsToTheEnd() async {
        let worker = NearAIWorker(label: "test.uncancelled", atOnce: 1)
        let runs = Runs()
        #expect(await worker.run(cancelled: { "cancelled" }, Self.slowCall(0.05, runs: runs)) == "finished")
        #expect(runs.value == 1)
    }

    @Test func aLoadFailureIsNamedInItsText() {
        #expect(ModuleLoadFailure.names(ModuleLoadFailure(reason: "hash mismatch").description))
        #expect(!ModuleLoadFailure.names("near.ai's verifier could not run here: deadlineExceeded"))
    }
}
