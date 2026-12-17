//
//  ConfidentialSession+Verdict.swift
//  teemoon
//
//  What the session *means* right now: chip state, degrade reason, send
//  gate. Kept off ConfidentialSession.swift so the lifecycle file is not
//  also the interpreter.
//

import Foundation

extension ConfidentialSession {

    /// Title / ladder mismatch count, honouring the UI-test seed.
    /// DCAP couldn't fetch or read Intel's collateral for a quote, or (a) couldn't for the compose manager's.
    var couldntCheckHardware: Bool {
        dcapVerification?.hasUnchecked == true || trustScope?.binding == .unchecked
            || listedTrustScopes?.contains { $0.binding == .unchecked } == true
    }

    /// A listed enclave failed (a) or (b), sent no boot log (the SDK's rule), or runs a file that doesn't hash to its
    /// pin: evidence, as the read one's (A4). No compose-manager attestation passes. Other running rows never reach here.
    var listedScopeBroken: Bool { listedTrustScopes?.contains(where: \.hardBreak) == true }

    /// A soft state in which the send would still go out sealed (the same peer the send seals to): the "still
    /// checking near.ai's hardware" confirm, never "send without encryption" (near-send-gate-rule, the maintainer 2026-11-06).
    var softButSealed: Bool {
        !degradeIsHardFailure && canSeal
    }

    /// near.ai's enclave list failed, came empty or over the cap: no sealed send, the ask offers re-verify or don't send.
    var enclaveListFailedAsks: Bool {
        attestation?.modelCandidatesListFailed == true && !degradeIsHardFailure && !sealedModelWentPlain
    }

    /// The read node's report never came beside a loaded list: no send, the ask offers re-verify or don't send.
    var readNodeUnreachedAsks: Bool {
        attestation?.readReportUnreached == true && !degradeIsHardFailure && !sealedModelWentPlain
    }

    /// near.ai rejected the key the record was asked with: no send, the ask offers fix key or don't send. A hard break
    /// outranks it.
    var keyRejectedAsks: Bool {
        guard let provider = activeProvider, provider.capabilities.contains(.attestation) else { return false }
        return (attestationKeyRejected || attestation?.keyRejected == true) && !degradeIsHardFailure && !sealedModelWentPlain
    }

    /// The title's "encrypted · hardware not confirmed" (trust-caption-sealed): a soft state that asks, whose
    /// send is still sealed, and whose last request didn't go out plain.
    var sealedButHardwareUnconfirmed: Bool {
        let asksAboutHardware = sendPolicy == .confirm
        let answeredWhileChecking = chipState == .degraded && attestationState == .verifying
        return (asksAboutHardware || answeredWhileChecking) && softButSealed && lastRequestUsedE2EE != false
    }

    /// What the chip reads; the gate reads `attestationState`. Once "send anyway" answered a pending ask for this
    /// record a send may leave while it runs, so the chip must not read verifying (formal/ ChipNeverVerifyingAtSend).
    var chipState: AttestationState {
        guard attestationState == .verifying, pendingKind != nil, hasConfirmed(pending: true) else { return attestationState }
        return .degraded
    }

    /// One confirm per (record, reason): the same record and reason don't ask again (near-send-gate-rule).
    func confirmationKey(pending: Bool) -> String? {
        guard let att = attestation else { return nil }
        let record = "\(att.fetchedAt.timeIntervalSince1970)|\(att.gatewayNonce ?? att.gpuNonce ?? "")"
        // A couldn't-check already known (policy .confirm) is what the ask answers, even while other checks run:
        // one answer covers the record (F4 strict). "pending" only when nothing is known yet.
        let reason = pending && sendPolicy != .confirm ? "pending" : e2eeDegradedReason ?? ""
        return "\(record)|\(reason)"
    }

    func hasConfirmed(pending: Bool) -> Bool {
        // The tier-downgrade ask is answered only by its own "send without encryption" (SealedModels.accept).
        guard !sealedModelWentPlain else { return false }
        return confirmationKey(pending: pending).map(confirmedDegrades.contains) ?? false
    }

    /// `answering`: the ask that was on screen, captured with the tap. Another ask's "send anyway" never disarms.
    func rememberConfirmation(pending: Bool, answering ask: E2EEAsk.Kind) {
        if sealedModelWentPlain, let provider = activeProvider {
            if ask == .tierDowngrade { sealedModels.accept(provider.model) }
            return
        }
        if let key = confirmationKey(pending: pending) { confirmedDegrades.insert(key) }
    }

