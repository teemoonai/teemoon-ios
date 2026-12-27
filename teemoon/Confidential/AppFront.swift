//
//  AppFront.swift
//  teemoon
//
//  Whether the app is in front, for the parts of a check. The system cuts an app's connections while it is away, so a part
//  that found no service then says nothing about the service.
//

import Foundation
import os

/// A part cut off while the app was away is made again on the return, for the same check: until it ends the state is
/// "checking" (the maintainer's call, 2026-12-22). One that failed with the app in front all along has failed.
final class AppFront: Sendable {
    /// `leaves` is odd while the app is away.
    private struct State { var leaves = 0; var waiting: [UUID: CheckedContinuation<Void, Never>] = [:] }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func left() { state.withLock { if $0.leaves % 2 == 0 { $0.leaves += 1 } } }

    func returned() {
        let waiting = state.withLock { s in
            if s.leaves % 2 == 1 { s.leaves += 1 }
            defer { s.waiting = [:] }
            return s.waiting.values.map { $0 }
        }
        waiting.forEach { $0.resume() }
    }

    /// `part`, and once more after a return when it ended `unanswered` and the app was away while it ran. A cancelled
    /// caller gets what the part gave.
    func leg<T>(isolation: isolated (any Actor)? = #isolation, unanswered: (T) -> Bool, _ part: () async -> T) async -> T {
        while true {
            let before = state.withLock { $0.leaves }
            let answer = await part()
            guard unanswered(answer), !Task.isCancelled else { return answer }
            if before % 2 == 0, state.withLock({ $0.leaves }) == before { return answer }
            await inFront()
            if Task.isCancelled { return answer }
        }
    }

    /// Returns at once while the app is in front; else on its return, or when the caller is cancelled.
    func inFront() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
                let now = state.withLock { s in
                    if s.leaves % 2 == 0 || Task.isCancelled { return true }
                    s.waiting[id] = waiting
                    return false
                }
                if now { waiting.resume() }
            }
        } onCancel: { state.withLock { $0.waiting.removeValue(forKey: id) }?.resume() }
    }
}
