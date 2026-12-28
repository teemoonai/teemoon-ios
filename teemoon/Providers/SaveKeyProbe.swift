//
//  SaveKeyProbe.swift
//  teemoon
//
//  The one request a save sends to check a key, and what its answer says. KeySaveCheckTests pins each provider.
//

import Foundation

enum SaveKeyProbe {

    /// What one save-time check of the key said. Only `.rejected` refuses the save; `.noCredit` (402) saves.
    enum Verdict: Equatable { case accepted, noCredit, rejected, unchecked }

    /// Presets no free request can check (NVIDIA /models is 200 to any key; Brave Answers' only check is a paid
    /// search): the save sends nothing and says the key was not checked.
    static func hasNoFreeCheck(endpoint: String) -> Bool {
        [Provider.nvidia, Provider.braveAnswers].contains {
            Provider.presetMatchKey($0.endpoint) == Provider.presetMatchKey(endpoint)
        }
    }

    /// A DEBUG `--uitesting` launch answers the UI tests' fake keys itself, with no request: a key with "uitest-" in it
    /// is accepted, "uitest-bad" refused, "uitest-offline" not reached. Shipping builds never do.
    static func uiTestVerdict(_ key: String, arguments: [String] = ProcessInfo.processInfo.arguments) -> Verdict? {
        #if DEBUG
        guard arguments.contains("--uitesting"), key.contains("uitest-") else { return nil }
        if key.contains("uitest-bad") { return .rejected }
        return key.contains("uitest-offline") ? .unchecked : .accepted
        #else
        return nil
        #endif
    }

    /// The save check for `key`: the UI tests' answer, else the provider's.
    static func check(_ request: URLRequest, key: String, http: any HTTPClient) async -> Verdict {
        guard let planned = uiTestVerdict(key) else { return await check(request, http: http) }
        try? await Task.sleep(for: .seconds(0.9))   // long enough to see the spinner
        return planned
    }

    /// What a server with no preset said about a key.
    struct ServerAnswer: Equatable {
        var verdict: Verdict
        /// The header it took the key in when that was not the one asked with first; nil: as asked.
        var authHeaderName: String?
        /// Its list is Anthropic's, at an address that did not say so: it is sent Messages.
        var speaksMessages = false
        /// The list it gave to this key; empty when it gave none.
        var models: [KnownModel] = []
    }

    /// `check` for a server with no preset. `wire` is what its address says it speaks, nil when only its list can tell;
    /// `header` the one a setup made by hand sends its key in, which is never traded for another.
    /// - A key refused as Bearer is asked about once more in `x-api-key` (`ServerAPI.detect`'s rule). Never at a provider of
    ///   the table: which header it reads is known, and its refusal stands.
    /// - Some list their models for anyone, so a yes counts only when the same list, asked again with no key, is refused
    ///   (`Keyless.refused`). Not when that ask merely fails (offline, a 5xx, a redirect): the key is then unchecked.
    /// - An open list says nothing, so the key is tried where the messages go: a wrong one is refused there, any other
    ///   answer leaves it unchecked. Never "works" from it.
    /// The second and third are for a server teemoon has no check of its own for. Never a second host.
    static func checkServer(_ request: URLRequest, key: String, wire: Provider.WireFormat? = nil,
                            header: String? = nil, http: any HTTPClient) async -> ServerAnswer {
        if uiTestVerdict(key) != nil { return ServerAnswer(verdict: await check(request, key: key, http: http)) }
        let google = GoogleRefusal(http: http)
        guard let url = request.url, url.lastPathComponent == "models" else {
            return ServerAnswer(verdict: await check(request, http: google))
        }
        let isCustom = EndpointModelCatalog.Source.resolve(host: url.host) == .generic
            && !Provider.presets.contains { $0.openAIBaseURL?.host?.lowercased() == url.host?.lowercased() }
        let asBearer = request.value(forHTTPHeaderField: "Authorization") != nil
        var asked = request
        var (first, list) = await listVerdict(request, http: google)
        var answer = ServerAnswer(verdict: first)

        if isCustom, asBearer, first == .rejected, !KeyServer.knows(host: url.host) {
            let second = inAPIKeyHeader(url, key: key)
            (first, list) = await listVerdict(second, http: google)
            guard first == .accepted else { return answer }
            // A list shown to anyone never read the second header: the refusal of the first stands.
            let keyless = await keylessAnswer(withoutKey(second), http: http)
            guard keyless != .open else { return answer }
            return ServerAnswer(verdict: keyless == .refused ? .accepted : .unchecked, authHeaderName: ServerAPI.messagesKeyHeader,
                                speaksMessages: wire == nil && ServerAPI.isMessagesList(list), models: models(list, at: url))
        }
        if isCustom, asBearer, first == .accepted, wire == nil, ServerAPI.isMessagesList(list) {
            // Its sends will carry x-api-key: what is said about the key is about that header.
            asked = inAPIKeyHeader(url, key: key)
            (first, list) = await listVerdict(asked, http: google)
            answer = ServerAnswer(verdict: first, authHeaderName: ServerAPI.messagesKeyHeader, speaksMessages: true)
        }
        guard first == .accepted else { return answer }
        answer.models = models(list, at: url)
        switch await keylessAnswer(withoutKey(asked), http: http) {
        case .refused: return answer
        case .open where isCustom:
            let messages = answer.speaksMessages || wire == .anthropicMessages
            answer.verdict = await openListVerdict(asked, key: key, header: answer.authHeaderName ?? header,
                                                   path: messages ? "messages" : "chat/completions", http: http)
        default: answer.verdict = .unchecked
        }
        return answer
    }

