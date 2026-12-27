//
//  EndpointDirectoryTests.swift
//  teemoonTests
//
//  Parses near.ai's authoritative endpoints directory (a real captured
//  snapshot, Fixtures/nearai_endpoints_directory.json) into the model → direct
//  host map used by the E2EE key fetch.
//

import Foundation
import os
import Testing
@testable import teemoon

@Suite("EndpointDirectory")
struct EndpointDirectoryTests {

    static func loadFixture(file: String = #filePath) throws -> Data {
        return try TestFixture.data("nearai_endpoints_directory.json", file: file)
    }

    @Test func parsesRealDirectory() throws {
        let map = try #require(EndpointDirectory.parseDirectory(try Self.loadFixture()))
        // Authoritative mappings — including slugs no heuristic would derive.
        #expect(map["zai-org/glm-5.1-fp8"] == "https://glm-5-1.completions.near.ai/v1")
        #expect(map["deepseek-ai/deepseek-v4-flash"] == "https://dsv4-flash.completions.near.ai/v1")
        // A domain serving multiple models maps each of them.
        #expect(map["z-ai/glm-5.2"] == "https://glm-5-2.completions.near.ai/v1")
        #expect(map["zai-org/glm-5.2-fp8"] == "https://glm-5-2.completions.near.ai/v1")
    }

    @Test func lookupIsCaseInsensitiveOnModelId() throws {
        let map = try #require(EndpointDirectory.parseDirectory(try Self.loadFixture()))
        // Keys are lowercased; callers lowercase the requested id before lookup.
        #expect(map["ZAI-ORG/GLM-5.1-FP8".lowercased()] == "https://glm-5-1.completions.near.ai/v1")
    }

    @Test func malformedJSONReturnsNil() {
        #expect(EndpointDirectory.parseDirectory(Data("{}".utf8)) == nil
                || EndpointDirectory.parseDirectory(Data("{}".utf8))?.isEmpty == true)
        #expect(EndpointDirectory.parseDirectory(Data("not json".utf8)) == nil)
    }

    @Test func absoluteDomainIsNotDoublePrefixed() {
        // Defensive: a domain already carrying a scheme is used as-is.
        let data = Data(#"{"endpoints":[{"domain":"https://x.completions.near.ai","models":["a/b"]}]}"#.utf8)
        #expect(EndpointDirectory.parseDirectory(data)?["a/b"] == "https://x.completions.near.ai/v1")
    }
}

/// The directory chooses where sealed prompts go, so it is also a filter.
@Suite("EndpointDirectory host rule")
struct EndpointDirectoryHostRuleTests {

    @Test func nearAIHostsOverHTTPSAreAccepted() {
        #expect(EndpointDirectory.confidentialHost("glm-5-3-flash.completions.near.ai")
                == "https://glm-5-3-flash.completions.near.ai")
        #expect(EndpointDirectory.confidentialHost("https://dsv4-flash.completions.near.ai")
                == "https://dsv4-flash.completions.near.ai")
    }

    @Test func everythingElseIsRejected() {
        #expect(EndpointDirectory.confidentialHost("http://glm.completions.near.ai") == nil)
        #expect(EndpointDirectory.confidentialHost("glm.completions.near.ai.evil.com") == nil)
        #expect(EndpointDirectory.confidentialHost("evil.example") == nil)
        #expect(EndpointDirectory.confidentialHost("glm.completions.near.ai:8443") == nil)
        #expect(EndpointDirectory.confidentialHost("glm.completions.near.ai/redirect") == nil)
    }

    /// A rejected row drops out of the map rather than poisoning it.
    @Test func aRejectedRowIsDroppedNotKept() throws {
        let json = """
        {"endpoints":[{"domain":"evil.example","models":["z-ai/glm-5.3-flash"]},
                      {"domain":"glm-5-3-flash.completions.near.ai","models":["z-ai/glm-5.3-flash"]}]}
        """
        let map = try #require(EndpointDirectory.parseDirectory(Data(json.utf8)))
        #expect(map["z-ai/glm-5.3-flash"] == "https://glm-5-3-flash.completions.near.ai/v1")
        #expect(!map.values.contains { $0.contains("evil.example") })
    }

