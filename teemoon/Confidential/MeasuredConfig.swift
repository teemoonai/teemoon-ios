//
//  MeasuredConfig.swift
//  teemoon
//
//  The measured-configuration panel for each plaintext-touching image: the
//  safety-relevant launch flags / env, live-parsed from the hash-verified
//  INNER model-layer compose (the document compose-manager actually launched;
//  its SHA256 equals the attested `file_sha256` from the compose-manager
//  action log). Per the audit's principle that "sight is context, not a
//  finding", the payload here is what the measured config *forbids*.
//
//  Copy rules (from the plaintext-surfacing audit):
//  • never "can't log" — sglang exposes an unauthenticated
//    /configure_logging endpoint, so "can't" would be false. The true claim
//    is "not configured to log — and the operator can't reconfigure it
//    without a measurement change or a signed action-log trace."
//  • the binding is "pinned by the attested action log and hash-checked" —
//    NOT a hardware measurement (mr_config measures the outer harness
//    compose; the inner document is bound via the compose-manager action
//    log, which teemoon verifies by hash).
//
//  Every line renders only what was actually parsed: a "holds" line requires
//  the flag's absence to be established in a recognized service block, and
//  anything found instead is named literally. Pure and testable.
//
//  TODO(digest-gated audit links): cross-check the measured config against
//  published per-component proxy/sglang source audits once available, gated by
//  an audited commit/digest map. The seam is `Line.links` (populated only with
//  the compose YAML link today — do not fabricate audit URLs).
//

import Foundation

struct MeasuredConfig: Equatable, Sendable {

    /// One parsed fact about the toucher's measured configuration.
    struct Line: Equatable, Sendable, Identifiable {
        enum State: Equatable, Sendable {
            /// The safety property holds as configured — soft verified tint.
            case holds
            /// Something is present that the reader should see named.
            case attention
        }
        let id: String
        let state: State
        let title: String
        /// Sentence with backtick-marked literal tokens (renders via proofText).
        let detail: String
        var links: [RunLink] = []
    }

    let lines: [Line]

    // MARK: Pinned copy (tested — the two rules the design fixes)

    /// The operator-reconfiguration qualifier. Never "can't log": the honest
    /// claim is about configuration + the cost of changing it.
    static let reconfigureQualifier =
        "not configured to log — and the operator can't reconfigure it without a measurement change or a signed action-log trace."

    /// How the parsed document is bound. Deliberately not "hardware-measured":
    /// the CPU's measurement covers the outer harness compose only.
    static let bindingNote =
        "parsed live from the inner compose — pinned by the attested action log and hash-checked on this device. the CPU's boot measurement alone does not cover this file."

    // MARK: Building the panel

    /// The measured configuration for one toucher role, parsed from the
    /// hash-verified inner compose. `yamlLink` (the compose YAML at the
    /// attested commit, built by the caller's existing RunLink machinery) is
    /// attached to the engine's logging line so the reader can check the
    /// flags themselves. nil when the compose has no block matching the role
    /// — the panel simply doesn't render rather than claiming anything.
    static func forRole(_ role: PlaintextExposure.Role,
                        innerComposeYAML yaml: String, model: String? = nil,
                        yamlLink: RunLink? = nil) -> MeasuredConfig? {
        switch role {
        case .modelServer:    return engineConfig(innerComposeYAML: yaml, model: model, yamlLink: yamlLink)
        case .e2eeTerminator: return proxyConfig(innerComposeYAML: yaml, model: model)
        }
    }

    /// Those of `services` that may answer for `model`: all but the ones that name another. When none names it, all of them:
    /// near.ai may spell an id in another way. Never the first one: a service that only mentions an engine may stand before it.
    private static func asked(_ services: [ComposeFile.Service], _ model: String?, name: (ComposeFile.Service) -> String?) -> [ComposeFile.Service] {
        func isAsked(_ s: ComposeFile.Service) -> Bool? { s.start.isRead ? name(s).map { $0.caseInsensitiveCompare(model ?? "") == .orderedSame } : nil }
        return services.contains { isAsked($0) == true } ? services.filter { isAsked($0) ?? true } : services
    }

