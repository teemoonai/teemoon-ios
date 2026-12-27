//
//  AppFrontTests.swift
//  teemoonTests
//
//  protects: a check cut off because the user left the app runs again by itself on return, and never says "nvidia couldn't be
//  reached" (the maintainer's call, 2026-12-22). Nine seconds in another app left that line until the person re-verified.
//

import Foundation
@testable import NearAITrust
import Testing
@testable import teemoon

@Suite("A check cut off by leaving the app")
@MainActor struct AppFrontTests {
    @Test func aPartThatFailedWhileAwayIsMadeAgainOnTheReturn() async throws {
        let front = AppFront(), tries = LockedBox(0)
        front.left()
        let leg = Task { await front.leg(unanswered: { $0 == nil }) { tries.value += 1; return tries.value > 1 ? "answer" : nil } }
        #expect(try await EnclaveListAskTests.until { tries.value == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(tries.value == 1, "it was made again while the app was away")
        front.returned()
        #expect(await leg.value == "answer")
        #expect(tries.value == 2)
    }

    @Test func aPartThatFailedInFrontHasFailed() async {
        let front = AppFront(), tries = LockedBox(0)
        let answer: String? = await front.leg(unanswered: { $0 == nil }) { tries.value += 1; return nil }
        #expect(answer == nil && tries.value == 1)
    }

    /// Left and back while it ran: the connection was cut, whichever side of the return it failed on.
    @Test func aPartTheAppLeftDuringIsMadeAgainOnce() async {
        let front = AppFront(), tries = LockedBox(0)
        let answer: String? = await front.leg(unanswered: { $0 == nil }) {
            tries.value += 1
            if tries.value == 1 { front.left(); front.returned() }
            return nil
        }
        #expect(answer == nil && tries.value == 2, "\(tries.value)")
    }

    @Test func aCancelledPartDoesNotWaitForTheReturn() async throws {
        let front = AppFront()
        front.left()
        let leg = Task { await front.leg(unanswered: { $0 == nil }) { () -> String? in nil } }
        try await Task.sleep(for: .milliseconds(30))
        leg.cancel()
        #expect(await leg.value == nil)
    }

    /// NVIDIA unreachable while the app was away: the verdict stays pending, then lands on the same record.
    @Test func nvidiaCutOffWhileAwayStaysPendingAndThenPasses() async throws {
        let asked = LockedBox(0)
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(), dcapService: DCAPService(services: .offline),
                                    nrasService: NRASService(ask: { _ in
                                        asked.value += 1
                                        if asked.value == 1 { throw URLError(.networkConnectionLost) }
                                        return .verified
                                    }))
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelNonce = String(repeating: "0c", count: 32)
        record.nvidiaPayload = "{\"nonce\":\"\(String(repeating: "0c", count: 32))\"}"
        s.attestation = record
        s.leftFront()
        s.verifyGPU(for: record)
        #expect(try await EnclaveListAskTests.until { asked.value == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(s.gpuAttestation == nil && s.verdictsPending, "a cut-off check read as an answer: \(String(describing: s.gpuAttestation))")
        s.cameToFront()
        #expect(try await EnclaveListAskTests.until { s.gpuAttestation != nil })
        #expect(s.gpuAttestation == .verified && asked.value == 2)
    }

    /// near.ai's own legs, for the same fetch: the list that found no service is asked for again, the gateway's report is not. The
    /// check's age counts from its start, so hours away never make old evidence read as new.
    @Test func theListCutOffWhileAwayIsAskedForAgainForTheSameCheck() async throws {
        let front = AppFront(), planted = CutOffOnce()
        let boot = LockedBox(Duration.seconds(10))
        front.left()
        let fetch = Task {
            try await FetchLinks.$current.withValue(FetchLinks(onList: { _, _ in }, front: front)) {
                try await AttestationService.fetch(baseURL: URL(string: "https://near.invalid/v1")!, apiKey: "", model: "m", providerID: UUID(),
                                                   near: planted, clock: NearClock { .init(wall: Date(), boot: boot.value) })
            }
        }
        #expect(try await EnclaveListAskTests.until { planted.lists.value == 1 })
        boot.value = .seconds(7200)
        front.returned()
        let record = try await fetch.value
        #expect(planted.lists.value == 2 && planted.gateways.value == 1)
        #expect(record.askedAtBoot == .seconds(10))
    }

    final class CutOffOnce: NearReportSource {
        let lists = LockedBox(0), gateways = LockedBox(0)
        func gateway(_ base: URL) async -> NearReports.Gateway? {
            gateways.withValue { $0 += 1 }
            return NearReports.Gateway(body: Data("{}".utf8), nonce: "n", peerSPKI: nil, check: PlantedReports.unchecked, pin: nil)
        }
        func list(_ base: URL, model: String, apiKey: String, landed: (@Sendable (Data, String) -> Void)?,
                  verifiedGateway: @escaping @concurrent @Sendable () async -> Data?) async -> NearReports.Listed {
            .none(unanswered: lists.withValue { $0 += 1; return $0 } == 1)
        }
        func checks(_ list: NearReports.List) async -> [NearReportCheck] { [] }
    }
}
