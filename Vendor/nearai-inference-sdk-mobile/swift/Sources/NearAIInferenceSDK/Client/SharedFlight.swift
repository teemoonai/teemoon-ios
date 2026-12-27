import Foundation
import Synchronization

final class SharedFlight<Value: Sendable>: Sendable {
    private struct State {
        var members = 0
        var waiters: [UInt64: CheckedContinuation<Value, any Error>] = [:]
        var nextWaiter: UInt64 = 0
        var result: Result<Value, any Error>?
        var settling = false
        var abandoned = false
        var task: Task<Void, Never>?
    }

    private let state = Mutex(State())

    func start(_ work: @escaping @Sendable () async throws -> Value, completed: @escaping @Sendable (Result<Value, any Error>) -> Void) {
        let task = Task {
            let result: Result<Value, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            self.state.withLock { $0.settling = true }
            completed(result)
            let waiters = self.state.withLock { s -> [CheckedContinuation<Value, any Error>] in
                s.result = result
                defer { s.waiters = [:] }
                return Array(s.waiters.values)
            }
            for waiter in waiters { waiter.resume(with: result) }
        }
        let cancelNow = state.withLock { s -> Bool in
            s.task = task
            return s.abandoned
        }
        if cancelNow { task.cancel() }
    }

    func join() -> Bool {
        state.withLock { s in
            if s.abandoned { return false }
            s.members += 1
            return true
        }
    }

    var isAbandoned: Bool { state.withLock { $0.abandoned } }

    var waiterCount: Int { state.withLock { $0.waiters.count } }

    func wait(onAbandon: @escaping @Sendable () -> Void) async throws -> Value {
        let id = state.withLock { s -> UInt64 in
            s.nextWaiter += 1
            return s.nextWaiter
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
                let now: Arrival<Value> = state.withLock { s in
                    if let result = s.result {
                        s.members -= 1
                        return .result(result)
                    }
                    if Task.isCancelled { return .cancelled }
                    s.waiters[id] = continuation
                    return .waiting
                }
                switch now {
                case .result(let result): continuation.resume(with: result)
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                    leave(onAbandon)
                case .waiting: break
                }
            }
        } onCancel: {
            guard let continuation = state.withLock({ $0.waiters.removeValue(forKey: id) }) else { return }
            continuation.resume(throwing: CancellationError())
            leave(onAbandon)
        }
    }

    private func leave(_ onAbandon: @Sendable () -> Void) {
        let (abandonedNow, task) = state.withLock { s -> (Bool, Task<Void, Never>?) in
            s.members -= 1
            guard s.members == 0, s.result == nil, !s.settling, !s.abandoned else { return (false, nil) }
            s.abandoned = true
            return (true, s.task)
        }
        guard abandonedNow else { return }
        task?.cancel()
        onAbandon()
    }

    func cancel() {
        state.withLock { $0.task }?.cancel()
    }

    func finished() async {
        await state.withLock { $0.task }?.value
    }
}

private enum Arrival<Value: Sendable>: Sendable {
    case result(Result<Value, any Error>), cancelled, waiting
}