    /// The policy the composer asks with: a confirm already given for this record and reason doesn't ask again.
    var sendPolicyAfterConfirmations: TrustSendPolicy {
        sendPolicy == .confirm && hasConfirmed(pending: false) ? .allow : sendPolicy
    }

    /// Older than `attestationMaxAge`, and the refetch failed.
    func recordIsStaleAndUnrefreshable(_ record: AttestationRecord) -> Bool {
        attestationFetchFailed && now().timeIntervalSince(record.fetchedAt) > Self.attestationMaxAge
    }

    var effectiveMismatchCount: Int {
        #if DEBUG
        if let seeded = Self.seededState, seeded.mismatchCount > 0 { return seeded.mismatchCount }
        #endif
        return mismatchedResponseCount
    }

    /// Combined security state derived from attestation + E2EE status.
    var attestationState: AttestationState {
        #if DEBUG
        if let seeded = Self.seededState { return seeded.state }
        #endif
        // NO PLATFORM GUARD HERE, DELIBERATELY.
        //
        // This whole computation used to sit inside `#if os(iOS)` with an
        // `#else return .none`, carried in mechanically by the AppManager
        // refactor (3500bd7) rather than decided. The effect on macOS was that
        // every fail-closed check below — code identity, recipe integrity, image
        // provenance, DCAP verdict, nonce echo, GPU and TLS attestation, E2EE key
        // binding to a verified model TEE — did not run, and every provider
        // reported "nothing to attest" while the UI looked like it had checked.
        //
        // Nothing in here is platform-specific: it reads model state and returns
        // an enum. An app whose stated value is verified confidential inference
        // must not silently answer `.none` on a platform it ships.
        guard let provider = activeProvider, provider.capabilities.contains(.attestation) else { return .none }
        // near.ai serves no confidential endpoint for this model — it can't be
        // attested, so present it as a plain non-attestable model rather than
        // spinning on "verifying" forever.
        if noConfidentialEndpoint { return .none }
        guard let attestation else {
            return attestationFetchFailed ? .degraded : .verifying
        }
        // A record past its age whose refetch failed is not still verified: soft, the send asks (T5).
        if recordIsStaleAndUnrefreshable(attestation) { return .degraded }
        // Fail-closed: if the manifest we were shown does not match what the
        // enclave actually booted, the code identity is broken regardless of E2EE.
        if attestation.codeIdentityVerified == false { return .degraded }
        // The gateway's quote doesn't cover the key it serves, or its boot log contradicts its quote (C1, C2).
        if attestation.gatewayEvidenceBroken { return .degraded }
        // Fail-closed: the running recipe (inner compose) did not match the hash
        // the signed action log pinned — the config that launched the model
        // enclave is unverified/tampered. This is the trust seam's load-bearing
        // check; a transient fetch failure (`.fetchFailed`) deliberately does
        // NOT reach here, so a GitHub blip never masquerades as tamper.
        if modelComposeIntegrityFailed { return .degraded }
        // The action log, the boot log (or its absence) or a running compose file contradicts the hardware (trust scope). Image
        // provenance is information only (1.1.2): never add it back here.
        if trustScope?.hardBreak == true || listedScopeBroken { return .degraded }
        // Fail-closed: real DCAP verification is the authoritative quote
        // verdict. A hard failure — quote doesn't verify, collateral
        // unavailable, or TCB revoked — breaks the hardware root of trust.
        // Out-of-date TCB is flagged in the sheet, not degraded (matching
        // near.ai's own verifier). nil = still in flight.
        if dcapVerification?.hasHardFailure == true { return .degraded }
        // Fail-closed: a quote that does not echo our request nonce may be a
        // replay of an older attestation.
        if attestation.nonceEchoed == false { return .degraded }
        // C3: a listed enclave holding the same key failed a check, or the read enclave isn't one near.ai lists (or its
        // report names another instance than its boot log).
        if attestation.candidatesBroken || attestation.readInstanceBroken { return .degraded }
        // Fail-closed: GPU evidence that didn't verify — whether NVIDIA rejected
        // it (hard) or NRAS was simply unreachable (inconclusive) — breaks the
        // GPU half of the trust chain either way. Both degrade; only a genuine
        // rejection is HARD (see `degradeIsHardFailure`). nil = in flight.
        if gpuAttestation?.isUnverified == true { return .degraded }
        // Fail-closed: TLS attestation that didn't verify — a fingerprint
        // mismatch (hard, possible MITM) or an unreachable/unparseable check
        // (inconclusive) — means the connection isn't provably terminating in
        // the enclave. `.notPerformed` (no direct host) is neutral; nil = in flight.
        if tlsAttestation?.isUnverified == true { return .degraded }
        // Intel couldn't be asked about a quote: soft, the send asks (near-send-gate-rule).
        if couldntCheckHardware { return .degraded }
        // near.ai's tier list never came: can't check, soft, the send asks (formal/ TierTimeout).
        if tierGaveUp { return .degraded }
        // C3: the list of enclaves holding the key never came, came empty or over the cap: no sealed send (`sendPolicy`).
        if attestation.modelCandidatesListFailed { return .degraded }
        // The read node's report never came: nothing names the read enclave, so no sealed send (`sendPolicy`).
        if attestation.readReportUnreached { return .degraded }
        // near.ai rejected the key the record was asked with: soft, and no send (`keyRejectedAsks`).
        if attestation.keyRejected { return .degraded }
        // Rule 7: no gateway evidence, so no pin for the chat: soft, the send asks (formal GatewayPin NoSilentUnpinnedSend).
        if gatewayUnchecked { return .degraded }
        // Fail-closed: a present-but-malformed key is a broken E2EE promise,
        // not "no E2EE expected". Both `e2eeDegradedReason` and
        // `e2eeBindingIntact` require `key.count == 32`; without this gate a
        // wrong-length key with a verified model quote read as `.ok` (green
        // chip) because `e2eeKeyBoundToModelTEE` returns nil — not false —
        // when the length is wrong.
        if let key = attestation.modelEd25519PubKey, key.count != 32 { return .degraded }
        let e2eeExpected = attestation.modelEd25519PubKey != nil
        if e2eeExpected {
            // After a request: reflect actual result.
            if lastRequestUsedE2EE == false { return .degraded }
            // E2EE key must be cryptographically bound to a verified model TEE.
            // If model attestation was parsed, check TDX verification + key binding.
            if let mqv = attestation.modelQuoteVerification {
                if !mqv.isVerified { return .degraded }
                if attestation.e2eeKeyBoundToModelTEE == false { return .degraded }
                // DCAP, GPU or TLS still in flight: the same predicate the send gate waits on.
                if verdictsPending { return .verifying }
                // The near.ai tier is still unknown: it could resolve to third-party and the send go plain, so never
                // "verified" yet (`verdictsPending` holds the send).
                if deadline.tier(for: provider.model) == .unknown { return .verifying }
                return .ok
            }
            // No model attestation available — can't confirm E2EE key provenance.
            return .degraded
        }
        // Attestation available but no Ed25519 key — TEE verified, no E2EE possible.
        return .degraded
    }

