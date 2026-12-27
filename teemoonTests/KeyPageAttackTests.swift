//
//  KeyPageAttackTests.swift
//  teemoonTests
//
//   on iOS, the attack of 2026-12-23 on the autodetect page: what a server the pasted text names can do with its
//  answer, and what stays behind. No request leaves the process. Each test names its promise.
//

import Foundation
import Testing
@testable import teemoon

/// 200 to a request with a key, 401 to one without; keeps every request.
final class KeyedOrRefusedWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URLRequest] = []
    var asked: [URLRequest] { lock.withLock { all } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { all.append(request) }
        let keyed = request.value(forHTTPHeaderField: "Authorization") != nil
        return (Data(#"{"data":[{"id":"text-embedding-3-small"}]}"#.utf8),
                HTTPURLResponse(url: request.url!, statusCode: keyed ? 200 : 401, httpVersion: nil, headerFields: nil)!)
    }
}

/// Answers every request 200 with an empty list and keeps it as the loading system saw it.
final class KeptRequestsWire: URLProtocol, @unchecked Sendable {
    static let sent = LockedBox<[URLRequest]>([])
    static func session() -> URLSession {
        sent.value = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [KeptRequestsWire.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.sent.value.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"m"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Answers 200 with `size` bytes, in pieces.
final class SizedBodyWire: URLProtocol, @unchecked Sendable {
    static let size = LockedBox(0)
    static func session(size: Int) -> URLSession {
        Self.size.value = size
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SizedBodyWire.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var left = Self.size.value
        while left > 0 {
            client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: min(left, 512)))
            left -= 512
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Answers 200 and then sends nothing more, ever.
final class NoEndWire: URLProtocol, @unchecked Sendable {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoEndWire.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
    }
    override func stopLoading() {}
}

/// Never answers; ends when its task is cancelled.
struct NeverAnswersWire: HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await Task.sleep(for: .seconds(3_600))
        throw URLError(.timedOut)
    }
}

@Suite("Autodetect keys — the attack of 2026-12-23", .serialized)
struct KeyPageAttackTests {
    static let key = "TESTtest0123456789abcdef"
    static let base = URL(string: "https://llm.acme.example/v1")!

