//
//  EnclaveListAskTests.swift
//  teemoonTests
//
//  Audit 1.1.1 A8 (card trust-copy-sweep-111 v4): when near.ai's list of enclaves failed and nothing is in flight, the
//  send asks to re-verify the list — not "still checking … wait", which waited on nothing — and re-verify asks for it.
//

import Foundation
import Testing
@testable import teemoon

@MainActor
@Suite("The failed enclave-list ask (A8)")
struct EnclaveListAskTests {

    /// The ask exactly as ChatView builds it, with no settle-timeout ask up.
    static func ask(_ s: ConfidentialSession) -> E2EEAsk {
        E2EEAsk.make(hardFailure: s.degradeIsHardFailure, pendingAsk: nil, softButSealed: s.softButSealed, cause: s.e2eeDegradedReason, deadlinePassed: s.deadlinePassed,
                     enclaveListFailed: s.enclaveListFailedAsks)
    }

    /// The gate's verified session on a model of its own whose near.ai tier is known: an unknown tier is itself a
    /// check in flight, and a tier recorded for the shared preview model would leak into other suites.
    static func session(_ candidates: ModelCandidates.Listed?, listFailed: Bool = false) -> ConfidentialSession {
        let model = "zai-org/A8-LIST-PROBE"
        var provider = Provider.nearAI
        provider.model = model
        provider.requiresAPIKey = false
        let store = ProviderStore(inMemory: true)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        NearAIModelCatalog.recordTiers([model: .teeOwn])
        let s = ConfidentialSession(providers: store)
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.model = model
        record.modelCandidates = candidates
        record.modelCandidatesListFailed = listFailed
        record.gpuNodeReportJSON = candidates?.enclaves.first.map { SendGateRuleTests.readReport($0.instanceID) }
        s.attestation = record
        s.lastRequestUsedE2EE = true
        s.imageProvenance = .allVerified(verified: [], thirdParty: [])
        s.provenanceSettled = true
        var dcap = RecordDCAPVerification()
        dcap.gateway = SendGateRuleTests.upToDate; dcap.model = SendGateRuleTests.upToDate
        s.dcapVerification = dcap
        s.gpuAttestation = .verified
        s.tlsAttestation = .verified
        s.trustScope = TrustScope(binding: .bound, boot: .matches)
        return s
    }

    /// 1.1.2: a failed list is no sealed send. The ask offers retry or don't send, never "send anyway".
    @Test func aFailedListOffersRetryOrDontSend() {
        let s = Self.session(nil, listFailed: true)
        #expect(!s.verdictsPending)
        #expect(s.e2eeDegradedReason == "teemoon couldn't load near.ai's list of enclaves for this model.")
        #expect(s.enclaveListFailedAsks)
        #expect(s.sendPolicy == .block)
        #expect(!s.degradeIsHardFailure, "near.ai's list not loading is not tamper")
        let ask = Self.ask(s)
        #expect(ask.title == "couldn't load near.ai's list of enclaves")
        #expect(ask.message == E2EESendChoice.listFailedMessage)
        #expect(ask.choices == [.retryVerification, .dontSend])
        #expect(ask.choices.map(\.label) == ["retry verification", "don't send"])
    }

    /// Something else in flight or another couldn't-check beside it: still no sealed send, still the list's ask.
    @Test func aFailedListNeverOffersASend() {
        let pending = Self.session(nil, listFailed: true)
        pending.gpuAttestation = nil
        pending.nrasTask = Task { try? await Task.sleep(for: .seconds(30)) }
        defer { pending.nrasTask?.cancel() }
        let intel = Self.session(nil, listFailed: true)
        intel.dcapVerification?.model = .unchecked("collateral: pcs unreachable")
        let refetching = Self.session(nil, listFailed: true)
        refetching.attestationFetchInFlight = true
        refetching.attestationTask = Task { try? await Task.sleep(for: .seconds(30)) }
        defer { refetching.attestationTask?.cancel() }
        for (name, s) in [("pending", pending), ("intel", intel), ("refetching", refetching)] {
            #expect(s.sendPolicy == .block, "\(name)")
            #expect(s.enclaveListFailedAsks, "\(name)")
            #expect(!Self.ask(s).choices.contains(.sendSealedUnconfirmed), "\(name) offered send anyway")
        }
        let clean = Self.session(ModelCandidatesGateTests.listed([.clean]))
        #expect(!clean.enclaveListFailedAsks)
    }

    /// Re-verify (`refreshAttestation`, what "retry verification" runs) fetches the record again, and the record fetch
    /// asks near.ai for the list again: counted on the wire.
    @Test func reverifyAsksNearAIForTheListAgain() async throws {
        let wire = CandidateListFetchTests.Stub { n in n == 1 ? (404, Data()) : (200, CandidateListFetchTests.body(entries: 1)) }
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: Offline()),
                                    nrasService: NRASService(http: Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.directBase = { _ in nil }
        s.fetchRecord = { provider, base, apiKey in
            var record = AttestationRecord.preview
            // AttestationService.fetch's list step, through the same calls.
            if let (body, nonce) = await AttestationService.candidateList(baseURL: base, model: provider.model,
                                                                          apiKey: apiKey, http: wire) {
                record.modelCandidates = AttestationService.adoptCandidates(body: body, nonce: nonce,
                                                                            sealedKey: record.modelEd25519PubKey ?? Data())
            }
            record.modelCandidatesListFailed = record.modelCandidates == nil
            return record
        }
        s.refreshAttestation()
        #expect(try await Self.until { s.attestation?.modelCandidatesListFailed == true })
        #expect(wire.requests.count == 1)

        s.refreshAttestation()
        #expect(try await Self.until { s.attestation?.modelCandidatesListFailed == false })
        #expect(wire.requests.count == 2, "re-verify did not ask for the list again")
        s.clearDerivedState(resetCounts: true)
    }

    /// "retry verification" tapped while a refetch is already in flight rides that refetch: one fetch, never a second
    /// on top of it (each fetch asks near.ai for a fresh record and list).
    @Test func retryWhileARefetchIsInFlightFetchesOnce() async throws {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                    dcapService: DCAPService(collateral: Offline()),
                                    nrasService: NRASService(http: Offline()))
        s.attestationTask?.cancel()
        s.freezeAttestationFixtures = true
        s.directBase = { _ in nil }
        let fetches = LockedBox(0)
        let gate = LockedBox(false)
        s.fetchRecord = { _, _, _ in
            fetches.value += 1
            while !gate.value { try await Task.sleep(for: .milliseconds(10)) }
            var record = AttestationRecord.preview
            record.modelCandidatesListFailed = true
            return record
        }
        s.refreshAttestation()
        #expect(try await Self.until { fetches.value == 1 }, "precondition: the first refetch started")
        #expect(s.attestationFetchInFlight)
        s.retryVerification()
        try await Task.sleep(for: .milliseconds(200))
        gate.value = true
        #expect(try await Self.until { !s.attestationFetchInFlight && s.attestation != nil })
        #expect(fetches.value == 1, "retry started a second refetch on top of the one in flight: \(fetches.value)")
        s.clearDerivedState(resetCounts: true)
    }

    /// The verifiers the adopted record starts stay off the network.
    struct Offline: CollateralProvider, NRASHTTPClient {
        func collateralJSON(forQuote rawQuote: Data) async throws -> Data { throw URLError(.notConnectedToInternet) }
        func post(_ url: URL, body: Data) async throws -> Data { throw URLError(.notConnectedToInternet) }
    }

    static func until(_ seconds: Double = 5, _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}
