//
//  ReplyBackgroundLease.swift
//  teemoon
//
//  Holds one reply's background time: the grace task, or iOS 26's continued processing (BackgroundReplyPolicy).
//

import Foundation
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// A running continued-processing task, as the lease sees it.
@MainActor
protocol ContinuedReplyTask: AnyObject {
    /// Called on the main actor when the system ends the task early (pressure, or the user's cancel).
    func setExpirationHandler(_ handler: @escaping @MainActor () -> Void)
    func report(completed: Int64, total: Int64)
    func complete(success: Bool)
}

/// The system's background APIs. Tests pass a fake; nothing else calls BGTaskScheduler or beginBackgroundTask for a reply.
@MainActor
protocol ReplyBackgroundScheduling: AnyObject {
    var continuedProcessingAvailable: Bool { get }
    var bundleID: String { get }
    /// Registers `identifier` and submits it with strategy `.fail`. Exactly one of `launched` / `refused` is called,
    /// on the main actor, possibly after this returns.
    func submitContinued(identifier: String, title: StaticString, subtitle: StaticString,
                         launched: @escaping @MainActor (any ContinuedReplyTask) -> Void,
                         refused: @escaping @MainActor (Error?) -> Void)
    /// nil when no grace task could be begun.
    func beginGrace(name: String, onExpire: @escaping @MainActor () -> Void) -> Int?
    func endGrace(_ ticket: Int)
    /// Calls `handler` each time the app resigns active (it is still the foreground app then). nil: never.
    func observeResignActive(_ handler: @escaping @MainActor () -> Void) -> Int?
    func stopObservingResignActive(_ token: Int)
}

@MainActor
final class ReplyBackgroundLease {
    let mechanism: BackgroundReplyPolicy.Mechanism
    let identifier: String
    private let scheduler: any ReplyBackgroundScheduling
    private let onExpire: @MainActor () -> Void
    private var grace: Int?
    private var task: (any ContinuedReplyTask)?
    private var refused = false
    private var submitted = false
    private var resignToken: Int?
    private var ticks: Int64 = 0
    private(set) var ended = false

    init(turnID: UUID, onDevice: Bool, scheduler: any ReplyBackgroundScheduling,
         onExpire: @escaping @MainActor () -> Void) {
        self.scheduler = scheduler
        self.onExpire = onExpire
        mechanism = BackgroundReplyPolicy.mechanism(onDevice: onDevice,
                                                    continuedProcessingAvailable: scheduler.continuedProcessingAvailable)
        identifier = BackgroundReplyPolicy.identifier(bundleID: scheduler.bundleID, turnID: turnID)
        // Held from Send until a continued task takes over, so a slow or refused submission leaves today's cover.
        grace = scheduler.beginGrace(name: "LLM Inference") { [weak self] in self?.expire() }
        guard mechanism == .continuedProcessing else { return }
        resignToken = scheduler.observeResignActive { [weak self] in self?.submitOnLeave() }
    }

    /// BackgroundReplyPolicy.submitAt: once per turn, and only while the turn still runs.
    private func submitOnLeave() {
        guard !ended, !submitted else { return }
        submitted = true
        stopObserving()
        scheduler.submitContinued(
            identifier: identifier, title: BackgroundReplyPolicy.Wording.title,
            subtitle: BackgroundReplyPolicy.Wording.subtitle,
            launched: { [weak self] task in
                guard let self, !self.ended else { return task.complete(success: true) }
                self.task = task
                task.setExpirationHandler { [weak self] in self?.expire() }
                self.reportProgress()
                self.syncGrace()
            },
            refused: { [weak self] _ in
                self?.refused = true
                self?.syncGrace()
            })
    }

    /// One stream event (a token, a reasoning chunk, a search round): the system reads a still task as stalled.
    func tick() {
        guard !ended else { return }
        ticks += 1
        reportProgress()
    }

    /// The turn is over (finished, failed, or stopped by the user).
    func end() {
        guard !ended else { return }
        ended = true
        stopObserving()
        if let task {
            task.report(completed: max(ticks, 1), total: max(ticks, 1))
            task.complete(success: true)
        }
        task = nil
        releaseGrace()
    }

