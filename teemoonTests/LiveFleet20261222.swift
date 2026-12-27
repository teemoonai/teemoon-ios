//
//  LiveFleet20261222.swift
//  teemoonTests
//
//  near.ai's attestation answers as recorded on 2026-12-22, 06:08 to 06:12 UTC (public attestation data, asked without a
//  key), for the replay suites: the gateway's `?model=` answer for each of sixteen models and five direct-host answers
//  (`signing_algo=ed25519`). The same recording Android replays; the files are its fixtures, uncompressed but for the answers.
//
//  - `nearai_live_20261222_answers.json.gz` (gzipped): each answer with its host, the query with its nonce, and the time.
//  - `nearai_live_20261222_recipes.json`: for each of the 85 recipe revisions those answers' action logs name, what a
//    fetch at the pinned commit found that day: the file's sha256 and its service names.
//  - `nearai_live_20261222_recipe_e1a3d558.yaml`, `…_e6cdbfaa.yaml`: the two running revisions of
//    `prod/deepseek-v4.1-flash-1017-vllm-pd4.yaml`, whole (their sha256 starts with the name).
//
//  Trimmed, so an answer here is not byte for byte the one served: `ohttp_key_config`, `ohttp_attestation`, the top-level
//  `event_log`, `info.app_cert`, `compose_manager_attestation.event_log` and `all_attestations` are removed;
//  `nvidia_payload` is cut to its `arch`; a value of 1.5 kB or more that occurs in several answers is stored once under
//  `shared` and put back here. Everything a check hashes or verifies is as served: the quotes, the AMD reports, the
//  measured composes, the boot logs, the action logs.
//
//  Not recorded, so no test settles it: Intel's collateral for these quotes on that day, NVIDIA's answer, the direct
//  hosts' node leg (`signing_algo=ecdsa`) and TLS probe, any direct answer of Kimi K3.1 Pro, Qwen or
//  DeepSeek-V4.1-Flash-1017-abliterated, and GitHub's build attestations.
//

import Foundation
import Testing
@testable import teemoon

enum LiveFleet20261222 {
    /// One recorded answer: `n` is its number in the recording, `at` when it was asked.
    struct Answer: @unchecked Sendable {
        let n: Int
        let host: String
        let query: String
        let at: Date
        let json: [String: Any]

