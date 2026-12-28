//
//  E2EEV4LiveTests.swift
//  teemoonTests
//
//  The v4 go/no-go probe: one sealed JSON request and one sealed streaming request to near.ai's gateway, both replies
//  opened by E2EEV4 (salt pinned, chunk_seq in order, encrypted_end count matching the frames). A PAID run: skipped
//  unless TEEMOON_LIVE=1, run only through tools/live_smoke.sh. The key is the host file ~/.NEAR_AI_API_KEY; never print
//  it, a request body or the session secret.
//

import Foundation
import Testing
import ModelBackend
@testable import teemoon

@Suite("E2EE v4 live probe (near.ai, paid)", .serialized, .enabled(if: liveKeysAllowed, "live: spends real keys; set TEEMOON_LIVE=1 (TEST_RUNNER_TEEMOON_LIVE=1)"))
struct E2EEV4LiveTests {

    /// The canonical id behind the near.ai smoke's `deepseek-ai/DeepSeek-V4-Flash` (2026-12-04 its attestation names this
    /// model). v4 refuses aliases at the gateway: never put an alias id here.
    static let model = "deepseek-ai/DeepSeek-V4.1-Flash-1017"
    static let prompt = "Reply with exactly one word: pong"

    @Test func oneJSONAndOneStreamingV4RequestOpen() async throws {
        let apiKey = try #require(hostHomeFile(".NEAR_AI_API_KEY"), "TEEMOON_LIVE=1 but no ~/.NEAR_AI_API_KEY")
        var provider = Provider.nearAI
        provider.model = Self.model
        let baseURL = try #require(provider.openAIBaseURL)
        let record = try await AttestationService.fetch(baseURL: baseURL, apiKey: apiKey, model: Self.model,
                                                        providerID: provider.id)
        let modelKey = try #require(record.modelEd25519PubKey, "near.ai attested no Ed25519 model key for \(Self.model)")
        print("[e2ee-v4-live] attestation fetched (free GET): model key \(modelKey.hexString.prefix(16))…, model quote verified: \(record.modelQuoteVerification != nil)")
        let peer = try ReferencePeer(modelEd25519PubKey: modelKey)
        let url = baseURL.appendingPathComponent("chat/completions")

        let json = await Self.jsonTurn(url: url, apiKey: apiKey, peer: peer)
        print("[e2ee-v4-live] JSON   | \(json.summary)")
        try? await Task.sleep(for: .seconds(2))
        let stream = await Self.streamTurn(url: url, apiKey: apiKey, peer: peer)
        print("[e2ee-v4-live] STREAM | \(stream.summary)")

        #expect(json.ok, "JSON: \(json.summary)")
        #expect(stream.ok, "stream: \(stream.summary)")
    }

