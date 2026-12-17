//
//  ConfidentialSession+Refresh.swift
//  teemoon
//
//  Fetch and adopt an attestation record for the active provider. Kept
//  off ConfidentialSession.swift so the type file is not also the
//  refresh task.
//

import Foundation
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "confidential")

extension ConfidentialSession {

    /// Cancels any in-flight fetch and starts a new one if the active provider supports attestation.
    /// The network request runs off the main thread via URLSession; state updates land back on the main actor.
    /// A same-context refresh keeps the current record visible while the fresh one loads; a context change clears.
    func refreshAttestation() {
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript("trust-fetch", "start")
        #endif
        // Xcode Previews must never touch the network: the attestation pipeline
        // (gateway + racing model fetch, Intel PCS, GitHub, NVIDIA) would hang
        // the preview sandbox and its spinners keep RenderPreview from ever
        // reaching a stable snapshot. Previews render from the static data the
        // view is initialized with, so skipping the fetch loses nothing.
        // Preview and `-DesignTour` must not fetch. A tour launch still
        // constructs this type in `TeemoonApp.init` before the body picks
        // the fixture tree, so the skip has to live here — but it must
        // read process flags, not `DesignTour` (Views).
        //
        // `freezeAttestationFixtures` protects a planted record; it does
        // not stop `attestationFetchFailed`. A near.ai outage during a
        // tour run stamped "(refresh failed)" onto the verified-ladder
        // screenshot. Treat the harness as offline, same as Preview.
        if Self.skipsLiveAttestation() { return }
        #if DEBUG
        // `UITEST_SEED_ATTESTATION=e2eeUnavailable`: keep the REAL record
        // absent (no live fetch, so no Ed25519 key and no E2EE peer) while
        // the seeded verdict still answers `.ok` for the send gate — the
        // forcing state for the finding-4.1 fail-closed refusal test. Same
        // DEBUG + `--uitesting` gate as `seededState` itself; a shipping
        // build cannot reach it.
        if let seeded = Self.seededState, seeded.suppressLiveAttestation {
            if seeded.plantsPendingVerifier, tlsTask == nil,
               activeProvider?.capabilities.contains(.attestation) == true {
                tlsTask = Task { try? await Task.sleep(for: .seconds(600)) }
            }
            return
        }
        #endif
        attestationTask?.cancel()
        attestationFetchInFlight = false
        attestationAttempt += 1
        attestationFetchFailed = false
        attestationKeyRejected = false
        // A provider or model switch clears every piece of derived state, whatever triggered the refresh;
        // a same-context refresh never does. Don't make the clear conditional on the caller.
        let context = activeProvider.map { "\($0.id.uuidString)|\($0.model)" }
        logger.warning("[refresh] context \(self.attestedContext ?? "nil", privacy: .public) -> \(context ?? "nil", privacy: .public)")
        if context != attestedContext {
            clearDerivedState(resetCounts: true)
        }
        attestedContext = context
        guard let provider = activeProvider,
              provider.capabilities.contains(.attestation),
              let base = provider.openAIBaseURL else {
            attestation = nil
            return
        }
        deadline.watchTier(provider)
        let provID = provider.id
        let apiKey = credential(for: provider)
        directHostMissing = false
        // Answered again by this fetch: a same-context refresh must not keep the last one's "none" (T5).
        noConfidentialEndpoint = false
        attestationAttemptedAt = Date()
        let fetch = fetchRecord
        let attempt = attestationAttempt
        // Beside the fetch, not after it: the probe needs only the direct host. `adopt` takes it for this attempt.
        if !freezeAttestationFixtures {
            tlsHeadStart.start(context: context, attempt: attempt, model: provider.model,
                               lookup: directBase, probe: tlsProbe)
        }
        attestationFetchInFlight = true
        attestationTask = Task { [weak self] in
            defer { if self?.attestationAttempt == attempt { self?.attestationFetchInFlight = false } }
            // Adopt results only while this task still speaks for the CURRENT
            // (provider, model): a cancelled-but-completing fetch from the
            // previous selection must never write its record back over the
            // fresh state (the second half of the switch-staleness bug — the
            // context clear alone can't stop an in-flight task that is
            // already past its last cancellation checkpoint).
            do {
                let fetched = try await fetch(provider, base, apiKey)
                guard !Task.isCancelled, self?.attestedContext == context else {
                    logger.info("Discarding stale attestation result (context switched mid-fetch)")
                    self?.tlsHeadStart.cancel(attempt: attempt)
                    return
                }
                guard let record = fetched else {
                    self?.tlsHeadStart.cancel(attempt: attempt)
                    // See `outcome(whenNoDirectHostFor:)`.
                    // `.none` — "ordinary model, nothing to verify" — is honest
                    // ONLY for a tier that claims no encryption: proxied, or
                    // attested third-party, neither of which has a confidential
                    // endpoint by design.
                    //
                    // An OWN-FLEET model with no host is unexplained: a cold
                    // directory, a failed fetch, or a gap in the published map.
                    // All three mean "couldn't check", and `.none` there sends
                    // in the clear under a row that says end-to-end encrypted.
                    // Degrade instead, so the send asks first.
                    let outcome = ConfidentialSession.outcome(whenNoDirectHostFor: provider.model)
                    if outcome == .degraded {
                        logger.warning("[refresh] no direct host for own-fleet model=\(provider.model, privacy: .public) — degraded, not .none")
                        self?.attestation = nil
                        self?.attestationFetchFailed = true
                        self?.directHostMissing = true
                        return
                    }
                    self?.noConfidentialEndpoint = true
                    self?.attestation = nil
                    return
                }
                self?.noConfidentialEndpoint = false
                logger.warning("[refresh] adopting record model=\(record.model ?? "nil", privacy: .public) nonce=\(String((record.gatewayNonce ?? "").prefix(4)), privacy: .public) composePath=\(record.modelComposePath ?? "nil", privacy: .public)")
                self?.adopt(record, for: provider)
            } catch {
                logger.error("Attestation fetch failed: \(error)")
                self?.tlsHeadStart.cancel(attempt: attempt)
                guard !Task.isCancelled, let self, self.attestedContext == context else { return }
                // Keep the cached record for E2EE — a stale key is better than plaintext.
                if self.attestation?.providerID == provID {
                    logger.info("Keeping cached attestation (age: \(Int(Date().timeIntervalSince(self.attestation?.fetchedAt ?? .distantPast)))s)")
                }
                // Typed, never read off the message: no retry with this key can pass.
                self.attestationKeyRejected = error is AttestationKeyRejected
                self.attestationFetchFailed = true
            }
        }
    }

