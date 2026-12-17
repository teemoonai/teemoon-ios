//
//  NoVerifiedClaimTests.swift
//  teemoonTests
//
//  No "verified" claim on a trust surface unless the verdict is ok (formal/ NoVerifiedClaimUnlessOk). the maintainer's wording
//  go, pm 2026-12-02 (pm/features/intel-pcs-tls.md "WORDING GO 2026-12-02"): the hero meta line reads "checked …" in
//  every state ("could not verify" while paused); the copied report's first line says "(VERIFIED)" only when every
//  check passed, otherwise "(NOT FULLY VERIFIED)".
//
//  Before the fix: the meta line read "verified just now" beside "one reply didn't check out"; the report said
//  "(VERIFIED)" on the gateway quote alone through an Intel PCS outage; the re-check run titled a soft degrade
//  "verified hardware".
//

import Foundation
import Testing
@testable import teemoon

@Suite("No verified claim unless the verdict is ok")
@MainActor
struct NoVerifiedClaimTests {

    /// Intel's PCS is down: every collateral request fails the way the outage did.
    struct PCSDown: CollateralHTTPClient {
        func get(_ url: URL) async throws -> (body: Data, headers: [String: String]) {
            throw URLError(.cannotConnectToHost)
        }
    }

    static let upToDate = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")

