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
    /// `reloadingDirectory`: a user re-verify. Either it or a record with no GPU-node report asks /endpoints again first.
    func refreshAttestation(reloadingDirectory: Bool = false) {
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
        again.start()
        attestationFetchInFlight = false
        attestationAttempt += 1
        attestationFetchFailed = false
        attestationKeyRejected = false
        // A provider or model switch clears every piece of derived state, whatever triggered the refresh;
        // a same-context refresh never does. Don't make the clear conditional on the caller.
        let context = activeProvider.map { "\($0.id.uuidString)|\($0.model)" }
        logger.warning("[refresh] context \(self.attestedContext ?? "nil", privacy: .public) -> \(context ?? "nil", privacy: .public)")
        let switched = context != attestedContext
        if switched {
            clearDerivedState(resetCounts: true)
            lastReverify = nil
        }
        let listUnanswered = endpointListUnanswered
        endpointListUnanswered = false
        let reloadsDirectory = listUnanswered || Self.reloadsDirectory(userReverify: reloadingDirectory, previous: attestation)
        attestedContext = context
        // What was found for this provider and model, in an earlier launch or before a switch away, before anything
        // reads the gate. With no provider nothing is saved (`knownMismatches.didSet` needs a context).
        if switched { knownMismatches = context.map(knownMismatchStore.load) ?? KnownMismatches() }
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
        // After a directory reload, never before it: the probe must ask the host the fetch will use.
        let startHeadStart = { [weak self] in
            guard let self, !self.freezeAttestationFixtures, self.attestationAttempt == attempt else { return }
            self.tlsHeadStart.start(context: context, attempt: attempt, model: provider.model,
                                    lookup: self.directBase, probe: self.tlsProbe)
        }
        let reloadDirectory = listUnanswered ? askDirectoryAgain : refreshDirectory
        if !reloadsDirectory { startHeadStart() }
        attestationFetchInFlight = true
        // NVIDIA is asked the moment the list lands. Never read by the gate before the record is adopted.
        let gpu = gpuHeadStart, nvidia = askNVIDIA, frozen = freezeAttestationFixtures
        gpu.begin(attempt: attempt)
        let links = FetchLinks(onList: { body, nonce in if !frozen { gpu.landed(body, nonce: nonce, attempt: attempt, ask: nvidia) } }, front: front)
        attestationTask = Task { [weak self] in
            defer {
                if let self, self.attestationAttempt == attempt {
                    self.attestationFetchInFlight = false
                    // The network came back while a fetch that then failed was out: nothing else would ask again.
                    if self.attestationFetchFailed, !Task.isCancelled { self.checkEnded(attempt) }
                }
            }
            if reloadsDirectory {
                await reloadDirectory()
                if !Task.isCancelled { startHeadStart() }
            }
            // Adopt results only while this task still speaks for the CURRENT
            // (provider, model): a cancelled-but-completing fetch from the
            // previous selection must never write its record back over the
            // fresh state (the second half of the switch-staleness bug — the
            // context clear alone can't stop an in-flight task that is
            // already past its last cancellation checkpoint).
            do {
                let fetched = try await FetchLinks.$current.withValue(links) { try await fetch(provider, base, apiKey) }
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
                if error is EndpointListUnanswered {
                    self.attestation = nil
                    guard ConfidentialSession.outcome(whenNoDirectHostFor: provider.model) == .degraded else { self.noConfidentialEndpoint = true; return }
                    self.endpointListUnanswered = true
                }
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

    /// The send ask's "retry check": a refetch already in flight for this provider and model answers it. Never
    /// start a second on top (each asks near.ai for a fresh record and list, and cancels the one in flight).
    func retryVerification() {
        let context = activeProvider.map { "\($0.id.uuidString)|\($0.model)" }
        if attestationFetchInFlight, attestationTask?.isCancelled == false, context == attestedContext { return }
        refreshAttestation(reloadingDirectory: true)
    }

    /// A tap on re-verify (the send ask's or the trust page's). Returns once no fetch is in flight: the one it started,
    /// the one already in flight for this model, or a later one (a switch's). Never return on the record the tap was
    /// about (formal ReverifyDone); each leg of the fetch has its own timeout.
    func reverify() async {
        reverifyWaits += 1
        defer { reverifyWaits -= 1 }
        let before = verifyFailure
        retryVerification()
        let context = attestedContext
        while attestationFetchInFlight, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // A switch mid-wait: the tap was about another model, so it leaves no line on this one.
        if !Task.isCancelled, attestedContext == context { lastReverify = ReverifyAttempt(at: now(), before: before) }
    }

    /// A user re-verify, or a record whose GPU node gave no report: the host it was read from may be the bad one.
    nonisolated static func reloadsDirectory(userReverify: Bool, previous: AttestationRecord?) -> Bool {
        userReverify || (previous.map { $0.gpuNodeReportJSON == nil } ?? false)
    }

    /// The model has no known host because near.ai's list gave no answer, not because the list leaves it out.
    struct EndpointListUnanswered: Error {}

    /// near.ai's /endpoints directory is the only host map: without the model's direct host the model-enclave manifest is
    /// never fetched. A saved copy of it is used at once, and the directory's own answer, when it is another host, moves the
    /// node's leg (`NodeHost`). `lease` opens the node leg's client; `fetch` is `AttestationService.fetch`. Tests hold all.
    nonisolated static func liveFetch(
        provider: Provider, base: URL, apiKey: String,
        lookup: @escaping @Sendable (String) async -> URL? = { await EndpointDirectory.shared.directBase(forModel: $0) },
        saved: @Sendable (String) -> URL? = { EndpointDirectory.persistedBase(forModel: $0) },
        listAnswered: @Sendable () async -> Bool = { await EndpointDirectory.shared.hasAnswered },
        lease: @Sendable () -> AttestationLease = { AttestationLease.fresh() },
        fetch: @Sendable (_ base: URL, _ apiKey: String, _ model: String, _ providerID: UUID, _ node: NodeHost,
                          _ http: any HTTPClient) async throws -> AttestationRecord = {
            try await AttestationService.fetch(baseURL: $0, apiKey: $1, model: $2, providerID: $3, node: $4, http: $5)
        }
    ) async throws -> AttestationRecord? {
        let model = provider.model
        let node: NodeHost
        if let known = saved(model) { node = NodeHost(saved: known, current: { await lookup(model) }) }
        else if let host = await lookup(model) { node = NodeHost(saved: host, current: { host }) }
        else if await listAnswered() { return nil } else { throw EndpointListUnanswered() }
        logger.warning("[refresh] fetching model=\(model, privacy: .public) gpuNode=\(node.saved?.absoluteString ?? "", privacy: .public)")
        let client = lease()
        defer { client.finish() }
        let record = try await fetch(base, apiKey, model, provider.id, node, client.http)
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
        // A failed reply reddens the record it was checked under; this record's own verdicts colour the lock from here.
        clearedMismatchCount += mismatchedResponseCount
        mismatchedResponseCount = 0
        attestation = record
        verifyImageProvenance(for: record)
        verifyQuotes(for: record)
        verifyGPU(for: record)
        verifyTLS(for: provider, headStart: tlsHeadStart.take(context: attestedContext, attempt: attestationAttempt))
        awaitCheckEnd()
    }

    // MARK: A check that couldn't reach a service is made again (`CheckAgain`, 2026-12-24)

    /// Every verdict of the adopted record is in, or its task was cancelled.
    private func awaitCheckEnd() {
        let attempt = attestationAttempt, dcap = dcapTask, gpu = nrasTask, tls = tlsTask, scope = trustScopeTask, listed = listedTrustScopeTask
        again.end?.cancel()
        again.end = Task { [weak self] in
            await dcap?.value; await gpu?.value; await tls?.value; await scope?.value; await listed?.value
            guard !Task.isCancelled, let self, self.attestationAttempt == attempt else { return }
            self.again.end = nil
            self.checkEnded(attempt)
        }
    }

    /// What the last finished check ended on for want of an answer; nil when it passed, found evidence, near.ai refused
    /// the key, or a verdict is still out. Evidence is never asked away.
    var unreached: Unreached? {
        guard let provider = activeProvider, provider.capabilities.contains(.attestation), !attestationKeyRejected, !standingBlock else { return nil }
        guard let attestation else { return attestationFetchFailed ? Unreached(busy: nil) : nil }
        guard !attestation.keyRejected, !degradeIsHardFailure else { return nil }
        if attestationFetchFailed { return Unreached(busy: nil) }
        let managers = ([trustScope].compactMap { $0 } + (listedTrustScopes ?? [])).compactMap(\.composeManagerNotCheckedHere)
        return Unreached.of(attestation, dcap: dcapVerification, gpu: gpuAttestation, tls: tlsAttestation, managers: managers, gatewayUnchecked: gatewayUnchecked)
    }

    /// The check of `attempt` is over, with a record or without.
    private func checkEnded(_ attempt: Int) {
        let asked = again.tried, early = again.returnedMeanwhile
        again.returnedMeanwhile = false
        guard let unreached else { again.tried = 0; return }
        if early { refreshAttestation(); return }
        guard let wait = CheckAgain.wait(unreached, tried: asked) else { return }
        logger.warning("[refresh] a service was busy: the check runs again in \(wait.components.seconds, privacy: .public) s")
        let sleep = again.sleep, front = front
        again.next?.cancel()
        again.next = Task { [weak self] in
            try? await sleep(wait)
            await front.inFront()
            guard !Task.isCancelled, let self, self.attestationAttempt == attempt else { return }
            self.again.next = nil   // this one: the refresh cancels what waits
            guard self.unreached != nil else { return }
            self.refreshAttestation()
            self.again.tried = asked + 1
        }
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
        gpuHeadStart.cancel()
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
        endpointListUnanswered = false
        modelArtifact = nil
        imageProvenance = nil
        provenanceInconclusive = false
        modelLayerVerification = nil
        // `knownMismatches` is NOT cleared here: writing it now would save an empty set under the context being left.
        // `refreshAttestation` swaps in the new context's stored set once the context is set.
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
            clearedMismatchCount = 0
            gatewayTrustResponseCount = 0
        }
    }

    /// Refetches attestation if the current record is older than `attestationMaxAge`
    /// or if the Ed25519 key is missing (e.g. model TEE was cold-starting during initial fetch).
    /// Called before each generation to keep the Ed25519 key fresh.
    /// A return to the foreground or of the network: a check that couldn't be done is made again (`unreached`), and a
    /// failed fetch through `refreshAttestationIfStale`'s rule (a key near.ai rejected waits out its interval). Never poll
    /// from here.
    /// A failed latest fetch is asked again whether or not a cached record survived it (formal RefetchAfterFailedFetch).
    func refetchUnavailable() {
        // A check is running: if it ends on a service it couldn't reach, it was asked too early.
        if attestationFetchInFlight || again.end != nil { again.returnedMeanwhile = true; return }
        guard attestationFetchFailed else {
            // A record that came while a service did not. One waiting out a busy service stays on its wait.
            if again.next == nil, unreached != nil { refreshAttestation() }
            return
        }
        if Self.sendRefetches(hasRecord: false, lastFetchFailed: true, keyRejected: attestationKeyRejected,
                              secondsSinceAttempt: attestationAttemptedAt.map { Date().timeIntervalSince($0) }) {
            refreshAttestation()
        } else {
            refreshAttestationIfStale()
        }
    }

    /// A foreground or a share arriving: the refetch the next send's `prepareTurn` would start, started now. Once per
    /// return, never on a timer; a fetch in flight is never doubled, and a failed latest fetch takes the failed-fetch rule.
    func refreshOnReturn() {
        if attestationFetchInFlight, attestationTask?.isCancelled == false { return }
        guard attestation != nil, !attestationFetchFailed, unreached == nil else { refetchUnavailable(); return }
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
        let keyMissing = record.modelEd25519PubKey == nil
        // Never start over a refetch that is still out: one slower than the gap between two sends would never land.
        if attestationFetchInFlight, attestationTask?.isCancelled == false { return }
        if recordNeedsRefetch(record) || keyMissing {
            logger.debug("Attestation refetch: \(keyMissing ? "Ed25519 key missing" : "past its hour, or its pin was refused")")
            refreshAttestation()
        }
    }
}
