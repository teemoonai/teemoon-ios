//
//  GPUHeadStart.swift
//  teemoon
//
//  NVIDIA is asked about each listed enclave's GPU evidence the moment near.ai's list lands, beside the rest of the record's
//  checks. `verifyGPU` takes the answers; until then nothing reads them, and a record is never made from them.
//

import Foundation
import NearAITrust
import os

final class GPUHeadStart: Sendable {
    private struct Asked: Hashable { let payload: String, nonce: String }
    private struct State { var attempt = -1; var running: [Asked: Task<NRASVerification, Never>] = [:] }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// A new fetch: what an earlier one asked answers nobody.
    func begin(attempt: Int) {
        let old = state.withLock { s in defer { s = State(attempt: attempt) }; return s.running.values.map { $0 } }
        old.forEach { $0.cancel() }
    }

    /// The list's bytes as served, unread by anything yet.
    func landed(_ body: Data, nonce: String, attempt: Int, ask: @escaping NRASService.Verify) {
        let payloads = Set(ModelCandidates.list(fromGatewayReport: body).prefix(NearReports.maxListed)
            .compactMap { ModelCandidates.gpuEvidence($0).payload }.filter { !$0.isEmpty })
        state.withLock { s in
            guard s.attempt == attempt else { return }
            for payload in payloads where s.running[Asked(payload: payload, nonce: nonce)] == nil {
                s.running[Asked(payload: payload, nonce: nonce)] = Task { await ask(payload, nonce) }
            }
        }
    }

    /// The answer to this evidence; nil when it wasn't asked: the caller asks.
    func take(_ payload: String, nonce: String?) async -> NRASVerification? {
        guard let nonce, let task = state.withLock({ $0.running[Asked(payload: payload, nonce: nonce)] }) else { return nil }
        let answer = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        // Ended by a newer fetch (`begin`), not by NVIDIA: never hand that on as "unreachable". The caller asks.
        if case .inconclusive = answer, task.isCancelled, !Task.isCancelled { return nil }
        return answer
    }

    func cancel() { begin(attempt: -1) }
}