    /// The caller's `onExpire` runs the turn's steps of `BackgroundReplyPolicy.onExpiry`; the lease releases the task.
    private func expire() {
        guard !ended else { return }
        ended = true
        stopObserving()
        onExpire()
        task?.complete(success: false)
        task = nil
        releaseGrace()
    }

    private func reportProgress() {
        let p = BackgroundReplyPolicy.progress(ticks: ticks)
        task?.report(completed: p.completed, total: p.total)
    }

    private func syncGrace() {
        let hold = BackgroundReplyPolicy.holdsGraceTask(mechanism, continuedLaunched: task != nil, refused: refused)
        if !hold { releaseGrace() }
    }

    private func stopObserving() {
        if let resignToken { scheduler.stopObservingResignActive(resignToken) }
        resignToken = nil
    }

    private func releaseGrace() {
        if let grace { scheduler.endGrace(grace) }
        grace = nil
    }
}

/// The real APIs. Continued processing exists on iOS 26+ only; below that `continuedProcessingAvailable` is false.
@MainActor
final class SystemReplyBackgroundScheduler: ReplyBackgroundScheduling {
    static let shared = SystemReplyBackgroundScheduler()

    var bundleID: String { Bundle.main.bundleIdentifier ?? "ai.teemoon.app" }

    var continuedProcessingAvailable: Bool {
        #if os(iOS)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    func submitContinued(identifier: String, title: StaticString, subtitle: StaticString,
                         launched: @escaping @MainActor (any ContinuedReplyTask) -> Void,
                         refused: @escaping @MainActor (Error?) -> Void) {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            let scheduler = BGTaskScheduler.shared
            // Continued-processing registrations may happen after launch; each turn's identifier is new, so once each.
            let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { task in
                guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
                MainActor.assumeIsolated { launched(SystemContinuedReplyTask(task)) }
            }
            guard registered else { return refused(nil) }
            let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "\(title)", subtitle: "\(subtitle)")
            request.strategy = .fail
            // Keep the compiler gate: Xcode 26.x (Swift 6.3) has no async submit and fails the build on this name.
            #if compiler(>=6.4)
            if #available(iOS 27.0, *) {
                Task.detached {
                    do { try await scheduler.submitTaskRequest(request) } catch {
                        await MainActor.run { refused(error) }
                    }
                }
                return
            }
            #endif
            do { try scheduler.submit(request) } catch { refused(error) }
            return
        }
        #endif
        refused(nil)
    }

    func beginGrace(name: String, onExpire: @escaping @MainActor () -> Void) -> Int? {
        let token = BackgroundWork.begin(name) { Task { @MainActor in onExpire() } }
        #if os(iOS)
        return token.flatMap { $0 == .invalid ? nil : $0.rawValue }
        #else
        return token.map { Int($0) }
        #endif
    }

    func endGrace(_ ticket: Int) {
        #if os(iOS)
        BackgroundWork.end(UIBackgroundTaskIdentifier(rawValue: ticket))
        #else
        BackgroundWork.end(BackgroundWork.Token(ticket))
        #endif
    }

    private var observers: [Int: NSObjectProtocol] = [:]
    private var nextObserver = 1

    func observeResignActive(_ handler: @escaping @MainActor () -> Void) -> Int? {
        #if os(iOS)
        let token = nextObserver
        nextObserver += 1
        observers[token] = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        return token
        #else
        return nil
        #endif
    }

    func stopObservingResignActive(_ token: Int) {
        if let observer = observers.removeValue(forKey: token) { NotificationCenter.default.removeObserver(observer) }
    }
}

#if os(iOS)
@available(iOS 26.0, *)
@MainActor
private final class SystemContinuedReplyTask: ContinuedReplyTask {
    private let task: BGContinuedProcessingTask
    init(_ task: BGContinuedProcessingTask) { self.task = task }

    func setExpirationHandler(_ handler: @escaping @MainActor () -> Void) {
        task.expirationHandler = { Task { @MainActor in handler() } }
    }
    func report(completed: Int64, total: Int64) {
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = completed
    }
    func complete(success: Bool) { task.setTaskCompleted(success: success) }
}
#endif
