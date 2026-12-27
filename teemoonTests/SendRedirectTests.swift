//
//  SendRedirectTests.swift
//  teemoonTests
//
//  protects: a send (chat, a tool-round follow-up, the title) never follows a redirect off the scheme, host and port
//  of the address the user typed, whatever key header it carries or none. Same-origin redirects still go.
//

import Foundation
import Testing
@testable import teemoon

/// Records every request the loading system starts; a scripted reply may redirect.
final class SendRedirectWire: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var body = ""
        var redirectTo: String? = nil
    }
    static let sent = LockedBox<[URLRequest]>([])
    static let script = LockedBox<[Reply]>([])
    static func reset(_ replies: [Reply]) { sent.value = []; script.value = replies }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SendRedirectWire.self]
        return URLSession(configuration: config)
    }
    static var origins: [String] {
        sent.value.map { "\($0.url?.scheme ?? "")://\($0.url?.host ?? "")\($0.url?.port.map { ":\($0)" } ?? "")" }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let index = Self.sent.value.count
        Self.sent.value.append(request)
        guard index < Self.script.value.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let reply = Self.script.value[index]
        if let target = reply.redirectTo, let url = URL(string: target) {
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target])!
            var next = request
            next.url = url
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("A send never follows a redirect off the address the user typed", .serialized)
struct SendRedirectTests {
    enum Key: String, CaseIterable, Sendable { case bearer, customHeader, none }

    static let home = "https://llm.example.com"
    static let reply = #"{"id":"c1","choices":[{"message":{"role":"assistant","content":"hello"},"finish_reason":"stop"}]}"#
    static let question: [[String: Any]] = [["role": "user", "content": "my private question"]]

    private func provider(_ key: Key) -> Provider {
        var provider = Provider(name: "custom", endpoint: "\(Self.home)/v1/chat/completions", model: "m")
        if key == .customHeader { provider.authHeaderName = "X-Teemoon-Custom-Auth" }
        return provider
    }

    private func transport(_ key: Key) -> HTTPTransport {
        HTTPTransport(provider: provider(key), apiKey: key == .none ? "" : "secret-key-123", teeContext: nil, tools: [],
                      urlSession: SendRedirectWire.session())
    }

    @Test(arguments: Key.allCases, [307, 308, 302])
    func aRedirectToAnotherHostIsNotFollowed(key: Key, status: Int) async {
        SendRedirectWire.reset([.init(status: status, redirectTo: "https://elsewhere.example/v1/chat/completions"),
                                .init(body: Self.reply)])
        let turn = try? await transport(key).runTurn(messages: Self.question, includeTools: false, onPartialContent: { _ in })
        #expect(SendRedirectWire.origins == [Self.home], "\(key.rawValue): the conversation reached \(SendRedirectWire.origins)")
        #expect(turn == nil, "\(key.rawValue): a refused redirect is an error, never a reply")
    }

    @Test(arguments: Key.allCases, ["http://llm.example.com/v1/chat/completions", "https://llm.example.com:8443/v1/chat/completions"])
    func aRedirectToAnotherSchemeOrPortIsNotFollowed(key: Key, target: String) async {
        SendRedirectWire.reset([.init(status: 307, redirectTo: target), .init(body: Self.reply)])
        _ = try? await transport(key).runTurn(messages: Self.question, includeTools: false, onPartialContent: { _ in })
        #expect(SendRedirectWire.origins == [Self.home], "\(key.rawValue): the conversation reached \(SendRedirectWire.origins)")
    }

    /// The second hop is judged against the first request, not the hop before it.
    @Test(arguments: Key.allCases)
    func aSecondHopIsJudgedAgainstTheOriginalAddress(key: Key) async {
        SendRedirectWire.reset([.init(status: 307, redirectTo: "\(Self.home)/v2/chat/completions"),
                                .init(status: 307, redirectTo: "https://elsewhere.example/v2/chat/completions"),
                                .init(body: Self.reply)])
        _ = try? await transport(key).runTurn(messages: Self.question, includeTools: false, onPartialContent: { _ in })
        #expect(SendRedirectWire.origins == [Self.home, Self.home],
                "\(key.rawValue): the conversation reached \(SendRedirectWire.origins)")
    }

    @Test(arguments: Key.allCases)
    func aSameOriginRedirectStillGoes(key: Key) async throws {
        SendRedirectWire.reset([.init(status: 307, redirectTo: "\(Self.home)/v2/chat/completions"), .init(body: Self.reply)])
        let turn = try await transport(key).runTurn(messages: Self.question, includeTools: false, onPartialContent: { _ in })
        #expect(SendRedirectWire.origins == [Self.home, Self.home])
        #expect(turn.content == "hello")
    }

    @Test(arguments: Key.allCases)
    func theTitleRequestDoesNotFollowARedirectToAnotherHost(key: Key) async throws {
        SendRedirectWire.reset([.init(status: 307, redirectTo: "https://elsewhere.example/v1/chat/completions"),
                                .init(body: Self.reply)])
        let title = try #require(ChatTitleRequest.liveTransport(provider: provider(key), apiKey: key == .none ? "" : "secret-key-123",
                                                                teeContext: nil, urlSession: SendRedirectWire.session()))
        _ = try? await title.runTurn(messages: ChatTitleRequest.messages(firstUserText: "my private question", firstReply: "hello"),
                                     includeTools: false, onPartialContent: { _ in })
        #expect(SendRedirectWire.origins == [Self.home], "\(key.rawValue): the title's text reached \(SendRedirectWire.origins)")
    }

    @Test func everySendCarriesTheGuard() {
        var request = URLRequest(url: URL(string: "https://cloud-api.near.ai/v1/chat/completions")!)
        #expect(KeyedRedirectGuard.sendDelegate(for: request) === KeyedRedirectGuard.sameOrigin, "no key")
        request.setValue("k", forHTTPHeaderField: "x-api-key")
        #expect(KeyedRedirectGuard.sendDelegate(for: request) === KeyedRedirectGuard.shared)
    }
}
