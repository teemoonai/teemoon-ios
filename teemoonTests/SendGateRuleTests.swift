//
//  SendGateRuleTests.swift
//  teemoonTests
//
//  near-send-gate-rule (the maintainer 2026-11-06), run from conformance/sendgate.json so android holds the same table:
//  outages (Intel PCS, NVIDIA, the TLS probe, GitHub, near.ai) ask or pass, never block; every evidence case
//  blocks; a seal-holding soft state never reaches "send without encryption"; the audits index never gates.
//

import Foundation
@testable import NearAIInferenceSDK
@testable import NearAITrust
import Testing
import TDXQuoteVerifier
@testable import teemoon

@Suite("The send gate blocks only on evidence")
@MainActor
struct SendGateRuleTests {
    struct Vectors: Decodable {
        struct Vector: Decodable {
            let name: String; let change: [String: String]; let policy: String; let alert: String; let reasonLine: String?
            /// The ask's kind when the alert alone doesn't name it: "fixKey" (near.ai rejected the key, 0.8.0).
            var ask: String? = nil
            /// The change lands after a send that the baseline allowed: the next send reads it.
            var landsAfterSend: Bool? = nil
            /// The ask's buttons in order, as E2ESendChoice ids (0.9.3 askChoicesRule).
            var choices: [String]? = nil
        }
        struct Timeout: Decodable { let name: String; let sealed: Bool; let accepted: Bool; let outcome: String }
        struct PCSStatus: Decodable { let endpoint: String; let status: Int; let `class`: String }
        struct NRASTLSCase: Decodable { let check: String; let `case`: String; let `class`: String }
        let vectors: [Vector]
        let settleTimeout: [Timeout]
        struct Scope: Decodable {
            struct Key: Decodable, Equatable { let record: String; let reason: String }
            struct Gate: Decodable { let record: String; let reason: String; let policy: String; let pending: Bool; let sealed: Bool }
            let name: String; let confirmed: Key; let gate: Gate; let outcome: String
        }
        let confirmScope: [Scope]
        struct PendingSource: Decodable { let name: String; let pending: [String]; let ask: String; let confirmReason: String; var holds: Bool? = nil }
        let pendingSources: [PendingSource]
        struct ListedState: Decodable {
            struct Inputs: Decodable {
                var entries: [String]? = nil; var instances: [String]? = nil; var dcap: [String]? = nil; var gpu: String? = nil
                var scopes: [String]? = nil; var scopesMissing: Bool? = nil; var listFailed: Bool? = nil; var record: Bool? = nil
                /// Whom the read report names: the first listed (absent), "unlisted" (i9) or "unnamed".
                var readInstance: String? = nil
            }
            let name: String; let inputs: Inputs; let listed: String
        }
        let listedStates: [ListedState]
        let pcsStatus: [PCSStatus]
        let nrasTlsCases: [NRASTLSCase]
        /// Whether a send asks near.ai again before it asks the user (0.9.0). lastFetch: none | unavailable | keyRejected.
        struct SendRefetch: Decodable {
            let name: String; let hasRecord: Bool; let lastFetch: String; let secondsSinceAttempt: Double; let refetch: Bool
            /// Where the send asks: "confirm" | "block" (the composer's gate) or absent (prepareTurn); the rule is the same.
            var gate: String? = nil
        }
        let sendRefetch: [SendRefetch]
        /// 0.9.3 modelNameRule: what the model leg's report names, and whether that source gives a key.
        struct ModelName: Decodable { let name: String; let requestedModel: String; let reportModelName: String?; let key: String }
        let modelName: [ModelName]
        /// 0.9.4 encryptionVersionRule: what a v4 send does with each answer; run by E2EEV4SendTests (it owns V4Stub).
        struct EncryptionVersion: Decodable {
            let name: String; let requestVersion: String; let status: Int; let body: String
            let requests: Int; let versionsOnWire: [String]; let turn: String
        }
        let encryptionVersion: [EncryptionVersion]
        /// 0.9.6 lockScopeRule: the node the audit vectors' chat runs on.
        struct LockNode: Decodable {
            let host: String; let commit: String; let file: String; let fileSHA256: String
            let running: [String]; let path: [String]; let compose: String
        }
        /// 0.9.6 lockScopeRule: one condition, scoped to this chat's route (own) or not (other, none).
        struct LockVector: Decodable {
            struct Page: Decodable {
                let kind: String; let verdictClass: String
                var services: [String]? = nil; var image: String? = nil; var digest: String? = nil
                var scoped_by: String? = nil; var onNode: Bool? = nil
            }
            struct Incident: Decodable { let kind: String; let id: String }
            let pair: String; let name: String; let scope: String; let kind: String
            var change: [String: String]? = nil; var mismatches: Int? = nil; var switched: Bool? = nil
            var reverified: Bool? = nil; var mismatchesAfter: Int? = nil
            var page: Page? = nil; var chatPath: String? = nil; var incident: Incident? = nil
            var hero: String? = nil; var lock: String? = nil; var historical: String? = nil
        }
        let lockNode: LockNode
        let lockScope: [LockVector]
        /// 0.9.10 unboundCasesRule: the unbound-log rule cell by cell; run by UnboundRunningGateTests.
        struct UnboundCase: Decodable {
            let name: String; let binding: String
            var boot: String? = nil; var running: String? = nil; var recipe: String? = nil; var listed: String? = nil
            var beside: String? = nil; var landsAfterSend: Bool? = nil; var known: String? = nil; var after: String? = nil
            /// 0.9.11: the binding of the log that found a known file (default: `binding`).
            var foundUnder: String? = nil
            let policy: String; let ask: String; let reason: String?
        }
        let unboundCases: [UnboundCase]
        let unboundReasonLines: [String: String]
    }