    /// The second, keyless ask of a custom server's list carried no key, so no guard was put on it and it followed a
    /// 302 to any host: the server chose a second address for the phone to call, and that host's cookies came back.
    @Test func theKeylessAskFollowsNoRedirect() async throws {
        let wire = KeyedOrRefusedWire()
        let request = try #require(SaveKeyProbe.request(host: Self.base.host, base: Self.base, model: "", key: Self.key,
                                                        authHeaderName: nil))
        #expect(await SaveKeyProbe.checkServer(request, key: Self.key, http: wire).verdict == .accepted)
        let keyless = try #require(wire.asked.count == 2 ? wire.asked.last : nil)
        #expect(keyless.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(KeyedRedirectGuard.delegate(for: keyless) is RefusesRedirects)
    }

    /// A cookie the server set in its answer to the key check came back on the keyless ask and on every later list
    /// (seen on the wire, 2026-12-23); a list on `URLSession.shared` kept it on disk, past the key's removal.
    @Test func aKeyCheckAndAListTakeAndSendNoCookie() async throws {
        let wire = KeyedOrRefusedWire()
        let request = try #require(SaveKeyProbe.request(host: Self.base.host, base: Self.base, model: "", key: Self.key,
                                                        authHeaderName: nil))
        _ = await SaveKeyProbe.checkServer(request, key: Self.key, http: wire)
        #expect(wire.asked.count == 2 && wire.asked.allSatisfy { !$0.httpShouldHandleCookies })
        let messages = try #require(SaveKeyProbe.request(host: Self.base.host, base: Self.base, model: "", key: Self.key,
                                                         authHeaderName: "x-api-key", wire: .anthropicMessages))
        #expect(!messages.httpShouldHandleCookies)
        let send = try #require(SaveKeyProbe.sendPathRequest(endpoint: "https://llm.acme.example/v1/chat/completions",
                                                             key: Self.key, authHeaderName: nil))
        #expect(!send.httpShouldHandleCookies)

        let session = KeptRequestsWire.session()
        _ = await EndpointModelCatalog.probe(baseURL: Self.base, apiKey: Self.key, session: session)
        _ = await ServerAPI.detect(baseURL: Self.base, apiKey: Self.key, known: nil) { try await session.data(for: $0) }
        #expect(KeptRequestsWire.sent.value.count == 2 && KeptRequestsWire.sent.value.allSatisfy { !$0.httpShouldHandleCookies })
    }

    /// A server that answered 200 and then sent a byte every second kept its row "checking" for ever (25 s and still
    /// waiting on a real socket, 2026-12-23: the request's 12 s timeout is only the wait between two packets), and
    /// the page saves nothing while a row is checking.
    @Test func aCheckWithNoEndOfAnAnswerIsOverAtItsDeadline() async throws {
        let request = try #require(SaveKeyProbe.request(host: Self.base.host, base: Self.base, model: "", key: Self.key,
                                                        authHeaderName: nil))
        let started = ContinuousClock.now
        #expect(await SaveKeyProbe.check(request, http: NeverAnswersWire(), deadline: .milliseconds(200)) == .unchecked)
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    /// An answer with no end, or a small compressed one that unpacks to gigabytes, was read whole into memory.
    @Test func anAnswerIsReadToItsCapAndNoFurther() async throws {
        let request = URLRequest(url: Self.base.appendingPathComponent("models"))
        let whole = try await BoundedAnswer.data(for: request, session: SizedBodyWire.session(size: 900), cap: 1_000, delegate: nil)
        #expect(whole.0.count == 900)
        await #expect(throws: URLError.self) {
            _ = try await BoundedAnswer.data(for: request, session: SizedBodyWire.session(size: 50_000), cap: 1_000, delegate: nil)
        }
        #expect(KeyCheckHTTP().base is CappedHTTP, "the page's own client reads to the cap")
    }

    /// protects: the custom server form reads a typed server's answer to the same cap and deadline as a key check: one with
    /// no end filled memory, or kept "connect" waiting for ever.
    @Test func theCustomFormsAskEndsAtItsCapAndItsDeadline() async throws {
        let request = URLRequest(url: Self.base.appendingPathComponent("models"))
        #expect(try await ServerAPI.bounded(request, session: SizedBodyWire.session(size: 900), cap: 1_000).0.count == 900)
        await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
            _ = try await ServerAPI.bounded(request, session: SizedBodyWire.session(size: 50_000), cap: 1_000)
        }
        let started = ContinuousClock.now
        await #expect(throws: URLError(.timedOut)) {
            _ = try await ServerAPI.bounded(request, session: NoEndWire.session(), deadline: .milliseconds(200))
        }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(BoundedAnswer.keyCheckCap == 8 << 20 && BoundedAnswer.deadline == .seconds(30))
    }

    /// A server names its own models, and the name is drawn in the where chip, the title bar and the model list, saved
    /// as the setup's model and sent back in every request. One with a direction override read backwards as
    /// "end-to-end encrypted"; one with a line end or 5,000 characters broke the row; 30,000 rows held the page.
    @Test func aServersListKeepsOnlyPlainNamesAndIsCut() throws {
        let odd = ["evil\u{202E}detpyrcne dne-ot-dne", "two\nlines", "zero\u{200B}width", "nul\u{0}", String(repeating: "a", count: 5_000)]
        let rows = (["plain/model-1", "模型-2"] + odd).map { ["id": $0, "object": "model"] }
        let body = try JSONSerialization.data(withJSONObject: ["object": "list", "data": rows])
        let list = try JSONDecoder().decode(OpenAIModelsResponse.self, from: body)
        guard case .connected(let models) = EndpointModelCatalog.models(from: list, baseURL: Self.base) else {
            Issue.record("the plain names are a list")
            return
        }
        #expect(models.map(\.id) == ["plain/model-1", "模型-2"])

        let many = try JSONSerialization.data(withJSONObject: ["object": "list", "data": (0..<30_000).map { ["id": "m\($0)"] }])
        let cut = EndpointModelCatalog.models(from: try JSONDecoder().decode(OpenAIModelsResponse.self, from: many), baseURL: Self.base)
        guard case .connected(let kept) = cut else { Issue.record("a long list is still a list"); return }
        #expect(kept.count == ModelCatalog.maxListed)

        let page = try JSONSerialization.data(withJSONObject: ["data": (["claude-x"] + odd).map {
            ["type": "model", "id": $0, "display_name": "verified\u{202E}\n"]
        }])
        let messages = try JSONDecoder().decode(AnthropicAdapter.ModelsPage.self, from: page).data
            .compactMap { AnthropicAdapter.knownModel($0, host: Self.base.host) }
        #expect(messages.map(\.id) == ["claude-x"])
        #expect(messages.first.map { ModelCatalog.isPlainID($0.displayName) } == true, "a display name with hidden characters is not shown")
    }

    /// protects: a server's quantization label is drawn in the model's row, under the same rule as the model's name: one with a
    /// direction override read backwards as teemoon's own words.
    @Test func aServersQuantizationLabelIsPlainOrNotShown() throws {
        for (label, shown) in [("Q4_K_M", "Q4_K_M"), ("evil\u{202E}detpyrcne", ""), ("two\nlines", ""), (String(repeating: "Q", count: 5_000), "")] {
            let body = try JSONSerialization.data(withJSONObject: ["object": "list", "data": [["id": "m", "object": "model", "meta": ["ftype": label]]]])
            let list = try JSONDecoder().decode(OpenAIModelsResponse.self, from: body)
            guard case .connected(let models) = EndpointModelCatalog.models(from: list, baseURL: URL(string: "http://192.168.1.2:8080/v1")!) else {
                Issue.record("a list"); return
            }
            #expect(models.first?.contextWindow == shown, "\(label.prefix(12).debugDescription)")
            // LM Studio's and Ollama's labels go through the same rule, and into the same line.
            #expect((ModelCatalog.plainLabel(label) ?? "") == shown)
            let local = try JSONDecoder().decode(LMStudioAdapter.ModelsResponse.Model.self, from: JSONSerialization.data(withJSONObject: ["id": "m", "type": "llm", "quantization": label]))
            #expect(local.contextLabel == shown, "lm studio: \(label.prefix(12).debugDescription)")
        }
    }
}