    /// One panel for several services: a property holds when it holds in each.
    private static func together(_ panels: [[Line]]) -> MeasuredConfig? {
        guard let first = panels.first else { return nil }
        return MeasuredConfig(lines: first.indices.map { i in panels.first { $0[i].state == .attention }?[i] ?? first[i] })
    }

    /// sglang: request logging off, no crash/disk-dump flags, weights pinned.
    static func engineConfig(innerComposeYAML inner: String, model: String? = nil, yamlLink: RunLink? = nil) -> MeasuredConfig? {
        let engines = ComposeText.file(inner)?.services.filter(\.isModelServer) ?? []
        return together(asked(engines, model, name: \.servedModel).map { engineLines($0.start, yamlLink) })
    }

    private static func engineLines(_ start: ComposeFile.Service.Start, _ yamlLink: RunLink?) -> [Line] {
        let flags = start.flags
        /// Never "holds" of a command that isn't known whole.
        func open(_ id: String, _ title: String, _ what: String) -> Line {
            Line(id: id, state: .attention, title: title, detail: "part of the launch command comes from a value this compose doesn't show — teemoon can't say \(what).", links: id == "logging" ? yamlLink.map { [$0] } ?? [] : [])
        }
        func value(of flag: String) -> String? { ComposeFile.Service.value(of: flag, in: flags) }
        var lines: [Line] = []

        // Request logging. `--log-requests` must be matched as an exact flag —
        // `--log-requests-level` shares the prefix and means something else.
        let logRequestsOn = flags.contains { $0 == "--log-requests" || $0.hasPrefix("--log-requests=") }
        let level = value(of: "--log-requests-level")
        if !start.isRead && !logRequestsOn && (level == nil || level == "0") {
            lines.append(open("logging", "request logging not known", "whether requests are logged"))
        } else if !logRequestsOn && (level == nil || level == "0") {
            let evidence = level == "0"
                ? "`--log-requests` absent, `--log-requests-level 0` (the minimum)"
                : "`--log-requests` absent"
            lines.append(Line(
                id: "logging", state: .holds,
                title: "request logging off",
                detail: "\(evidence) — \(reconfigureQualifier)",
                links: yamlLink.map { [$0] } ?? []))
        } else {
            let found = ([logRequestsOn ? "--log-requests" : nil,
                          level.map { "--log-requests-level \($0)" }]
                .compactMap { $0 }).joined(separator: ", ")
            lines.append(Line(
                id: "logging", state: .attention,
                title: "request-logging flags present",
                detail: "the launch command carries `\(found)` — request logging is configured on.",
                links: yamlLink.map { [$0] } ?? []))
        }

        // Crash / disk dump flags — named literally when present.
        let dumpFlags = flags.filter { t in
            guard t.hasPrefix("--") else { return false }
            let l = t.lowercased()
            return l.contains("dump") || l.contains("crash")
        }
        if !start.isRead && dumpFlags.isEmpty {
            lines.append(open("dumps", "dump flags not known", "whether requests or crash state are written to disk"))
        } else if dumpFlags.isEmpty {
            lines.append(Line(
                id: "dumps", state: .holds,
                title: "no crash or disk-dump flags",
                detail: "no launch flag writes requests or crash state to disk (`dump`/`crash` flags absent from the command)."))
        } else {
            lines.append(Line(
                id: "dumps", state: .attention,
                title: "dump flags present",
                detail: "the launch command carries `\(dumpFlags.joined(separator: " "))`."))
        }

        // Weights pinned to an immutable revision.
        if !start.isRead {
            lines.append(open("revision", "weights pin not known", "which weights are loaded"))
        } else if let rev = value(of: "--revision") {
            lines.append(Line(
                id: "revision", state: .holds,
                title: "weights pinned to an immutable revision",
                detail: "`--revision \(rev.prefix(12))…` — the exact weight files are fixed; a swapped model is a different document hash."))
        } else {
            lines.append(Line(
                id: "revision", state: .attention,
                title: "weights not revision-pinned",
                detail: "the launch command carries no `--revision` — the model path could serve moving weights."))
        }

        return lines
    }