    static func vectors(file: String = #filePath) throws -> Vectors? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/sendgate.json")
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    /// The SDK's name for the document each kit endpoint serves.
    static let pcsPiece = ["tcb": "tcb_info", "pckcrl": "pck_crl", "qeIdentity": "qe_identity", "rootCrl": "root_ca_crl"]
    static let pcsURLMark = ["tcb": "/tcb?", "pckcrl": "/pckcrl?", "qeIdentity": "/qe/identity", "rootCrl": "RootCA.der"]

    static let upToDate = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")

    /// The baseline, then the vector's one change.
    func session(_ change: [String: String]) -> ConfidentialSession {
        let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        session.attestationTask?.cancel()
        session.attestation = .preview
        session.lastRequestUsedE2EE = true
        session.imageProvenance = .allVerified(verified: [], thirdParty: [])
        session.provenanceSettled = true
        var dcap = RecordDCAPVerification()
        dcap.gateway = Self.upToDate; dcap.model = Self.upToDate
        session.gpuAttestation = .verified
        session.tlsAttestation = .verified
        var scope = TrustScope(binding: .bound, boot: .matches)
        var noReadScope = false   // no node quote: the read trust scope never runs
        let src = ActionLogReading.Source(commit: "c", file: "f", fileSHA256: "s")
        let svc = ActionLogReading.RunningService(service: "proxy", source: src, tag: nil, since: nil)
        for (key, value) in change {
            switch (key, value) {
            case ("dcap", "unchecked"): dcap.model = .unchecked("collateral: pcs unreachable")
            case ("dcap", "failed"): dcap.model = .failed("signature invalid")
            case ("pcs", let answer):
                let parts = answer.split(separator: ":").map(String.init)
                let error = NearAIError(.quoteCollateralUnavailable, details: ["service": "intel_pcs", "reason": "http_status", "status": .int(Int(parts[1])!),
                                                                               "collateral": .string(Self.pcsPiece[parts[0]]!)])
                dcap.model = DCAPVerification(.refused(error, on: .hardware), quoteHex: "")
            case ("listedDcap", "failed"): dcap.listed = [Self.upToDate, .failed("signature invalid")]
            case ("listedDcap", "unchecked"): dcap.listed = [Self.upToDate, .unchecked("collateral: pcs unreachable")]
            case ("listedDcap", "tcbRelaunchAdvised"):
                dcap.listed = [Self.upToDate, .verified(tcbStatus: DCAPTcbStatus(rawStatus: "TDRelaunchAdvised"), mrConfigIdHex: "", reportDataHex: ""),
                               Self.upToDate]
            case ("listedDcap", "secondOfThreeFailed"):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean, .clean])
                session.attestation = record
                dcap.listed = [Self.upToDate, .failed("signature invalid"), Self.upToDate]
            // The read enclave's own instance, listed (slot 2): each listed check failing on it.
            case ("listedDcap", "failedOnReadInstance"):
                session.attestation = Self.readListedSecond([.clean, .clean])
                dcap.listed = [Self.upToDate, .failed("signature invalid")]
            case ("listedNras", let kind) where kind.hasSuffix(Self.onReadInstance):
                session.attestation = Self.readListedSecond([.clean, .clean])
                let nvidia: NRASVerification = kind.hasPrefix("failed") ? .failed("NVIDIA rejected the evidence") : .inconclusive("NRAS unreachable")
                session.gpuAttestation = NRASVerification.worst([.verified, .listed(.verified, readInstance: false),
                                                                 .listed(nvidia, readInstance: true)])
            case ("listedEntry", let kind) where kind.hasSuffix(Self.onReadInstance):
                let bad = ModelCandidates.Mismatch(rawValue: String(kind.dropLast(Self.onReadInstance.count)))
                if bad == nil { Issue.record("unknown listedEntry \(kind)") }
                session.attestation = Self.readListedSecond([.clean, .mismatch(bad ?? .quoteInvalid)])
            case ("listedNras", "failed"): session.gpuAttestation = .listedFailed(nvidia: "NVIDIA rejected the evidence")
            case ("listedNras", "inconclusive"): session.gpuAttestation = .listedInconclusive(nvidia: "NRAS unreachable")
            case ("listedNras", "absent"): session.gpuAttestation = .listedInconclusive(nvidia: NRASVerification.evidenceAbsent)
            // Each per-entry check itself runs on the live list in ModelCandidatesTests; here the gate reads its result.
            case ("listedEntry", let kind):
                let bad: ModelCandidates.Mismatch? = switch kind {
                case "debugTd", "advertisedReportData": .quotePolicy
                case "mrConfig": .mrConfig
                case "nonce": .nonce
                case "keyNotInQuote": .keyNotInQuote
                default: nil
                }
                if bad == nil { Issue.record("unknown listedEntry \(kind)") }
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .mismatch(bad ?? .quoteInvalid), .clean])
                session.attestation = record
            // The same instance listed twice: it counts once, and a failing copy fails it.
            case ("listedDuplicate", let kind):
                var record = AttestationRecord.preview
                record.modelCandidates = Self.duplicated(second: kind == "secondCopyFails" ? .mismatch(.nonce) : .clean)
                // The read enclave is i1: the duplicated i0 is another enclave (on the read one it reads its own line).
                record.gpuNodeReportJSON = Self.readReport(Self.iid("i1"))
                session.attestation = record
            case ("dcap", "revoked"): dcap.model = .verified(tcbStatus: .revoked, mrConfigIdHex: "", reportDataHex: "")
            case ("nras", "inconclusive"): session.gpuAttestation = .inconclusive("NRAS unreachable")
            case ("nras", "failed"): session.gpuAttestation = .failed("NVIDIA rejected the evidence")
            case ("nras", "malformed"): session.gpuAttestation = .failed("GPU evidence payload unparseable")
            case ("nras", "teemoon"): session.gpuAttestation = .inconclusive(NRASVerification.teemoonFault)
            case ("tls", "inconclusive"): session.tlsAttestation = .inconclusive("probe unreachable")
            case ("tls", "failed"): session.tlsAttestation = .failed("fingerprint mismatch")
            case ("tls", "malformed"): session.tlsAttestation = .failed("attestation response missing TLS fields")
            case ("tls", "teemoon"): session.tlsAttestation = .inconclusive(NRASVerification.teemoonFault)
            case ("binding", "unchecked"): scope.binding = .unchecked
            // 0.9.9: no compose-manager quote. UnboundRunningGateTests feeds these vectors through TrustScope.run.
            case ("binding", "notBound"): scope.binding = .notBound
            case ("binding", "mismatch"): scope.binding = .mismatch(.actionsHash)
            case ("boot", "mismatch"): scope.boot = .mismatch(.rtmr3)
            case ("boot", "absent"): scope.boot = .absent
            // 1.1.2: the per-log fetch budget spent ends a row inconclusive, like an outage.
            case ("running", "budgetSpent"): scope.running = [.init(service: svc, outcome: .inconclusive)]
            case ("running", let outcome):
                scope.running = [.init(service: svc, outcome: RunningPairCheck.Outcome(rawValue: outcome)!)]
            case ("chatPath", "ambiguous"): scope.chatPath = .ambiguous("two services serve this host")
            case ("refetch", "failedStale"):
                session.attestationFetchFailed = true
                let fetched = AttestationRecord.preview.fetchedAt
                session.now = { fetched.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
            case ("image", "unpublished"):
                let ref = ProvenanceService.ImageRef(image: "nearaidev/compose-manager-launcher", digest: String(repeating: "a", count: 64))
                session.imageProvenance = .incomplete(verified: [], failures: [.init(ref: ref, reason: .unverified(.fetchFailed("HTTP 404")))],
                                                      thirdParty: [])
            case ("image", "failed"):
                let ref = ProvenanceService.ImageRef(image: "nearaidev/compose-manager-launcher", digest: String(repeating: "a", count: 64))
                session.imageProvenance = .incomplete(verified: [], failures: [.init(ref: ref, reason: .unverified(.malformedBundle("signature invalid")))],
                                                      thirdParty: [])
            case ("image", "inconclusive"):
                session.imageProvenance = nil
                session.provenanceInconclusive = true
            case ("recipe", "mismatch"): session.modelLayerVerification = .hashMismatch
            // S37: each through the check itself, on today's glm-5.3-flash quotes.
            case ("quote", "debug"):
                let quote = (try! LiveGLM53Reports.load()).model["intel_quote"] as! String
                dcap.model = .failed(QuoteChecks.failure(quoteHex: LiveGLM53Reports.withDebugBit(quote))!)
            case ("reportData", "mismatch"):
                let gw = (try! LiveGLM53Reports.load()).gatewayLeg
                dcap.gateway = .failed(QuoteChecks.failure(quoteHex: gw["intel_quote"] as! String,
                                                           advertisedReportData: LiveGLM53Reports.flipped(gw["report_data"] as! String))!)
            case ("modelMrConfig", "mismatch"):
                var record = AttestationRecord.preview
                record.modelComposeManifest = "services: {}"
                session.attestation = record
            case ("modelQuote", "absent"):
                session.attestation = Self.keyWithNoQuote()
            case ("nras", "absent"):
                var record = AttestationRecord.preview
                record.modelIntelQuote = "aa"
                record.nvidiaPayload = nil
                session.attestation = record
                session.verifyGPU(for: record)
            // The SDK seals only to a listed entry that passed: the read enclave must be one of the listed instances.
            // An entry with no instance_id parses to "": a read report naming "" or blanks is never that entry.
            // The read report's unsigned info.instance_id names another instance than its boot log replays to.
            case ("readInstance", "claimsAnotherID"):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean, .clean])
                record.gpuNodeReportJSON = Self.readReport(Self.iid("i0"), claimed: Self.iid("i9"))
                session.attestation = record
            // A read report with no node quote (no replayed id, no read trust scope) beside its listed copy (by the
            // unsigned field) with no boot log (audit via android).
            case ("readInstance", "noQuoteBesideListedBootAbsent"):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean])
                record.gpuNodeReportJSON = Self.readReport(Self.iid("i1"), quote: false)
                session.attestation = record
                session.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches), TrustScope(binding: .bound, boot: .absent)]
                noReadScope = true
            // Ids through ModelCandidates.enclaves on the live list's real quotes and boot logs (2026-11-19 capture).
            case ("liveList", let kind):
                let c = try! LiveCandidates.load()
                var list = c.list
                let elsewhere = Self.iid("i9")   // an id no listed boot log carries
                switch kind {
                case "entryClaimsAnotherID": list[2] = Self.claiming(list[2], String(repeating: "0", count: 40))
                case "entryClaimsTheReadID": list[1] = Self.claiming(list[1], elsewhere)
                case "readFromBootLog": break
                default: Issue.record("unknown liveList \(kind)")
                }
                var report = try! JSONSerialization.jsonObject(with: c.body) as! [String: Any]
                report["model_attestations"] = list
                let listed = ModelCandidates.enclaves(body: try! JSONSerialization.data(withJSONObject: report), nonce: c.nonce, sealedKey: c.key)
                var record = AttestationRecord.preview
                record.modelCandidates = listed
                record.gpuNodeReportJSON = Self.readReport(kind == "entryClaimsTheReadID" ? elsewhere : listed?.enclaves.first?.instanceID)
                session.attestation = record
            // The direct GPU-node leg gave no report beside a loaded list: no read trust scope either. 0.9.9: whatever
            // the kind it kept, the gate and the line are unreached's.
            case ("readInstance", let kind) where kind.hasPrefix("unreached"):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean, .clean])
                record.gpuNodeReportJSON = nil
                record.gpuIntelQuote = nil
                switch kind {
                case "unreached": record.gpuLegFailure = .unreachable
                case "unreachedRejected": record.gpuLegFailure = .rejected(status: 404)
                case "unreachedMisrouted": record.gpuLegFailure = .misrouted
                default: Issue.record("unknown readInstance \(kind)")
                }
                session.attestation = record
                noReadScope = true
            case ("readInstance", let kind) where kind.hasSuffix("BesideEmptyListed") || kind.hasSuffix("BesideBlankListed"):
                let id = kind.hasPrefix("empty") ? "" : " "
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidates.Listed(enclaves: [(id, "c0"), (Self.iid("i1"), "c1"), (Self.iid("i2"), "c2")].map {
                    ModelCandidates.Enclave(instanceID: $0.0, composeHash: $0.1, appID: "a", keyProviderID: nil, mrKMS: nil, result: .clean)
                })
                record.gpuNodeReportJSON = Self.readReport(id)
                session.attestation = record
            case ("readInstance", let kind):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean, .clean])
                record.gpuNodeReportJSON = Self.readReport(["listed": "i1", "unlisted": "i9"][kind].map(Self.iid))
                session.attestation = record
            // The read enclave's own listed entry fails its boot-log check: the read enclave's line.
            case ("candidates", "bootLogOnReadInstance"):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .mismatch(.bootLog), .clean])
                record.gpuNodeReportJSON = Self.readReport(Self.iid("i1"))
                session.attestation = record
            // C3: the listed enclaves (ModelCandidatesTests runs the checks themselves on the live list).
            case ("candidates", let kind):
                var record = AttestationRecord.preview
                // An empty or over-cap list is a list that didn't load (Packages/NearAITrust NearFetchTests).
                if ["listFailed", "listEmpty", "listOverCap"].contains(kind) { record.modelCandidatesListFailed = true } else {
                    let bad = ModelCandidates.Mismatch(rawValue: kind) ?? .mrConfig   // "mismatch": any check
                    record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .mismatch(bad), .clean])
                }
                session.attestation = record
            // The read enclave's own instance, listed (slot 2): any line about it is the read enclave's, never "another enclave".
            case ("listedScope", let kind) where kind.hasSuffix(Self.onReadInstance):
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidatesGateTests.listed([.clean, .clean])
                record.gpuNodeReportJSON = Self.readReport(Self.iid("i1"))
                session.attestation = record
                let bad = Self.listedScope(String(kind.dropLast(Self.onReadInstance.count)), svc)
                if bad == nil { Issue.record("unknown listedScope \(kind)") }
                session.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches)] + (bad.map { [$0] } ?? [])
            // A4: a listed enclave's trust scope (ListedTrustScopeTests runs TrustScope.run on the live list).
            case ("listedScope", let kind):
                let bad = Self.listedScope(kind, svc)
                if bad == nil { Issue.record("unknown listedScope \(kind)") }
                session.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches)] + (bad.map { [$0] } ?? [])
            // C1/C2 (docs/NEARAI_SDK_C.md): the preview gateway quote commits to no TLS key.
            case ("gwTls", "mismatch"):
                var record = AttestationRecord.preview
                record.gatewayTLS = GatewayTLSEvidence(fingerprint: String(repeating: "ab", count: 32),
                                                       peerSPKI: String(repeating: "ab", count: 32))
                session.attestation = record
            case ("gwTls", "absent"):
                var record = AttestationRecord.preview
                record.gatewayTLS = GatewayTLSEvidence(fingerprint: nil, peerSPKI: String(repeating: "ab", count: 32))
                session.attestation = record
            // Rule 7 (the maintainer 2026-11-18: b): the gateway leg never answered, so there is no pin.
            case ("gwTls", "none"):
                var record = AttestationRecord.preview
                record.gatewayTLS = nil
                session.attestation = record
            case ("gwBoot", "mismatch"):
                var record = AttestationRecord.preview
                record.gatewayBootLog = .mismatch(.rtmr3)
                session.attestation = record
            case ("audit", "leaks"): break   // nothing in the gate reads the audits index: see below
            // 0.9.3: no key from the model leg (none served, or a report that didn't name the model): what fetch() builds.
            case ("modelKey", "absent"), ("modelName", "absent"): session.attestation = Self.keyAbsent()
            case ("nearFetch", _): break   // after the loop: it marks whichever record the other changes left
            default: Issue.record("unknown change \(key)=\(value)")
            }
        }
        // The baseline's read enclave is one near.ai lists (the first), unless the vector is about that.
        if change["readInstance"] == nil, var record = session.attestation, record.gpuNodeReportJSON == nil,
           let first = record.modelCandidates?.enclaves.first {
            record.gpuNodeReportJSON = Self.readReport(first.instanceID)
            session.attestation = record
        }
        if let fetch = change["nearFetch"] { Self.applyNearFetch(fetch, to: session) }
        session.dcapVerification = dcap
        session.trustScope = noReadScope ? nil : scope
        return session
    }

    /// `leg:status:keyed|keyless` (0.8.0): what AttestationService.fetch leaves when near.ai answers `status` on `leg`
    /// (report, list, gateway = both, all = no record); KeyRejectedFetchTests runs the fetch itself on each.
    static func applyNearFetch(_ value: String, to session: ConfidentialSession) {
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count == 3, let status = Int(parts[1]) else { Issue.record("bad nearFetch \(value)"); return }
        let rejected = NearReports.rejectsKey(status: status, keyed: parts[2] == "keyed")
        switch parts[0] {
        case "all":
            session.attestation = nil
            session.attestationFetchFailed = true
            session.attestationKeyRejected = rejected
        case "report", "list", "gateway":
            var record = session.attestation ?? .preview
            if parts[0] != "report" {
                record.modelCandidates = nil
                record.modelCandidatesListFailed = true
            }
            record.keyRejected = record.keyRejected || rejected
            session.attestation = record
        default: Issue.record("unknown nearFetch leg \(value)")
        }
    }

    static let onReadInstance = "OnReadInstance"

    /// The preview record with these listed results, its read enclave the second listed (i1).
    static func readListedSecond(_ results: [ModelCandidates.Result]) -> AttestationRecord {
        var record = AttestationRecord.preview
        record.modelCandidates = ModelCandidatesGateTests.listed(results)
        record.gpuNodeReportJSON = readReport(Self.iid("i1"))
        return record
    }

    /// A harness label as the id dstack's boot log carries (hex of its bytes): what `ModelCandidates.enclaves` names an
    /// entry by. A blank label stays blank (no instance-id event is blank).
    nonisolated static func iid(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? label : Data(label.utf8).hexString
    }

    /// The read record's GPU-node report as dstack serves it: an RTMR3 `instance-id` event for `instanceID` and `system-ready`
    /// after it (hex; no event when nil, blank or not hex) in `info.tcb_info.event_log`, the node quote (`intel_quote`) whose RTMR3 the log replays to
    /// unless `replays` is false (none when `quote` is false), and the unsigned `info.instance_id` (`claimed`, by default
    /// `instanceID` itself).
    nonisolated static func readReport(_ instanceID: String?, claimed: String?? = .none, replays: Bool = true,
                                        quote: Bool = true) -> Data {
        var rows: [[String: Any]] = []
        var events: [BootLogReplay.Entry] = []
        if let id = instanceID, let payload = try? Data(hexString: id), !payload.isEmpty {
            let type: UInt32 = 134_217_729
            let digest = BootLogReplay.digest(of: .init(imr: 3, eventType: type, digest: Data(), event: "instance-id", payload: payload))
            events.append(.init(imr: 3, eventType: type, digest: digest, event: "instance-id", payload: payload))
            rows.append(["imr": 3, "event_type": Int(type), "digest": digest.hexString, "event": "instance-id",
                         "event_payload": payload.hexString])
            events.append(.init(imr: 3, eventType: type, digest: Data(), event: "system-ready", payload: Data()))
            rows.append(["imr": 3, "event_type": Int(type), "digest": "", "event": "system-ready", "event_payload": ""])
        }
        var body = Data(count: 584)
        let rtmr3 = replays ? BootLogReplay.replay(events) : Data(repeating: 0xEE, count: 48)
        body.replaceSubrange(472..<520, with: rtmr3)
        var info: [String: Any] = ["tcb_info": ["event_log": rows]]
        if let named = claimed ?? instanceID { info["instance_id"] = named }
        var report: [String: Any] = ["info": info]
        if quote { report["intel_quote"] = (Data(count: 48) + body).hexString }
        return try! JSONSerialization.data(withJSONObject: report)
    }

    /// A live list entry whose unsigned info.instance_id says `id` (its quote and boot log untouched).
    static func claiming(_ entry: [String: Any], _ id: String) -> [String: Any] {
        var entry = entry, info = entry["info"] as! [String: Any]
        info["instance_id"] = id
        entry["info"] = info
        return entry
    }

    /// One listed enclave's trust scope, by the kit's listedScope name.
    static func listedScope(_ kind: String, _ svc: ActionLogReading.RunningService) -> TrustScope? {
        switch kind {
        case "bindingMismatch": TrustScope(binding: .mismatch(.actionsHash), boot: .matches)
        case "bootMismatch": TrustScope(binding: .bound, boot: .mismatch(.rtmr3))
        case "bindingUnchecked": TrustScope(binding: .unchecked, boot: .matches)
        case "bootAbsent": TrustScope(binding: .bound, boot: .absent)
        case "bindingNotBound": TrustScope(binding: .notBound, boot: .matches)
        case "runningMismatch": {
            var s = TrustScope(binding: .bound, boot: .matches)
            s.running = [.init(service: svc, outcome: .mismatch)]
            return s
        }()
        default: nil
        }
    }

    private func alert(_ s: ConfidentialSession) -> String {
        switch s.sendPolicy {
        case .allow: "none"
        // A soft block that is neither the key nor the list (the read node unreached) is the unavailable ask.
        case .block: s.keyRejectedAsks || s.degradeIsHardFailure ? "blocked" : s.enclaveListFailedAsks ? "listFailed" : "unavailable"
        case .confirm: s.softButSealed ? "stillChecking" : "unavailable"
        }
    }

    /// The kit's choice ids.
    static func id(_ choice: E2EESendChoice) -> String {
        switch choice {
        case .retryVerification: "retryVerification"
        case .sendAnyway: "sendAnyway"
        case .dontSend: "dontSend"
        case .sendSealedUnconfirmed: "sendSealedUnconfirmed"
        case .wait: "wait"
        case .fixKey: "fixKey"
        }
    }

    /// The preview record as fetch() builds it when the model leg gave no key: no key, no model quote, no list asked.
    static func keyAbsent() -> AttestationRecord {
        let p = AttestationRecord.preview
        return AttestationRecord(
            composeHash: p.composeHash, mrtd: p.mrtd, osImageHash: p.osImageHash, modelOSImageHash: nil,
            intelQuote: p.intelQuote, composeManifest: p.composeManifest, gpuArch: p.gpuArch,
            gpuNodeComposeHash: p.gpuNodeComposeHash, gpuNodeComposeManifest: p.gpuNodeComposeManifest,
            modelFileHash: p.modelFileHash, modelComposePath: p.modelComposePath, modelComposeCommit: p.modelComposeCommit,
            modelComposeTag: p.modelComposeTag, modelDeployedAt: p.modelDeployedAt,
            modelPreviouslyDeployedAt: p.modelPreviouslyDeployedAt, signingAddress: p.signingAddress,
            gpuSigningAddress: p.gpuSigningAddress, modelEd25519PubKey: nil,
            quoteVerification: p.quoteVerification, gpuQuoteVerification: p.gpuQuoteVerification,
            modelQuoteVerification: nil, fetchedAt: p.fetchedAt, providerID: p.providerID, model: p.model)
    }

    /// Instance i0 listed twice, then i1: the second copy's result is `second`.
    static func duplicated(second: ModelCandidates.Result) -> ModelCandidates.Listed {
        ModelCandidates.Listed(enclaves: [(iid("i0"), ModelCandidates.Result.clean), (iid("i0"), second), (iid("i1"), .clean)].map {
            ModelCandidates.Enclave(instanceID: $0.0, composeHash: "c", appID: "a", keyProviderID: nil, mrKMS: nil, result: $0.1)
        })
    }

    /// The preview record with its model key kept and no model quote: what a report with a key and no readable quote parses to.
    static func keyWithNoQuote() -> AttestationRecord {
        var record = AttestationRecord.preview
        record.modelQuoteVerification = nil
        record.modelIntelQuote = nil
        return record
    }

    /// Audit v1.1.0-6c5f7a2 LOW: a key no quote proves blocks, and is never the "still checking" ask with send anyway.
    @Test func aModelKeyWithNoQuoteBlocks() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session(["modelQuote": "absent"])
            #expect(s.attestation?.modelEd25519PubKey?.count == 32)
            #expect(s.degradeIsHardFailure)
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "the encryption key isn't bound to verified hardware.")
        }
    }

    /// Audit 1.1.1: a listed enclave whose quote is signed by a key it carries itself blocks the send, through the gate.
    @Test func aForgedListedEnclaveBlocks() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try ForgedSibling.load()
            let s = session([:])
            #expect(s.sendPolicy == .allow)
            var record = s.attestation!
            record.modelCandidates = ModelCandidates.enclaves(body: f.listBody, nonce: f.nonce, sealedKey: f.sealedKey)
            s.attestation = record
            #expect(s.sendPolicy == .block)
            #expect(s.degradeIsHardFailure)
        }
    }

    /// Audit 1.1.1: a listed enclave's DCAP verdict gates like the model leg's: failure blocks, couldn't-check asks.
    @Test func aListedEnclavesDCAPGatesLikeTheModelLegs() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let failed = session(["listedDcap": "failed"])
            #expect(failed.sendPolicy == .block)
            #expect(failed.degradeIsHardFailure)
            let unchecked = session(["listedDcap": "unchecked"])
            #expect(unchecked.sendPolicy == session(["dcap": "unchecked"]).sendPolicy)
            #expect(!unchecked.degradeIsHardFailure)
        }
    }

    /// Audit 1.1.1 / release handoff (b): the forged quote as the read enclave's own, Intel unreachable. The local
    /// parse must refuse it, so the send blocks instead of asking "still checking" with send anyway.
    @Test func aForgedFirstEnclaveBlocksWhileIntelCannotBeReached() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let f = try ForgedSibling.load()
            let s = session(["dcap": "unchecked"])
            #expect(s.sendPolicy != .block)   // Intel unreachable alone asks
            let p = AttestationRecord.preview
            var record = AttestationRecord(
                composeHash: p.composeHash, mrtd: p.mrtd, osImageHash: p.osImageHash, modelOSImageHash: p.modelOSImageHash,
                intelQuote: p.intelQuote, composeManifest: p.composeManifest, gpuArch: p.gpuArch,
                gpuNodeComposeHash: p.gpuNodeComposeHash, gpuNodeComposeManifest: p.gpuNodeComposeManifest,
                modelFileHash: p.modelFileHash, modelComposePath: p.modelComposePath, modelComposeCommit: p.modelComposeCommit,
                modelComposeTag: p.modelComposeTag, modelDeployedAt: p.modelDeployedAt,
                modelPreviouslyDeployedAt: p.modelPreviouslyDeployedAt, signingAddress: p.signingAddress,
                gpuSigningAddress: p.gpuSigningAddress, modelEd25519PubKey: f.sealedKey,
                quoteVerification: p.quoteVerification, gpuQuoteVerification: p.gpuQuoteVerification,
                modelQuoteVerification: try TDXQuoteVerifier.verify(quoteHex: f.quoteHex),
                fetchedAt: p.fetchedAt, providerID: p.providerID, model: p.model)
            record.modelIntelQuote = f.quoteHex
            // The forged quote carries the record's own key and our nonce: only the QE binding can refuse it.
            #expect(record.e2eeKeyInModelReportData == true)
            s.attestation = record
            #expect(record.e2eeKeyBoundToModelTEE == false)
            #expect(s.sendPolicy == .block)
            #expect(s.degradeIsHardFailure)
        }
    }

    /// C1: a gateway whose quote doesn't cover its TLS key, or that left the key out when asked, blocks.
    @Test func aGatewayCertificateItsQuoteDoesNotCoverBlocks() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            for change in [["gwTls": "mismatch"], ["gwTls": "absent"]] {
                let s = session(change)
                #expect(s.attestationState == .degraded, "\(change)")
                #expect(s.degradeIsHardFailure, "\(change)")
                #expect(s.sendPolicy == .block, "\(change)")
                #expect(s.e2eeDegradedReason == GatewayTLSBinding.reasonLine, "\(change)")
            }
        }
    }

    /// Rule 7: no gateway evidence asks once per record, softly, with its own sheet; never a silent unpinned send.
    @Test func noGatewayEvidenceAsksBeforeASealedSend() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session(["gwTls": "none"])
            #expect(s.attestationState == .degraded)
            #expect(!s.degradeIsHardFailure)
            #expect(s.sendPolicy == .confirm)
            #expect(s.e2eeDegradedReason == GatewayNoEvidence.reasonLine)
            let ask = s.e2eeAskGatewayUnchecked
            #expect(ask?.title == GatewayNoEvidence.title)
            #expect(ask?.choices == [.sendSealedUnconfirmed, .dontSend])
            s.rememberConfirmation(pending: false, answering: ask?.kind ?? .verification)
            #expect(s.sendPolicyAfterConfirmations == .allow)
        }
    }

    /// The baseline record's gateway is bound: no ask, and the chat is pinned.
    @Test func theBaselineGatewayIsBound() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session([:])
            #expect(s.attestation?.gatewayTLSBinding == .bound)
            #expect(s.e2eeAskGatewayUnchecked == nil)
            #expect(s.sendPolicy == .allow)
        }
    }

    /// C2: the gateway's boot log against its own quote, as the model node's.
    @Test func aGatewayBootLogMismatchBlocks() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session(["gwBoot": "mismatch"])
            #expect(s.degradeIsHardFailure)
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == GatewayBootLog.reasonLine)
        }
    }

    @Test func everyVectorGivesItsPolicyAndAlert() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            #expect(v.vectors.count >= 16)
            for vector in v.vectors {
                let s = session(vector.change)
                let policy: String = switch s.sendPolicy { case .allow: "allow"; case .confirm: "confirm"; case .block: "block" }
                #expect(policy == vector.policy, "\(vector.name): \(policy)")
                #expect(alert(s) == vector.alert, "\(vector.name): \(alert(s))")
                if let line = vector.reasonLine { #expect(s.e2eeDegradedReason == line, "\(vector.name): \(s.e2eeDegradedReason ?? "nil")") }
                // The ask ChatView shows: fix key or don't send, never retry, exactly when the kit says so.
                let choices = ChatViewModel().e2eeAsk(session: s).choices
                if vector.ask == "fixKey" {
                    #expect(choices == [.fixKey, .dontSend], "\(vector.name): \(choices.map(\.label))")
                } else {
                    #expect(!choices.contains(.fixKey), "\(vector.name) offered fix key")
                }
                if let want = vector.choices {
                    #expect(choices.map(Self.id) == want, "\(vector.name): \(choices.map(Self.id))")
                }
                // 0.9.14 endedAskRule: these checks have ended, so a tap on send never says "still checking" (2026-12-24).
                if vector.alert == "stillChecking", s.e2eeAskGatewayUnchecked == nil {
                    let ask = ChatViewModel().e2eeAsk(session: s), cause = try #require(s.e2eeDegradedReason, "\(vector.name)")
                    #expect(ask.title == "couldn't check near.ai's hardware", "\(vector.name): \(ask.title)")
                    #expect(ask.message == "\(cause) if you send now, your message is locked to the model's key, but the hardware behind that key isn't confirmed.",
                            "\(vector.name): \(ask.message)")
                    #expect(ask.choices.map(\.label) == ["send anyway", "don't send"], "\(vector.name)")
                }
                // 0.9.9 unboundRunningRule: the same block, said as unconfirmed evidence.
                if vector.ask == "unconfirmed" {
                    let ask = ChatViewModel().e2eeAsk(session: s)
                    #expect(!ask.title.contains("check failed") && !ask.message.contains("tampered"),
                            "\(vector.name): \(ask.title) / \(ask.message)")
                }
            }
        }
    }

    // MARK: 0.9.6 lockScope: the locks take a warning colour only from this chat's model or route

    /// 1.2.0 retro (the maintainer 2026-12-13), after (an incident), (a FLUX finding on a shared node) and (a caveat
    /// naming other models) each turned a lock orange. Every lockScope vector, by the loop: own gives its lock and hero,
    /// other and none read as their kind's baseline. formal/TeemoonTrust.tla LockOnlyForOwnRoute.
    @Test func everyLockVectorTakesItsColourOnlyFromItsOwnRoute() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () throws in
            guard let v = try Self.vectors() else { return }
            #expect(v.lockScope.count >= 20)
            let sessionBaseline = lockAndHero(session([:]), audit: Self.emptyAudit())
            #expect(sessionBaseline.lock == "green" && sessionBaseline.hero == "ok", "the sendgate baseline reads green: \(sessionBaseline)")
            let auditBaseline = try Self.auditLock(nil, chatPath: "path", node: v.lockNode)
            #expect(auditBaseline.lock == "green" && auditBaseline.hero == "ok", "a verified node with no page reads green: \(auditBaseline)")
            for vector in v.lockScope {
                let got: (lock: String, hero: String)
                let baseline: (lock: String, hero: String)
                switch vector.kind {
                case "session":
                    let s = session(vector.change ?? [:])
                    if let n = vector.mismatches { s.mismatchedResponseCount = n }
                    if vector.switched == true {
                        s.clearDerivedState(resetCounts: true)
                        Self.adoptBaseline(s)
                    }
                    // 0.9.8: a same-model re-verify. Frozen, so adopt() keeps the planted verdicts and asks no network.
                    if vector.reverified == true {
                        s.freezeAttestationFixtures = true
                        let record = try #require(s.attestation, "\(vector.name)")
                        let provider = try #require(s.activeProvider, "\(vector.name)")
                        s.adopt(record, for: provider)
                        if let n = vector.mismatchesAfter { s.mismatchedResponseCount = n }
                    }
                    got = lockAndHero(s, audit: Self.emptyAudit()); baseline = sessionBaseline
                case "audit":
                    got = try Self.auditLock(vector.page, chatPath: vector.chatPath ?? "path", node: v.lockNode); baseline = auditBaseline
                case "incident":
                    let inc = try #require(vector.incident, "\(vector.name)")
                    got = lockAndHero(session([:]), audit: Self.incidentAudit(kind: inc.kind, id: inc.id)); baseline = sessionBaseline
                default:
                    Issue.record("unknown lockScope kind \(vector.kind)"); continue
                }
                switch vector.scope {
                case "own":
                    if let lock = vector.lock { #expect(got.lock == lock, "\(vector.name): lock \(got.lock)") }
                    if let hero = vector.hero { #expect(got.hero == hero, "\(vector.name): hero \(got.hero)") }
                case "other", "none":
                    #expect(got.lock == baseline.lock, "\(vector.name): another route's condition coloured the lock \(got.lock)")
                    #expect(got.hero == baseline.hero, "\(vector.name): another route's condition coloured the hero \(got.hero)")
                default:
                    Issue.record("unknown lockScope scope \(vector.scope)")
                }
            }
            for pair in Set(v.lockScope.map(\.pair)) {
                let scopes = Set(v.lockScope.filter { $0.pair == pair }.map(\.scope))
                #expect(scopes.contains("own") && (scopes.contains("other") || scopes.contains("none")), "\(pair): \(scopes)")
            }
            #expect(Set(v.lockScope.compactMap(\.historical)) == ["case 7", "case 8", "case 44"])
            #expect(Set(v.lockScope.compactMap(\.chatPath)) == ["path", "ambiguous", "untraceable"], "pending is no lockScope value")
        }
    }

    /// The fix must not reach past a resolved path: the pages of the off-path audit vectors still colour the lock when
    /// the path can't be traced (exposurescope decision 3: every service on the node is on it).
    @Test func offPathPagesStillCountOnAnUntracedPath() throws {
        guard let v = try Self.vectors() else { return }
        let names = ["review-leaks": "other/leaks-recipe-page-names-flux-beside-it",
                     "review-caveat": "other/compromisable-recipe-page-names-flux-beside-it",
                     "image-page": "other/leaks-image-page-for-flux-engine-beside-it"]
        for (pair, name) in names {
            let vector = try #require(v.lockScope.first { $0.name == name }, "\(pair)")
            let own = try #require(v.lockScope.first { $0.pair == pair && $0.scope == "own" })
            let got = try Self.auditLock(vector.page, chatPath: "ambiguous", node: v.lockNode)
            #expect(got.lock == own.lock && got.hero == own.hero, "\(name) on an ambiguous path: \(got)")
        }
    }

    /// The audit vectors' chat path is ChatPath's walk of the kit's node, through the nginx block that names its host.
    @Test func theLockNodeWalksToThisChatsEngine() throws {
        guard let v = try Self.vectors() else { return }
        let n = v.lockNode
        let walked = ConformanceExposureScopeVectors.walk(
            host: n.host, running: n.running, compose: n.compose,
            source: ActionLogReading.Source(commit: n.commit, file: n.file, fileSHA256: n.fileSHA256))
        guard case .path(let hops) = walked else { Issue.record("lockNode: \(walked)"); return }
        #expect(hops.map(\.service) == n.path)
    }

    /// The title lock and the trust hero as ChatView and TrustLadderView draw them.
    func lockAndHero(_ s: ConfidentialSession, audit: AuditIndex) -> (lock: String, hero: String) {
        let hero = TrustHero.severity(s, provider: s.activeProvider, audit: audit, timedOut: false)
        let chip = TitleTrust.chipMode(state: s.chipState, provider: s.activeProvider, isHardFailure: s.degradeIsHardFailure,
                                       hardwareUnconfirmedButSealed: s.sealedButHardwareUnconfirmed,
                                       mismatchCount: s.effectiveMismatchCount)
        return (Self.tint(TitleLockTint.of(chip: chip, state: s.chipState, hero: hero)), Self.severity(hero))
    }

    /// The next model's clean record after a switch, filled in only where the switch left nothing: a verdict the switch
    /// kept would still show.
    static func adoptBaseline(_ s: ConfidentialSession) {
        if s.attestation == nil { s.attestation = .preview }
        if s.imageProvenance == nil { s.imageProvenance = .allVerified(verified: [], thirdParty: []) }
        if s.dcapVerification == nil {
            var dcap = RecordDCAPVerification()
            dcap.gateway = upToDate; dcap.model = upToDate
            s.dcapVerification = dcap
        }
        if s.gpuAttestation == nil { s.gpuAttestation = .verified }
        if s.tlsAttestation == nil { s.tlsAttestation = .verified }
        if s.trustScope == nil { s.trustScope = TrustScope(binding: .bound, boot: .matches) }
        if s.lastRequestUsedE2EE == nil { s.lastRequestUsedE2EE = true }
    }

    static func emptyIndex() -> AuditIndex.Index {
        AuditIndex.Index(schema: 1, images: [:], sources: nil, projects: nil, tagAudits: nil, manifests: [:], measured: [],
                         os: nil, verdicts: nil)
    }

    static func emptyAudit() -> AuditIndex { AuditIndex(fixedIndex: emptyIndex(), loadedAt: Date()) }

    static func incidentAudit(kind: String, id: String) -> AuditIndex {
        var index = emptyIndex()
        index.incidents = .init(records: ["incidents/kit-lock-scope.md": AuditIndex.Incident(
            status: "open", summary: "kit", scope: [.init(kind: kind, id: id)],
            window: .init(from: "2026-11-06", to: nil), sources: nil)])
        return AuditIndex(fixedIndex: index, loadedAt: Date())
    }

    /// A verified session's lock and hero under the node's audit rollup, the index holding only `page`.
    static func auditLock(_ page: Vectors.LockVector.Page?, chatPath: String,
                          node: Vectors.LockNode) throws -> (lock: String, hero: String) {
        let source = ActionLogReading.Source(commit: node.commit, file: node.file, fileSHA256: node.fileSHA256)
        // 0.9.7: untraceable is a record the walk never runs on (PathTrace.untraceable), never pending.
        let trace: PathTrace = switch chatPath {
        case "ambiguous": .traced(.ambiguous("kit"))
        case "untraceable": .untraceable
        default: .traced(ConformanceExposureScopeVectors.walk(host: node.host, running: node.running,
                                                               compose: node.compose, source: source))
        }
        var enclavePages: [URL] = []
        var audit = emptyAudit()
        if let page {
            let recipe = page.kind == "recipe"
            let image = page.image ?? "", digest = page.digest ?? ""
            let images: [String: [String]] = recipe ? [:] : [image: [digest]]
            let manifests: [String: [String]] = recipe ? ["\(ProvenanceService.modelComposeRepo)/\(node.file)": [node.fileSHA256]] : [:]
            var index = AuditIndex.Index(schema: 1, images: images, sources: nil, projects: nil, tagAudits: nil,
                                         manifests: manifests, measured: [], os: nil, verdicts: nil)
            let bare = AuditIndex(fixedIndex: index)
            let found: URL? = recipe ? bare.manifestAuditURL(path: node.file, fileSHA256: node.fileSHA256)
                                     : bare.imageAuditURL(image: image, digest: digest)
            let url = try #require(found, "\(page)")
            let key = ConformanceExposureScopeVectors.page(url)
            let exposure: AuditIndex.Exposure = recipe
                ? AuditIndex.Exposure(summary: "r", scope_kind: "recipe", services: page.services)
                : AuditIndex.Exposure(summary: "i", scope_kind: "image", scoped_by: page.scoped_by)
            index.verdictClass = [key: page.verdictClass]
            index.exposure = [key: exposure]
            if page.onNode == true { enclavePages = [url] }
            audit = AuditIndex(fixedIndex: index, loadedAt: Date())
        }
        let rollup = ModelNodeAudit.rollup(enclavePages, covered: true, trace: trace, runningSources: [source],
                                           wholeHost: false, composeManager: nil, audit: audit)
        let hero = TrustVerdict.heroSeverity(.ok, auditState: rollup.state)
        return (tint(TitleLockTint.of(chip: .verified, state: .ok, hero: hero)), severity(hero))
    }

    static func tint(_ t: TitleLockTint) -> String {
        switch t { case .red: "red"; case .warningMark: "warningMark"; case .label: "label"; case .grey: "grey"; case .green: "green" }
    }

    static func severity(_ h: AttestationSummary.HeaderSeverity) -> String {
        switch h { case .ok: "ok"; case .advisory: "advisory"; case .failed: "failed"; case .neutral: "neutral" }
    }

    /// 0.9.3 modelNameRule: a model report gives a key only when it names the requested model.
    @Test func everyModelNameRowGivesItsKey() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            #expect(v.modelName.count >= 5)
            for row in v.modelName {
                var report: [String: Any] = ["signing_public_key": String(repeating: "ab", count: 32)]
                if let name = row.reportModelName { report["model_name"] = name }
                #expect((ModelCandidates.sealedKey([report], model: row.requestedModel) == nil ? "absent" : "present") == row.key, "\(row.name)")
            }
        }
    }

    /// 1.1.2 audit amendment: the running comparison never holds a send, but a mismatch it finds after one degrades the
    /// session, so the next send blocks like any late evidence.
    @Test func evidenceThatLandsAfterASendBlocksTheNextOne() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            let late = v.vectors.filter { $0.landsAfterSend == true }
            #expect(!late.isEmpty)
            for vector in late {
                let s = session([:])
                #expect(s.sendPolicy == .allow && !s.sendPending, "\(vector.name): the first send went out")
                s.lastRequestUsedE2EE = true
                let landed = session(vector.change)
                s.trustScope = landed.trustScope
                s.listedTrustScopes = landed.listedTrustScopes
                s.modelLayerVerification = landed.modelLayerVerification
                let policy: String = switch s.sendPolicy { case .allow: "allow"; case .confirm: "confirm"; case .block: "block" }
                #expect(policy == vector.policy, "\(vector.name): the next send \(policy)")
            }
        }
    }

    /// 1.1.2 listedStates: the five Listed states from the hardware and key checks only, never GitHub.
    @Test func everyListedStateRowGivesItsState() throws {
        guard let v = try Self.vectors() else { return }
        #expect(v.listedStates.count >= 15)
        for row in v.listedStates {
            let i = row.inputs
            let results: [ModelCandidates.Result] = (i.entries ?? ["clean", "clean", "clean"]).map {
                $0 == "clean" ? .clean : .mismatch(ModelCandidates.Mismatch(rawValue: $0)!)
            }
            let ids = (i.instances ?? results.indices.map { "i\($0)" }).map(Self.iid)
            var record = AttestationRecord.preview
            record.modelCandidates = ModelCandidates.Listed(enclaves: zip(ids, results).map {
                ModelCandidates.Enclave(instanceID: $0.0, composeHash: "c", appID: "a", keyProviderID: nil, mrKMS: nil, result: $0.1)
            })
            record.modelCandidatesListFailed = i.listFailed ?? false
            record.gpuNodeReportJSON = i.readInstance == "unreached" ? nil
                : Self.readReport(i.readInstance == "unnamed" ? nil : i.readInstance == "unlisted" ? Self.iid("i9") : ids.first)
            var dcap = RecordDCAPVerification()
            dcap.listed = (i.dcap ?? ["ok", "ok", "ok"]).map {
                switch $0 { case "failed": .failed("signature invalid"); case "unchecked": .unchecked("collateral: pcs unreachable"); default: Self.upToDate }
            }
            let gpu: NRASVerification = switch i.gpu {
            case "listedFailed": .listedFailed(nvidia: "NVIDIA rejected the evidence")
            case "listedInconclusive": .listedInconclusive(nvidia: "NRAS unreachable")
            default: .verified
            }
            let src = ActionLogReading.Source(commit: "c", file: "f", fileSHA256: "s")
            let svc = ActionLogReading.RunningService(service: "proxy", source: src, tag: nil, since: nil)
            func scope(_ token: String) -> TrustScope {
                var s = TrustScope(binding: .bound, boot: .matches)
                switch token {
                case "ok": break
                case "bindingMismatch": s.binding = .mismatch(.actionsHash)
                case "bootMismatch": s.boot = .mismatch(.rtmr3)
                case "bootAbsent": s.boot = .absent
                case "bindingUnchecked": s.binding = .unchecked
                case "bindingNotBound": s.binding = .notBound
                case "runningMismatch": s.running = [.init(service: svc, outcome: .mismatch)]
                case "runningInconclusive": s.running = [.init(service: svc, outcome: .inconclusive)]
                case "runningNotFetched": s.running = [.init(service: svc, outcome: .notFetched)]
                case "runningUnpublished": s.running = [.init(service: svc, outcome: .unpublished)]
                default: Issue.record("unknown scope \(token)")
                }
                return s
            }
            let scopes: [TrustScope]? = i.scopesMissing == true ? nil : (i.scopes ?? results.map { _ in "ok" }).map(scope)
            let got = KeyCustodyCopy.listed(record: i.record == false ? nil : record, dcap: dcap, gpu: gpu, scopes: scopes)
            #expect("\(got)" == row.listed, "\(row.name): \(got)")
        }
    }

    @Test func aSealHoldingSoftStateNeverOffersSendUnencrypted() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            for vector in v.vectors where vector.policy == "confirm" {
                let s = session(vector.change)
                if s.currentTEEContext()?.e2eePeer != nil {
                    #expect(alert(s) != "unavailable", "\(vector.name) reached 'couldn't lock this message'")
                } else {
                    // No key: nothing can be sent, so the ask never offers to send without encryption (0.9.3).
                    #expect(vector.alert == "unavailable", "\(vector.name): an unsealed confirm is the unavailable ask")
                    #expect(!ChatViewModel().e2eeAsk(session: s).choices.contains(.sendAnyway), "\(vector.name) offered send without encryption")
                }
            }
        }
    }

    /// F4: a confirmation counts only for the (record, reason) the gate reads after prepareTurn.
    @Test func aConfirmationIsScopedToItsRecordAndReason() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            #expect(v.confirmScope.count >= 6)
            for row in v.confirmScope {
                let accepted = row.confirmed == .init(record: row.gate.record, reason: row.gate.reason)
                let policy: TrustSendPolicy = switch row.gate.policy { case "block": .block; case "confirm": .confirm; default: .allow }
                let got = ChatViewModel.postPrepare(policy: policy, acceptedDegrade: accepted,
                                                    verdictsPending: row.gate.pending, sealed: row.gate.sealed)
                let name: String = switch got { case .proceed: "proceed"; case .confirmPending: "confirmPending"; case .refuse: "refuse" }
                #expect(name == row.outcome, "\(row.name): \(name)")
                // The chat raises a soft reason's question itself, over the held message; it never turns a refusal or a question into a send.
                let chat = ChatViewModel.askingNow(got, policy: policy, sealed: row.gate.sealed)
                #expect(chat == (name == "refuse" && policy == .confirm && row.gate.sealed ? .confirmPending : got), "\(row.name)")
            }
        }
    }

    /// S30 (sendgate.json 0.7.0 pendingSources): each hardware kind holds the send and is confirmed as "pending";
    /// image provenance and the running comparison never hold (holds: false).
    @Test func everyPendingSourceHoldsTheSendAndAsksItsQuestion() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            #expect(v.pendingSources.count >= 4)
            for source in v.pendingSources {
                let model = "zai-org/S30-PENDING-\(source.name)"
                var provider = Provider.nearAI
                provider.model = model
                let store = ProviderStore(inMemory: true)
                store.addProvider(provider)
                store.currentProviderID = provider.id.uuidString
                let tierKnown = !source.pending.contains("tier")
                if tierKnown { NearAIModelCatalog.recordTiers([model: .teeOwn]) }
                let live = ConfidentialSession(providers: store)
                live.attestationTask?.cancel()
                var record = AttestationRecord.preview
                record.model = model
                live.attestation = record
                live.lastRequestUsedE2EE = true
                live.imageProvenance = .allVerified(verified: [], thirdParty: [])
                live.provenanceSettled = true
                var dcap = RecordDCAPVerification()
                dcap.gateway = Self.upToDate; dcap.model = Self.upToDate
                live.dcapVerification = dcap
                live.gpuAttestation = .verified
                live.tlsAttestation = .verified
                live.trustScope = TrustScope(binding: .bound, boot: .matches)
                var held: [Task<Void, Never>] = []
                defer { held.forEach { $0.cancel() } }
                for kind in source.pending {
                    switch kind {
                    case "running":
                        // (a)(b) answered; the running comparison still fetching.
                        let t = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
                        held.append(t); live.runningComparisonTask = t
                    case "hardware":
                        live.tlsAttestation = nil
                        let t = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
                        held.append(t); live.tlsTask = t
                    case "staleRefetch":
                        let fetched = record.fetchedAt
                        live.now = { fetched.addingTimeInterval(ConfidentialSession.attestationMaxAge + 1) }
                        let t = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
                        held.append(t); live.attestationTask = t
                        live.attestationFetchInFlight = true
                    case "provenance":
                        live.imageProvenance = nil
                        live.provenanceSettled = false
                        let t = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
                        held.append(t); live.provenanceTask = t
                    case "tier": break
                    default: Issue.record("unknown pending kind \(kind)")
                    }
                }
                NearAIModelCatalog.$tierListSeenOverride.withValue(tierKnown ? nil : false) {
                    guard source.holds ?? true else {
                        #expect(!live.sendPending && !live.verdictsPending, "\(source.name) held the send")
                        #expect(live.sendPolicy == .allow && live.attestationState == .ok, "\(source.name): \(live.attestationState)")
                        return
                    }
                    #expect(live.sendPending, "\(source.name): nothing reads pending")
                    let ask = E2EEAsk.make(hardFailure: false, pendingAsk: live.pendingKind, softButSealed: live.softButSealed, cause: nil)
                    let askName = ask.title == E2EESendChoice.stillCheckingTitle ? "stillChecking" : ask.title
                    #expect(askName == source.ask, "\(source.name): asked \(askName)")
                    #expect(ask.choices.map(\.label) == ["send anyway", "wait"], "\(source.name)")
                    live.rememberConfirmation(pending: true, answering: .verification)
                    let key = live.confirmationKey(pending: true) ?? ""
                    #expect(key.hasSuffix("|\(source.confirmReason)"), "\(source.name): confirmed as \(key)")
                    #expect(live.hasConfirmed(pending: true))
                }
            }
        }
    }

    @Test func theSettleTimeoutAsksOnlyWhenTheSendWouldBeSealed() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            for t in v.settleTimeout {
                let got = ChatViewModel.postPrepare(policy: .allow, acceptedDegrade: t.accepted, verdictsPending: true, sealed: t.sealed)
                let name: String = switch got { case .proceed: "proceed"; case .confirmPending: "confirmPending"; case .refuse: "refuse" }
                #expect(name == t.outcome, "\(t.name): \(name)")
            }
            #expect(ChatViewModel.postPrepare(policy: .block, acceptedDegrade: true, verdictsPending: true, sealed: true) != .proceed,
                    "evidence still blocks at the timeout")
        }
    }

    /// The maintainer 2026-11-06 "yes block": Intel's 404 for a platform it doesn't know is evidence, so a forged quote
    /// with an unregistered FMSPC never reaches "send anyway". Every status is pinned so android agrees.
    @Test func everyIntelStatusHasItsClass() async throws {
        guard let v = try Self.vectors() else { return }
        let snapshot = try CollateralSnapshot.load()
        #expect(v.pcsStatus.contains { $0.endpoint == "tcb" && $0.status == 404 && $0.class == "hard" })
        for row in v.pcsStatus {
            // The snapshot answers every request except the one endpoint.
            let result = await DCAPService(services: .intel(snapshot, failing: (Self.pcsURLMark[row.endpoint]!, row.status))).check(snapshot.quoteHex)
            let got = result.isUnchecked ? "unchecked" : result.isHardFailure ? "hard" : "\(result)"
            #expect(got == row.class, "\(row.endpoint) \(row.status): \(got)")
        }
    }

    /// near-gate-nvidia-tls-split (the maintainer 2026-11-06): each case run through the real verifier lands in its class.
    /// outage = soft with its own reason, evidence = hard, teemoon = soft with the approved fault line.
    @Test func everyNVIDIAAndTLSCaseHasItsClass() async throws {
        guard let v = try Self.vectors() else { return }
        let nras = try NRASServiceTests.loadFixture()
        let tls = try TLSAttestationVerifierTests.load()
        func nrasResult(_ name: String) async -> NRASVerification? {
            switch name {
            case "nras-unreachable":
                return await nras.service(response: nil).verify(payloadJSON: nras.nvidiaPayload, expectedNonceHex: nras.requestNonce)
            case "jwks-unreachable":
                return await nras.service(response: nras.responseData, keysReachable: false)
                    .verify(payloadJSON: nras.nvidiaPayload, expectedNonceHex: nras.requestNonce)
            case "payload-unparseable":
                return await nras.service(response: nras.responseData).verify(payloadJSON: "not json", expectedNonceHex: nras.requestNonce)
            case "response-unrecognised":
                return await nras.service(response: Data("{}".utf8)).verify(payloadJSON: nras.nvidiaPayload, expectedNonceHex: nras.requestNonce)
            case "token-unrecognised":
                return await nras.service(response: Data(#"[["JWT","not-a-token"],{}]"#.utf8))
                    .verify(payloadJSON: nras.nvidiaPayload, expectedNonceHex: nras.requestNonce)
            case "signing-key-unknown-after-refetch":
                return await nras.service(response: nras.responseData, jwks: Data(#"{"keys":[]}"#.utf8))
                    .verify(payloadJSON: nras.nvidiaPayload, expectedNonceHex: nras.requestNonce)
            case "nonce-not-recorded":
                return await nras.service(response: nras.responseData).verify(payloadJSON: nras.nvidiaPayload, expectedNonceHex: nil)
            case "payload-absent":
                var record = AttestationRecord.preview
                record.modelIntelQuote = "aa"
                record.nvidiaPayload = nil
                let session = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
                session.attestationTask?.cancel()
                session.verifyGPU(for: record)
                return session.gpuAttestation
            default: return nil
            }
        }
        func tlsResult(_ name: String) -> TLSAttestation? {
            switch name {
            case "response-missing-fields":
                return TLSAttestationVerifier.verifyResponse(Data(#"{"signing_address":"0x00"}"#.utf8), liveCertDER: tls.certDER, nonceHex: tls.nonce).0
            case "quote-unparseable":
                return TLSAttestationVerifier.verifyBindings(quoteHex: "00", signingAddress: tls.signingAddress, signingAlgo: tls.signingAlgo,
                                                             tlsCertFingerprintHex: tls.tlsCertFingerprint, liveCertDER: tls.certDER, nonceHex: tls.nonce)
            case "address-or-fingerprint-encoding":
                return TLSAttestationVerifier.verifyBindings(quoteHex: tls.intelQuote, signingAddress: "0xzz", signingAlgo: tls.signingAlgo,
                                                             tlsCertFingerprintHex: tls.tlsCertFingerprint, liveCertDER: tls.certDER, nonceHex: tls.nonce)
            case "certificate-not-captured":
                return TLSAttestationVerifier.verifyResponse(Data("{}".utf8), liveCertDER: nil, nonceHex: tls.nonce).0
            case "certificate-malformed":
                return TLSAttestationVerifier.verifyBindings(quoteHex: tls.intelQuote, signingAddress: tls.signingAddress, signingAlgo: tls.signingAlgo,
                                                             tlsCertFingerprintHex: tls.tlsCertFingerprint, liveCertDER: Data([0x30, 0x03, 0x02]), nonceHex: tls.nonce)
            case "quote-unchecked":
                return TLSAttestationVerifier.withQuoteCheck(.verified, dcap: .unchecked("collateral: pcs unreachable"))
            default: return nil
            }
        }
        func klass(hard: Bool, reason: String?) -> String {
            hard ? "evidence" : reason == NRASVerification.teemoonFault ? "teemoon" : "outage"
        }
        #expect(v.nrasTlsCases.count >= 13)
        for row in v.nrasTlsCases {
            let got: String
            if row.check == "nras", let r = await nrasResult(row.case) {
                #expect(!r.isVerified, "\(row.case)")
                got = klass(hard: r.isHardFailure, reason: r.reason)
            } else if row.check == "tls", let r = tlsResult(row.case) {
                #expect(r.isUnverified, "\(row.case)")
                got = klass(hard: r.isHardFailure, reason: r.reason)
            } else {
                Issue.record("no driver for \(row.check)/\(row.case)"); continue
            }
            #expect(got == row.class, "\(row.check)/\(row.case): \(got)")
        }
    }

    /// trust-caption-sealed (the maintainer 2026-11-06): a seal-holding soft state titles "encrypted · hardware not
    /// confirmed" with the closed lock; a hard break and a missing key keep their own words.
    @Test func aSealHoldingSoftStateTitlesEncryptedHardwareNotConfirmed() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard let v = try Self.vectors() else { return }
            for vector in v.vectors {
                let s = session(vector.change)
                #expect(s.sealedButHardwareUnconfirmed == (vector.alert == "stillChecking"), "\(vector.name)")
            }
            #expect(TrustVerdict.chipCaption(mode: .softDegrade, state: .degraded, hardwareUnconfirmedButSealed: true)
                    == "encrypted · hardware not confirmed")
            #expect(TrustVerdict.chipCaption(mode: .softDegrade, state: .degraded) == "not end-to-end encrypted")
            #expect(TrustVerdict.chipCaption(mode: .hardBlock, state: .degraded, hardwareUnconfirmedButSealed: true)
                    == "check failed, sending blocked")
            let unsent = session(["dcap": "unchecked"])
            unsent.lastRequestUsedE2EE = false
            #expect(!unsent.sealedButHardwareUnconfirmed, "a request that went out plain is never titled encrypted")
        }
    }

    @Test func aConfirmIsAskedOncePerRecordAndReason() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session(["dcap": "unchecked"])
            #expect(s.sendPolicyAfterConfirmations == .confirm)
            s.rememberConfirmation(pending: false, answering: .verification)
            #expect(s.sendPolicyAfterConfirmations == .allow, "the same record and reason don't ask again")
            s.gpuAttestation = .inconclusive("NRAS unreachable")
            s.dcapVerification = { var d = RecordDCAPVerification(); d.model = Self.upToDate; return d }()
            #expect(s.sendPolicyAfterConfirmations == .confirm, "a different reason asks again")
        }
    }

    /// The maintainer asked whether the audits could block sends: they can't, and this keeps it so. The gate's code
    /// never names the audits index; a tripwire on the source, like the one that keeps ImageIO out.
    @Test func theGateNeverReadsTheAuditsIndex() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            guard TestFixture.sourceTreeAvailable() else { return }
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            for path in ["teemoon/Confidential/ConfidentialSession+Verdict.swift", "teemoon/Chat/ChatViewModel.swift",
                         "teemoon/Presentation/SendChoices.swift"] {
                let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
                #expect(!source.contains("AuditIndex") && !source.contains("auditState") && !source.contains("verdictClass"),
                        "\(path) reads the audits index")
            }
        }
    }
}
