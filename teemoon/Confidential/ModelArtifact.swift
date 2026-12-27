//
//  ModelArtifact.swift
//  teemoon
//
//  The pinned model artifact, parsed from the hash-verified model-layer compose
//  YAML (the inner `*.yaml` the compose-manager launches inside the model
//  enclave). This is the difference between what the app is *told* it's talking
//  to — the served alias, which the provider controls and can misstate — and
//  what is *actually* loaded: a specific HuggingFace repo at an immutable
//  revision, with a real quantization.
//
//  The payoff is drift detection: when the served alias advertises a different
//  quantization than the pinned weights actually are (e.g. served as
//  `…-FP8` while the pinned path is `QuantTrio/GLM-5.1-AWQ`), the alias
//  understates the quantization — honest disclosure the user would otherwise
//  have to read the compose to discover.
//
//  Pure and testable: `parse(fromComposeYAML:servingModel:)` takes text, returns a value.
//

import Foundation

struct ModelArtifact: Equatable, Sendable {
    /// The pinned weights: a HuggingFace repo path, e.g. "QuantTrio/GLM-5.1-AWQ".
    let modelPath: String
    /// The immutable revision the weights are pinned to (HF commit), if given.
    let revision: String?
    /// The alias the provider serves this model under — the string apps see,
    /// e.g. "zai-org/GLM-5.1-FP8". Provider-controlled; may mislead.
    let servedName: String?
    /// Quantization derived from the *pinned model path* (never the alias),
    /// e.g. "AWQ". nil when the path carries no recognizable quant tag.
    let quant: String?

    /// Known quantization tags, matched on token boundaries so "FP8" never
    /// matches inside "FP16". Longer, more specific tokens are listed so a
    /// boundary hit is unambiguous.
    private static let quantTokens: Set<String> = [
        "AWQ", "GPTQ", "GGUF", "EETQ", "MXFP4",
        "FP8", "FP16", "FP4", "BF16",
        "INT8", "INT4", "W4A16", "W8A8", "W4A8",
    ]

    /// The clean model name for display — the pinned path with its vendor
    /// prefix and quant suffix stripped: "QuantTrio/GLM-5.1-AWQ" → "GLM-5.1".
    var baseModelName: String {
        let afterSlash = modelPath.split(separator: "/").last.map(String.init) ?? modelPath
        guard let q = quant else { return afterSlash }
        for sep in ["-", "_"] {
            let suffix = "\(sep)\(q)"
            if afterSlash.uppercased().hasSuffix(suffix.uppercased()) {
                return String(afterSlash.dropLast(suffix.count))
            }
        }
        return afterSlash
    }

    /// The quantization tag the *served alias* implies (may differ from the
    /// real one — that difference is the drift).
    var servedQuant: String? {
        servedName.flatMap { Self.quantTag(in: $0) }
    }

    /// True when the served alias advertises a different quantization than the
    /// pinned weights actually are. Informational, not a failure.
    var quantDrift: Bool {
        guard let quant, let servedQuant else { return false }
        return quant.uppercased() != servedQuant.uppercased()
    }

    /// One-line disclosure of the drift, for display.
    var driftNote: String? {
        guard quantDrift, let quant, let served = servedName else { return nil }
        return "served as `\(served)`, but the pinned weights are `\(modelPath)` (\(quant))."
    }

    // MARK: Parsing

    /// Every model server declared in the compose, each from its own service's command: `--model-path`, `--revision` and
    /// `--served-model-name`, or `vllm serve <repo>`. near.ai runs several models through one reused node via COMBINED composes
    /// (e.g. `dsv4-qwen36-gemma4.yaml`). Never pair a flag with another service's: a download job's `--revision` named the weights.
    static func parseAll(fromComposeYAML yaml: String) -> [ModelArtifact] {
        (ComposeText.file(yaml)?.services ?? []).flatMap(\.launches).map { launch in
            let (modelPath, snapshot) = canonicalRepo(launch.path)
            return ModelArtifact(modelPath: modelPath, revision: launch.revision ?? snapshot, servedName: launch.servedName, quant: quantTag(in: modelPath))
        }
    }

    /// The artifact for the REQUESTED model on a (possibly multi-model) node:
    /// the server whose `--served-model-name` is `requested` — exact first, then
    /// same-vendor to tolerate alias spellings (`z-ai` vs `zai-org`). Falls back
    /// to the first server when nothing matches or `requested` is nil, so it is
    /// never worse than the first.
    static func parse(fromComposeYAML yaml: String, servingModel requested: String? = nil) -> ModelArtifact? {
        let all = parseAll(fromComposeYAML: yaml)
        guard !all.isEmpty else { return nil }
        guard let requested else { return all.first }
        if let exact = all.first(where: {
            $0.servedName?.caseInsensitiveCompare(requested) == .orderedSame
        }) { return exact }
        if let sameVendor = all.first(where: {
            ($0.servedName).map { !NearAIModelCatalog.differentVendor($0, requested) } ?? false
        }) { return sameVendor }
        return all.first
    }

    /// A model server may be pointed at a local Hugging Face cache instead of
    /// a repo id: `…/hub/models--zai-org--GLM-5.3-Flash/snapshots/84c6a6aa…`.
    /// The repo is the `models--<org>--<name>` component and the snapshot is
    /// its revision; the last path component is a commit hash, which is what
    /// the trust ladder named the model by (GLM-5.3 flash, 2026-09-09).
    static func canonicalRepo(_ path: String) -> (repo: String, snapshot: String?) {
        let parts = path.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(where: { $0.hasPrefix("models--") }) else { return (path, nil) }
        let idParts = parts[i].dropFirst("models--".count).components(separatedBy: "--")
        guard idParts.count >= 2 else { return (path, nil) }
        let repo = idParts[0] + "/" + idParts[1...].joined(separator: "--")
        var snapshot: String?
        if let s = parts.firstIndex(of: "snapshots"), s + 1 < parts.count { snapshot = parts[s + 1] }
        return (repo, snapshot)
    }

    /// The recognized quantization tag inside a repo/alias string, matched on
    /// non-alphanumeric boundaries so "FP8" won't match inside "FP16".
    static func quantTag(in s: String) -> String? {
        let parts = Set(
            s.uppercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init))
        // Prefer a deterministic order so multi-tag strings resolve stably.
        return quantTokens.sorted().first { parts.contains($0) }
    }
}

extension ComposeFile.Service {
    /// The model servers its command starts: more than one only in a command that starts several.
    fileprivate var launches: [(path: String, revision: String?, servedName: String?)] {
        let flags = flags
        // A model server declares its weights in one of two forms: `--model-path <repo>` (sglang, older vLLM), or `vllm serve <repo>`.
        var found: [(at: Int, path: String)] = []
        for (i, flag) in flags.enumerated() {
            let next = i + 1 < flags.count ? flags[i + 1] : nil
            if flag == "--model-path", let next { found.append((i, next)) }
            else if flag.hasPrefix("--model-path=") { found.append((i, String(flag.dropFirst("--model-path=".count)))) }
            else if flag == "serve", i > 0, flags[i - 1] == "vllm", let next, !next.hasPrefix("-") { found.append((i, next)) }
        }
        return found.enumerated().map { n, one in
            let own = flags[one.at..<(n + 1 < found.count ? found[n + 1].at : flags.count)]
            return (one.path, Self.value(of: "--revision", in: own), Self.value(of: "--served-model-name", in: own))
        }
    }
}
