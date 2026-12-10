//
//  E2EEV3LiveTests.swift
//  teemoonTests
//
//  docs/E2EE_V3.md "Live check": one sealed v3 request to each near.ai model teemoon can seal to, and its reply must
//  open. A PAID run: skipped unless TEEMOON_E2EE_V3_LIVE=1 (xcodebuild: TEST_RUNNER_TEEMOON_E2EE_V3_LIVE=1). The key is
//  the host file ~/.NEAR_AI_API_KEY, read by `hostHomeFile`; never print it.
//
//  Each v3 turn is paired, seconds later, with a v2 control shaped as 1.1.1 (tf/1.1.1-65) sent it: same model, key,
//  base URL and attested model key. v2 lives only here; the app never sends it. v2 also failing → near.ai outage;
//  only v3 failing → suspect X-Encryption-Version 3 / X-No-Aliasing.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("E2EE v3 live (near.ai, paid)", .serialized, .enabled(if: liveKeysAllowed, "live: spends real keys; set TEEMOON_LIVE=1 (TEST_RUNNER_TEEMOON_LIVE=1)"))
struct E2EEV3LiveTests {

    static var enabled: Bool { ProcessInfo.processInfo.environment["TEEMOON_E2EE_V3_LIVE"] == "1" }

    @Test(.enabled(if: E2EEV3LiveTests.enabled, "paid: set TEEMOON_E2EE_V3_LIVE=1"))
    func everySealableNearAIModelAnswersAV3RequestThatOpens() async throws {
        let apiKey = try #require(hostHomeFile(".NEAR_AI_API_KEY"), "no ~/.NEAR_AI_API_KEY on the host")
        let models = try #require(await NearAIModelCatalog.fetchLive(apiKey: apiKey), "near.ai /v1/models unavailable")
        let sealable = NearAIModelCatalog.encryptedChoices(from: models).map(\.id)
        try #require(!sealable.isEmpty, "near.ai lists no model teemoon can seal to")
        print("[e2ee-v3-live] \(sealable.count) model(s): \(sealable.joined(separator: ", "))")
        print("[e2ee-v3-live] start \(ISO8601DateFormatter().string(from: Date()))")
        var failures: [String] = []
        for id in sealable {
            var provider = Provider.nearAI
            provider.model = id
            provider.extraParams = ["max_tokens": "32"]
            let baseURL = try #require(provider.openAIBaseURL)
            let record: AttestationRecord
            do {
                record = try await AttestationService.fetch(baseURL: baseURL, apiKey: apiKey, model: id,
                                                            providerID: provider.id, gpuNodeURL: nil)
            } catch {
                print("[e2ee-v3-live] ATTEST-FAIL \(id): \(Self.oneLine(String(describing: error)))")
                failures.append("\(id): attestation")
                continue
            }
            guard let modelKey = record.modelEd25519PubKey else {
                print("[e2ee-v3-live] ATTEST-FAIL \(id): no model key")
                failures.append("\(id): no model key")
                continue
            }
            let v3 = await Self.v3Turn(provider: provider, apiKey: apiKey, record: record)
            print("[e2ee-v3-live] v3 \(v3.ok ? "ok  " : "FAIL") \(id) | status \(v3.status) | \(v3.ids) | \(v3.note)")
            if !v3.ok { failures.append("\(id): v3 \(v3.status)") }
            try? await Task.sleep(for: .seconds(2))
            let v2 = await Self.v2Control(baseURL: baseURL, model: id, apiKey: apiKey, modelKey: modelKey)
            print("[e2ee-v3-live] v2 \(v2.ok ? "ok  " : "FAIL") \(id) | status \(v2.status) | \(v2.ids) | \(v2.note)")
        }
        print("[e2ee-v3-live] end \(ISO8601DateFormatter().string(from: Date()))")
        #expect(failures.isEmpty, "\(failures)")
    }

    struct Attempt { var ok: Bool; var status: String; var ids: String; var note: String }

    // MARK: - v3 (the app's path)