    /// 2026-12-06: one run answers "does every model near.ai serves with E2EE take v4?". The list is the live, keyless
    /// /v1/models; near.ai's own fleet (`owned_by` nearai) minus non-chat models. A model with no attested Ed25519 key is
    /// reported, not probed. Each probed model gets one JSON and one streaming v4 request, named by its attested model.
    @Test func everyE2EEModelNearAIServesAcceptsV4() async throws {
        let apiKey = try #require(hostHomeFile(".NEAR_AI_API_KEY"), "TEEMOON_LIVE=1 but no ~/.NEAR_AI_API_KEY")
        let (listData, _) = try await URLSession.shared.data(from: try #require(URL(string: ProviderKeyValidator.nearAIModelsURL)))
        let list = try #require((try JSONSerialization.jsonObject(with: listData) as? [String: Any])?["data"] as? [[String: Any]])
        let notChat = ["embedding", "reranker", "whisper", "privacy-filter", "flux"]
        var ids: [String] = []
        for m in list {
            guard let id = m["id"] as? String, (m["owned_by"] as? String) == "nearai" else { continue }
            if notChat.contains(where: { id.lowercased().contains($0) }) { print("[e2ee-v4-all] \(id) | not a chat model, skipped"); continue }
            ids.append(id)
        }
        print("[e2ee-v4-all] probing \(ids.count) model(s): \(ids.joined(separator: ", "))")
        var failed: [String] = []
        for id in ids {
            var provider = Provider.nearAI
            provider.model = id
            let baseURL = try #require(provider.openAIBaseURL)
            let record: AttestationRecord
            do {
                record = try await AttestationService.fetch(baseURL: baseURL, apiKey: apiKey, model: id,
                                                            providerID: provider.id)
            } catch {
                print("[e2ee-v4-all] \(id) | attestation failed: \(Self.oneLine(String(describing: error)).prefix(200))")
                failed.append(id); continue
            }
            guard let modelKey = record.modelEd25519PubKey else {
                print("[e2ee-v4-all] \(id) | no attested model key: not an E2EE model, not probed"); continue
            }
            let named = record.attestedModelName ?? id
            let peer = try ReferencePeer(modelEd25519PubKey: modelKey)
            let url = baseURL.appendingPathComponent("chat/completions")
            let json = await Self.jsonTurn(url: url, apiKey: apiKey, peer: peer, model: named)
            print("[e2ee-v4-all] \(id) as \(named) | JSON   | \(json.summary)")
            try? await Task.sleep(for: .seconds(1))
            let stream = await Self.streamTurn(url: url, apiKey: apiKey, peer: peer, model: named)
            print("[e2ee-v4-all] \(id) as \(named) | STREAM | \(stream.summary)")
            if !(json.ok && stream.ok) { failed.append(id) }
        }
        #expect(failed.isEmpty, "v4 refused or unopened for: \(failed)")
    }

    /// The app's own send path (ConfidentialLanguageModel → HTTPTransport), not the codec alone: one glm-5.3-flash turn must
    /// go out sealed as v4, name the attested model, and decrypt to text. The request's sent headers say which version left.
    @Test @MainActor func theAppsSendPathSealsV4() async throws {
        let apiKey = try #require(hostHomeFile(".NEAR_AI_API_KEY"), "TEEMOON_LIVE=1 but no ~/.NEAR_AI_API_KEY")
        var provider = Provider.nearAI
        provider.model = "z-ai/glm-5.3-flash"
        provider.extraParams = ["max_tokens": "512"]
        let baseURL = try #require(provider.openAIBaseURL)
        let record = try await AttestationService.fetch(baseURL: baseURL, apiKey: apiKey, model: provider.model,
                                                        providerID: provider.id)
        try #require(record.modelEd25519PubKey != nil, "near.ai attested no model key for \(provider.model)")
        let results = LockedBox<[RequestResult]>([])
        let callbacks = StreamCallbacks(onSourcesFound: { _ in }, onQueriesFound: { _ in }, onToolExecutionEnded: {},
                                        onSuccess: { r in results.value = results.value + [r] })
        let context = try #require(TEEContext(provider: provider, apiKey: apiKey, attestation: record))
        let model = ConfidentialLanguageModel(provider: provider, apiKey: apiKey, priorMessages: [], context: context, events: callbacks)
        let session = LanguageModelSession(model: model)
        print("LIVE-REQUEST near.ai \(provider.model) e2ee app path")  // counted by tools/live_smoke.sh
        var text = ""
        for try await snapshot in session.streamResponse(to: Self.prompt) { text = snapshot.content }
        await waitFor(timeout: .seconds(20), interval: .milliseconds(250)) { !results.value.isEmpty }
        let result = try #require(results.value.last, "no RequestResult delivered")
        let sent = E2EEVersionCopy.version(sentWith: result.requestHeaders)
        let body = result.requestBodyJSON ?? ""
        print("[e2ee-v4-app] sent X-Encryption-Version=\(sent ?? "none") e2ee=\(result.isE2EEActive) text \(text.count) chars; body names glm-5.3-flash: \(body.contains("glm-5.3-flash"))")
        #expect(result.isE2EEActive, "request went out in plaintext")
        #expect(sent == "4", "the app sent version \(sent ?? "none"), not 4")
        #expect(!text.isEmpty, "the v4 reply opened to nothing")
    }

    static func requestIDs(_ headers: [AnyHashable: Any]) -> String {
        let picked = headers.compactMap { key, value -> String? in
            let name = String(describing: key)
            let lower = name.lowercased()
            guard !lower.contains("auth"), !lower.contains("cookie"), !lower.contains("key") else { return nil }
            guard lower.contains("request") || lower.contains("trace") || lower.contains("cf-ray")
                    || lower.hasSuffix("-id") || lower == "date" else { return nil }
            return "\(lower)=\(value)"
        }.sorted()
        return picked.isEmpty ? "no id header" : picked.joined(separator: " ")
    }

    static func oneLine(_ s: String) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").prefix(400))
    }