private final class FailingDirectoryStub: URLProtocol {
    nonisolated(unsafe) static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("EndpointDirectory — a failure is remembered", .serialized)
struct EndpointDirectoryFailureTests {
    /// `buildModels` asks once per own-fleet row. A host that is down must
    /// cost one round trip per minute, not one timeout per row.
    @Test func aFailedFetchIsNotRepeatedForEveryRow() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingDirectoryStub.self]
        FailingDirectoryStub.requests = 0
        let directory = EndpointDirectory(session: URLSession(configuration: config))
        for id in ["own/one", "own/two", "own/three"] {
            _ = await directory.directBase(forModel: id)
        }
        #expect(FailingDirectoryStub.requests == 1)
    }

    /// protects: a person's tap or return with no address in hand asks at once, not a minute after the failure (2026-12-24). A plain refresh doesn't.
    @Test func aTapAsksAgainAfterAFailure() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FailingDirectoryStub.self]
        FailingDirectoryStub.requests = 0
        let directory = EndpointDirectory(session: URLSession(configuration: config), persists: false)
        #expect(await directory.directBase(forModel: "own/one") == nil)
        #expect(await !directory.hasAnswered, "a failure read as a list without the model")
        await directory.refresh()
        _ = await directory.directBase(forModel: "own/one")
        #expect(FailingDirectoryStub.requests == 1)
        await directory.refresh(forgettingFailure: true)
        _ = await directory.directBase(forModel: "own/one")
        #expect(FailingDirectoryStub.requests == 2)
    }

    /// A refresh cancelled mid-fetch (a model switch) is not a failure: the next
    /// refresh must still ask, or an own-fleet model reads degraded for a minute.
    @Test func aCancelledFetchIsNotRememberedAsAFailure() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingThenFailingDirectoryStub.self]
        HangingThenFailingDirectoryStub.requests.withLock { $0 = 0 }
        let directory = EndpointDirectory(session: URLSession(configuration: config))
        let first = Task { await directory.directBase(forModel: "own/one") }
        for _ in 0..<200 where HangingThenFailingDirectoryStub.requests.withLock({ $0 }) == 0 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        first.cancel()
        _ = await first.value
        _ = await directory.directBase(forModel: "own/one")
        #expect(HangingThenFailingDirectoryStub.requests.withLock { $0 } == 2)
    }
}
}

/// Answers after a moment, its own number in the host's name.
private final class SlowDirectoryStub: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    override func stopLoading() { stopped.withLock { $0 = true } }
    override func startLoading() {
        let n = Self.requests.withLock { $0 += 1; return $0 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [self] in
            guard !stopped.withLock({ $0 }) else { return }
            let body = #"{"endpoints":[{"domain":"host-\#(n).completions.near.ai","models":["own/one"]}]}"#
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@Suite("EndpointDirectory — lookups at once share one request", .serialized)
struct EndpointDirectorySharedLoadTests {
    private func directory() -> EndpointDirectory {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlowDirectoryStub.self]
        SlowDirectoryStub.requests.withLock { $0 = 0 }
        return EndpointDirectory(session: URLSession(configuration: config), persists: false)
    }
    private var requests: Int { SlowDirectoryStub.requests.withLock { $0 } }
    private func asked(_ n: Int) async { while requests < n { try? await Task.sleep(for: .milliseconds(5)) } }

    /// protects: a cold start asks for near.ai's hosts once; the TLS probe and the fetch each asked (2026-12-24).
    @Test func twoLookupsAtOnceAskOnce() async {
        let directory = directory()
        async let probe = directory.directBase(forModel: "own/one")
        async let fetch = directory.directBase(forModel: "own/one")
        let hosts = await [probe, fetch].map { $0?.host }
        #expect(hosts == ["host-1.completions.near.ai", "host-1.completions.near.ai"] && requests == 1)
    }

    /// protects: a re-verify's reload is never answered by a request that was out before it.
    @Test func aReloadDuringARequestAsksAgain() async {
        let directory = directory()
        let before = Task { await directory.directBase(forModel: "own/one") }
        await asked(1)
        await directory.refresh()
        #expect(await directory.directBase(forModel: "own/one")?.host == "host-2.completions.near.ai")
        _ = await before.value
        #expect(await directory.directBase(forModel: "own/one")?.host == "host-2.completions.near.ai" && requests == 2)
    }

    /// protects: one caller giving up leaves the other its answer.
    @Test func oneCallerGivingUpEndsNobodyElsesRequest() async {
        let directory = directory()
        let first = Task { await directory.directBase(forModel: "own/one") }
        await asked(1)
        let second = Task { await directory.directBase(forModel: "own/one") }
        try? await Task.sleep(for: .milliseconds(50))
        first.cancel()
        _ = await first.value
        #expect(await second.value?.host == "host-1.completions.near.ai" && requests == 1)
    }
}

/// The first request never answers (until cancelled); later ones answer 503.
private final class HangingThenFailingDirectoryStub: URLProtocol {
    static let requests = OSAllocatedUnfairLock(initialState: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let n = Self.requests.withLock { $0 += 1; return $0 }
        guard n > 1 else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
