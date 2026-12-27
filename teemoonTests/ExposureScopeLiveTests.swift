//
//  ExposureScopeLiveTests.swift
//  teemoonTests
//
//  The over-warning seen on build 65 (keyless capture 2026-11-22, capture-65-all): Qwen3.6 and Qwen3.8 on the
//  small-models pack enclave e4b83d92 read LEAKS because their engines run sglang 2321e3c2, the image FLUX runs, and
//  that image page's leak is FLUX-only. The audits index at a dev commit marks the page scoped_by "recipe"; the pack's
//  f4916294 page names FLUX alone. GitHub is a stub serving the vendored f4916294 file; every other revision 404s.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Recipe-scoped image exposure on the build-65 capture")
@MainActor
struct ExposureScopeLiveTests {
    static let sglangPage = "images/docker.io/nearaidev/sglang/sha256-2321e3c217f0757fe285187d28553183f051b8d1ceccb0deb6a7459c43ed3a45.md"

    /// `unscoped`: the same index with every scoped_by removed, the rule before audits 4fc1876.
    static func audit(unscoped: Bool = false) throws -> AuditIndex {
        var index = try #require(AuditIndex.decodeIndex(try TestFixture.data("audits_index_269f2e4.json")))
        if unscoped { index.exposure = index.exposure?.mapValues { var e = $0; e.scoped_by = nil; return e } }
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }

