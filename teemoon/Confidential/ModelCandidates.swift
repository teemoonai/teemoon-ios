//
//  ModelCandidates.swift
//  teemoon
//
//  SDK track C3 (docs/NEARAI_SDK_C.md §C3): every enclave near.ai lists for a model (gateway `?model=` →
//  `model_attestations[]`) holds the key a sealed request goes to, so each passes the checks the read one passes.
//  Residual, never to be called closed: the key is derived from app_id, so enclaves near.ai's key service admits but
//  doesn't list hold it too.
//

import Foundation
import NearAITrust
import TDXQuoteVerifier

enum ModelCandidates {
    enum Mismatch: String, Equatable, Sendable, CaseIterable {
        case keyDiffers, quoteInvalid, keyNotInQuote, nonce, quotePolicy, mrConfig, bootLog, keyProviderDiffers
    }

    enum Result: Equatable, Sendable {
        case clean
        case mismatch(Mismatch)
    }

    /// One listed enclave, as the expert view (C4) shows it. `keyProviderID` and `mrKMS` must agree across the list.
    struct Enclave: Equatable, Sendable {
        let instanceID: String
        let composeHash: String
        let appID: String
        let keyProviderID: String?
        let mrKMS: String?
        var result: Result
        /// The enclave's own quote and the report_data it advertises: DCAPService runs them as it runs the model leg's.
        var quoteHex: String? = nil
        var advertisedReportData: String? = nil
        /// The enclave's GPU evidence, checked with NRAS against the list's nonce like the model leg's (A3).
        var nvidiaPayload: String? = nil
        /// The entry as served: TrustScope.run reads it as it reads the model node's report (A4).
        var reportJSON: Data? = nil
        /// The guest OS its boot measured: the reviewed row looks its page up as it does the read enclave's (A5).
        var osImageHash: String? = nil
        /// No Intel quote and no AMD SEV-SNP attestation teemoon can read either. It picks the reason line and nothing
        /// else: the entry still fails `check`.
        var noIntelQuote = false
        /// No Intel quote, an AMD SEV-SNP attestation instead: AMD's root judges this entry (`SNPRecordCheck`).
        var snpLeg: SNPLeg? = nil
        /// AMD's verdict, set at fetch. nil is not verified: the entry blocks until it has one that passes.
        var snp: SNPVerification? = nil
        /// near.ai's SDK's whole check of this entry; nil only in a record no fetch made.
        var check: NearReportCheck? = nil
    }

    struct Listed: Equatable, Sendable {
        let enclaves: [Enclave]
        /// The nonce the list was asked with: each enclave's quote and GPU evidence must echo it.
        var nonce: String? = nil
    }

