//
//  ListRedirectTests.swift
//  teemoonTests
//
//  protects: 3c (the 1.2.2 review, 2026-12-22): a model list and a key check carry the key under Authorization
//  and leaned on the loading system to drop it on a redirect to another host. They are held to their own scheme, host
//  and port themselves, as a send is (SendRedirectTests). Same-origin redirects still go. Since the review of
//  2026-12-23 so is every other request with a key; KeyedRequestsKeepToOriginTests finds one that is not.
//

import Foundation
import Testing
@testable import teemoon

/// Records every request the loading system starts; the first replies may redirect, one after another.
final class ListRedirectWire: URLProtocol, @unchecked Sendable {
    static let sent = LockedBox<[URLRequest]>([])
    static let redirects = LockedBox<[String]>([])
    static func reset(redirectTo targets: String...) { sent.value = []; redirects.value = targets }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ListRedirectWire.self]
        return URLSession(configuration: config)
    }
    static var hosts: [String] { sent.value.compactMap { $0.url?.host } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let step = Self.sent.value.count
        Self.sent.value.append(request)
        if let target = Self.redirects.value.dropFirst(step).first, let url = URL(string: target) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target])!
            var next = request
            next.url = url
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"object":"list","data":[{"id":"m1","object":"model"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("A model list and a key check never follow a redirect off the address the user typed", .serialized)
struct ListRedirectTests {
    static let base = URL(string: "https://llm.example.com/v1")!

    @Test(arguments: ["https://elsewhere.example/v1/models", "http://llm.example.com/v1/models",
                      "https://llm.example.com:8443/v1/models"])
    func theModelListStaysOnItsOrigin(target: String) async {
        ListRedirectWire.reset(redirectTo: target)
        _ = await EndpointModelCatalog.fetchList(OpenAIModelsResponse.self, from: Self.base.appendingPathComponent("models"),
                                                 apiKey: "secret-key-123", session: ListRedirectWire.session())
        #expect(ListRedirectWire.hosts == ["llm.example.com"], "followed to \(target)")
    }

    @Test(arguments: ["https://elsewhere.example/v1/models", "http://llm.example.com/v1/models",
                      "https://llm.example.com:8443/v1/models"])
    func theKeyCheckStaysOnItsOrigin(target: String) async {
        ListRedirectWire.reset(redirectTo: target)
        let request = SaveKeyProbe.request(host: Self.base.host, base: Self.base, model: "m1", key: "secret-key-123",
                                           authHeaderName: nil)!
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-key-123")
        let verdict = await SaveKeyProbe.check(request, http: URLSessionHTTP(session: ListRedirectWire.session()))
        #expect(ListRedirectWire.sent.value.count == 1, "followed to \(target)")
        #expect(verdict != .accepted)
    }

    /// A chain: the first step stays on the origin and is followed, the second leaves it and is not.
    @Test(arguments: ["https://elsewhere.example/v1/models", "http://llm.example.com/v1/models",
                      "https://llm.example.com:8443/v1/models"])
    func aChainOfRedirectsStopsWhereItLeavesTheOrigin(target: String) async {
        let own = "https://llm.example.com/v1/models/"
        ListRedirectWire.reset(redirectTo: own, target)
        _ = await EndpointModelCatalog.fetchList(OpenAIModelsResponse.self, from: Self.base.appendingPathComponent("models"),
                                                 apiKey: "secret-key-123", session: ListRedirectWire.session())
        #expect(ListRedirectWire.sent.value.map { $0.url?.absoluteString } == ["https://llm.example.com/v1/models", own],
                "the list's chain to \(target)")
        ListRedirectWire.reset(redirectTo: own, target)
        let request = SaveKeyProbe.request(host: Self.base.host, base: Self.base, model: "m1", key: "secret-key-123",
                                           authHeaderName: nil)!
        let verdict = await SaveKeyProbe.check(request, http: URLSessionHTTP(session: ListRedirectWire.session()))
        #expect(ListRedirectWire.sent.value.map { $0.url?.absoluteString } == ["https://llm.example.com/v1/models", own],
                "the key check's chain to \(target)")
        #expect(verdict != .accepted)
    }

    /// Each of the other keyed requests a fake session reaches, by name.
    private static func ask(_ name: String) async {
        let session = ListRedirectWire.session(), http = URLSessionHTTP(session: session)
        switch name {
        case "fireworks's list":
            _ = await FireworksAdapter.listModels(baseURL: URL(string: "https://api.fireworks.ai/inference/v1")!,
                                                  apiKey: "secret-key-123", session: session)
        default: _ = await ProviderKeyValidator.validate(key: "secret-key-123", endpoint: .openRouter, http: http)
        }
    }

    @Test(arguments: ["fireworks's list", "the onboarding key check"])
    func theOtherKeyedRequestsStayOnTheirOrigin(name: String) async throws {
        ListRedirectWire.reset(redirectTo: "https://elsewhere.example/v1/models")
        await Self.ask(name)
        let first = try #require(ListRedirectWire.sent.value.first, "nothing was asked")
        #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer secret-key-123", "precondition: it carries the key")
        #expect(!ListRedirectWire.hosts.contains("elsewhere.example"), "\(name) followed a redirect to another host")
        // The control: its own origin is still followed.
        let own = "https://\(first.url?.host ?? "")/moved"
        ListRedirectWire.reset(redirectTo: own)
        await Self.ask(name)
        #expect(ListRedirectWire.sent.value.dropFirst().first?.url?.absoluteString == own, "\(name) lost a same-origin redirect")
    }

    /// near.ai serves its lists to anyone, so they never carry the key; its enclave list and reports go through the SDK, which
    /// follows no redirect at all (Packages/NearAITrust NearWireTests).
    @Test func nearAIsPublicListsCarryNoKey() async {
        ListRedirectWire.reset(redirectTo: "https://elsewhere.example/v1/models")
        _ = await NearAIModelCatalog.fetchLive(session: ListRedirectWire.session())
        _ = await EndpointModelCatalog.fetchList(OpenAIModelsResponse.self, from: URL(string: "https://cloud-api.near.ai/v1/models")!,
                                                 apiKey: "secret-key-123", session: ListRedirectWire.session())
        #expect(ListRedirectWire.sent.value.count >= 2)
        #expect(ListRedirectWire.sent.value.allSatisfy { r in r.allHTTPHeaderFields?.values.contains { $0.contains("secret-key-123") } != true })
        #expect(!ListRedirectWire.hosts.contains("elsewhere.example"))
    }

    @Test func aRedirectOnItsOwnOriginStillGoes() async {
        ListRedirectWire.reset(redirectTo: "https://llm.example.com/v1/models/")
        let result = await EndpointModelCatalog.fetchList(OpenAIModelsResponse.self,
                                                          from: Self.base.appendingPathComponent("models"),
                                                          apiKey: "secret-key-123", session: ListRedirectWire.session())
        #expect(ListRedirectWire.sent.value.count == 2)
        if case .failure(let kind) = result { Issue.record("same-origin redirect failed: \(kind)") }
    }
}
