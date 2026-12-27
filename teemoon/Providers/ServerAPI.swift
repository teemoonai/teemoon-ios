//
//  ServerAPI.swift
//  teemoon
//
//  Which API a custom server speaks, chat completions or Messages, and the one probe that finds out. The order: the
//  user's choice, then the address, then the shape of the model list, then chat completions. The form saves what this
//  decided into the endpoint's path, so the save check and the send (`Provider.wireFormat`) read the same answer.
//  ServerAPIDetectionTests.
//

import Foundation

enum ServerAPI {

    /// The choice under "advanced", saved as `apiChoice`. nil is automatic; an unknown word reads as automatic.
    enum Choice: String, CaseIterable, Sendable {
        case chatCompletions = "chat-completions"
        case messages

        init?(stored: String?) {
            guard let stored, let choice = Choice(rawValue: stored) else { return nil }
            self = choice
        }

        var wire: Provider.WireFormat { self == .messages ? .anthropicMessages : .openAIChat }
    }

    /// From the address alone; nil when only the server's answer can tell. A path ending `/chat/completions` wins even
    /// on Anthropic's host; any path ending `/messages` is Messages.
    static func fromAddress(_ endpoint: String) -> Provider.WireFormat? {
        var s = endpoint.trimmingCharacters(in: .whitespaces).lowercased()
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/chat/completions") { return .openAIChat }
        if s.hasSuffix("/messages") { return .anthropicMessages }
        if Provider.isAnthropicHost(URL(string: s)?.host) { return .anthropicMessages }
        return nil
    }

    static func resolve(choice: Choice?, endpoint: String, listShape: Provider.WireFormat?) -> Provider.WireFormat {
        choice?.wire ?? fromAddress(endpoint) ?? listShape ?? .openAIChat
    }

    /// Anthropic's list: no top-level `object`, at least one row, every row `type` "model" and no `object`.
    static func isMessagesList(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["object"] == nil,
              let rows = json["data"] as? [[String: Any]], !rows.isEmpty else { return false }
        return rows.allSatisfy { ($0["type"] as? String) == "model" && $0["object"] == nil }
    }

    // MARK: - The probe

    /// What a server said about itself: its API, the header it took the key in (nil: Authorization: Bearer), its list.
    struct Found: Equatable, Sendable {
        var wire: Provider.WireFormat
        var authHeaderName: String?
        var result: EndpointModelCatalog.ProbeResult
    }

    static let messagesKeyHeader = "x-api-key"

    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Never follows a redirect: the key and the question go only to the host the user typed.
    /// The answer is read to the key check's cap and deadline: the server is the user's typing, and may never end it.
    static let liveSend: Send = { try await bounded($0, session: SessionNetwork.publicHostSession) }

    static func bounded(_ request: URLRequest, session: URLSession, cap: Int = BoundedAnswer.keyCheckCap,
                        deadline: Duration = BoundedAnswer.deadline) async throws -> (Data, URLResponse) {
        let answer = await BoundedAnswer.within(deadline) { () -> Result<(Data, URLResponse), any Error>? in
            do { return .success(try await BoundedAnswer.data(for: request, session: session, cap: cap, delegate: RefusesRedirects.shared)) }
            catch { return .failure(error) }
        }
        guard let answer else { throw URLError(.timedOut) }
        return try answer.get()
    }

    /// Bearer first, then `x-api-key` once if the first is refused as unauthorised; then, only when that was taken, the
    /// list once with no key: a server that shows its list to anyone took no key in `x-api-key`, and Bearer's refusal
    /// stands. The key is never sent a third time. An address known to be Messages is asked only with `x-api-key`; a list
    /// found to be Messages is asked again with it. A provider of the table gets no second ask: its header is known.
    static func detect(baseURL: URL, apiKey: String, known: Provider.WireFormat?,
                       send: Send = liveSend) async -> Found {
        let key = apiKey.trimmingCharacters(in: .whitespaces)
        if known == .anthropicMessages {
            let answer = await fetch(baseURL, key: key, header: messagesKeyHeader, send: send)
            return Found(wire: .anthropicMessages, authHeaderName: messagesKeyHeader, result: parse(answer, baseURL))
        }
        let bearer = await fetch(baseURL, key: key, header: nil, send: send)
        switch bearer {
        case .failure(.unauthorized) where !key.isEmpty && !KeyServer.knows(host: baseURL.host):
            let second = await fetch(baseURL, key: key, header: messagesKeyHeader, send: send)
            guard case .success(let data) = second else {
                return Found(wire: known ?? .openAIChat, authHeaderName: nil, result: parse(second, baseURL))
            }
            if case .success = await fetch(baseURL, key: "", header: messagesKeyHeader, send: send) {
                return Found(wire: known ?? .openAIChat, authHeaderName: nil, result: parse(bearer, baseURL))
            }
            let wire = known ?? (isMessagesList(data) ? .anthropicMessages : .openAIChat)
            return Found(wire: wire, authHeaderName: messagesKeyHeader, result: parse(second, baseURL))
        case .success(let data) where known == nil && isMessagesList(data):
            guard !key.isEmpty else {
                return Found(wire: .anthropicMessages, authHeaderName: nil, result: parse(bearer, baseURL))
            }
            let again = await fetch(baseURL, key: key, header: messagesKeyHeader, send: send)
            return Found(wire: .anthropicMessages, authHeaderName: messagesKeyHeader, result: parse(again, baseURL))
        default:
            return Found(wire: known ?? .openAIChat, authHeaderName: nil, result: parse(bearer, baseURL))
        }
    }

    /// `GET {base}/models`, the key under `header` (nil: Bearer). x-api-key goes with Anthropic's version header.
    private static func fetch(_ base: URL, key: String, header: String?,
                              send: Send) async -> Swift.Result<Data, EndpointModelCatalog.FailureKind> {
        var request = URLRequest(url: base.appendingPathComponent("models"), timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        let key = Provider.listKey(key, for: base)
        guard key.isEmpty || KeyEntry.isClean(key, at: base) else { return .failure(.unauthorized) }
        if !key.isEmpty {
            if let header {
                KeyedRedirectGuard.setKey(key, header: header, on: &request)
            } else {
                KeyedRedirectGuard.setBearer(key, on: &request)
            }
        }
        if header == messagesKeyHeader {
            for (name, value) in AnthropicAdapter.headers() { request.setValue(value, forHTTPHeaderField: name) }
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            return .failure(EndpointModelCatalog.failureKind(forTransport: error))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let kind = EndpointModelCatalog.failureKind(forStatus: status, body: data, sentKey: !key.isEmpty) {
            return .failure(kind)
        }
        return .success(data)
    }

    static func parse(_ answer: Swift.Result<Data, EndpointModelCatalog.FailureKind>,
                              _ base: URL) -> EndpointModelCatalog.ProbeResult {
        switch answer {
        case .failure(let kind): return .failed(kind)
        case .success(let data):
            if isMessagesList(data) {
                guard let page = try? JSONDecoder().decode(AnthropicAdapter.ModelsPage.self, from: data) else {
                    return .failed(.badResponse)
                }
                let models = page.data.prefix(ModelCatalog.maxListed).compactMap { AnthropicAdapter.knownModel($0, host: base.host) }
                return models.isEmpty ? .failed(.badResponse) : .connected(models)
            }
            guard let list = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) else {
                return .failed(.badResponse)
            }
            return EndpointModelCatalog.models(from: list, baseURL: base)
        }
    }
}

/// A task delegate that refuses every redirect: the answer is the 3xx itself, read as a failure.
final class RefusesRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = RefusesRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