    /// Human-readable reason why E2EE is not available. Non-nil only when the provider
    /// supports attestation but E2EE cannot be established.
    var e2eeDegradedReason: String? {
        guard let provider = activeProvider, provider.capabilities.contains(.attestation) else { return nil }
        // The key is the cause, so it is named first; a hard break keeps its own line (`keyRejectedAsks`).
        if keyRejectedAsks { return KeyRejectedCopy.reason }
        guard let attestation else {
            if directHostMissing { return "near.ai lists no confidential host for this model yet." }
            if attestationFetchFailed { return "couldn't reach the attestation server." }
            return nil // still loading
        }
        if recordIsStaleAndUnrefreshable(attestation) { return "couldn't reach the attestation server." }
        let listedIDs = attestation.modelCandidates?.enclaves.map(\.instanceID) ?? []
        if let dcap = dcapVerification, dcap.hasHardFailure {
            let readListedFailed = zip(listedIDs, dcap.listed).contains { attestation.isReadInstance($0) && $1.isHardFailure }
            let readLegFailed = readListedFailed || [dcap.gateway, dcap.model, dcap.gpu].contains { $0?.isHardFailure == true }
            return readLegFailed ? ReadEnclaveReason.dcap : ListedEnclaveReason.enclaveFailed
        }
        // Mirror every degrade condition in `attestationState` so the alert
        // names the actual cause — an unexplained block gets misattributed to
        // whatever flag happens to be visible (e.g. an out-of-date TCB, which
        // deliberately does NOT degrade).
        if attestation.codeIdentityVerified == false { return ReadEnclaveReason.code }
        if case .mismatch? = attestation.gatewayTLSBinding { return GatewayTLSBinding.reasonLine }
        if case .mismatch? = attestation.gatewayBootLog { return GatewayBootLog.reasonLine }
        if modelComposeIntegrityFailed {
            return trustScope?.binding == .bound
                ? "the running recipe doesn't match the signed action log, so the launched configuration is unverified."
                : TrustScopeText.runningMismatchUnsignedBanner
        }
        if let reason = trustScope.flatMap(Self.readScopeReason) { return reason }
        if attestation.readInstanceIDContradicted { return TrustScopeText.bootLogBanner }
        // Before the listed lines: with the read enclave unnamed or unlisted, no listed entry can be called "another enclave".
        if attestation.readInstanceUnlisted { return ReadEnclaveReason.notListed }
        for (i, scope) in (listedTrustScopes ?? []).enumerated() {
            // The read enclave listed: every line about it is its own, never "another enclave".
            if i < listedIDs.count, attestation.isReadInstance(listedIDs[i]), let reason = Self.readScopeReason(scope) {
                return reason
            }
            if case .mismatch = scope.binding { return ListedEnclaveReason.enclaveFailed }
            if case .mismatch = scope.boot { return ListedEnclaveReason.bootLog }
            if scope.hardBreak { return ListedEnclaveReason.enclaveFailed }
        }
        if attestation.nonceEchoed == false { return ReadEnclaveReason.nonce }
        if let reason = attestation.candidatesReason { return reason }
        if couldntCheckHardware {
            // Only listed quotes unchecked: name the listed enclaves, never the read one's Intel line.
            let readLegUnchecked = dcapVerification.map { [$0.gateway, $0.model, $0.gpu].contains { $0?.isUnchecked == true } } == true
                || trustScope?.binding == .unchecked || listedTrustScopes?.contains { $0.binding == .unchecked } == true
            return readLegUnchecked ? "intel's hardware check couldn't be completed (service unreachable)."
                                    : KeyCustodyCopy.listedSentence(.unfinished)
        }
        // A check that failed inside teemoon proved nothing about the service: say so, not "unreachable".
        if case .inconclusive(NRASVerification.teemoonFault)? = gpuAttestation { return NRASVerification.teemoonFault }
        if case .inconclusive(NRASVerification.teemoonFault)? = tlsAttestation { return NRASVerification.teemoonFault }
        // No GPU evidence was sent: nothing was unreachable, so never "(service unreachable)".
        if case .inconclusive(NRASVerification.evidenceAbsent)? = gpuAttestation { return NRASVerification.evidenceAbsent }
        if case .listedFailed? = gpuAttestation { return ListedEnclaveReason.enclaveFailed }
        if case .listedInconclusive? = gpuAttestation { return KeyCustodyCopy.listedSentence(.unfinished) }
        if let gpu = gpuAttestation, gpu.isUnverified {
            return gpu.isHardFailure
                ? "nvidia gpu attestation failed verification."
                : "nvidia gpu attestation couldn't be completed (service unreachable)."
        }
        if let tls = tlsAttestation, tls.isUnverified {
            return tls.isHardFailure
                ? "the model node's tls certificate doesn't match its attestation."
                : "teemoon couldn't check the model node's tls certificate (unreachable)."
        }
        if lastRequestUsedE2EE == false, let reason = lastE2EEFailReason {
            return reason
        }
        guard let key = attestation.modelEd25519PubKey, key.count == 32 else {
            return "the model's encryption key is unavailable."
        }
        if let mqv = attestation.modelQuoteVerification {
            if !mqv.isVerified { return ReadEnclaveReason.quoteFailed }
            if attestation.e2eeKeyBoundToModelTEE == false { return ReadEnclaveReason.keyNotBound }
        } else {
            return ReadEnclaveReason.keyNotBound
        }
        // The mildest reasons: last, so they never mask a worse one in the hero. A failed list is no send at all.
        if attestation.modelCandidatesListFailed { return ListedEnclaveReason.listFailed }
        if attestation.readReportUnreached { return "couldn't reach the attestation server." }
        if gatewayUnchecked { return GatewayNoEvidence.reasonLine }
        if tierGaveUp { return VerdictDeadline.tierReason }
        return nil
    }