    static func pairs() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PackGitHub.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "exposure-scope-\(UUID().uuidString)")!)
    }

    static func capture(_ slug: String) throws -> (listed: ModelCandidates.Listed, host: String) {
        let root = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_small_models_e4b83d92_20261122.json")) as! [String: Any]
        let model = try #require((root["models"] as? [String: Any])?[slug] as? [String: Any])
        let list = try #require(model["model_attestations"] as? [[String: Any]])
        let key = try Data(hexString: list[0]["signing_public_key"] as! String)
        return (try ListedTrustScopeTests.listed(list, nonce: model["nonce"] as! String, key: key), model["host"] as! String)
    }

    static func scopes(_ listed: ModelCandidates.Listed, host: String) async -> [TrustScope] {
        let bound = await ModelCandidates.trustScopes(listed, dcap: { _, _ in ListedTrustScopeTests.ok })
        return await ModelCandidates.runningRows(listed, scopes: bound, pairs: pairs(), host: host)
    }

    static func states(_ listed: ModelCandidates.Listed, _ scopes: [TrustScope], _ audit: AuditIndex) -> [EverydayAuditState] {
        zip(listed.enclaves, scopes).map { ModelNodeAudit.listedState($0, scope: $1, host: nil, audit: audit).state }
    }

    /// The capture as build 65 read it: one listed enclave, e4b83d92, its chat path ending on an sglang 2321e3c2 engine.
    static func qwen(_ slug: String, engine: String) async throws -> (listed: ModelCandidates.Listed, scopes: [TrustScope]) {
        let (listed, host) = try capture(slug)
        let scopes = await scopes(listed, host: host)
        #expect(listed.enclaves.map { String($0.composeHash.prefix(8)) } == ["e4b83d92"])
        let scope = try #require(scopes.first)
        #expect(scope.binding == .bound && scope.boot == .matches)
        #expect(scope.running.count == 42 && scope.running.allSatisfy { $0.outcome == .verified && !$0.undecidable })
        guard case .path(let hops)? = scope.chatPath else { Issue.record("\(slug): \(String(describing: scope.chatPath))"); return (listed, scopes) }
        let last = try #require(hops.last)
        #expect(last.service == engine)
        #expect(last.source.fileSHA256.hasPrefix("f4916294"))
        #expect(last.image?.digest.hasPrefix("2321e3c2") == true, "\(slug): \(String(describing: last.image))")
        return (listed, scopes)
    }

    /// The scopes as if the log attributed every running service: what the exposure rule alone decides.
    /// This capture's log is pruned too (1.2.2: a service no retained entry attributes makes the row a gap).
    static func attributed(_ scopes: [TrustScope]) -> [TrustScope] {
        scopes.map { var scope = $0; scope.unattributedServices = []; return scope }
    }

    @Test(arguments: [("qwen3-6-35b", "model-sg-qwen36-35b-a3b-fp8-tp1-r1"), ("qwen3-8-27b", "model-sg-qwen38-27b-fp8-tp1-coloc")])
    func qwenOnTheFluxImageNoLongerReadsLeaks(_ slug: String, _ engine: String) async throws {
        let (listed, scopes) = try await Self.qwen(slug, engine: engine)
        #expect(Self.states(listed, scopes, try Self.audit(unscoped: true)) == [.leaks], "before: the image's FLUX leak counted")
        #expect(Self.states(listed, Self.attributed(scopes), try Self.audit()) == [.reviewed], "\(slug)")
        // As recorded: the pack's log leaves services unattributed, so the row is a gap, never the FLUX leak.
        #expect(scopes.allSatisfy { !$0.unattributedServices.isEmpty }, "\(slug)")
        #expect(Self.states(listed, scopes, try Self.audit()) == [.incomplete], "\(slug)")
    }

    @Test func qwenVLOnItsOwnImageIsNotChangedByTheScope() async throws {
        let (listed, host) = try Self.capture("qwen3-vl-30b")
        let scopes = await Self.scopes(listed, host: host)
        guard case .path(let hops)? = scopes.first?.chatPath else { Issue.record("no path"); return }
        #expect(hops.last?.service == "model-vllm-qwen3vl-30b-a3b-fp8-tp1")
        #expect(Self.states(listed, Self.attributed(scopes), try Self.audit(unscoped: true)) == [.reviewed])
        #expect(Self.states(listed, Self.attributed(scopes), try Self.audit()) == [.reviewed])
        #expect(Self.states(listed, scopes, try Self.audit(unscoped: true)) == [.incomplete])
        #expect(Self.states(listed, scopes, try Self.audit()) == [.incomplete])
    }

    /// glm-5.3-flash (keyless read list 2026-11-24, four listed enclaves): the row reads what it read before the rule.
    @Test func glmFlashRowIsUnchanged() async throws {
        let root = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_glm53flash_readlist_20261124.json")) as! [String: Any]
        let body = try JSONSerialization.data(withJSONObject: root["list"]!)
        let list = ModelCandidates.list(fromGatewayReport: body)
        let key = try Data(hexString: list[0]["signing_public_key"] as! String)
        let listed = try #require(ModelCandidates.enclaves(body: body, nonce: root["listNonce"] as! String, sealedKey: key))
        let scopes = await Self.scopes(listed, host: "glm-5-3-flash.completions.near.ai")
        let before = Self.states(listed, scopes, try Self.audit(unscoped: true))
        let after = Self.states(listed, scopes, try Self.audit())
        print("[exposure-scope] glm-5.3-flash before \(before) after \(after) paths \(scopes.map { String(describing: $0.chatPath).prefix(60) })")
        #expect(ModelNodeAudit.worst(before.map { ($0, String?.none) }).state == ModelNodeAudit.worst(after.map { ($0, String?.none) }).state)
    }
}

/// raw.githubusercontent.com for the one revision vendored here; 404 for the rest.
private final class PackGitHub: URLProtocol, @unchecked Sendable {
    static let pack = RunningPairCheck.url(for: .init(commit: "2a23eb9c0503d730cb87bf65628a08e0ee8f74b0", file: "prod/pack-small-models.yaml",
                                                      fileSHA256: "f4916294365d6ee89143de1a4838625b96ccc1b682812a19a8642ff857058cf4"))
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let body = request.url == Self.pack ? try? TestFixture.data("nearai_pack_small_models_f4916294.yaml") : nil
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