    /// Every check passed: the healthy baseline. near.ai lists two enclaves (the read one first), each checked: without
    /// a list the sealed step reads "checking the enclaves near.ai listed" and the verdict is rightly not ok.
    static func healthy() -> ConfidentialSession {
        let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        session.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean])
        record.gpuNodeReportJSON = SendGateRuleTests.readReport(record.modelCandidates?.enclaves.first?.instanceID)
        session.attestation = record
        session.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches), TrustScope(binding: .bound, boot: .matches)]
        session.lastRequestUsedE2EE = true
        session.imageProvenance = .allVerified(verified: [], thirdParty: [])
        session.provenanceSettled = true
        var dcap = RecordDCAPVerification()
        dcap.gateway = upToDate; dcap.model = upToDate
        dcap.listed = [upToDate, upToDate]
        session.dcapVerification = dcap
        session.gpuAttestation = .verified
        session.tlsAttestation = .verified
        session.modelLayerVerification = .verified
        session.trustScope = TrustScope(binding: .bound, boot: .matches)
        return session
    }

    /// The model quote's DCAP verdict, run through the real verifier against a PCS that doesn't answer.
    static func pcsOutage() async throws -> ConfidentialSession {
        let snapshot = try CollateralServiceTests.loadSnapshot()
        let result = await DCAPVerifier(collateral: IntelPCSCollateralProvider(http: PCSDown()))
            .verify(quoteHex: snapshot.quoteHex, nowSecs: snapshot.nowSecs)
        #expect(result.isUnchecked, "precondition: an unreachable PCS is a couldn't-check, not evidence: \(result)")
        let session = healthy()
        session.dcapVerification?.model = result
        return session
    }

    /// What the trust ladder reads: its summary (TrustLadderView.summary) and its verdict.
    struct Surface {
        let name: String
        let summary: AttestationSummary
        let verdict: TrustVerdict
        var metaLine: String { summary.metaLine(verdict: verdict, now: summary.attestation?.fetchedAt ?? Date()) }
        var shareFirstLine: String {
            summary.shareText(verdictOk: verdict.isOk, e2eeMessageCount: 1, verifiedResponseCount: 1,
                              mismatchedResponseCount: 0).components(separatedBy: "\n")[0]
        }
        var runHero: (title: String, subtitle: String) { VerificationRunView.heroLines(summary: summary, verdict: verdict) }
        /// Every user-visible string the sweep reads.
        var strings: [String] {
            [verdict.heroTitle, verdict.heroSubtitle, metaLine, shareFirstLine, verdict.chipCaption,
             runHero.title, runHero.subtitle]
        }
    }

    static func surface(_ name: String, _ s: ConfidentialSession) -> Surface {
        let summary = AttestationSummary(
            attestation: s.attestation, state: s.attestationState, timedOut: false,
            provider: s.activeProvider,
            lastRequestUsedE2EE: s.lastRequestUsedE2EE, lastE2EEFailReason: s.lastE2EEFailReason,
            verifiedResponseCount: s.verifiedResponseCount, mismatchedResponseCount: s.effectiveMismatchCount,
            gatewayTrustResponseCount: s.gatewayTrustResponseCount,
            attestationFetchFailed: s.attestationFetchFailed, imageProvenance: s.imageProvenance,
            dcapVerification: s.dcapVerification, nrasVerification: s.gpuAttestation,
            listedTrustScopes: s.listedTrustScopes,
            tlsAttestation: s.tlsAttestation,
            modelLayerVerification: s.modelLayerVerification,
            degradeIsHardFailure: s.degradeIsHardFailure,
            e2eeIntact: s.e2eeBindingIntact,
            provenanceInconclusive: s.provenanceInconclusive, deadlinePassed: s.deadlinePassed)
        let verdict = s.trustVerdict(summary: summary, audit: (.reviewed, nil), providerDisplayName: "near.ai",
                                     isLocal: false, isSelfHosted: false)
        return Surface(name: name, summary: summary, verdict: verdict)
    }

    /// A positive "verified" claim. Negations say the opposite and are not claims: "not fully verified",
    /// "could not verify", "unverified", "not verified", "couldn't be verified", "isn't bound to verified hardware".
    static func claimsVerified(_ text: String) -> Bool {
        var t = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        for negation in ["not fully verified", "could not verify", "couldn't be verified", "unverified", "not verified",
                         "isn't bound to verified"] {
            t = t.replacingOccurrences(of: negation, with: "")
        }
        return t.contains("verified")
    }

    /// The named states: the healthy baseline, the PCS outage paused and after "send anyway", a record that never
    /// came, a stale record, still checking, a reply that didn't check out, a hard break, GitHub down.
    static func namedStates() async throws -> [Surface] {
        var out = [surface("healthy", healthy())]

        let outage = try await pcsOutage()
        out.append(surface("pcs outage, paused", outage))
        outage.rememberConfirmation(pending: false, answering: .verification)
        #expect(outage.sendPolicyAfterConfirmations == .allow, "precondition: send anyway answered the ask")
        out.append(surface("pcs outage, after send anyway", outage))

        let noRecord = healthy()
        noRecord.attestation = nil
        noRecord.attestationFetchFailed = true
        out.append(surface("no record, fetch failed", noRecord))

        let stale = healthy()
        stale.attestationFetchFailed = true
        let fetched = AttestationRecord.preview.fetchedAt
        stale.now = { fetched.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
        out.append(surface("stale record, refetch failed", stale))

        let checking = healthy()
        checking.attestation = nil
        out.append(surface("unchecked, verifying", checking))

        let checkingTLS = healthy()
        checkingTLS.tlsAttestation = nil
        out.append(surface("tls still checking", checkingTLS))

        let mismatch = healthy()
        mismatch.verifiedResponseCount = 2
        mismatch.mismatchedResponseCount = 1
        out.append(surface("a reply didn't check out", mismatch))

        let hard = healthy()
        hard.dcapVerification?.model = .failed("signature invalid")
        out.append(surface("hard break", hard))

        let github = healthy()
        github.imageProvenance = nil
        github.provenanceInconclusive = true
        out.append(surface("github down", github))
        return out
    }

    // MARK: - the baseline

    @Test func theHealthyBaselineIsOkAndSaysVerifiedOnlyInTheReport() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.surface("healthy", Self.healthy())
            #expect(s.summary.state == .ok)
            #expect(s.verdict.isOk, "the baseline must be ok, or every sweep below is vacuous")
            #expect(s.shareFirstLine == "near.ai TEE Attestation (VERIFIED)")
            #expect(s.metaLine.hasPrefix("checked just now"), "\(s.metaLine)")
        }
    }

    // MARK: - the hero meta line

    @Test func theMetaLineSaysCheckedNeverVerified() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for s in try await Self.namedStates() {
                #expect(!s.metaLine.lowercased().contains("verified"), "\(s.name): \(s.metaLine)")
                if s.verdict.sendPolicy != .allow {
                    #expect(s.metaLine.hasPrefix("could not verify"), "\(s.name) is paused: \(s.metaLine)")
                } else if s.summary.state != .verifying {
                    #expect(s.metaLine.hasPrefix("checked "), "\(s.name): \(s.metaLine)")
                }
            }
        }
    }

    @Test func theOutageIsPausedAndStaysCouldNotVerifyAfterSendAnyway() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let outage = try await Self.pcsOutage()
            #expect(outage.attestationState == .degraded)
            #expect(outage.sealedButHardwareUnconfirmed, "the outage's 'encrypted · hardware not confirmed'")
            #expect(Self.surface("paused", outage).metaLine.hasPrefix("could not verify"))
            outage.rememberConfirmation(pending: false, answering: .verification)
            let after = Self.surface("after send anyway", outage)
            #expect(!after.metaLine.lowercased().contains("verified"), "\(after.metaLine)")
            #expect(!after.verdict.isOk)
        }
    }

    @Test func theTimeFormsSayChecked() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let fresh = Self.surface("healthy", Self.healthy()).summary
            let record = try #require(fresh.attestation, "the session's own record: .preview stamps a new fetchedAt per read")
            #expect(fresh.timestampText(now: record.fetchedAt) == "checked just now")
            #expect(fresh.timestampText(now: record.fetchedAt.addingTimeInterval(90)) == "checked 1 min ago")
            #expect(fresh.timestampText(now: record.fetchedAt.addingTimeInterval(300)) == "checked 5 mins ago")
            let time = record.fetchedAt.formatted(date: .omitted, time: .shortened)
            #expect(fresh.timestampText(now: record.fetchedAt.addingTimeInterval(7200)) == "checked \(time)")
            let failed = Self.healthy()
            failed.attestationFetchFailed = true
            let refreshFailed = Self.surface("refresh failed", failed).summary
            let failedAt = try #require(refreshFailed.attestation).fetchedAt
            #expect(refreshFailed.timestampText(now: failedAt) == "checked just now (refresh failed)")
        }
    }

    // MARK: - the copied report

    @Test func theReportSaysVerifiedOnlyWhenTheVerdictIsOk() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for s in try await Self.namedStates() where s.summary.attestation != nil {
                let expected = s.verdict.isOk ? "near.ai TEE Attestation (VERIFIED)" : "near.ai TEE Attestation (NOT FULLY VERIFIED)"
                #expect(s.shareFirstLine == expected, "\(s.name)")
            }
            let outage = try await Self.pcsOutage()
            #expect(Self.surface("pcs outage", outage).shareFirstLine == "near.ai TEE Attestation (NOT FULLY VERIFIED)",
                    "the gateway quote verified, but Intel couldn't be asked about the model's")
        }
    }

    /// Intel's PCS unreachable: the model quote's DCAP was never checked, so its report row is "Incomplete", never "Verified".
    @Test func theReportsDCAPRowIsIncompleteDuringAPCSOutage() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let outage = Self.surface("pcs outage", try await Self.pcsOutage())
            let rows = outage.summary.shareText(verdictOk: outage.verdict.isOk, e2eeMessageCount: 1, verifiedResponseCount: 1,
                                                mismatchedResponseCount: 0).components(separatedBy: "\n")
            let dcap = rows.filter { $0.hasPrefix("Intel DCAP (dcap-qvl): ") }
            #expect(dcap.count == 1, "\(rows)")
            #expect(dcap.first?.hasPrefix("Intel DCAP (dcap-qvl): Incomplete") == true, "\(dcap)")
            #expect(!rows.contains { $0.hasPrefix("Intel DCAP (dcap-qvl): Verified") }, "\(dcap)")
        }
    }

    // MARK: - the re-check run

    @Test func theRunHeroNeverSaysVerifiedHardware() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for s in try await Self.namedStates() {
                let hero = s.runHero
                #expect(!hero.title.contains("verified hardware"), "\(s.name): \(hero.title)")
                #expect(!hero.subtitle.contains("hardware verified"), "\(s.name): \(hero.subtitle)")
                #expect(hero.title == s.verdict.heroTitle && hero.subtitle == s.verdict.heroSubtitle,
                        "\(s.name): the run's hero is the ladder's approved hero")
            }
        }
    }

    // MARK: - the sweep

    /// Every state the session can be in, the named ones and each sendgate.json vector: a "verified" claim on the
    /// hero, the meta line, the report's first line, the chip caption or the run's hero only when the verdict is ok.
    @Test func noSurfaceClaimsVerifiedUnlessTheVerdictIsOk() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            var surfaces = try await Self.namedStates()
            if let v = try SendGateRuleTests.vectors() {
                for vector in v.vectors {
                    surfaces.append(Self.surface("vector \(vector.name)", SendGateRuleTests().session(vector.change)))
                }
                #expect(surfaces.count > 30)
            }
            for s in surfaces {
                for text in s.strings where Self.claimsVerified(text) {
                    #expect(s.verdict.isOk, "\(s.name): \"\(text)\" with the verdict not ok")
                }
            }
        }
    }

    /// The copied report's per-check rows say "Verified" for that one check, whatever the verdict (not the label). Known
    /// claims, listed so a new one can't arrive unseen; a wording change to these needs the maintainer's go (pm 2026-12-02).
    static let knownReportRowClaims = [
        "Intel DCAP (dcap-qvl): Verified",
        "Code identity (manifest \u{2194} MRCONFIGID): Verified",
        "Image provenance (Sigstore/Rekor): Verified (",
        "Attestation freshness (nonce echo): Verified",
        "Response signatures (content binding + ecrecover): Verified",
    ]

    @Test func theReportsRowClaimsAreKnown() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            var surfaces = try await Self.namedStates()
            if let v = try SendGateRuleTests.vectors() {
                surfaces += v.vectors.map { Self.surface("vector \($0.name)", SendGateRuleTests().session($0.change)) }
            }
            var seen: [String: [String]] = [:]
            for s in surfaces where !s.verdict.isOk {
                let rows = s.summary.shareText(verdictOk: false, e2eeMessageCount: 1, verifiedResponseCount: 1,
                                               mismatchedResponseCount: 0).components(separatedBy: "\n").dropFirst()
                for row in rows where Self.claimsVerified(row) {
                    let known = Self.knownReportRowClaims.first { row.hasPrefix($0) }
                    #expect(known != nil, "\(s.name): an unlisted report claim \"\(row)\"")
                    if let known { seen[known, default: []].append(s.name) }
                }
            }
            for (claim, states) in seen.sorted(by: { $0.key < $1.key }) {
                print("KNOWN-CLAIM \(claim) | \(states.count) not-ok states | \(states.prefix(6).joined(separator: ", "))")
            }
        }
    }

    /// "N verified this session" (responseSigDetail) renders only on a mismatch (the ladder's and the run's .stuck
    /// signature step), where it reads "N mismatch of M" instead.
    @Test func theSessionCountDetailNeverRendersVerified() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for s in try await Self.namedStates() where s.summary.responseSigState == .stuck {
                #expect(!Self.claimsVerified(s.summary.responseSigDetail), "\(s.name): \(s.summary.responseSigDetail)")
            }
        }
    }

    /// The same rule over the verdict's own inputs: hero and chip never say verified, whatever the verdict.
    @Test func theVerdictsOwnSentencesNeverClaimVerified() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let states: [AttestationState] = [.ok, .degraded, .verifying]
            for state in states {
                for paused in [false, true] {
                    for hard in [false, true] {
                        for mismatches in [0, 1, 2] {
                            for passed in [false, true] {
                                let v = TrustVerdict.make(.init(attestationState: state, requiresConfirmation: paused,
                                                                degradeIsHardFailure: hard, mismatchedResponseCount: mismatches,
                                                                modelName: "GLM-5.3", e2eeKeyBound: true,
                                                                listedEnclaves: .checked, provenanceState: .done,
                                                                everyCheckPassed: passed))
                                for text in [v.heroTitle, v.heroSubtitle, v.chipCaption] where Self.claimsVerified(text) {
                                    #expect(v.isOk, "\(state) paused=\(paused) hard=\(hard) mismatches=\(mismatches): \(text)")
                                }
                                if v.isOk {
                                    #expect(state == .ok && !paused && !hard && mismatches == 0 && passed)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
