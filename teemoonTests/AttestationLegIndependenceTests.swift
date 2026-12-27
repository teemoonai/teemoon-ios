//
//  AttestationLegIndependenceTests.swift
//  teemoonTests
//
//  protects: one missing claim never discards the others (the 2026-09-04 incident: near.ai's gateway answered 401, and the
//  key the model's own report had given went with it), nothing a leg did not serve reads as its evidence, and the direct
//  node never sees the API key (the maintainer's call, 2026-12-22).
//

import Foundation
import NearAITrust
import Synchronization
import Testing
@testable import teemoon

private enum Fixture {
    static let nearAI = URL(string: "https://cloud-api.near.ai/v1")!
    static let node = NodeHost(saved: URL(string: "https://gpu-node.example/v1")!, current: { URL(string: "https://gpu-node.example/v1") })
    static let model = "zai-org/GLM-5.1-FP8"
    static let keyHex = String(repeating: "ab", count: 32), keyBytes = Data(repeating: 0xab, count: 32)
    static let refused = Data(#"{"error":{"message":"Missing authorization header"}}"#.utf8)

    static let gatewayReport = Data("""
    {"gateway_attestation":{"intel_quote":"","signing_address":"0xgateway",\
    "info":{"compose_hash":"hash-compose","os_image_hash":"hash-os",\
    "tcb_info":{"mrtd":"hash-mrtd","app_compose":"services: {}"}}}}
    """.utf8)
    static let gpuReport = Data(
        #"{"signing_address":"0xgpu","nvidia_payload":"{\"arch\":\"AMPERE\"}","info":{"compose_hash":"gpu-compose"}}"#.utf8)

    static func list(_ names: [String?] = [model]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["model_attestations": names.map { name in
            var entry: [String: Any] = ["signing_public_key": keyHex, "nvidia_payload": #"{"arch":"HOPPER"}"#, "info": ["os_image_hash": "hash-model-os"]]
            entry["model_name"] = name
            return entry
        }])
    }
}

/// The direct node: `failures` times 503, then `status` with `body`.
private final class Node: HTTPClient {
    private let state = Mutex<[URLRequest]>([])
    let status: Int, body: Data, failures: Int
    init(status: Int = 200, body: Data = Fixture.gpuReport, failures: Int = 0) { self.status = status; self.body = body; self.failures = failures }
    var requests: [URLRequest] { state.withLock { $0 } }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let n = state.withLock { $0.append(request); return $0.count }
        let status = n <= failures ? 503 : status
        return (status == 200 ? body : Fixture.refused, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite("An attestation fetch's claims are independent")
struct AttestationLegIndependenceTests {
    private func fetch(_ near: PlantedReports, node: Node? = nil, model: String = Fixture.model, key: String = "sk") async throws -> AttestationRecord {
        try await AttestationService.fetch(baseURL: Fixture.nearAI, apiKey: key, model: model, providerID: UUID(),
                                           node: node == nil ? nil : Fixture.node, near: near, http: node ?? Node(status: 404))
    }

    @Test func noGatewayReportDoesNotDiscardTheModelKey() async throws {
        let record = try await fetch(PlantedReports(list: Fixture.list()))
        #expect(record.modelEd25519PubKey == Fixture.keyBytes && record.attestedModelName == Fixture.model)
        #expect(record.modelNonce != nil && record.modelOSImageHash == "hash-model-os" && record.gpuArch == "HOPPER")
        #expect(record.signingAddress == nil && record.gatewayNonce == nil && record.gatewayCheck == nil && record.quoteVerification == nil)
        #expect(record.intelQuote == "" && record.composeHash == "" && record.mrtd == "" && record.osImageHash == "" && record.composeManifest == nil)
        #expect(!record.modelCandidatesListFailed)
    }

    @Test func aGatewayAnswerThatIsNoReportIsKeptAsACheckThatBlocks() async throws {
        let near = PlantedReports(gateway: Data("<html>502</html>".utf8), list: Fixture.list())
        let record = try await fetch(near)
        #expect(record.modelEd25519PubKey == Fixture.keyBytes && record.signingAddress == nil && record.intelQuote == "")
        #expect(record.gatewayCheck?.outcome == .cant)
        #expect(await DCAPService(services: .offline).forOneRecord(record).verify(record: record).gateway?.neverSends == true)
    }

    /// An empty model asks for no list, so there is no key and nothing for listed enclaves to hold.
    @Test func anEmptyModelYieldsNoKeyAndAsksNoList() async throws {
        let near = PlantedReports(gateway: Fixture.gatewayReport, list: Fixture.list())
        let record = try await fetch(near, model: "")
        #expect(record.modelEd25519PubKey == nil && record.modelCandidates == nil && !record.modelCandidatesListFailed)
        #expect(near.asks == ["gateway"])
    }

    @Test func theListIsCheckedAgainstTheNonceItWasAskedWith() async throws {
        let live = try LiveCandidates.load()
        let record = try await fetch(PlantedReports(list: live.body), model: "z-ai/glm-5.3-flash")
        let listed = try #require(record.modelCandidates)
        #expect(listed.nonce == String(repeating: "0b", count: 32) && listed.enclaves.allSatisfy { $0.result == .mismatch(.nonce) })
    }

    @Test func theNodesEvidenceAloneIsARecordAndItNeverSeesTheKey() async throws {
        let node = Node()
        let record = try await fetch(PlantedReports(), node: node)
        #expect(record.gpuSigningAddress == "0xgpu" && record.gpuArch == "AMPERE" && record.gpuNodeComposeHash == "gpu-compose" && record.gpuNonce != nil)
        #expect(record.signingAddress == nil && record.modelEd25519PubKey == nil && record.modelCandidatesListFailed)
        #expect(node.requests.count == 1 && node.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!node.requests[0].description.contains("sk") && node.requests[0].allHTTPHeaderFields?.values.contains { $0.contains("sk") } != true)
        #expect(KeyedRedirectGuard.delegate(for: node.requests[0]) === RefusesRedirects.shared)
    }

    @Test func noEvidenceAtAllThrowsAndSaysWhenItWasTheKey() async throws {
        await #expect(throws: NSError.self) { try await fetch(PlantedReports()) }
        await #expect(throws: AttestationKeyRejected(status: 401)) { try await fetch(PlantedReports(answer: .keyRejected(status: 401))) }
        let record = try await fetch(PlantedReports(gateway: Fixture.gatewayReport, answer: .keyRejected(status: 403)))
        #expect(record.keyRejected && record.modelCandidatesListFailed)
    }

    @Test func everythingAnsweredFieldForField() async throws {
        let near = PlantedReports(gateway: Fixture.gatewayReport, list: Fixture.list()), node = Node()
        let record = try await fetch(near, node: node)
        #expect(record.composeHash == "hash-compose" && record.mrtd == "hash-mrtd" && record.osImageHash == "hash-os" && record.composeManifest == "services: {}")
        #expect(record.signingAddress == "0xgateway" && record.intelQuote == "" && record.quoteVerification == nil)
        #expect(record.modelEd25519PubKey == Fixture.keyBytes && record.modelOSImageHash == "hash-model-os")
        #expect(record.gpuArch == "HOPPER", "the listed enclave's own arch wins over the node's")
        #expect(record.gpuSigningAddress == "0xgpu" && record.gpuNodeHost == "gpu-node.example")
        #expect(record.gatewayNonce == near.gatewayNonce && record.modelNonce == near.listNonce)
        #expect(near.asks.sorted() == ["gateway", "list \(Fixture.model) +key"])
    }

    @Test func aRefusingNodeIsNoEvidenceAndABusyOneIsAskedAgain() async throws {
        let refusing = Node(status: 401), busy = Node(failures: 1)
        let refused = try await fetch(PlantedReports(gateway: Fixture.gatewayReport), node: refusing)
        #expect(refused.gpuNonce == nil && refused.gpuSigningAddress == nil && refused.gpuNodeReportJSON == nil && refused.gpuLegFailure == .rejected(status: 401))
        #expect(refusing.requests.count == 1)
        #expect(try await fetch(PlantedReports(gateway: Fixture.gatewayReport), node: busy).gpuSigningAddress == "0xgpu")
        #expect(busy.requests.count == 2)
    }

    /// sendgate.json modelNameRule: a list that names no model, or another beside this one, gives no key.
    @Test func aListForAnotherModelGivesNoKey() async throws {
        for names in [[nil], ["vendor/other"], [Fixture.model, "vendor/other"], [Fixture.model, nil]] as [[String?]] {
            let record = try await fetch(PlantedReports(gateway: Fixture.gatewayReport, list: Fixture.list(names)))
            #expect(record.modelEd25519PubKey == nil && record.modelCandidatesListFailed, "\(names)")
        }
        let cased = try await fetch(PlantedReports(list: Fixture.list([Fixture.model.uppercased()])))
        #expect(cased.modelEd25519PubKey == Fixture.keyBytes && cased.attestedModelName == Fixture.model.uppercased(), "the served name is kept verbatim")
    }
}

@Suite("The direct node's host")
struct NodeHostTests {
    private static let old = URL(string: "https://old.completions.near.ai/v1")!, new = URL(string: "https://new.completions.near.ai/v1")!

    /// A saved copy of the directory is used at once; when the directory names another host first, the node is asked there.
    @Test func aSavedHostIsAskedAtOnceAndLeftWhenTheDirectoryMovedIt() async {
        let asked = Mutex<[URL]>([])
        let slow: @Sendable (URL) async -> Result<String, GPULegFailure> = { host in
            asked.withLock { $0.append(host) }
            if host == Self.old { try? await Task.sleep(for: .seconds(20)) }
            return .success(host.host!)
        }
        let start = ContinuousClock.now
        let moved = await NodeHost(saved: Self.old, current: { try? await Task.sleep(for: .milliseconds(50)); return Self.new }).leg(slow)
        #expect(moved.host == Self.new && (try? moved.leg.get()) == Self.new.host && asked.withLock { $0 } == [Self.old, Self.new])
        #expect(ContinuousClock.now - start < .seconds(10), "never waits for the host it left")
        // The directory is silent, or names the same host or none: the saved host's answer stands.
        for current in [Self.new, nil] as [URL?] {
            let kept = await NodeHost(saved: Self.new, current: { if current == nil { try? await Task.sleep(for: .seconds(20)) }; return current }).leg(slow)
            #expect(kept.host == Self.new)
        }
        let unknown = await NodeHost(saved: nil, current: { nil }).leg(slow)
        #expect(unknown.host == nil && (try? unknown.leg.get()) == nil)
    }
}
