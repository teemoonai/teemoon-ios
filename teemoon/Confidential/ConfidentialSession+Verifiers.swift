//
//  ConfidentialSession+Verifiers.swift
//  teemoon
//
//  The four post-fetch checks: image provenance, DCAP, NVIDIA NRAS, TLS.
//  Kept off ConfidentialSession.swift so the lifecycle file is not also
//  the verifier fan-out.
//

import CryptoKit
import Foundation
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "confidential")

extension ConfidentialSession {

    /// The manifests and the model layer a provenance verdict is about. Another node gives another key.
    nonisolated static func provenanceKey(for record: AttestationRecord) -> String {
        let parts = [record.composeManifest ?? "", record.gpuNodeComposeManifest ?? "", record.modelComposePath ?? "",
                     record.modelComposeCommit ?? "", record.modelFileHash ?? ""]
        return Data(SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))).hexString
    }

    /// Verifies image provenance for the record's manifest (async, off the
    /// attestation fetch). Fail-closed: any fetch/verify failure yields an
    /// `.incomplete` result, which degrades the security state. Skipped when
    /// there is no manifest to check.
    /// Scopes the verified model-layer YAML to the requested model and reads its artifact. Keep it nonisolated
    /// async: the YAML work must not run on the main actor (docs/ATTESTATION_FLOW.md, "Where the work runs").
    nonisolated static func scopeModelLayer(_ inner: String, model: String?,
                                            parse: @Sendable (String, String?) -> ModelArtifact?) async
        -> (scoped: String, isCut: Bool, artifact: ModelArtifact?) {
        let (scoped, isCut) = PlaintextExposure.cut(inner, toModel: model)
        return (scoped, isCut, parse(scoped, model))
    }

    func verifyImageProvenance(for record: AttestationRecord) {
        if freezeAttestationFixtures { return }
        provenanceTask?.cancel()
        // A transient pass keeps this, for the same record only; only evidence replaces it.
        let key = Self.provenanceKey(for: record)
        let previous = provenanceKey == key ? imageProvenance : nil
        imageProvenance = nil
        provenanceKey = key
        modelLayerVerification = nil
        modelLayerManifest = nil
        modelArtifact = nil
        provenanceSettled = true
        provenanceInconclusive = false
        // Both attested container sets: the gateway CVM's manifest and the
        // model node's own manifest (the enclave that reads plaintext).
        let manifests: [(host: String, manifest: String)] = [
            (host: "gateway", manifest: record.composeManifest ?? ""),
            (host: "model", manifest: record.gpuNodeComposeManifest ?? ""),
        ].filter { !$0.manifest.isEmpty }
        guard !manifests.isEmpty || record.modelComposeCommit != nil else { return }
        let service = provenanceService
        let parse = modelLayerParse
        provenanceSettled = false
        let run = UUID()
        provenanceRun = run
        provenanceTask = Task { [weak self] in
            defer { if self?.provenanceRun == run { self?.provenanceSettled = true } }
            var all = manifests
            var layerVerification: ModelLayerVerification? = nil
            // The inference layer: fetch the model YAML at the attested
            // commit/path and hash-check it against the pinned value — extending
            // per-image provenance one level down. The three outcomes are
            // distinct: a `.hashMismatch` is fail-closed (degrades via
            // `modelComposeIntegrityFailed`); a `.fetchFailed` is transient
            // (advisory only, never a tamper accusation).
            if let path = record.modelComposePath, let commit = record.modelComposeCommit,
               let sha = record.modelFileHash {
                switch await service.fetchModelLayerManifest(
                    path: path, commit: commit, expectedSHA256: sha) {
                case .verified(let inner):
                    layerVerification = .verified
                    // Scope a COMBINED node's compose to the REQUESTED model for
                    // display: near.ai reuses one node for several models, but the
                    // E2EE proxy routes YOUR request only to YOUR model's server,
                    // so the co-located servers never receive your plaintext. Drop
                    // them (and their engine-image anchors) so the tiers + image
                    // list reflect only the model you're talking to. Hash
                    // verification already passed on the FULL attested inner; the
                    // scoped view is a subset of that same document.
                    let (scopedInner, isCut, artifact) = await Self.scopeModelLayer(inner, model: record.model, parse: parse)
                    // The manifest is ALWAYS kept: identity was already established
                    // by the verified served `model_name` (gpuReportServesExpectedModel),
                    // so the compose is only DISPLAY enrichment. On reused/combined
                    // nodes vLLM's bare-positional form (gpt-oss / Qwen3-VL) isn't
                    // cleanly parseable, so if the selected artifact doesn't serve
                    // the requested model, adopt NO artifact (header falls back to
                    // the requested id — never the wrong model, the original
                    // DeepSeek-shows-Qwen bug) but STILL keep the manifest so the
                    // panel stays complete instead of collapsing to "couldn't
                    // determine".
                    all.append((host: "model", manifest: scopedInner))
                    if !Task.isCancelled, self?.provenanceKey == key {
                        // Keep the verified (scoped) text: PlaintextExposure + the
                        // measured-config panel read this same document.
                        self?.modelLayerManifest = scopedInner
                        self?.modelLayerIsCut = isCut
                        if let artifact,
                           !NearAIModelCatalog.differentVendor(artifact.servedName, record.model) {
                            logger.warning("[provenance] artifact base=\(artifact.baseModelName, privacy: .public) served=\(artifact.servedName ?? "nil", privacy: .public) for \(record.model ?? "nil", privacy: .public)")
                            self?.modelArtifact = artifact
                        } else {
                            logger.warning("[provenance] no matching model-layer artifact for \(record.model ?? "nil", privacy: .public) on reused/combined node — keeping images+tiers, name falls back to requested id")
                            self?.modelArtifact = nil
                        }
                    }
                case .hashMismatch(let expected, let got):
                    // Adversarial: the recipe on disk is NOT what the action log
                    // pinned. Do NOT add it to the provenance set — but the
                    // session fails closed via `modelComposeIntegrityFailed`, so
                    // the outer-only provenance can't fall back to a benign
                    // `.allVerified` and read as safe.
                    layerVerification = .hashMismatch
                    logger.error("[provenance] INTEGRITY BREAK — inner compose hash mismatch (pinned \(expected, privacy: .public), got \(got, privacy: .public)) — degrading fail-closed")
                case .fetchFailed:
                    // Transient — could not reach the source. Advisory only; the
                    // next refresh retries. Never a tamper accusation.
                    layerVerification = .fetchFailed
                case .tooLarge:
                    layerVerification = .tooLarge
                }
                // Publish the recipe verdict IMMEDIATELY (before the slow
                // per-image manifest sweep below). A detected hash mismatch must
                // degrade fail-closed the instant it's known — not render green
                // for the seconds `verifyManifests` takes, and never be dropped
                // if this task is cancelled mid-sweep (model switch / re-verify).
                if !Task.isCancelled {
                    self?.modelLayerVerification = layerVerification
                    self?.knownMismatches.settleRecipe(layerVerification)
                }
            }
            let result = await service.verifyManifests(all)
            guard !Task.isCancelled else { return }
            self?.modelLayerVerification = layerVerification
            if result.isInconclusive {
                // Rate limit / network trouble only — no negative evidence.
                // Leave provenance pending instead of degrading the session;
                // the next attestation refresh retries.
                logger.warning("[provenance] inconclusive (transient fetch errors only) — keeping this record's last verdict")
                self?.imageProvenance = previous
                self?.provenanceInconclusive = previous == nil
                return
            }
            self?.provenanceInconclusive = false
            self?.imageProvenance = result
            switch result {
            case .allVerified(let refs, let thirdParty):
                logger.info("[provenance] all \(refs.count) near.ai image(s) trace to a pinned workflow (\(thirdParty.count) third-party sidecar(s) digest-pinned)")
            case .incomplete(let verified, let failures, _):
                if result.isUnpublishedOnly {
                    logger.warning("[provenance] \(verified.count) verified, \(failures.count) unpublished (GitHub 404) — sealed send still allowed")
                } else {
                    logger.warning("[provenance] \(verified.count) verified, \(failures.count) near.ai image(s) unverified — degrading")
                }
            }
        }
    }

    /// The record's DCAP verdicts and its trust scopes, on one DCAP pass: a quote both ask about goes to Intel once.
    func verifyQuotes(for record: AttestationRecord) {
        if freezeAttestationFixtures { return } // planted verdicts stay; a live answer must not replace them
        let dcap = dcapService.forOneRecord(record, front: front)
        verifyDCAP(for: record, using: dcap)
        verifyTrustScope(for: record, using: dcap)
    }

    /// Runs real DCAP verification over the record's quotes (async, off the
    /// attestation fetch — it needs Intel PCS collateral). Fail-closed: a
    /// hard failure degrades the security state via `attestationState`.
    func verifyDCAP(for record: AttestationRecord, using dcap: DCAPService? = nil) {
        dcapTask?.cancel()
        // A refusal the fetch already made holds the send now: never leave it unread until Intel answers for another quote.
        dcapVerification = DCAPService.refusedAtFetch(record)
        let service = dcap ?? dcapService
        dcapTask = Task { [weak self] in
            let result = await service.verify(record: record)
            guard !Task.isCancelled else { return }
            self?.dcapVerification = result
            if result.hasHardFailure {
                logger.warning("[dcap] hard failure — degrading session")
            }
        }
    }

    /// Trust scope for the GPU node's report. Always answers once started (an unreadable report reads as not
    /// bound and no boot log), or `verdictsPending` would wait on it forever. (a)(b) answer first; (c)'s GitHub
    /// fetches run in `runningComparisonTask`, which nothing that holds a send may read.
    func verifyTrustScope(for record: AttestationRecord, using dcap: DCAPService? = nil) {
        trustScopeTask?.cancel()
        trustScope = nil
        trustScopeTask = nil
        listedTrustScopeTask?.cancel()
        listedTrustScopes = nil
        listedTrustScopeTask = nil
        runningComparisonTask?.cancel()
        runningComparisonTask = nil
        let service = dcap ?? dcapService
        let pairs = runningPairCheck
        let host = record.gpuNodeHost
        // Every listed enclave holds the sealed key: each gets the read enclave's trust scope (A4).
        let listed = record.modelCandidates.flatMap { $0.enclaves.isEmpty ? nil : $0 }
        if let listed {
            listedTrustScopeTask = Task { [weak self] in
                let scopes = await ModelCandidates.trustScopes(listed, dcap: { await service.verify(quoteHex: $0, label: $1) })
                guard !Task.isCancelled else { return }
                self?.listedTrustScopes = scopes
                if scopes.contains(where: \.hardBreak) { logger.warning("[trust-scope] listed enclave hard break — degrading session") }
            }
        }
        let json = record.gpuNodeReportJSON
        let quote = record.gpuIntelQuote.flatMap { $0.isEmpty ? nil : $0 }
        if let json, let quote {
            let nonce = record.gpuNonce
            trustScopeTask = Task { [weak self] in
                let node = await service.verify(quoteHex: quote, label: "gpu")
                let scope = await TrustScope.checkBound(reportJSON: json, nodeQuoteHex: quote, nonceHex: nonce,
                                                        dcap: { await service.verify(quoteHex: $0, label: "compose-manager") },
                                                        nodeDCAP: node)
                    ?? TrustScope(binding: .notBound, boot: .absent)
                guard !Task.isCancelled else { return }
                self?.trustScope = scope
                if scope.hardBreak { logger.warning("[trust-scope] hard break — degrading session") }
            }
        }
        let listedTask = listedTrustScopeTask, readTask = trustScopeTask
        guard listedTask != nil || readTask != nil else { return }
        // (c) after (a)(b), merged into the answered scopes: a mismatch it finds degrades the session for the NEXT send.
        runningComparisonTask = Task { [weak self] in
            await readTask?.value
            var rows: [TrustScope.RunningRow] = []
            var readLogSeen = false
            if !Task.isCancelled, let json, let scope = self?.trustScope {
                let withRows = await TrustScope.withRunning(scope, reportJSON: json, pairs: pairs, host: host)
                guard !Task.isCancelled else { return }
                self?.trustScope?.running = withRows.running
                self?.trustScope?.chatPath = withRows.chatPath
                self?.trustScope?.runningImages = withRows.runningImages
                self?.trustScope?.unattributedServices = withRows.unattributedServices
                rows = withRows.running
                readLogSeen = TrustScope.hasActionLog(reportJSON: json)
                // Known at once: the listed comparison below may take as long again.
                self?.knownMismatches.note(rows)
            }
            await listedTask?.value
            guard !Task.isCancelled else { return }
            guard let listed, let scopes = self?.listedTrustScopes else {
                // No list (it failed to load, or near.ai sent none): the listed enclaves' logs were not read, so a
                // file one of them pinned can only end by matching, never by not being named here.
                self?.knownMismatches.settle(rows, everyLogSeen: false)
                return
            }
            let withRows = await ModelCandidates.runningRows(listed, scopes: scopes, pairs: pairs, host: host)
            guard !Task.isCancelled, self?.listedTrustScopes?.count == withRows.count else { return }
            for (i, scope) in withRows.enumerated() {
                self?.listedTrustScopes?[i].running = scope.running
                self?.listedTrustScopes?[i].chatPath = scope.chatPath
                self?.listedTrustScopes?[i].runningImages = scope.runningImages
                self?.listedTrustScopes?[i].unattributedServices = scope.unattributedServices
            }
            // An enclave that serves no log, or an unreadable one, was not seen.
            let listedLogsSeen = listed.enclaves.allSatisfy { $0.reportJSON.map(TrustScope.hasActionLog(reportJSON:)) == true }
            self?.knownMismatches.settle(rows + withRows.flatMap(\.running), everyLogSeen: readLogSeen && listedLogsSeen)
            if withRows.contains(where: \.runningMismatch) { logger.warning("[trust-scope] listed running mismatch — degrading session") }
        }
    }

    /// NVIDIA's answer to one piece of evidence; one it couldn't give because the app was away is asked for again on the return.
    var askNVIDIA: NRASService.Verify {
        let service = nrasService, front = front
        return { payload, nonce in
            await front.leg(unanswered: { if case .inconclusive = $0 { true } else { false } }) {
                await service.verify(payloadJSON: payload, expectedNonceHex: nonce)
            }
        }
    }

    /// Verifies the record's GPU evidence against NVIDIA NRAS (async, off the attestation fetch); fail-closed once
    /// evidence exists. A model node that answered with no `nvidia_payload` couldn't be checked: soft, never verified.
    func verifyGPU(for record: AttestationRecord) {
        if freezeAttestationFixtures { return } // planted verdicts stay; a live answer must not replace them
        nrasTask?.cancel()
        gpuAttestation = nil
        // A cancelled handle left here reads as pending in `verdictsPending` for the new record's whole life.
        nrasTask = nil
        let payload = record.nvidiaPayload.flatMap { $0.isEmpty ? nil : $0 }
        let modelAbsent = payload == nil && record.modelIntelQuote?.isEmpty == false
        // Every enclave near.ai lists holds the sealed key, so each one's GPU evidence is checked like the model leg's.
        let listed = record.modelCandidates?.enclaves.map { ($0.nvidiaPayload, record.isReadInstance($0.instanceID)) } ?? []
        let listNonce = record.modelCandidates?.nonce
        guard payload != nil || !listed.isEmpty else {
            if modelAbsent { gpuAttestation = .inconclusive(NRASVerification.evidenceAbsent) }
            return
        }
        let nvidia = askNVIDIA, started = gpuHeadStart
        // Asked when the list landed, for a record this fetch made; any other is asked now.
        let ask: @Sendable (String, String?) async -> NRASVerification = { payload, nonce in
            if let answer = await started.take(payload, nonce: nonce) { return answer }
            return await nvidia(payload, nonce)
        }
        let nonce = record.modelNonce
        nrasTask = Task { [weak self] in
            let results = await withTaskGroup(of: (Int, NRASVerification).self) { group in
                if let payload { group.addTask { (0, await ask(payload, nonce)) } }
                for (i, (p, isRead)) in listed.enumerated() {
                    group.addTask {
                        guard let p, !p.isEmpty else {
                            return (i + 1, NRASVerification.listed(.inconclusive(NRASVerification.evidenceAbsent), readInstance: isRead))
                        }
                        let verdict = await ask(p, listNonce)
                        return (i + 1, NRASVerification.listed(verdict, readInstance: isRead))
                    }
                }
                var out: [(Int, NRASVerification)] = []
                for await r in group { out.append(r) }
                return out.sorted { $0.0 < $1.0 }.map(\.1)
            }
            guard !Task.isCancelled else { return }
            self?.gpuAttestation = NRASVerification.worst((modelAbsent ? [.inconclusive(NRASVerification.evidenceAbsent)] : []) + results)
        }
    }

    /// Probes the model node's TLS key against its attestation (async, off the
    /// fetch); not the chat's gateway connection. Runs against the model's authoritative direct host; when the
    /// model has no direct host, TLS attestation isn't applicable
    /// (`.notPerformed`). Fail-closed: a `.failed` verdict degrades the state.
    /// `headStart`: the same probe, started beside this record's fetch (`TLSHeadStart`); nil probes now.
    func verifyTLS(for provider: Provider, headStart: Task<TLSAttestation, Never>? = nil) {
        if freezeAttestationFixtures { headStart?.cancel(); return } // planted verdicts stay; a live answer must not replace them
        tlsTask?.cancel()
        tlsAttestation = nil
        let probe = tlsProbe
        let model = provider.model
        let lookup = directBase
        tlsTask = Task { [weak self] in
            let result: TLSAttestation
            if let headStart {
                result = await withTaskCancellationHandler { await headStart.value } onCancel: { headStart.cancel() }
            } else {
                guard let directBase = await lookup(model) else {
                    // A cancelled lookup writes nothing: a newer check may be pending on this session.
                    guard !Task.isCancelled else { return }
                    self?.tlsAttestation = .notPerformed
                    return
                }
                // No credential is passed: the probe is deliberately unauthenticated
                // (see TLSAttestationVerifier.makeProbeRequest) — it rides an
                // any-trust connection whose peer is only verified AFTER the fact.
                result = await probe(directBase)
            }
            guard !Task.isCancelled else { return }
            self?.tlsAttestation = result
            if case .failed(let why) = result { logger.warning("[tls] failed — \(why, privacy: .public)") }
        }
    }
}