    /// vllm-proxy-rs: OHTTP on — E2EE terminates here, by literal env.
    static func proxyConfig(innerComposeYAML inner: String, model: String? = nil) -> MeasuredConfig? {
        let proxies = ComposeText.file(inner)?.services.filter(\.isTerminator) ?? []
        return together(asked(proxies, model, name: \.modelName).map(proxyLines))
    }

    private static func proxyLines(_ service: ComposeFile.Service) -> [Line] {
        // As written: a default the operator can override is no literal.
        let ohttp = service.variable("OHTTP_ENABLED").flatMap { $0 }?.raw
        var lines: [Line] = []
        if ohttp?.lowercased() == "true" {
            lines.append(Line(
                id: "ohttp", state: .holds,
                title: "end-to-end encryption terminates here",
                detail: "`OHTTP_ENABLED=true` is literal in this compose — your sealed request is decrypted only inside this service, next to the model."))
        } else if let ohttp {
            lines.append(Line(
                id: "ohttp", state: .attention,
                title: "OHTTP not enabled",
                detail: "this block sets `OHTTP_ENABLED=\(ohttp)` — the E2EE terminator role isn't backed by this value."))
        } else {
            // Terminator signal came from TLS_CERT only; say what's known.
            lines.append(Line(
                id: "ohttp", state: .attention,
                title: "OHTTP flag not found",
                detail: "this block terminates TLS but sets no `OHTTP_ENABLED` — the E2EE claim rests on the key-binding check above, not this compose."))
        }
        return lines
    }

    // MARK: Group-level invariant — allowed_envs (outer measured compose)

    /// Env names the operator can set without a new measurement: the outer app_compose's own `allowed_envs`, read as dstack reads it.
    /// Never taken from the text: another key can hold the first "allowed_envs", and a name can be written with an escape.
    /// nil when it names none, or when its Compose file isn't read — no claim then.
    static func allowedEnvs(inOuterManifest text: String) -> [String]? {
        guard let manifest = try? StrictJSON.manifest(text), manifest["docker_compose_file"] == nil || ComposeText.refusal(text) == nil,
              case .array(let names)? = manifest["allowed_envs"] else { return nil }
        let texts = names.compactMap(\.text)
        return texts.count == names.count ? texts : nil
    }

    /// The allowed envs that look like logging/debug switches — the invariant
    /// is that this comes back empty.
    static func loggingSuspects(inAllowedEnvs envs: [String]) -> [String] {
        envs.filter { name in
            let u = name.uppercased()
            return ["LOG", "DEBUG", "TRACE", "DUMP", "VERBOSE"].contains { u.contains($0) }
        }
    }

    /// The group-level caption for the model enclave: whether any operator-
    /// settable env (no measurement change needed) is a logging/debug switch.
    /// nil when the outer manifest exposes no allowed_envs to check — teemoon
    /// then makes no claim.
    static func allowedEnvsCaption(outerManifest: String) -> String? {
        guard let envs = allowedEnvs(inOuterManifest: outerManifest) else { return nil }
        let suspects = loggingSuspects(inAllowedEnvs: envs)
        if suspects.isEmpty {
            return "none of the \(envs.count) operator-settable env vars (`allowed_envs`, outer measured compose) is a logging or debug switch — every log knob in the launch config is a literal the operator can't reach without a new measurement or a signed action-log trace."
                + (StartScript.runs(in: outerManifest) ? " \(StartScriptCopy.notCovered)" : "")
        }
        return "operator-settable env vars include \(suspects.map { "`\($0)`" }.joined(separator: ", ")) — a logging/debug-shaped switch reachable without a measurement change."
    }

    // MARK: Egress (disclosed limit)

    /// Whether the compose shows NO network-layer egress confinement: no
    /// `internal: true` network anywhere in the document. true = the absence
    /// is established (disclose it); false = some confinement is declared.
    /// This derives a *disclosed limit*, not a finding — confinement of the
    /// plaintext-handling containers rests on their audited code behavior.
    static func lacksEgressConfinement(composeYAML yaml: String) -> Bool {
        ComposeText.file(yaml)?.internalNetworks.isEmpty ?? true
    }
}