    private static func v3Turn(provider: Provider, apiKey: String, record: AttestationRecord) async -> Attempt {
        let tap = MetricsTap()
        let session = URLSession(configuration: .ephemeral, delegate: tap, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let context = TEEContext(provider: provider, apiKey: apiKey, attestation: record),
              context.e2eePeer != nil
        else { return Attempt(ok: false, status: "-", ids: "-", note: "no TEE context / E2EE peer") }
        let transport = HTTPTransport(provider: provider, apiKey: apiKey, teeContext: context, tools: [],
                                      urlSession: session)
        var attempt = Attempt(ok: false, status: "-", ids: "-", note: "")
        do {
            let out = try await transport.runTurn(
                messages: [["role": "user", "content": "Reply with exactly one word: pong"]],
                includeTools: false, onPartialContent: { _ in })
            let version = E2EEVersionCopy.version(sentWith: out.report.requestHeaders) ?? "?"
            let reply = out.content + out.reasoning
            attempt.ok = out.report.isE2EEActive && version == "3" && !reply.isEmpty
            attempt.note = "sealed=\(out.report.isE2EEActive) X-Encryption-Version=\(version) reply=\(reply.count) chars"
        } catch let error as LLMError {
            attempt.note = "\(error.userMessage) body: \(oneLine(error.responseBody ?? "-"))"
        } catch {
            attempt.note = oneLine(String(describing: error))
        }
        await waitFor(timeout: .seconds(3)) { tap.chat != nil }
        if let chat = tap.chat {
            attempt.status = chat.status.map(String.init) ?? "-"
            attempt.ids = requestIDs(chat.headers)
        }
        return attempt
    }

    // MARK: - v2 control, as 1.1.1 sent it (test target only)

    private static func v2Control(baseURL: URL, model: String, apiKey: String, modelKey: Data) async -> Attempt {
        var attempt = Attempt(ok: false, status: "-", ids: "-", note: "")
        do {
            let peer = try E2EEPeer(modelEd25519PubKey: modelKey)
            // tf/1.1.1-65 HTTPTransport.makeBody, with the test's max_tokens extra (numbers → Double), sorted keys.
            let sealedContent = try E2EEEnvelope.seal(plaintext: Data("Reply with exactly one word: pong".utf8),
                                                      recipientPubKey: peer.modelX25519PubKey).hexString
            let body: [String: Any] = [
                "model": model,
                "messages": [["role": "user", "content": sealedContent]],
                "stream": true,
                "stream_options": ["include_usage": true],
                "max_tokens": 32.0,
            ]
            var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"), timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            // tf/1.1.1-65 E2EEPeer.headers.
            let v2Headers = [
                "X-Signing-Algo": "ed25519",
                "X-Client-Pub-Key": peer.clientPubKeyHex,
                "X-Model-Pub-Key": peer.modelPubKeyHex,
                "X-Encryption-Version": "2",
                "X-Encrypt-All-Fields": "true",
            ]
            for (k, v) in v2Headers { request.setValue(v, forHTTPHeaderField: k) }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)

            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let http = response as? HTTPURLResponse
            attempt.status = http.map { String($0.statusCode) } ?? "-"
            attempt.ids = requestIDs(http?.allHeaderFields ?? [:])
            var raw = Data()
            for try await byte in bytes { raw.append(byte) }
            let text = String(decoding: raw, as: UTF8.self)
            guard http?.statusCode == 200 else {
                attempt.note = "body: \(oneLine(text))"
                return attempt
            }
            var reply = "", fields = 0
            func openFields(_ object: [String: Any]) throws {
                for key in ["content", "reasoning_content", "reasoning"] {
                    if let hex = object[key] as? String, !hex.isEmpty { reply += try peer.decrypt(hex); fields += 1 }
                }
            }
            let jsons: [String] = text.contains("data:")
                ? text.components(separatedBy: "\n").compactMap { line in
                    guard line.hasPrefix("data:") else { return nil }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    return payload == "[DONE]" ? nil : payload
                }
                : [text]
            for payload in jsons {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                      let choices = obj["choices"] as? [[String: Any]] else { continue }
                for choice in choices {
                    if let delta = choice["delta"] as? [String: Any] { try openFields(delta) }
                    if let message = choice["message"] as? [String: Any] { try openFields(message) }
                }
            }
            attempt.ok = !reply.isEmpty
            attempt.note = "v2 reply opened: \(fields) field(s), \(reply.count) chars"
        } catch {
            attempt.note = "error: \(oneLine(String(describing: error)))"
        }
        return attempt
    }

    // MARK: - Helpers

    /// Response headers that identify the request. Never one that carries the key.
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

    /// Captures the chat/completions response the transport saw (status and headers), for its request id.
    final class MetricsTap: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var _chat: (status: Int?, headers: [AnyHashable: Any])?
        var chat: (status: Int?, headers: [AnyHashable: Any])? { lock.withLock { _chat } }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let http = metrics.transactionMetrics.last?.response as? HTTPURLResponse ?? task.response as? HTTPURLResponse,
                  http.url?.path.hasSuffix("chat/completions") == true else { return }
            lock.withLock { _chat = (http.statusCode, http.allHeaderFields) }
        }
    }
}