    /// `model_attestations[]` from the gateway's `?model=` answer; empty when there is none.
    static func list(fromGatewayReport data: Data) -> [[String: Any]] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["model_attestations"] as? [[String: Any]] ?? []
    }

    /// The checks the read enclave always passes, on one listed enclave, no network. DCAP, NRAS and the compose
    /// manager per enclave are C3b. Every failure is evidence: the key a sealed request goes to reaches this enclave.
    /// `sdk`: near.ai's SDK's check of this entry, whose reading of the boot log is taken when it verified it.
    static func check(_ c: [String: Any], sealedKey: Data, nonceHex: String, sdk: NearReportCheck? = nil) -> Result {
        guard let key = hex(c["signing_public_key"]), key == sealedKey else { return .mismatch(.keyDiffers) }
        // No Intel quote: only what needs nothing from AMD is judged here. The hardware verdict is `Enclave.snp`.
        if let leg = SNPLeg(report: c, prefix: key, nonceHex: nonceHex) { return leg.local }
        guard let quoteHex = c["intel_quote"] as? String,
              let qv = try? TDXQuoteVerifier.verify(quoteHex: quoteHex), qv.isVerified else { return .mismatch(.quoteInvalid) }
        let rd = qv.measurements.reportData
        guard rd.count >= 64, rd.prefix(32) == key else { return .mismatch(.keyNotInQuote) }
        guard let nonce = hex(nonceHex), rd.dropFirst(32).prefix(32) == nonce else { return .mismatch(.nonce) }
        if QuoteChecks.failure(quoteHex: quoteHex, advertisedReportData: c["report_data"] as? String) != nil {
            return .mismatch(.quotePolicy)
        }
        let info = c["info"] as? [String: Any]
        let tcb = tcbInfo(info)
        guard let compose = tcb?["app_compose"] as? String,
              QuoteChecks.mrConfigCommits(qv.measurements.mrConfigID, toComposeSHA256: ComposeDigest().hex(of: compose))
        else { return .mismatch(.mrConfig) }
        let osImage = hex(info?["os_image_hash"])
        let boot = BootLogReplay.result(sdk, list: tcb?["event_log"], nodeRTMR3: qv.measurements.rtmr3, osImageHash: osImage) ?? BootLogReplay.check(
            entries: BootLogReplay.entries(from: tcb?["event_log"]), nodeRTMR3: qv.measurements.rtmr3, appCompose: compose, osImageHash: osImage)
        if case .mismatch = boot { return .mismatch(.bootLog) }
        // `.absent` blocks through the enclave's trust scope (`trustScopes`, `listedScopeBroken`).
        return .clean
    }

    /// The key a request to `model` is sealed to: the first listed entry's (sendgate.json modelNameRule). nil when any entry
    /// names no model or another one: a list that says otherwise is not this model's. Every other entry is then held to it.
    static func sealedKey(_ list: [[String: Any]], model: String) -> Data? {
        guard !list.isEmpty, list.allSatisfy({ ($0["model_name"] as? String)?.caseInsensitiveCompare(model) == .orderedSame }),
              let key = hex(list[0]["signing_public_key"]), key.count == 32 else { return nil }
        return key
    }

    /// The entry whose quote, compose and evidence the record carries as the model's: the read enclave's own when it
    /// passed, else the first that passed, else the first.
    static func carried(_ listed: Listed, readInstance report: Data?) -> Int {
        let read = report.flatMap { ReadInstanceMemo.names(inReport: $0).replayed }
        return listed.enclaves.firstIndex { read != nil && $0.instanceID == read && $0.result == .clean }
            ?? listed.enclaves.firstIndex { $0.result == .clean } ?? 0
    }

    /// What teemoon's row reads for an entry only near.ai's SDK refuses. AMD's entries keep their own verdict.
    private static func refused(_ why: NearReportCheck.Why?) -> Mismatch {
        switch why {
        case .key: .keyNotInQuote
        case .nonce: .nonce
        case .compose: .mrConfig
        case .bootLog: .bootLog
        case .policy: .quotePolicy
        case .quote, .unchecked, nil: .quoteInvalid
        }
    }

    /// Which machine a listed entry (its JSON) is, by what its hardware measured; never by the name it gives itself. nil: it doesn't say.
    static func measuredInstance(ofEntry json: Data) -> String? {
        guard let entry = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        return BootLogReplay.instanceID(info: entry["info"] as? [String: Any], nodeQuoteHex: entry["intel_quote"] as? String) ?? SNPLeg.instanceID(inReport: entry)
    }

    /// Each listed enclave with its result and what the expert view names it by. An entry is clean only when both say so:
    /// near.ai's SDK (`checks`, entry by entry) and teemoon's own reading of the same bytes; one both refuse keeps teemoon's
    /// reason. An entry the SDK could not check stays unrefused here and blocks through its DCAP or AMD verdict.
    static func enclaves(body: Data, nonce: String, sealedKey: Data, checks: [NearReportCheck]? = nil) -> Listed? {
        let list = list(fromGatewayReport: body)
        guard !list.isEmpty, checks == nil || checks?.count == list.count else { return nil }
        return Listed(enclaves: sameKeyService(list.enumerated().map { i, c in
            let info = c["info"] as? [String: Any]
            let sdk = checks?[i]
            let snpLeg = SNPLeg(report: c, prefix: sealedKey, nonceHex: nonce)
            let theirs = snpLeg == nil ? sdk?.verified?.deployment.runtimeMeasurements : nil
            // Read here too for the key provider, which the SDK doesn't give or look at (a log that names two is refused); the rest
            // only for an entry it didn't verify. With no list of the app's own, from the one the SDK read.
            let quoteHex = c["intel_quote"] as? String
            var read = BootLogReplay.read(info: info, nodeQuoteHex: quoteHex)
            if theirs != nil, read == .absent, let node = quoteHex.flatMap({ try? Data(hexString: $0) }).flatMap(TDReport.init(quote:)) {
                read = BootLogReplay.read(entries: BootLogReplay.reportsOwnList(c), nodeRTMR3: node.rtmr3)
            }
            let boot = read.measured
            let provider = boot?.keyProvider.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            // The entry's id is the one its boot log measured (near.ai's SDK's word for an entry it verified), or its AMD
            // launch document names ("" when none); an unsigned info.instance_id naming another fails it.
            let replayed = theirs.map { $0.instanceID.map(BootLogReplay.plainHex) } ?? boot?.instanceID ?? snpLeg?.described.instanceID
            var result = check(c, sealedKey: sealedKey, nonceHex: nonce, sdk: sdk)
            if result == .clean, let replayed, let claimed = AttestationRecord.named(info?["instance_id"]), claimed != replayed {
                result = .mismatch(.bootLog)
            }
            if result == .clean, theirs != nil, read == .mismatch(.twice) { result = .mismatch(.bootLog) }
            // Evidence under two names: near.ai's SDK holds one to this request's nonce, and NVIDIA would be asked about the other.
            let evidence = Self.gpuEvidence(c)
            if result == .clean, evidence.named > 1 { result = .mismatch(.nonce) }
            if result == .clean, snpLeg == nil, let sdk, sdk.outcome == .hard { result = .mismatch(refused(sdk.why)) }
            return Enclave(instanceID: replayed ?? "", composeHash: info?["compose_hash"] as? String ?? "",
                           appID: info?["app_id"] as? String ?? "",
                           keyProviderID: provider?["id"] as? String ?? snpLeg?.described.keyProviderID,
                           mrKMS: theirs.map { $0.mrKMS.map(BootLogReplay.plainHex) } ?? boot?.mrKMS, result: result,
                           quoteHex: c["intel_quote"] as? String, advertisedReportData: c["report_data"] as? String,
                           nvidiaPayload: evidence.payload,
                           reportJSON: try? JSONSerialization.data(withJSONObject: c),
                           osImageHash: info?["os_image_hash"] as? String,
                           noIntelQuote: blank(c["intel_quote"]) && !blank(c["dstack_attestation"]) && snpLeg == nil,
                           snpLeg: snpLeg, check: sdk)
        }), nonce: nonce)
    }

    /// One instance listed twice counts once: its worst copy. A failing copy must never be dropped for a clean one.
    static func instances(_ enclaves: [Enclave]) -> [Enclave] {
        var out: [Enclave] = []
        for e in enclaves {
            guard let i = out.firstIndex(where: { $0.instanceID == e.instanceID }) else { out.append(e); continue }
            if out[i].result == .clean { out[i].result = e.result }
        }
        return out
    }

    /// One key, one key service: an enclave whose key provider or mr-kms differs from the FIRST listed's is evidence (a
    /// split list marks every enclave unlike the first). Absent on every enclave is nothing to compare; a prior mismatch stays.
    /// One whose boot log is refused names no key service, so it is not the first.
    static func sameKeyService(_ enclaves: [Enclave]) -> [Enclave] {
        guard let first = enclaves.first(where: { $0.result != .mismatch(.bootLog) }) else { return enclaves }
        return enclaves.map { e in
            guard e.result == .clean, e.keyProviderID != first.keyProviderID || e.mrKMS != first.mrKMS else { return e }
            var e = e
            e.result = .mismatch(.keyProviderDiffers)
            return e
        }
    }

    /// Whether two records' enclaves name one key service: a turn moves to a newer record only then.
    static func sameKeyService(_ a: Listed?, _ b: Listed?) -> Bool {
        a?.enclaves.first?.keyProviderID == b?.enclaves.first?.keyProviderID && a?.enclaves.first?.mrKMS == b?.enclaves.first?.mrKMS
    }

    /// Trust scope (a)(b) on each listed enclave, the read enclave's path: the entry's own quote and the list's nonce.
    /// An entry it can't read has no boot log, which blocks. (c) is `runningRows`, outside anything that holds a send.
    static func trustScopes(_ listed: Listed, dcap: @escaping @Sendable (_ quoteHex: String, _ label: String) async -> DCAPVerification?) async -> [TrustScope] {
        await withTaskGroup(of: (Int, TrustScope).self) { group in
            for (i, enclave) in listed.enclaves.enumerated() {
                group.addTask {
                    let unread = TrustScope(binding: .notBound, boot: .absent)
                    guard let json = enclave.reportJSON, let quote = enclave.quoteHex, !quote.isEmpty else {
                        return (i, enclave.snpLeg?.scope ?? unread)
                    }
                    let node = await dcap(quote, "listed \(i + 1)")
                    let scope = await TrustScope.checkBound(reportJSON: json, nodeQuoteHex: quote, nonceHex: listed.nonce, sdk: enclave.check,
                                                            dcap: { await dcap($0, "listed \(i + 1) compose-manager") }, nodeDCAP: node)
                    return (i, scope ?? unread)
                }
            }
            var out: [(Int, TrustScope)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// (c) for each listed scope, after (a)(b) answered: nothing that holds a send waits on these fetches.
    static func runningRows(_ listed: Listed, scopes: [TrustScope], pairs: RunningPairCheck,
                            host: String? = nil) async -> [TrustScope] {
        await withTaskGroup(of: (Int, TrustScope).self) { group in
            for (i, scope) in scopes.enumerated() {
                group.addTask {
                    guard i < listed.enclaves.count, let json = listed.enclaves[i].reportJSON else { return (i, scope) }
                    return (i, await TrustScope.withRunning(scope, reportJSON: json, pairs: pairs, host: host))
                }
            }
            var out: [(Int, TrustScope)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// An entry's GPU evidence, its name in any capitals as near.ai's SDK reads it, and how many members have that name. Two are none.
    static func gpuEvidence(_ entry: [String: Any]) -> (payload: String?, named: Int) {
        let named = entry.filter { $0.key.caseInsensitiveCompare("nvidia_payload") == .orderedSame }
        return (named.count == 1 ? payloadString(named.first?.value) : nil, named.count)
    }

    /// `nvidia_payload` arrives as a JSON string; an object is re-encoded so NRAS reads the same bytes either way.
    static func payloadString(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        guard let v, JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func tcbInfo(_ info: [String: Any]?) -> [String: Any]? {
        if let t = info?["tcb_info"] as? [String: Any] { return t }
        guard let s = info?["tcb_info"] as? String, let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    private static func blank(_ v: Any?) -> Bool {
        (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }

    private static func hex(_ v: Any?) -> Data? {
        guard let s = v as? String else { return nil }
        return try? Data(hexString: s.hasPrefix("0x") ? String(s.dropFirst(2)) : s)
    }
}

extension AttestationRecord {
    /// A non-blank id string, else nil: an empty or blank id names no one.
    static func named(_ v: Any?) -> String? {
        guard let id = v as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    /// The read report's id as its boot log replays against the report's own node quote (the `gpuIntelQuote` DCAP checks),
    /// as a listed entry's does, and its unsigned info.instance_id.
    private var readInstanceNames: (replayed: String?, claimed: String?) {
        guard let json = gpuNodeReportJSON else { return (nil, nil) }
        return readInstanceMemo.names(of: json)
    }

    /// The read enclave's instance: its replayed RTMR3 instance-id event; nil when there is none or the log didn't replay.
    var readInstanceID: String? { readInstanceNames.replayed }

    /// The read report's unsigned info.instance_id names another instance than its boot log: evidence, the boot-log line.
    var readInstanceIDContradicted: Bool {
        let n = readInstanceNames
        guard let replayed = n.replayed, let claimed = n.claimed else { return false }
        return claimed != replayed
    }

    /// Whether a listed entry is the read enclave's own. An entry with no instance_id parses to "": never anyone's.
    func isReadInstance(_ listedID: String) -> Bool {
        guard let id = readInstanceID, !listedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return listedID == id
    }

    /// Whether `entry` is the read enclave's, by its instance or, where its check failed and left it none, by its quote. Display only.
    func isReadEntry(_ entry: ModelCandidates.Enclave) -> Bool {
        if isReadInstance(entry.instanceID) { return true }
        guard let quote = entry.quoteHex, !quote.isEmpty else { return false }
        return [modelIntelQuote, gpuIntelQuote].contains { $0?.caseInsensitiveCompare(quote) == .orderedSame }
    }

    /// The SDK seals only to a listed entry that passed (inference-sdk 9cc67f72 inference.rs:1025-1038): a read enclave
    /// near.ai doesn't list is evidence, and so is a read report that names none (fail closed). No list: listFailed gates.
    /// No report at all is `readReportUnreached`, an outage: never fold it in here.
    var readInstanceUnlisted: Bool {
        guard let enclaves = modelCandidates?.enclaves, !enclaves.isEmpty, gpuNodeReportJSON != nil else { return false }
        guard readInstanceID != nil else { return true }
        return !enclaves.contains { isReadInstance($0.instanceID) }
    }

    /// The direct GPU-node leg gave no report beside a loaded list: nothing names the read enclave. No send, but retryable,
    /// never evidence (`readNodeUnreachedAsks`).
    var readReportUnreached: Bool {
        guard let enclaves = modelCandidates?.enclaves, !enclaves.isEmpty else { return false }
        return gpuNodeReportJSON == nil
    }

    /// The read enclave isn't one near.ai lists, or its report names another instance than its boot log: evidence.
    var readInstanceBroken: Bool { readInstanceUnlisted || readInstanceIDContradicted }

    /// C3: a listed enclave failed a check. Evidence wherever it is read.
    var candidatesBroken: Bool { ModelCandidates.instances(modelCandidates?.enclaves ?? []).contains { $0.result != .clean } }

    /// The read enclave is one near.ai lists, also where its entry's boot log failed and left it no name. Display only, as `listedKeysStand`.
    var readInstanceStands: Bool {
        !readInstanceIDContradicted && (!readInstanceUnlisted || modelCandidates?.enclaves.contains(where: isReadEntry) == true)
    }

    /// Every listed enclave holds the key in its own quote, whatever else was refused: a boot log or a compose file is read after the key.
    /// Display only: the gate reads `candidatesBroken`.
    var listedKeysStand: Bool {
        (modelCandidates?.enclaves ?? []).allSatisfy { [.clean, .mismatch(.mrConfig), .mismatch(.bootLog)].contains($0.result) }
    }

    /// Every listed enclave came with no Intel quote: nothing was contradicted, there is nothing teemoon can check.
    /// The line only; never read this in a gate.
    var listedCarryNoIntelQuote: Bool {
        guard let enclaves = modelCandidates?.enclaves, !enclaves.isEmpty else { return false }
        return enclaves.allSatisfy(\.noIntelQuote)
    }

    /// The worst listed enclave's reason. The read enclave's lines only on its own entry: elsewhere the reader must learn
    /// it was another enclave.
    var candidatesReason: String? {
        guard let bad = ModelCandidates.instances(modelCandidates?.enclaves ?? []).first(where: { $0.result != .clean }) else { return nil }
        if isReadInstance(bad.instanceID), case .mismatch(let m) = bad.result, let own = ReadEnclaveReason.entry(m) { return own }
        switch bad.result {
        case .mismatch(.keyDiffers): return ListedEnclaveReason.otherKey
        case .mismatch(.keyProviderDiffers): return ListedEnclaveReason.otherKeyService
        case .mismatch(.bootLog): return ListedEnclaveReason.bootLog
        default: return ListedEnclaveReason.enclaveFailed
        }
    }
}

/// The read enclave's own lines, for its listed copy as for its own legs. Existing wording only: no new text here.
enum ReadEnclaveReason {
    static let quoteFailed = "the model's hardware attestation failed verification."
    static let notListed = "this enclave isn't on near.ai's list for this model, so teemoon won't send to it."
    static let keyNotBound = "the encryption key isn't bound to verified hardware."
    static let nonce = "the attestation didn't echo this session's nonce (possible replay)."
    static let dcap = "the hardware quote failed Intel DCAP verification."
    static let code = "the running code doesn't match the attested manifest."

    /// The read enclave's line for its own listed entry failing `ModelCandidates.check`; nil keeps the list's line
    /// (key services differing is about the list, not one enclave).
    static func entry(_ m: ModelCandidates.Mismatch) -> String? {
        switch m {
        case .quoteInvalid: quoteFailed
        case .keyNotInQuote, .keyDiffers: keyNotBound
        case .nonce: nonce
        case .quotePolicy: dcap
        case .mrConfig: code
        case .bootLog: TrustScopeText.bootLogBanner
        case .keyProviderDiffers: nil
        }
    }
}

/// Card trust-copy-sweep-111 v4 (A10, A12, A13), verbatim: why a send is held over the enclaves near.ai lists.
enum ListedEnclaveReason {
    static let listFailed = "teemoon couldn't load near.ai's list of enclaves for this model."
    static let enclaveFailed = "an enclave near.ai lists for this model failed verification."
    /// Proposed 2026-12-17, not yet approved wording: move it to the approved-wording suite when the maintainer signs it off.
    static let noIntelQuote = "near.ai sent no Intel TDX quote for this model's enclaves, only evidence teemoon can't check yet."
    static let bootLog = "another enclave near.ai lists for this model runs code its boot log doesn't match."
    static let otherKey = "near.ai lists an enclave for this model that holds a different key."
    static let otherKeyService = "near.ai's enclaves for this model name different key services for the same key."
}

extension BootLogReplay {
    /// The answer for a report near.ai's SDK verified. It replayed the report's own `event_log` by the same rule, and its measurements
    /// count. `list`, the app's own (`info.tcb_info.event_log`), must say the same when it is there; with none the SDK's reading is
    /// enough. Then the guest image the report claims without a signature. nil: the SDK didn't verify it, so `check` reads the list.
    static func result(_ check: NearReportCheck?, list: Any?, nodeRTMR3: Data, osImageHash claimed: Data?) -> Result? {
        guard let measured = check?.verified?.deployment.runtimeMeasurements else { return nil }
        if let list, !(list is NSNull) {
            guard let entries = entries(from: list) else { return .mismatch(.otherReading) }
            switch read(entries: entries, nodeRTMR3: nodeRTMR3) {
            case .absent: break
            case .mismatch(let why): return .mismatch(why)
            case .measured(let own):
                func same(_ theirs: String?, _ own: String?) -> Bool { plainHex(theirs ?? "") == own ?? "" }
                guard same(measured.instanceID, own.instanceID), same(measured.mrKMS, own.mrKMS), same(measured.osImageHash, own.osImageHash),
                      same(measured.composeHash, own.composeHash) else { return .mismatch(.otherReading) }
            }
        }
        guard measured.composeHash != nil else { return .absent }
        if let os = measured.osImageHash, let claimed, plainHex(os) != claimed.hexString { return .mismatch(.osImageHash) }
        return .matches
    }

    /// The list near.ai's SDK read: a report's own `event_log`, JSON or JSON in a text.
    static func reportsOwnList(_ report: [String: Any]) -> [Entry]? {
        guard let text = report["event_log"] as? String else { return entries(from: report["event_log"]) }
        return entries(from: try? JSONSerialization.jsonObject(with: Data(text.utf8)))
    }

    /// The SDK's hex as the log had it: a prefix and capitals are allowed there.
    static func plainHex(_ hex: String) -> String { (hex.hasPrefix("0x") || hex.hasPrefix("0X") ? String(hex.dropFirst(2)) : hex).lowercased() }
}
