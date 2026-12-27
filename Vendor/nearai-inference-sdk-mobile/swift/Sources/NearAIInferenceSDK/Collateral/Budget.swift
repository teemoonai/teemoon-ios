import Foundation
import Synchronization

struct BudgetExceeded: Error, Sendable, Equatable {}

func withBudget<T: Sendable>(
    clock: any SDKClock, until deadline: ContinuousClock.Instant, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let race = BudgetRace<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            guard race.begin(continuation) else { return }
            let work = Task.detached {
                do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
            }
            let watchdog = Task.detached {
                do {
                    try await clock.wait(until: deadline)
                    race.finish(.failure(BudgetExceeded()))
                } catch {
                }
            }
            race.started(work, watchdog)
        }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

private final class BudgetRace<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, any Error>?
        var outcome: Result<T, any Error>?
        var tasks: [Task<Void, Never>] = []
    }
    private let state = Mutex(State())

    func begin(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
        let early: Result<T, any Error>? = state.withLock { s in
            if let outcome = s.outcome { return outcome }
            s.continuation = continuation
            return nil
        }
        if let early {
            continuation.resume(with: early)
            return false
        }
        return true
    }

    func started(_ tasks: Task<Void, Never>...) {
        let done = state.withLock { s in
            s.tasks = tasks
            return s.outcome != nil
        }
        if done { for task in tasks { task.cancel() } }
    }

    var isOver: Bool { state.withLock { $0.outcome != nil } }

    func finish(_ result: Result<T, any Error>) {
        let (continuation, tasks): (CheckedContinuation<T, any Error>?, [Task<Void, Never>]) = state.withLock { s in
            guard s.outcome == nil else { return (nil, []) }
            s.outcome = result
            defer { s.continuation = nil }
            return (s.continuation, s.tasks)
        }
        for task in tasks { task.cancel() }
        continuation?.resume(with: result)
    }
}

enum VerifierCall {
    static let atOnce = 4

    static let line = VerifierLine(atOnce: atOnce)

    static func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T { try await line.run(body) }
}

struct VerifierLine: Sendable {
    private let queue = OperationQueue()
    var atOnce: Int { queue.maxConcurrentOperationCount }

    init(atOnce: Int) {
        queue.name = "inference-sdk-mobile.verifier-call"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = atOnce
    }

    func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let race = BudgetRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                guard race.begin(continuation) else { return }
                queue.addOperation {
                    if race.isOver { return }
                    race.finish(Result { try body() })
                }
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }
}
