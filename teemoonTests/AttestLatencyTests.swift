//
//  AttestLatencyTests.swift
//  teemoonTests
//
//  protects: near.ai's checks overlap instead of queueing (the maintainer, 2026-12-12: 5-10 s before a shared
//  photo could go). The gate's decisions stay pinned by SendGateRuleTests.
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

/// Records which requests have been asked, and lets one wait for another.
actor AttestAsked {
    private(set) var marks: [String] = []
    func note(_ mark: String) { marks.append(mark) }
    func count(_ mark: String) -> Int { marks.filter { $0 == mark }.count }
    /// True when `mark` was asked within `seconds`.
    func waitFor(_ mark: String, seconds: Double = 2) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !marks.contains(mark), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return marks.contains(mark)
    }
}

// MARK: - NVIDIA is asked the moment the list lands

@Suite("NVIDIA is asked beside the record's other checks")
struct GPUHeadStartTests {
    /// The gateway is slow; NVIDIA has each listed enclave's evidence before it answers, once each, and `verifyGPU` takes
    /// those answers. A check a later fetch replaced answers nobody.
    @Test func nvidiaHasTheEvidenceBeforeTheGatewayAnswers() async throws {
        let live = try LiveCandidates.load()
        let asked = AttestAsked(), started = GPUHeadStart()
        started.begin(attempt: 1)
        let nvidia = NRASService(ask: { payload in await asked.note("nvidia \(payload.count)"); return .verified })
        let ask: NRASService.Verify = { await nvidia.verify(payloadJSON: $0, expectedNonceHex: $1) }
        let near = PlantedReports(gateway: Data("{}".utf8), list: live.body, listNonce: live.nonce, gatewayTakes: .milliseconds(400))
        let fetch = Task {
            try await FetchLinks.$current.withValue(FetchLinks { started.landed($0, nonce: $1, attempt: 1, ask: ask) }) {
                try await AttestationService.fetch(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", model: "z-ai/glm-5.3-flash", providerID: UUID(), near: near)
            }
        }
        let listed = live.list.compactMap { ModelCandidates.payloadString($0["nvidia_payload"]) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await asked.marks.count == Set(listed).count, "asked while the gateway was still out")
        let record = try await fetch.value
        for payload in listed { #expect(await started.take(payload, nonce: record.modelCandidates?.nonce) == .verified) }
        #expect(await asked.marks.count == Set(listed).count, "never asked twice")
        #expect(await started.take(listed[0], nonce: String(repeating: "00", count: 32)) == nil, "another nonce's evidence is another question")
        started.landed(live.body, nonce: live.nonce, attempt: 0, ask: ask)
        started.begin(attempt: 2)
        #expect(await started.take(listed[0], nonce: live.nonce) == nil)
    }

    /// protects: a part of a check that was cut off is made again, never "nvidia couldn't be reached" (the maintainer's
    /// call, 2026-12-22). Security review, 2026-12-23: a newer fetch for the same place ended the held record's ask, and
    /// the record took that as NVIDIA's "unreachable", an ask with "send anyway" about a service nobody had heard from.
    @Test func anAskEndedByANewerFetchIsNoAnswerOfNVIDIAs() async throws {
        let started = GPUHeadStart(), payload = #"{"nonce":"aa"}"#
        started.begin(attempt: 1)
        let nvidia = NRASService(ask: { _ in try await Task.sleep(for: .seconds(30)); return .verified })
        let body = try JSONSerialization.data(withJSONObject: ["model_attestations": [["nvidia_payload": payload]]])
        started.landed(body, nonce: "aa", attempt: 1) { await nvidia.verify(payloadJSON: $0, expectedNonceHex: $1) }
        async let taken = started.take(payload, nonce: "aa")
        try await Task.sleep(for: .milliseconds(150))
        started.begin(attempt: 2)
        #expect(await taken == nil, "the held record's caller must ask NVIDIA itself")
    }
}