    /// The read enclave's trust-scope line, for its own scope and for its listed copy alike: one rule.
    static func readScopeReason(_ scope: TrustScope) -> String? {
        if case .mismatch = scope.binding { return TrustScopeText.actionLogBanner }
        if case .mismatch = scope.boot { return TrustScopeText.bootLogBanner }
        if scope.boot == .absent { return TrustScopeText.bootRecordMissingBanner }
        guard scope.runningMismatch else { return nil }
        return scope.binding == .bound
            ? "the running recipe doesn't match the signed action log, so the launched configuration is unverified."
            : TrustScopeText.runningMismatchUnsignedBanner
    }

    /// Key bound to a verified model TEE; DCAP checked, GPU/TLS not in an unverified state (formal/ IntactBindingNeedsDcapChecked).
    /// Never use it as the send's seal predicate: that is `softButSealed` / `canSeal`.
    var e2eeBindingIntact: Bool {
        guard let att = attestation,
              dcapVerification?.hasHardFailure != true,
              // Not hard is not verified: a quote Intel couldn't check binds nothing (android's rule).
              !couldntCheckHardware,
              att.codeIdentityVerified != false,
              att.nonceEchoed != false, !att.candidatesBroken, !att.readInstanceBroken, !att.readReportUnreached,
              let key = att.modelEd25519PubKey, key.count == 32,
              att.modelQuoteVerification?.isVerified == true,
              att.e2eeKeyBoundToModelTEE != false else { return false }
        if gpuAttestation?.isUnverified == true { return false }
        if tlsAttestation?.isUnverified == true { return false }
        return true
    }

