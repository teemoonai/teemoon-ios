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

    /// AMD's key server gave nothing for an AMD enclave and nothing valid was cached, or Intel for the gateway's or a
    /// listed enclave's quote, or this phone couldn't run an AMD or Intel check on any quote, a trust scope's compose-manager quote included, or NVIDIA's answer (its clock): no send, the ask offers re-verify or
    /// don't send. Never "send anyway" (the maintainer's call, 2026-12-17), and never evidence. So does near.ai's list of addresses that gave no answer.
    var hardwareUncheckedAsks: Bool {
        (endpointListUnanswered && attestation == nil || attestation?.amdUnreached == true || dcapVerification?.neverSends == true || tlsAttestation?.uncheckedNoSend == true
            || gpuAttestation?.uncheckedNoSend == true || TrustScope.notCheckedHere(read: trustScope, listed: listedTrustScopes))
            && !degradeIsHardFailure && !sealedModelWentPlain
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
        // Past its hour a record is another thing to answer for: never let a "send anyway" given before cover it.
        let record = "\(att.fetchedAt.timeIntervalSince1970)|\(att.gatewayNonce ?? att.gpuNonce ?? "")\(recordExpired(att) ? "|past its hour" : "")"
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
            if ask == .tierDowngrade { TierDowngrade.accept(provider, sealed: sealedModels) }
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
        attestationFetchFailed && recordExpired(record)
    }

    var effectiveMismatchCount: Int {
        #if DEBUG
        if let seeded = Self.seededState, seeded.mismatchCount > 0 { return seeded.mismatchCount }
        #endif
        return mismatchedResponseCount
    }

    /// Combined security state derived from attestation + E2EE status.
    var attestationState: AttestationState {
        #if TEEMOON_FRAME_LOG
        RowFrameLog.transcript("att-state", "")
        #endif
        #if DEBUG
        if let seeded = Self.seededState { return seeded.state }
        #endif
        // NO PLATFORM GUARD HERE, DELIBERATELY.
        //
        // This whole computation used to sit inside `#if os(iOS)` with an
        // `#else return .none`, carried in mechanically by the AppManager
        // refactor rather than decided. The effect on macOS was that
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
        if trustScope?.hardBreak == true || listedScopeBroken || knownMismatches.hasRunning { return .degraded }
        // Fail-closed: real DCAP verification is the authoritative quote
        // verdict. A hard failure — quote doesn't verify, collateral
        // unavailable, or TCB revoked — breaks the hardware root of trust.
        // Out-of-date TCB is flagged in the sheet, not degraded (matching
        // near.ai's own verifier). nil = still in flight.
        if dcapVerification?.hasHardFailure == true { return .degraded }
        // AMD's root (formal HardwareRoot): an AMD enclave or leg that is not verified is never ok, whatever the reason:
        // evidence, a CPU with no firmware floor, or AMD's key server not answering.
        if attestation.snpUnproven { return .degraded }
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
            if let verified = attestation.modelLegVerified {
                if !verified { return .degraded }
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

    /// The send ask's line for why E2EE is not established (kit sendgate reasonLine). Its wording lives in `verifyFailure`.
    var e2eeDegradedReason: String? { verifyFailure?.line }

    /// Why E2EE is not established: the check, and the ask's line for it. Non-nil only when the provider supports
    /// attestation but E2EE cannot be established. The trust page's header and step both read `plain` off this one
    /// value: never derive a second reason beside it.
    var verifyFailure: VerifyFailure? {
        typealias F = VerifyFailure
        // A standing block the record can't speak for (none came, or the model is no longer attested): the line is
        // the known finding's, never "couldn't reach the attestation server".
        if standingBlock, !hardFailure(countingUnconfirmed: true) {
            switch blockFraming {
            case .cannotRecheck: return F(.runningUnconfirmed, TrustScopeText.runningMismatchCannotRecheckBanner)
            case .failed: return F(.codeMismatch, TrustScopeText.runningMismatchSignedBanner)
            default: return F(.runningUnconfirmed, TrustScopeText.runningMismatchUnsignedBanner)
            }
        }
        // An unconfirmed or checking block carries only its own line; a failed one never carries theirs.
        switch blockFraming {
        case .unconfirmed: return F(.runningUnconfirmed, TrustScopeText.runningMismatchUnsignedBanner)
        case .checking: return F(.runningUnconfirmed, TrustScopeText.runningMismatchCheckingBanner)
        case .cannotRecheck: return F(.runningUnconfirmed, TrustScopeText.runningMismatchCannotRecheckBanner)
        case .failed: return failure(countingUnconfirmed: false)
        case .couldntCheck, nil: return failure(countingUnconfirmed: true)
        }
    }

    /// `countingUnconfirmed: false` skips every line whose cause is only a running file or recipe against a log no
    /// hardware confirms, so other evidence beside it is named. Only `verifyFailure` may pass false.
    private func failure(countingUnconfirmed: Bool) -> VerifyFailure? {
        typealias F = VerifyFailure
        // A read-scope line: only the unconfirmed-log line is `.runningUnconfirmed`, so the page never rewords it.
        func scoped(_ reason: String) -> F {
            F(reason == TrustScopeText.runningMismatchUnsignedBanner ? .runningUnconfirmed : .codeMismatch, reason)
        }
        guard let provider = activeProvider, provider.capabilities.contains(.attestation) else { return nil }
        // The key is the cause, so it is named first; a hard break keeps its own line (`keyRejectedAsks`).
        if keyRejectedAsks { return F(.keyRejected, KeyRejectedCopy.reason) }
        guard let attestation else {
            if endpointListUnanswered { return F(.checkUnfinished, SendRefusalDraftCopy.noAddress) }
            if directHostMissing { return F(.noHost, "near.ai lists no confidential host for this model yet.") }
            if attestationFetchFailed { return F(.nearUnreachable, F.unreachedLine) }
            return nil // still loading
        }
        // Evidence in the record outranks its age, as the block does.
        if recordIsStaleAndUnrefreshable(attestation), !hardFailure(countingUnconfirmed: countingUnconfirmed) { return F(.nearUnreachable, F.unreachedLine) }
        let listedIDs = attestation.modelCandidates?.enclaves.map(\.instanceID) ?? []
        // AMD's root judged these: its own line, never Intel's. Evidence about the gateway (a TDX guest) keeps its line first.
        if dcapVerification?.gateway?.isHardFailure != true, let line = attestation.snpHardReason { return F(.amdHardware, line) }
        if let dcap = dcapVerification, dcap.hasHardFailure {
            let readListedFailed = zip(listedIDs, dcap.listed).contains { attestation.isReadInstance($0) && $1.isHardFailure }
            let readLegFailed = readListedFailed || [dcap.gateway, dcap.model, dcap.gpu].contains { $0?.isHardFailure == true }
            if readLegFailed { return F(.readQuote, ReadEnclaveReason.dcap) }
            // Enclaves with no Intel quote fail DCAP by having none: their own line, after the gateway's below.
            if !attestation.listedCarryNoIntelQuote { return F(.listedQuote, ListedEnclaveReason.enclaveFailed) }
        }
        // Mirror every degrade condition in `attestationState` so the alert
        // names the actual cause — an unexplained block gets misattributed to
        // whatever flag happens to be visible (e.g. an out-of-date TCB, which
        // deliberately does NOT degrade).
        if attestation.codeIdentityVerified == false { return F(.codeMismatch, ReadEnclaveReason.code) }
        if case .mismatch? = attestation.gatewayTLSBinding { return F(.gatewayCertificate, GatewayTLSBinding.reasonLine) }
        if case .mismatch? = attestation.gatewayBootLog { return F(.codeMismatch, GatewayBootLog.reasonLine) }
        if attestation.listedCarryNoIntelQuote { return F(.listedEnclave, ListedEnclaveReason.noIntelQuote) }
        // What the hardware establishes about the read scope comes first: a contradicted log, a boot record.
        if let scope = trustScope, scope.confirmedBreak, !(scope.binding == .bound && modelComposeIntegrityFailed),
           let reason = Self.readScopeReason(scope) { return scoped(reason) }
        let logBound = trustScope?.binding == .bound
        if modelComposeIntegrityFailed {
            if logBound { return F(.codeMismatch, TrustScopeText.runningMismatchSignedBanner) }
            if countingUnconfirmed { return F(.runningUnconfirmed, TrustScopeText.runningMismatchUnsignedBanner) }
        }
        if countingUnconfirmed, let reason = trustScope.flatMap(Self.readScopeReason) { return scoped(reason) }
        if attestation.readInstanceIDContradicted { return F(.codeMismatch, TrustScopeText.bootLogBanner) }
        // Before the listed lines: with the read enclave unnamed or unlisted, no listed entry can be called "another enclave".
        if attestation.readInstanceUnlisted { return F(.notListed, ReadEnclaveReason.notListed) }
        for (i, scope) in (listedTrustScopes ?? []).enumerated() {
            // The read enclave listed: every line about it is its own, never "another enclave".
            if i < listedIDs.count, attestation.isReadInstance(listedIDs[i]), countingUnconfirmed || scope.confirmedBreak,
               let reason = Self.readScopeReason(scope) {
                return scoped(reason)
            }
            if case .mismatch = scope.binding { return F(.listedEnclave, ListedEnclaveReason.enclaveFailed) }
            if case .mismatch = scope.boot { return F(.listedEnclave, ListedEnclaveReason.bootLog) }
            if scope.confirmedBreak { return F(.listedEnclave, ListedEnclaveReason.enclaveFailed) }
            // Another enclave's file against a log of its own that no hardware confirms: unconfirmed, as the read one's.
            if countingUnconfirmed, scope.unconfirmedBreak { return F(.runningUnconfirmed, TrustScopeText.runningMismatchUnsignedBanner) }
        }
        // A file known from before, after what the scopes in hand say for themselves. Failed only when the log that
        // pinned it was bound.
        if knownMismatches.hasConfirmedRunning { return F(.codeMismatch, TrustScopeText.runningMismatchSignedBanner) }
        if countingUnconfirmed, knownMismatches.hasRunning { return F(.runningUnconfirmed, TrustScopeText.runningMismatchUnsignedBanner) }
        if attestation.nonceEchoed == false { return F(.nonce, ReadEnclaveReason.nonce) }
        if let reason = attestation.candidatesReason { return F(F.kind(candidates: attestation), reason) }
        // The rest of `hardFailure`'s evidence, before every line that says a check couldn't finish: a blocked send never names a busy service as
        // its cause while another check failed (2026-12-24).
        if case .listedFailed? = gpuAttestation { return F(.gpuEvidence, ListedEnclaveReason.enclaveFailed) }
        if gpuAttestation?.isHardFailure == true { return F(.gpuEvidence, "NVIDIA GPU attestation failed verification.") }
        if tlsAttestation?.isHardFailure == true { return F(.nodeCertificate, "the model node's tls certificate doesn't match its attestation.") }
        if let key = attestation.modelEd25519PubKey, key.count == 32 {
            if lastRequestUsedE2EE == false, let reason = lastE2EEFailReason { return F(.sendFailed, reason) }
            guard let verified = attestation.modelLegVerified else { return F(.keyNotBound, ReadEnclaveReason.keyNotBound) }
            // An AMD leg AMD couldn't be asked about is unproven, not evidence.
            if !verified, attestation.modelQuoteVerification != nil || !attestation.amdUnreached { return F(.readQuote, ReadEnclaveReason.quoteFailed) }
            if verified, attestation.e2eeKeyBoundToModelTEE == false { return F(.keyNotBound, ReadEnclaveReason.keyNotBound) }
        }
        // Before Intel's couldn't-check line: this one is no send, and the reader must learn why.
        if attestation.amdUnreached || tlsAttestation?.uncheckedNoSend == true {
            return F(.checkUnfinished, attestation.snpUncheckedReason ?? tlsAttestation?.reason ?? SNPReason.amdUnreachable)
        }
        // Intel's check that never sends: this phone couldn't run it, or Intel gave nothing and nothing is kept. The line says which.
        if let line = dcapVerification?.heldLine { return F(.checkUnfinished, line) }
        // The same for a compose manager's quote, which only the trust scope checks: never Intel's "unreachable" line below.
        if let line = TrustScope.notCheckedHereLine(read: trustScope, listed: listedTrustScopes) { return F(.checkUnfinished, line) }
        // And for NVIDIA's answer: this phone's clock, or a check that broke off here.
        if case .noSend(let line)? = gpuAttestation { return F(.checkUnfinished, line) }
        if couldntCheckHardware {
            // Only listed quotes unchecked: name the listed enclaves, never the read one's Intel line.
            let readLegUnchecked = dcapVerification.map { [$0.gateway, $0.model, $0.gpu].contains { $0?.isUnchecked == true } } == true
                || trustScope?.binding == .unchecked || listedTrustScopes?.contains { $0.binding == .unchecked } == true
            return F(.checkUnfinished, readLegUnchecked ? IntelCopy.unreachable : KeyCustodyCopy.listedSentence(.unfinished))
        }
        // A check that failed inside teemoon proved nothing about the service: say so, not "unreachable".
        if case .inconclusive(NRASVerification.teemoonFault)? = gpuAttestation { return F(.checkUnfinished, NRASVerification.teemoonFault) }
        if case .inconclusive(NRASVerification.teemoonFault)? = tlsAttestation { return F(.checkUnfinished, NRASVerification.teemoonFault) }
        // No GPU evidence was sent: nothing was unreachable, so never "(service unreachable)".
        if case .inconclusive(NRASVerification.evidenceAbsent)? = gpuAttestation { return F(.checkUnfinished, NRASVerification.evidenceAbsent) }
        if case .listedInconclusive? = gpuAttestation { return F(.checkUnfinished, KeyCustodyCopy.listedSentence(.unfinished)) }
        if gpuAttestation?.isUnverified == true { return F(.checkUnfinished, NRASVerification.unreachable) }
        if tlsAttestation?.isUnverified == true { return F(.checkUnfinished, "teemoon couldn't check the model node's tls certificate (unreachable).") }
        if lastRequestUsedE2EE == false, let reason = lastE2EEFailReason {
            return F(.sendFailed, reason)
        }
        guard let key = attestation.modelEd25519PubKey, key.count == 32 else {
            return F(.keyUnavailable, "the model's encryption key is unavailable.")
        }
        if let verified = attestation.modelLegVerified {
            if !verified { return F(.readQuote, ReadEnclaveReason.quoteFailed) }
            if attestation.e2eeKeyBoundToModelTEE == false { return F(.keyNotBound, ReadEnclaveReason.keyNotBound) }
        } else {
            return F(.keyNotBound, ReadEnclaveReason.keyNotBound)
        }
        // The mildest reasons: last, so they never mask a worse one in the hero. A failed list is no send at all.
        if attestation.modelCandidatesListFailed { return F(.listNotLoaded, ListedEnclaveReason.listFailed) }
        if attestation.readReportUnreached { return F(F.kind(gpuLeg: attestation.gpuLegFailure), F.unreachedLine) }
        if gatewayUnchecked { return F(.checkUnfinished, GatewayNoEvidence.reasonLine) }
        if tierGaveUp { return F(.checkUnfinished, VerdictDeadline.tierReason) }
        return nil
    }

    /// The read enclave's trust-scope line, for its own scope and for its listed copy alike: one rule.
    static func readScopeReason(_ scope: TrustScope) -> String? {
        if case .mismatch = scope.binding { return TrustScopeText.actionLogBanner }
        if case .mismatch = scope.boot { return TrustScopeText.bootLogBanner }
        if scope.boot == .absent { return TrustScopeText.bootRecordMissingBanner }
        guard scope.runningMismatch else { return nil }
        return scope.binding == .bound ? TrustScopeText.runningMismatchSignedBanner : TrustScopeText.runningMismatchUnsignedBanner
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
              !att.snpUnproven,
              let key = att.modelEd25519PubKey, key.count == 32,
              att.modelLegVerified == true,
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
    var degradeIsHardFailure: Bool { hardFailure(countingUnconfirmed: true) }

    /// A known mismatch stands for this provider and model: the send is blocked whatever else is true (`sendPolicy`).
    var standingBlock: Bool { !knownMismatches.isEmpty }

    /// How this block is worded, nil when nothing blocks hard, but for `.couldntCheck`: blocked without evidence (`hardwareUncheckedAsks`). Failed outranks the rest: unconfirmed or checking
    /// only while a running file or recipe against an unconfirmed log is the block's ONLY evidence.
    var blockFraming: BlockFraming? {
        guard hardFailure(countingUnconfirmed: true) else {
            // A standing block the record can't speak for: there is none, or the model is no longer attested.
            guard standingBlock else { return hardwareUncheckedAsks ? .couldntCheck : nil }
            if activeProvider?.capabilities.contains(.attestation) != true { return .cannotRecheck }
            return knownMismatches.hasConfirmedRunning ? .failed : .unconfirmed
        }
        guard !hardFailure(countingUnconfirmed: false) else { return .failed }
        // The read scope is still out: nothing says yet whether hardware confirms the log. No scope and no task is
        // a record with no read scope at all, which never will.
        if trustScope == nil, trustScopeTask != nil { return .checking }
        return .unconfirmed
    }

    /// `countingUnconfirmed: false` leaves out only a running file or recipe mismatch (found now or known from before
    /// a refresh) under a log that is not bound. Nothing but `blockFraming` may pass false: the gate always counts them.
    private func hardFailure(countingUnconfirmed: Bool) -> Bool {
        #if DEBUG
        if let seeded = Self.seededState { return seeded.hardFailure }
        #endif
        guard attestationState == .degraded, let att = attestation else { return false }
        if att.codeIdentityVerified == false { return true }
        if att.gatewayEvidenceBroken { return true }
        let logBound = trustScope?.binding == .bound
        // A known file is failed only when the log that pinned it was bound; the recipe goes by the read scope's log.
        if (modelComposeIntegrityFailed && logBound) || knownMismatches.hasConfirmedRunning { return true }
        if countingUnconfirmed, modelComposeIntegrityFailed || knownMismatches.hasRunning { return true }
        if let scope = trustScope, scope.confirmedBreak || (countingUnconfirmed && scope.unconfirmedBreak) { return true }
        if listedTrustScopes?.contains(where: { $0.confirmedBreak || (countingUnconfirmed && $0.unconfirmedBreak) }) == true {
            return true
        }
        if dcapVerification?.hasHardFailure == true { return true }
        // AMD evidence or an unjudged CPU blocks like a failed quote. AMD unreachable is not here:
        // an outage is never evidence (formal HardwareRoot OutageIsNeverEvidence); `hardwareUncheckedAsks` holds that send,
        // as it holds a check this phone couldn't run (Intel's `.notCheckedHere`).
        if att.snpHardBlock { return true }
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
            guard let verified = att.modelLegVerified else { return true }
            // An AMD leg AMD couldn't be asked about is unproven, not evidence (`snpHardBlock` took every other AMD case).
            if !verified { return att.modelQuoteVerification != nil || !att.amdUnreached }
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
        // Block first: a known mismatch for this provider and model blocks every send, plain included, with or
        // without a record, whether or not the model is still attested or was ever sealed. Never move this down.
        if standingBlock { return .block }
        if sealedModelWentPlain { return .confirm }
        if keyRejectedAsks { return .block }
        let policy = TrustVerdict.sendPolicy(requiresConfirmation: requiresE2EEConfirmation,
                                             hardFailure: degradeIsHardFailure)
        // near.ai controls the list and is the party checked: a list that didn't load is never "send anyway" (the SDK's rule).
        // The same for a read node that never answered: nothing names the enclave the send would reach.
        // And for AMD's key server: with nothing valid cached the hardware is unchecked, and that is no send either.
        return policy == .confirm && (enclaveListFailedAsks || readNodeUnreachedAsks || hardwareUncheckedAsks) ? .block : policy
    }

    /// Every check of a record in hand ended and the send is clear.
    var checkedClean: Bool {
        attestation != nil && activeProvider?.capabilities.contains(.attestation) == true && !sendPending && sendPolicy == .allow
    }

    /// The ask the send gate shows. `pendingAsk`: the composer's settle-timeout ask, nil when none is up. The only
    /// place an ask is chosen: the composer and the trust page's last sentence must never read two.
    /// Once nothing is still out, a soft ask says how the check ended, for a held message and a fresh tap alike.
    func e2eeAsk(pendingAsk: PendingKind?) -> E2EEAsk {
        // A known mismatch with no record, or on a model no longer attested: its own block ask, never a soft one. A
        // key near.ai rejected keeps the fix-key ask (nothing is sent there either, and retry can't help).
        if standingBlock, !degradeIsHardFailure, !keyRejectedAsks, let framing = blockFraming {
            return E2EEAsk.make(hardFailure: true, pendingAsk: nil, softButSealed: false, cause: e2eeDegradedReason,
                                framing: framing)
        }
        return e2eeAskTierDowngrade ?? e2eeAskGatewayUnchecked ?? E2EEAsk.make(
            hardFailure: degradeIsHardFailure, pendingAsk: pendingAsk,
            softButSealed: softButSealed, cause: e2eeDegradedReason,
            deadlinePassed: deadlinePassed, enclaveListFailed: enclaveListFailedAsks,
            keyRejected: keyRejectedAsks, readNodeUnreached: readNodeUnreachedAsks,
            hardwareUnchecked: hardwareUncheckedAsks, framing: blockFraming, checksEnded: !sendPending,
            noRecordYet: attestation == nil && attestationFetchInFlight && !attestationFetchFailed)
    }

    /// The held send's ask has no button that sends: the paused sheet must not promise a confirmation.
    var heldAskOffersNoSend: Bool { !e2eeAsk(pendingAsk: nil).offersSend }

    /// Whether sending a message requires user confirmation because E2EE is expected
    /// but cannot be established.
    var requiresE2EEConfirmation: Bool {
        guard let provider = activeProvider, provider.capabilities.contains(.attestation) else { return false }
        return attestationState == .degraded
    }
}