    /// sendgate.json `sendRefetch`: whether a send with no record asks near.ai again before it asks the user.
    nonisolated static func sendRefetches(hasRecord: Bool, lastFetchFailed: Bool, keyRejected: Bool,
                                          secondsSinceAttempt: TimeInterval?) -> Bool {
        guard !hasRecord, lastFetchFailed else { return false }
        // An unreachable answer may be stale (a key saved offline): never ask the user from it. Only near.ai's own
        // rejection of the key waits out the interval, since the same key gets the same answer.
        if !keyRejected { return true }
        return secondsSinceAttempt.map { $0 > attestationRetryInterval } ?? true
    }

    /// The composer's confirm/block ask (sendgate.json `sendRefetchRule`, 0.9.1): when `sendRefetches` says so, ask
    /// near.ai once and wait for that answer; true means the caller re-reads the gate, once (formal/KeyRejectedFirstSend.tla).
    func refetchBeforeAsk(waitingUpTo timeout: Duration = .seconds(10)) async -> Bool {
        guard Self.sendRefetches(hasRecord: attestation != nil, lastFetchFailed: attestationFetchFailed,
                                 keyRejected: attestationKeyRejected,
                                 secondsSinceAttempt: attestationAttemptedAt.map { Date().timeIntervalSince($0) }) else { return false }
        let context = attestedContext
        refreshAttestation()
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, attestedContext == context, attestation == nil, !attestationFetchFailed {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// The send ask's "retry verification": a refetch already in flight for this provider and model answers it. Never
    /// start a second on top (each asks near.ai for a fresh record and list, and cancels the one in flight).
    func retryVerification() {
        let context = activeProvider.map { "\($0.id.uuidString)|\($0.model)" }
        if attestationFetchInFlight, attestationTask?.isCancelled == false, context == attestedContext { return }
        refreshAttestation()
    }

    /// near.ai's live /endpoints directory is the only host map: without the model's direct host the model-enclave
    /// manifest is never fetched and the E2EE key cannot bind to the node.
    nonisolated static func liveFetch(provider: Provider, base: URL, apiKey: String) async throws -> AttestationRecord? {
        guard let gpuNodeURL = await EndpointDirectory.shared.directBase(forModel: provider.model) else { return nil }
        logger.warning("[refresh] fetching model=\(provider.model, privacy: .public) gpuNode=\(gpuNodeURL.absoluteString, privacy: .public)")
        let record = try await AttestationService.fetch(baseURL: base, apiKey: apiKey, model: provider.model,
                                                        providerID: provider.id, gpuNodeURL: gpuNodeURL)
        logger.info("Attestation loaded — gateway: \(record.signingAddress ?? "nil", privacy: .public), gpu: \(record.gpuSigningAddress ?? "nil", privacy: .public)")
        return record
    }

    /// Never split this with an await: `verdictsPending` only sees a launched
    /// task, so a record without its verifiers would let a send through.
    func adopt(_ record: AttestationRecord, for provider: Provider) {
        // An unsealed turn's block belongs to the record it went out under; the new record's verdicts gate new sends.
        // Its reply keeps its own mark (Message.isE2EE). Never clear `true`: a turn may be in flight.
        if lastRequestUsedE2EE == false {
            lastRequestUsedE2EE = nil
            lastE2EEFailReason = nil
        }
        attestation = record
        verifyImageProvenance(for: record)
        verifyQuotes(for: record)
        verifyGPU(for: record)
        verifyTLS(for: provider, headStart: tlsHeadStart.take(context: attestedContext, attempt: attestationAttempt))
    }

    /// Resets all attestation-derived display state on a provider/model switch
    /// so nothing from the previous selection bleeds into the new one. Cancels
    /// the in-flight verify tasks too. Counts are per-context, so they reset on
    /// a real switch but not on an in-place re-verify.
    func clearDerivedState(resetCounts: Bool) {
        provenanceTask?.cancel()
        // Cancel AND drop the handles: a cancelled verifier never answers, and
        // a handle with no answer reads as a verdict still pending.
        dcapTask?.cancel(); dcapTask = nil
        nrasTask?.cancel(); nrasTask = nil
        tlsTask?.cancel(); tlsTask = nil
        tlsHeadStart.cancel()
        trustScopeTask?.cancel(); trustScopeTask = nil
        trustScope = nil
        listedTrustScopeTask?.cancel(); listedTrustScopeTask = nil
        runningComparisonTask?.cancel(); runningComparisonTask = nil
        listedTrustScopes = nil
        attestation = nil
        noConfidentialEndpoint = false
        directHostMissing = false
        modelArtifact = nil
        imageProvenance = nil
        provenanceInconclusive = false
        modelLayerVerification = nil
        modelLayerManifest = nil
        dcapVerification = nil
        gpuAttestation = nil
        tlsAttestation = nil
        lastRequestUsedE2EE = nil
        lastSealedE2EEVersion = nil
        lastE2EEFailReason = nil
        if resetCounts {
            verifiedResponseCount = 0
            mismatchedResponseCount = 0
            gatewayTrustResponseCount = 0
        }
    }

    /// Refetches attestation if the current record is older than `attestationMaxAge`
    /// or if the Ed25519 key is missing (e.g. model TEE was cold-starting during initial fetch).
    /// Called before each generation to keep the Ed25519 key fresh.
    /// A return to the foreground or of the network: only a failed fetch with nothing in flight acts, through
    /// `refreshAttestationIfStale`'s rule (a key near.ai rejected waits out its interval). Never poll from here.
    func refetchUnavailable() {
        guard attestationFetchFailed, !attestationFetchInFlight else { return }
        refreshAttestationIfStale()
    }

    /// A foreground or a share arriving: the refetch the next send's `prepareTurn` would start, started now. Once per
    /// return, never on a timer; a fetch in flight is never doubled, and with no record only the failed-fetch rule acts.
    func refreshOnReturn() {
        if attestationFetchInFlight, attestationTask?.isCancelled == false { return }
        guard attestation != nil else { refetchUnavailable(); return }
        refreshAttestationIfStale()
    }

    func refreshAttestationIfStale() {
        guard let record = attestation else {
            // A failed fetch is retried, at most once a minute: a directory
            // that lagged the catalogue, or a server that was down, must not
            // stay degraded until a provider switch.
            if Self.sendRefetches(hasRecord: false, lastFetchFailed: attestationFetchFailed,
                                  keyRejected: attestationKeyRejected,
                                  secondsSinceAttempt: attestationAttemptedAt.map { Date().timeIntervalSince($0) }) {
                refreshAttestation()
            }
            return
        }
        let age = now().timeIntervalSince(record.fetchedAt)
        let keyMissing = record.modelEd25519PubKey == nil
        if recordNeedsRefetch(record) || keyMissing {
            logger.debug("Attestation refetch: \(keyMissing ? "Ed25519 key missing" : "stale (\(Int(age))s old)")")
            refreshAttestation()
        }
    }
}