        private func queryValue(_ name: String) -> String? {
            query.split(separator: "&").first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
        /// The nonce its request carried.
        var nonce: String { queryValue("nonce") ?? "" }
        /// The model the gateway was asked for, or the one a direct host says it serves.
        var model: String { queryValue("model")?.removingPercentEncoding ?? json["model_name"] as? String ?? "" }
        var direct: Bool { json["model_attestations"] == nil }
        var list: [[String: Any]] { json["model_attestations"] as? [[String: Any]] ?? [] }
        /// The sealed key: the first listed entry's, or a direct answer's own.
        var key: Data {
            get throws { try Data(hexString: try #require((direct ? json : list.first)?["signing_public_key"] as? String)) }
        }
        var body: Data { get throws { try JSONSerialization.data(withJSONObject: json) } }

        /// The list as the fetch checks it, at the nonce it was asked with unless another is given.
        func listed(nonce: String? = nil) throws -> ModelCandidates.Listed {
            try #require(ModelCandidates.enclaves(body: try body, nonce: nonce ?? self.nonce, sealedKey: try key))
        }
    }

    struct Recipe: Sendable {
        let sha256: String
        let services: [String]
    }

    private struct Recording: @unchecked Sendable {
        let answers: [Answer]
        let recipes: [String: Recipe]
    }

    private static let recording: Recording = {
        do { return try load() } catch { fatalError("nearai_live_20261222 fixtures: \(error)") }
    }()

    private static func load() throws -> Recording {
        let root = try #require(try JSONSerialization.jsonObject(with: TestFixture.gunzipped("nearai_live_20261222_answers.json.gz")) as? [String: Any])
        let shared = try #require(root["shared"] as? [String: Any])
        let time = ISO8601DateFormatter()
        var answers: [Answer] = []
        for (n, value) in try #require(root["answers"] as? [String: Any]) {
            let o = try #require(value as? [String: Any])
            let asked = try #require(o["time_utc"] as? String)
            let body = try #require(o["body"])
            answers.append(Answer(n: try #require(Int(n)), host: try #require(o["host"] as? String),
                                  query: try #require(o["query"] as? String),
                                  at: try #require(time.date(from: asked)),
                                  json: try #require(whole(body, shared) as? [String: Any])))
        }
        var recipes: [String: Recipe] = [:]
        let rows = try #require(try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_20261222_recipes.json")) as? [[String: Any]])
        for row in rows {
            let commit = try #require(row["commit"] as? String)
            let file = try #require(row["file"] as? String)
            let key = "\(commit)/\(file)"
            recipes[key] = Recipe(sha256: try #require(row["sha256"] as? String), services: try #require(row["services"] as? [String]))
        }
        return Recording(answers: answers.sorted { $0.n < $1.n }, recipes: recipes)
    }

    /// A value stored once is put back where it stood.
    private static func whole(_ value: Any, _ shared: [String: Any]) -> Any {
        if let object = value as? [String: Any] {
            if object.count == 1, let name = object["$shared"] as? String, let stored = shared[name] { return whole(stored, shared) }
            return object.mapValues { whole($0, shared) }
        }
        if let array = value as? [Any] { return array.map { whole($0, shared) } }
        return value
    }

    static var answers: [Answer] { recording.answers }
    static var lists: [Answer] { answers.filter { !$0.direct } }
    static var directs: [Answer] { answers.filter(\.direct) }
    static func answer(_ n: Int) throws -> Answer { try #require(answers.first { $0.n == n }) }
    static func list(for model: String) throws -> Answer { try #require(lists.first { $0.model == model }) }
    /// What a fetch of each recipe revision found on 2026-12-22, by "commit/file".
    static var recipes: [String: Recipe] { recording.recipes }

    /// A recipe revision kept whole, by the first eight of its sha256.
    static func recipeBody(_ sha8: String) throws -> Data { try TestFixture.data("nearai_live_20261222_recipe_\(sha8).yaml") }

    static let sevSNPModels = ["deepseek-ai/DeepSeek-V4.1-Flash-1214", "deepseek-ai/DeepSeek-V4.1-Flash-1214-abliterated",
                               "moonshotai/kimi-k3.1-pro", "moonshotai/kimi-k3.1-pro-abliterated"]

    /// The instances each model's list named, by the first eight of the id.
    static let listedInstances: [String: [String]] = [
        "deepseek-ai/DeepSeek-V4.1-Flash-1214": ["1ca6cfae", "1c610454"],
        "deepseek-ai/DeepSeek-V4.1-Flash-1214-abliterated": ["1ca6cfae", "1c610454"],
        "moonshotai/kimi-k3.1-pro": ["13cd2e59", "ed386204"],
        "moonshotai/kimi-k3.1-pro-abliterated": ["13cd2e59", "ed386204"],
        "deepseek-ai/DeepSeek-V4.1-Flash-1017": ["a7b85a92", "7bb9af0a"],
        "deepseek-ai/DeepSeek-V4.1-Flash-1017-abliterated": ["a7b85a92", "7bb9af0a"],
        "z-ai/glm-5.3-flash": ["19aea169", "a8a25faa"],   // its own machine, then the shared one
        "Qwen/Qwen3.8-27B": ["a8a25faa", "0e37e762"],
        "Qwen/Qwen3.8-27B-abliterated": ["a8a25faa", "0e37e762"],
        "Qwen/Qwen3.6-35B-A3B-FP8": ["a8a25faa"],
        "Qwen/Qwen3-VL-30B-A3B-Instruct": ["a8a25faa"],
        "Qwen/Qwen3-Embedding-0.6B": ["a8a25faa"],
        "Qwen/Qwen3-Reranker-0.6B": ["a8a25faa"],
        "black-forest-labs/FLUX.2-klein-4B": ["a8a25faa"],
        "openai/whisper-large-v3": ["a8a25faa"],
        "openai/privacy-filter": ["a8a25faa"],
    ]

    /// An entry's action log; nil for a guest that serves none (SEV-SNP).
    static func actions(_ entry: [String: Any]) -> [[String: Any]]? {
        (entry["compose_manager_attestation"] as? [String: Any])?["actions"] as? [[String: Any]]
    }

    /// The service names of every revision `TrustScope.running` would fetch for this log, as that day's fetch found
    /// them: a revision whose pinned hash is not the fetched file's names nothing.
    static func names(for actions: [[String: Any]]) -> [ActionLogReading.Source: [String]] {
        var out: [ActionLogReading.Source: [String]] = [:]
        for source in Set(ActionLogReading.wholeFileSources(actions: actions) + ActionLogReading.upRevisionSources(actions: actions)) {
            guard let recipe = recipes["\(source.commit)/\(source.file)"],
                  source.fileSHA256.isEmpty || source.fileSHA256 == recipe.sha256 else { continue }
            out[source] = recipe.services
        }
        return out
    }

    /// (c) for one listed entry from the recorded fetches, with no network: the rows as `TrustScope.running` builds them
    /// for a listed enclave (no file bodies, so no chat path).
    static func running(_ entry: [String: Any], bound: Bool = true) -> (rows: [TrustScope.RunningRow], names: [ActionLogReading.Source: [String]]) {
        guard let actions = actions(entry) else { return ([], [:]) }
        let names = names(for: actions)
        let services = ActionLogReading.runningServices(actions: actions) { names[$0] }
        let (rows, _) = TrustScope.runningSection(actions: actions, services: services, names: names, texts: [:],
                                                  outcomes: services.map { ($0.source, RunningPairCheck.Outcome.verified) },
                                                  model: entry["model_name"] as? String, host: nil, bound: bound)
        return (rows, names)
    }

    /// A pair check whose GitHub serves the two recipe revisions kept whole, and 404 for anything else.
    static func recordedPairs() -> RunningPairCheck {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordedRecipes.self]
        return RunningPairCheck(session: URLSession(configuration: config),
                                defaults: UserDefaults(suiteName: "live-fleet-20261222-\(UUID().uuidString)")!)
    }

    /// Intel's collateral for these quotes was not recorded: the verdict is given.
    static let intelUpToDate = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
}

/// raw.githubusercontent.com for the recorded day: the two whole revisions of the 1017 recipe at their commits.
private final class RecordedRecipes: URLProtocol, @unchecked Sendable {
    static let file = "prod/deepseek-v4.1-flash-1017-vllm-pd4.yaml"
    static let commits = ["c3a26e27002382372367563766c0b45414bcb525": "e1a3d558", "9a35b9fb514e09ecb3a39ec3820f11a8d447b4a1": "e6cdbfaa"]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let sha8 = Self.commits.first { url.path == "/\(RunningPairCheck.repo)/\($0.key)/\(Self.file)" }?.value
        let body = url.host == "raw.githubusercontent.com" ? sha8.flatMap { try? LiveFleet20261222.recipeBody($0) } : nil
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
