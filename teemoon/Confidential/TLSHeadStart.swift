//
//  TLSHeadStart.swift
//  teemoon
//
//  The model node's TLS probe needs only the direct host, not the record, so it starts beside the record fetch and
//  `adopt` hands it to `verifyTLS`. Until then nothing reads it: `tlsTask` is still set only at adopt.
//

import Foundation

@MainActor
final class TLSHeadStart {
    private struct Running {
        let context: String?
        let attempt: Int
        let task: Task<TLSAttestation, Never>
    }

    private var running: Running?

    /// Never hand this task to the gate before its record is adopted; `take` is the only way out.
    func start(context: String?, attempt: Int, model: String,
               lookup: @escaping (String) async -> URL?,
               probe: @escaping @Sendable (URL) async -> TLSAttestation) {
        cancel()
        let task = Task<TLSAttestation, Never> {
            guard let directBase = await lookup(model) else { return .notPerformed }
            return await probe(directBase)
        }
        running = Running(context: context, attempt: attempt, task: task)
    }

    /// The probe started for this fetch, once. Any other probe is cancelled: a later fetch probes again.
    func take(context: String?, attempt: Int) -> Task<TLSAttestation, Never>? {
        defer { running = nil }
        guard let running, running.context == context, running.attempt == attempt else {
            running?.task.cancel()
            return nil
        }
        return running.task
    }

    /// A fetch that adopts no record: its probe answers nobody.
    func cancel(attempt: Int? = nil) {
        guard let running, attempt == nil || running.attempt == attempt else { return }
        running.task.cancel()
        self.running = nil
    }

    var isRunning: Bool { running != nil }
}
