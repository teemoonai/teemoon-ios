//
//  SessionNetworkTests.swift
//  teemoonTests
//
//  Backlog #102: the seam that keeps a hosted test off the network. `HostedTestRun` recognises the host of a unit-test
//  run; a `ConfidentialSession` or `VerdictDeadline` built there without a network gets `SessionNetwork.offline`,
//  and a test that wants an answer passes its own. The verifiers that hold a URLSession get `publicHostSession`, which
//  refuses every request there. The app passes none and Release compiles the test-host branch
//  out, so a shipping session keeps its live defaults: `aLaunchThatIsNotATestRunKeepsTheLiveDefaults` holds the
//  rule's inputs, HostedSessionAsksNoLiveHostTests holds the outcome.
//

import Foundation
import Testing
@testable import teemoon

@Suite("The host of a unit-test run is recognised; nothing else is")
struct HostedTestRunTests {
    private let host = ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]

    @Test func anyOfXcodesKeysMarksAUnitTestHost() {
        for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"] {
            #expect(HostedTestRun.detect(environment: [key: "x"], arguments: ["teemoon"]), "\(key)")
        }
    }

    @Test func aLaunchThatIsNotATestRunKeepsTheLiveDefaults() {
        #expect(!HostedTestRun.detect(environment: [:], arguments: ["teemoon"]))
        #expect(!HostedTestRun.detect(environment: ["HOME": "/", "XCODE_RUNNING_FOR_PREVIEWS": "1"], arguments: ["teemoon"]))
        #expect(!HostedTestRun.detect(environment: [:], arguments: ["teemoon", "-DesignTour"]))
    }

    /// The app under a UI test drives the real attestation flow, and a TEEMOON_LIVE=1 run exists to reach near.ai.
    @Test func aUITestLaunchAndALiveRunKeepTheLiveDefaults() {
        #expect(!HostedTestRun.detect(environment: host, arguments: ["teemoon", "--uitesting"]))
        #expect(!HostedTestRun.detect(environment: host.merging(["TEEMOON_LIVE": "1"]) { $1 }, arguments: ["teemoon"]))
    }

    /// This process is a unit-test host. If Xcode stops setting every key above, this is the case that says so.
    @Test func thisProcessIsRecognised() {
        #expect(HostedTestRun.isActive == !liveKeysAllowed)
        #expect((SessionNetwork.hostedTestDefault != nil) == !liveKeysAllowed)
        #expect((SessionNetwork.publicHostSession === URLSession.shared) == liveKeysAllowed)
    }
}

@MainActor
@Suite("A session's network is injected, and offline in a hosted test")
struct SessionNetworkTests {

    @Test func offlineAsksNobodyAndAnswersNothing() async throws {
        let offline = SessionNetwork.offline
        #expect(await offline.directBase("z-ai/glm-5.3-flash") == nil)
        #expect(await offline.tlsProbe(URL(string: "https://node.no-live-net.invalid/v1")!) == .notPerformed)
        #expect(await offline.loadTierList(.nearAI) == false)
        // The record fetch does not fail (a failure is a verdict): it waits until its refresh is cancelled.
        let fetch = offline.fetchRecord
        let waiting = Task { try await fetch(.nearAI, URL(string: "https://gateway.no-live-net.invalid/v1")!, "") }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
    }

    @Test(.enabled(if: !liveKeysAllowed, "TEEMOON_LIVE=1 keeps the live defaults"))
    func aSessionBuiltInAHostedTestGetsTheOfflineNetwork() async {
        let session = ConfidentialSession(providers: previewStore())
        #expect(session.tlsProbeOverride != nil, "the model node's probe is still the live one")
        #expect(await session.directBase("z-ai/glm-5.3-flash") == nil, "the directory is still the live one")
        #expect(session.attestationFetchInFlight, "the refresh ran, on a fetch that has not answered")
        session.attestationTask?.cancel()
    }

    /// The verifiers that hold a URLSession, not a closure (image provenance, the launcher index, the running-pair
    /// check) and near.ai's shared `/endpoints` directory: built without a session in a hosted test, theirs fails
    /// every request as offline. An adopted record's GitHub fetches ended the same way when the guard refused them.
    @Test(.enabled(if: !liveKeysAllowed, "TEEMOON_LIVE=1 keeps the live defaults"))
    func aVerifierBuiltInAHostedTestGetsASessionThatAsksNobody() async throws {
        let offline = SessionNetwork.publicHostSession
        #expect(ProvenanceService().session === offline, "image provenance still asks GitHub")
        var code: URLError.Code?
        do {
            _ = try await offline.data(from: URL(string: "https://public-host.no-live-net.invalid/x")!)
        } catch {
            code = (error as? URLError)?.code
        }
        #expect(code == .notConnectedToInternet)
        let commit = String(repeating: "0", count: 40)
        try #require(ActionLogReading.rawGitHubURL(repo: ProvenanceService.modelComposeRepo, commit: commit, file: "prod/x.yaml") != nil)
        let fetch = await ProvenanceService().fetchModelLayerManifest(path: "prod/x.yaml", commit: commit,
                                                                      expectedSHA256: String(repeating: "0", count: 64))
        #expect(fetch == .fetchFailed, "an unreachable source is transient, never a mismatch")
    }

    /// The seam is read before init's own refresh: the probe starts beside the fetch, both the injected ones.
    @Test func anInjectedNetworkAnswersTheSessionsFirstRefresh() async throws {
        let probed = LockedBox(false)
        var network = SessionNetwork.offline
        network.directBase = { _ in URL(string: "https://node.no-live-net.invalid/v1") }
        network.tlsProbe = { _ in
            probed.value = true
            return .notPerformed
        }
        network.fetchRecord = { _, _, _ in
            while !probed.value { try await Task.sleep(for: .milliseconds(5)) }
            throw URLError(.cannotFindHost)
        }
        let session = ConfidentialSession(providers: previewStore(), network: network)
        #expect(try await EnclaveListAskTests.until { session.attestationFetchFailed && !session.attestationFetchInFlight },
                "init's refresh did not run on the injected fetch, or the injected probe never started beside it")
        #expect(probed.value)
        #expect(!session.attestationKeyRejected)
        #expect(session.attestation == nil)
    }

    /// A deadline the session builds for itself loads its tier list from the same network.
    @Test func anInjectedNetworkLoadsTheSessionsTierList() async throws {
        let asked = LockedBox(0)
        var network = SessionNetwork.offline
        network.loadTierList = { _ in
            asked.value += 1
            return false
        }
        let session = ConfidentialSession(providers: previewStore(), network: network)
        #expect(await session.deadline.loadTierList(.nearAI) == false)
        #expect(asked.value >= 1)
        session.attestationTask?.cancel()
    }
}