    private static func models(_ list: Data, at url: URL) -> [KnownModel] {
        guard case .connected(let models) = ServerAPI.parse(.success(list), url.deletingLastPathComponent()) else { return [] }
        return models
    }

    private static func listVerdict(_ request: URLRequest, http: any HTTPClient) async -> (Verdict, Data) {
        guard let (status, body) = await answer(request, http: http, deadline: BoundedAnswer.deadline) else { return (.unchecked, Data()) }
        return (verdict(request, status: status, body: body), body)
    }

    /// The same list with the key in `x-api-key`. Such a server may be Anthropic's API, which wants its version too.
    private static func inAPIKeyHeader(_ url: URL, key: String) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 12)
        KeyedRedirectGuard.setKey(key.trimmingCharacters(in: .whitespacesAndNewlines), header: ServerAPI.messagesKeyHeader, on: &request)
        for (name, value) in AnthropicAdapter.headers() { request.setValue(value, forHTTPHeaderField: name) }
        request.httpShouldHandleCookies = false
        KeyedRedirectGuard.keepToOrigin(&request)
        return request
    }

    /// What the list says to a request with no key, after it answered the same one with the key.
    private enum Keyless { case open, refused, nothing }

    /// Any 4xx refuses it (Google's is a 404, seen 2026-12-27): only the key was missing. Not 408 and 429, which are about
    /// time and traffic, and never a 5xx, a redirect or no answer.
    private static func keylessAnswer(_ request: URLRequest, http: any HTTPClient) async -> Keyless {
        guard let (status, _) = await answer(request, http: http, deadline: BoundedAnswer.deadline) else { return .nothing }
        switch status {
        case 200..<300: return .open
        case 408, 429: return .nothing
        case 400..<500: return .refused
        default: return .nothing
        }
    }

    private static func withoutKey(_ asked: URLRequest) -> URLRequest {
        var keyless = URLRequest(url: asked.url!, timeoutInterval: 12)
        if let version = asked.value(forHTTPHeaderField: "anthropic-version") {
            keyless.setValue(version, forHTTPHeaderField: "anthropic-version")
        }
        keyless.httpShouldHandleCookies = false
        // Never followed: with no key on it nothing else holds it to this host, and the server picks where it goes.
        KeyedRedirectGuard.keepToOrigin(&keyless, followsNone: true)
        return keyless
    }

    /// `sendPathRequest` beside the open list that took the key, with the key in the same header.
    private static func openListVerdict(_ list: URLRequest, key: String, header: String?, path: String,
                                        http: any HTTPClient) async -> Verdict {
        var parts = list.url.flatMap { URLComponents(url: $0.deletingLastPathComponent(), resolvingAgainstBaseURL: false) }
        parts?.query = nil
        guard let base = parts?.url else { return .unchecked }
        guard let send = sendPathRequest(endpoint: base.appendingPathComponent(path).absoluteString, key: key, authHeaderName: header) else { return .unchecked }
        return await checkSendPath(send, key: key, http: http) == .rejected ? .rejected : .unchecked
    }

    /// Google answers 400 to a key it refuses, and of its newer AQ. format in words that don't mention a key. A list
    /// request holds nothing else to refuse, so a 400 from it reads as a 401 and the row says so plainly.
    private struct GoogleRefusal: HTTPClient {
        let http: any HTTPClient
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let (body, response) = try await http.data(for: request)
            guard let url = request.url, url.host == "generativelanguage.googleapis.com",
                  (response as? HTTPURLResponse)?.statusCode == 400,
                  let refused = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil) else { return (body, response) }
            return (body, refused)
        }
    }

    /// The request for this setup, or nil when no check can say a key is wrong (save as before, no notice).
    /// Never point near.ai at /models or add an NVIDIA check: both answer 200 to any key (probed 2026-11-26).
    /// `wire` is the setup's (`Provider.wireFormat`): a Messages host other than near.ai and OpenRouter, whose own key
    /// checks stay, is asked as the transport asks it, with x-api-key and never Bearer. near.ai on /v1/messages gets
    /// `nearMessagesRequest`, never the attestation report (a non-TEE model answers that with a provider error).
    /// Every check is held to its own scheme, host and port on a redirect (`KeyedRedirectGuard.keepToOrigin`).
    static func request(host: String?, base: URL, model: String, key: String, authHeaderName: String?,
                        wire: Provider.WireFormat = .openAIChat) -> URLRequest? {
        guard var request = unkeptRequest(host: host, base: base, model: model, key: key, authHeaderName: authHeaderName,
                                          wire: wire) else { return nil }
        // Never a cookie: the server would know this phone again on the keyless ask and on every later request.
        request.httpShouldHandleCookies = false
        KeyedRedirectGuard.keepToOrigin(&request)
        return request
    }

    private static func unkeptRequest(host: String?, base: URL, model: String, key: String, authHeaderName: String?,
                                      wire: Provider.WireFormat) -> URLRequest? {
        guard let key = KeyEntry.usable(key, at: base) else { return nil }
        let url: URL
        if Provider.isAnthropicHost(host) {
            return messagesListRequest(base: base, key: key)
        } else if Provider.isNearAIHost(host) {
            if wire == .anthropicMessages { return nearMessagesRequest(base: base, key: key) }
            url = nearAttestationReportURL(base: base, model: model)
        } else if OpenRouterAdapter.handles(host: host) {
            url = URL(string: ProviderKeyValidator.openRouterAuthKeyURL)!
        } else if NVIDIAAdapter.handles(host: host) {
            return nil
        } else if wire == .anthropicMessages {
            return messagesListRequest(base: base, key: key)
        } else {
            url = base.appendingPathComponent("models")
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        let header = authHeaderName?.trimmingCharacters(in: .whitespaces)
        if let header, !header.isEmpty, !Provider.isNearAIHost(host), !OpenRouterAdapter.handles(host: host) {
            KeyedRedirectGuard.setCredential(key, header: header, on: &request)
        } else {
            KeyedRedirectGuard.setBearer(key, on: &request)
        }
        return request
    }

    /// The list a Messages key reads, sent exactly as the catalogue sends it. Never Authorization: Bearer.
    private static func messagesListRequest(base: URL, key: String) -> URLRequest {
        var request = URLRequest(url: AnthropicAdapter.pageURL(baseURL: base, after: nil), timeoutInterval: 12)
        KeyedRedirectGuard.setKey(key, header: "x-api-key", on: &request)
        for (name, value) in AnthropicAdapter.headers() { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// near.ai's /v1/messages with body `{}` and the setup's own x-api-key (D3, the maintainer's call,
    /// 2026-12-18). No model and no messages, so nothing is billed. Never Bearer; never follows a redirect
    /// (KeyedRedirectGuard). Read by `nearMessagesVerdict`, never by `verdict`.
    static func nearMessagesRequest(base: URL, key: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(AnthropicMessagesRequest.path), timeoutInterval: 12)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        for (name, value) in AnthropicMessagesRequest.headers(apiKey: key) { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// 3b: a custom server whose model list is open to anyone takes any key, so a wrong one said "connected" and
    /// the first send met a 401. After the list accepted a typed key, the form POSTs `{}` once to the setup's own send
    /// address (`savedEndpoint`) with the headers a send carries, following no redirect. No model and no messages, so
    /// nothing is generated or billed. Never for a known provider (AddEditProviderModel.saveChecked decides that).
    static func sendPathRequest(endpoint: String, key: String, authHeaderName: String?) -> URLRequest? {
        guard let url = URL(string: endpoint), url.scheme != nil, url.host != nil, let key = KeyEntry.usable(key, at: url) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let header = authHeaderName?.trimmingCharacters(in: .whitespaces) ?? ""
        if Provider(name: "", endpoint: endpoint, model: "").wireFormat == .anthropicMessages {
            for (name, value) in AnthropicMessagesRequest.headers(apiKey: key, to: url) where name != "content-type" {
                request.setValue(value, forHTTPHeaderField: name)
            }
        } else if !header.isEmpty {
            KeyedRedirectGuard.setCredential(key, header: header, on: &request)
        } else {
            KeyedRedirectGuard.setBearer(key, on: &request)
        }
        request.httpShouldHandleCookies = false
        KeyedRedirectGuard.keepToOrigin(&request, followsNone: true)
        return request
    }

    /// 401, or a 400/403/422 whose body names the key as wrong: refused. Any other 400/422 is past auth: taken. Any
    /// other 403 (a firewall, no permission) is unchecked: never "connected", never a refusal the user can't save past.
    /// Anything else (a 404, a 5xx, a 3xx, offline) says nothing new: nil, and the list's answer stands.
    static func sendPathVerdict(status: Int, body: Data) -> Verdict? {
        // Asked as a 400: `failureKind` reads the body there, and takes a 403 for the key's whatever it says.
        let blamesKey = EndpointModelCatalog.failureKind(forStatus: 400, body: body) == .unauthorized
        switch status {
        case 401: return .rejected
        case 400, 422: return blamesKey ? .rejected : .accepted
        case 403: return blamesKey ? .rejected : .unchecked
        default: return nil
        }
    }

    /// Never log the request: its headers carry the key. A UI test's fake key is answered here too, with no request.
    static func checkSendPath(_ request: URLRequest, key: String, http: any HTTPClient,
                              arguments: [String] = ProcessInfo.processInfo.arguments) async -> Verdict? {
        if let planned = uiTestVerdict(key, arguments: arguments) { return planned }
        guard let (status, body) = await answer(request, http: http, deadline: BoundedAnswer.deadline) else { return nil }
        return sendPathVerdict(status: status, body: body)
    }

    static func isNearMessagesProbe(_ request: URLRequest) -> Bool {
        request.httpMethod == "POST" && Provider.isNearAIHost(request.url?.host)
            && request.url?.lastPathComponent == AnthropicMessagesRequest.path
    }

    /// 401/403: the key is rejected. 400 ("missing field model") is past auth: accepted. Anything else (5xx, a 2xx
    /// nobody expects, 402, 429) says nothing about the key. Never read 400 as accepted for any other request.
    static func nearMessagesVerdict(status: Int) -> Verdict {
        switch status {
        case 401, 403: .rejected
        case 400: .accepted
        default: .unchecked
        }
    }

    /// The gateway report the session's model leg asks for (model, ed25519, a fresh nonce): served only to a real key.
    static func nearAttestationReportURL(base: URL, model: String) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("attestation/report"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "signing_algo", value: "ed25519"),
                     URLQueryItem(name: "nonce", value: AttestationService.randomNonce())]
        let model = model.trimmingCharacters(in: .whitespaces)
        if !model.isEmpty { items.insert(URLQueryItem(name: "model", value: model), at: 0) }
        c.queryItems = items
        return c.url!
    }

    /// 401/403 and xAI's 400 "incorrect api key" reject; 2xx accepts; 402 is a real key with no credit; anything
    /// else says nothing about the key.
    static func verdict(status: Int, body: Data) -> Verdict {
        switch EndpointModelCatalog.failureKind(forStatus: status, body: body, sentKey: true) {
        case nil: .accepted
        case .paymentRequired?: .noCredit
        case .unauthorized?: .rejected
        default: .unchecked
        }
    }

    /// `verdict`, but a yes needs the provider's own answer in it: a café's sign-in page is a 200 too, and an empty list came
    /// from nobody who knows the account (2026-12-27: "key works"). near.ai's report comes only through a verified gateway.
    private static func verdict(_ request: URLRequest, status: Int, body: Data) -> Verdict {
        let said = verdict(status: status, body: body)
        guard said == .accepted, !KeyCheckHTTP.isNearReport(request) else { return said }
        let json = try? JSONSerialization.jsonObject(with: body)
        let object = json as? [String: Any]
        guard request.url?.lastPathComponent == "models" else { return object == nil ? .unchecked : .accepted }
        let rows = json as? [Any] ?? object?["data"] as? [Any] ?? object?["models"] as? [Any] ?? []
        return rows.isEmpty ? .unchecked : .accepted
    }

    /// Never log the request: its headers carry the key. Never wait past `deadline`: the page can't save while a row
    /// is still being checked.
    static func check(_ request: URLRequest, http: any HTTPClient, deadline: Duration = BoundedAnswer.deadline) async -> Verdict {
        guard let (status, body) = await answer(request, http: http, deadline: deadline) else { return .unchecked }
        return isNearMessagesProbe(request) ? nearMessagesVerdict(status: status) : verdict(request, status: status, body: body)
    }

    private static func answer(_ request: URLRequest, http: any HTTPClient, deadline: Duration) async -> (status: Int, body: Data)? {
        await BoundedAnswer.within(deadline) { () -> (status: Int, body: Data)? in
            guard let (body, response) = try? await http.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
            return (status, body)
        }
    }
}