    /// Whether the current degrade is a HARD, adversarial integrity break
    /// (tamper, replay, MITM, an unbound/unverified key) as opposed to a
    /// transient/operational condition (verifier unreachable, an image still
    /// tracing to source). Drives the red-vs-orange hero tier: a hard break must
    /// render RED, never as a benign advisory. False whenever the session isn't
    /// degraded, or the only cause is soft (fetch failure, provenance still in
    /// flight, or E2EE simply unavailable with the key otherwise intact).
    var degradeIsHardFailure: Bool {
        #if DEBUG
        if let seeded = Self.seededState { return seeded.hardFailure }
        #endif
        guard attestationState == .degraded, let att = attestation else { return false }
        if att.codeIdentityVerified == false { return true }
        if att.gatewayEvidenceBroken { return true }
        if modelComposeIntegrityFailed { return true }
        if trustScope?.hardBreak == true || listedScopeBroken { return true }
        if dcapVerification?.hasHardFailure == true { return true }
        if att.nonceEchoed == false { return true }
        if att.candidatesBroken || att.readInstanceBroken { return true }
        // HARD only for a genuine negative verdict (NVIDIA rejection / nonce
        // replay; TLS fingerprint mismatch / binding failure). An unreachable
        // NRAS/TLS check is `.inconclusive` → soft: it still degrades (above),
        // but must never be branded tamper/MITM with a no-bypass block.
        if gpuAttestation?.isHardFailure == true { return true }
        if tlsAttestation?.isHardFailure == true { return true }
        if att.modelEd25519PubKey != nil {
            // Plaintext went out unsealed, or the key isn't bound to a verified
            // model TEE — both are hard breaks of the E2EE guarantee.
            if lastRequestUsedE2EE == false { return true }
            // A key no readable quote proves is unproven: whoever answered chose it. Never "still checking" (1.1.0 audit LOW).
            guard let mqv = att.modelQuoteVerification else { return true }
            if !mqv.isVerified { return true }
            if att.e2eeKeyBoundToModelTEE == false { return true }
        }
        // Remaining degrades — no Ed25519 key, a couldn't-check, or model attestation
        // simply unavailable — are advisory.
        return false
    }

    /// THE send gate, canonical. `.allow` sends; `.confirm` requires the user
    /// to see the degrade and choose; `.block` refuses outright. Every entry
    /// point that can start a generation — ChatView (via
    /// `ChatViewModel.sendPolicy(session:)`, which delegates here) and the
    /// Siri/Shortcuts `RequestLLMIntent` — must consult THIS property; a
    /// second derivation is exactly how the intent bypassed the gate.
    var sendPolicy: TrustSendPolicy {
        // Item 1: the capability guard below is exactly where a demoted model falls out, so this comes first.
        if sealedModelWentPlain { return .confirm }
        if keyRejectedAsks { return .block }
        let policy = TrustVerdict.sendPolicy(requiresConfirmation: requiresE2EEConfirmation,
                                             hardFailure: degradeIsHardFailure)
        // near.ai controls the list and is the party checked: a list that didn't load is never "send anyway" (the SDK's rule).
        // The same for a read node that never answered: nothing names the enclave the send would reach.
        return policy == .confirm && (enclaveListFailedAsks || readNodeUnreachedAsks) ? .block : policy
    }

    /// Whether sending a message requires user confirmation because E2EE is expected
    /// but cannot be established.
    var requiresE2EEConfirmation: Bool {
        guard let provider = activeProvider, provider.capabilities.contains(.attestation) else { return false }
        return attestationState == .degraded
    }
}