    struct Outcome {
        var ok = false
        var parts: [String] = []
        mutating func add(_ s: String) { parts.append(s) }
        var summary: String { (ok ? "OK " : "FAIL ") + parts.joined(separator: " | ") }
    }

    static func request(url: URL, apiKey: String, sealed: E2EEV4SealedRequest) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 120)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        for (k, v) in sealed.headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = sealed.body
        return r
    }

    /// Status, ids and the error's type/code/message from a refusal. Never the request.
    static func describeRefusal(_ status: Int, _ body: Data, _ headers: [AnyHashable: Any], into o: inout Outcome) {
        o.add("HTTP \(status)")
        o.add(Self.requestIDs(headers))
        if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let err = obj["error"] as? [String: Any] {
            o.add("error.type=\(err["type"] ?? "-") error.code=\(err["code"] ?? "-") message=\(Self.oneLine("\(err["message"] ?? "-")").prefix(200))")
        } else {
            o.add("body: \(Self.oneLine(String(decoding: body.prefix(300), as: UTF8.self)))")
        }
    }

    static func usage(_ any: Any?) -> String {
        guard let u = any as? [String: Any] else { return "none" }
        return "prompt=\(u["prompt_tokens"] ?? "-") completion=\(u["completion_tokens"] ?? "-") total=\(u["total_tokens"] ?? "-")"
    }

    static func jsonTurn(url: URL, apiKey: String, peer: ReferencePeer, model: String = E2EEV4LiveTests.model) async -> Outcome {
        var o = Outcome()
        do {
            let sealed = try E2EEV4.sealChat(["model": model, "messages": [["role": "user", "content": prompt]],
                                              "max_tokens": 32, "stream": false], peer: peer)
            print("LIVE-REQUEST near.ai \(model) e2ee-v4 json")  // counted by tools/live_smoke.sh
            let (data, response) = try await URLSession.shared.data(for: request(url: url, apiKey: apiKey, sealed: sealed))
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? -1
            guard status == 200 else {
                describeRefusal(status, data, http?.allHeaderFields ?? [:], into: &o)
                return o
            }
            o.add("HTTP 200")
            o.add(Self.requestIDs(http?.allHeaderFields ?? [:]))
            let outer = try (JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            o.add("outer keys=\(outer.keys.sorted())")
            let blob = (outer["encrypted_response"] as? String).flatMap { try? Data(hexString: $0) }
            do {
                let opened = try E2EEV4.openResponse(outer, session: sealed.session)
                let choice = (opened["choices"] as? [[String: Any]])?.first
                let message = choice?["message"] as? [String: Any]
                let content = (message?["content"] as? String) ?? ""
                let reasoning = (message?["reasoning_content"] as? String ?? message?["reasoning"] as? String) ?? ""
                o.add("opened: yes (frame_kind 1, chunk_seq 0, final)")
                o.add("salt=\(blob.map { $0.prefix(16).hexString } ?? "?") (single frame)")
                o.add("content \(content.count) chars, reasoning \(reasoning.count) chars, finish=\(choice?["finish_reason"] ?? "-")")
                o.add("usage(sealed) \(usage(opened["usage"])); usage(outer) \(usage(outer["usage"]))")
                o.ok = true
            } catch {
                o.add("opened: NO (\(error))")
            }
        } catch {
            o.add("error: \(Self.oneLine(String(describing: error)))")
        }
        return o
    }

    static func streamTurn(url: URL, apiKey: String, peer: ReferencePeer, model: String = E2EEV4LiveTests.model) async -> Outcome {
        var o = Outcome()
        do {
            let sealed = try E2EEV4.sealChat(["model": model, "messages": [["role": "user", "content": prompt]],
                                              "max_tokens": 32, "stream": true,
                                              "stream_options": ["include_usage": true]], peer: peer)
            print("LIVE-REQUEST near.ai \(model) e2ee-v4 stream")  // counted by tools/live_smoke.sh
            let (bytes, response) = try await URLSession.shared.bytes(for: request(url: url, apiKey: apiKey, sealed: sealed))
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? -1
            var raw = Data()
            for try await byte in bytes { raw.append(byte) }
            guard status == 200 else {
                describeRefusal(status, raw, http?.allHeaderFields ?? [:], into: &o)
                return o
            }
            o.add("HTTP 200")
            o.add(Self.requestIDs(http?.allHeaderFields ?? [:]))

            let opener = E2EEV4StreamOpener(session: sealed.session)
            var events = 0, salts = Set<String>(), endCount: UInt64?, done = false, content = 0, reasoning = 0
            var lastUsage: Any?, outerUsage: Any?, failure: String?, eventLines = 0
            for line in String(decoding: raw, as: UTF8.self).components(separatedBy: "\n") {
                if line.hasPrefix("event:") { eventLines += 1; if line.contains("error") { failure = failure ?? "unauthenticated event: error" } }
                guard line.hasPrefix("data:"), failure == nil else { continue }
                var payload = Substring(line.dropFirst(5))
                if payload.first == " " { payload = payload.dropFirst() }
                let text = String(payload)
                if text == "[DONE]" { done = true }
                if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                    for k in ["encrypted_event", "encrypted_end", "encrypted_abort"] {
                        if let h = obj[k] as? String { salts.insert(String(h.prefix(32))) }
                    }
                    if obj["usage"] != nil { outerUsage = obj["usage"] }
                }
                do {
                    switch try opener.open(data: text) {
                    case .event(let chunk)?:
                        events += 1
                        if let u = chunk["usage"], !(u is NSNull) { lastUsage = u }
                        for c in (chunk["choices"] as? [[String: Any]]) ?? [] {
                            let d = c["delta"] as? [String: Any]
                            content += (d?["content"] as? String)?.count ?? 0
                            reasoning += ((d?["reasoning_content"] as? String) ?? (d?["reasoning"] as? String))?.count ?? 0
                        }
                    case .end(let n)?: endCount = n
                    case nil: break
                    }
                } catch {
                    failure = "frame \(events) refused: \(error)"
                }
            }
            if failure == nil { do { try opener.finish() } catch { failure = "finish: \(error)" } }
            o.add("events opened \(events) (chunk_seq 0…\(max(events - 1, 0)) in order: \(failure == nil ? "yes" : "no"))")
            o.add("encrypted_end chunk_count=\(endCount.map(String.init) ?? "none") vs frames \(events): \(endCount == UInt64(events) ? "match" : "MISMATCH")")
            o.add("salt pinned: \(opener.pinnedSalt != nil && salts.count == 1 ? "yes, 1 salt over \(events + (endCount == nil ? 0 : 1)) frames" : "NO (\(salts.count) salts)")")
            o.add("[DONE] after end: \(done)")
            o.add("event: lines \(eventLines)")
            o.add("content \(content) chars, reasoning \(reasoning) chars")
            o.add("usage(sealed) \(usage(lastUsage)); usage(outer) \(usage(outerUsage))")
            if let failure { o.add("refused: \(failure)") }
            o.ok = failure == nil && endCount == UInt64(events) && events > 0 && salts.count == 1 && done
        } catch {
            o.add("error: \(Self.oneLine(String(describing: error)))")
        }
        return o
    }
}
