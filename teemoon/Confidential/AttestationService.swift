//
//  AttestationService.swift
//  teemoon
//
//  One attestation fetch: near.ai's gateway report and its list of the model's enclaves through the shared SDK
//  (`NearReports`), and the direct node's own leg (+GPU, host routing in +Routing). The resulting data model is AttestationRecord.
//

import Foundation
import NearAITrust
import os
import SEVSNPVerifier
import TDXQuoteVerifier

private let logger = Logger(subsystem: "ai.teemoon", category: "attestation")

// MARK: - Fetch failures

/// fetch() had no evidence from any leg, and near.ai rejected the key on the list it was asked for with it.
struct AttestationKeyRejected: Error, Equatable { let status: Int }

// MARK: - Where a fetch asks

/// near.ai's reports, fetched and checked by its SDK. The API key passes through `list` alone, and only to a gateway this
/// phone has verified (`NearReports.listAsked`). Tests stand in recorded answers.
protocol NearReportSource: Sendable {
    func gateway(_ base: URL) async -> NearReports.Gateway?
    func list(_ base: URL, model: String, apiKey: String, landed: (@Sendable (_ body: Data, _ nonce: String) -> Void)?,
              verifiedGateway: @escaping @Sendable () async -> Data?) async -> NearReports.Listed
    func checks(_ list: NearReports.List) async -> [NearReportCheck]
    /// The checks that ended on a busy AMD, made once more where its documents are held by now (`NearReports.again`).
    func again(_ list: NearReports.List, _ checks: [NearReportCheck]) async -> [NearReportCheck]
}

extension NearReportSource {
    func again(_ list: NearReports.List, _ checks: [NearReportCheck]) async -> [NearReportCheck] { checks }
}

/// The app's. A connection of its own for each fetch: a near.ai replica that stopped answering must not carry the next one.
struct LiveReports: NearReportSource {
    private let reports = NearAI.reports
    private let transport = NearServices.freshTransport()

    func gateway(_ base: URL) async -> NearReports.Gateway? { await reports.gateway(base, over: transport) }
    func list(_ base: URL, model: String, apiKey: String, landed: (@Sendable (Data, String) -> Void)?,
              verifiedGateway: @escaping @Sendable () async -> Data?) async -> NearReports.Listed {
        await reports.list(base, model: model, apiKey: apiKey, over: transport, landed: landed, verifiedGateway: verifiedGateway)
    }
    func checks(_ list: NearReports.List) async -> [NearReportCheck] { await reports.checks(list) }
    func again(_ list: NearReports.List, _ checks: [NearReportCheck]) async -> [NearReportCheck] { await reports.again(list, checks) }
}

/// What one fetch tells its session before the record is made. Nothing may be decided from it.
struct FetchLinks: Sendable {
    @TaskLocal static var current: FetchLinks?
    /// The list's bytes and the nonce it was asked with.
    var onList: @Sendable (_ body: Data, _ nonce: String) -> Void
    /// Whether the app is in front: a leg it cut off by leaving is asked again.
    var front = AppFront()
}

/// The model's direct host. A saved copy of near.ai's directory is used at once; when the directory then names another host
/// before the node answered, the node is asked there instead.
struct NodeHost: Sendable {
    var saved: URL?
    /// The directory's own answer. nil: it names none.
    var current: @Sendable () async -> URL?

    private enum Step<R: Sendable>: Sendable { case answered(Result<R, GPULegFailure>), directory(URL?) }

    func leg<R: Sendable>(_ ask: @escaping @Sendable (URL) async -> Result<R, GPULegFailure>) async -> (host: URL?, leg: Result<R, GPULegFailure>) {
        guard let saved else {
            guard let host = await current() else { return (nil, .failure(.unreachable)) }
            return (host, await ask(host))
        }
        let first = Task { await ask(saved) }, moved = Task { await current() }
        return await withTaskCancellationHandler {
            // Unstructured tasks behind the stream: neither waits for the other.
            let steps = AsyncStream<Step<R>> { out in
                Task { out.yield(.answered(await first.value)) }
                Task { out.yield(.directory(await moved.value)) }
            }
            for await step in steps {
                switch step {
                case .answered(let leg): moved.cancel(); return (saved, leg)
                case .directory(let host?) where host != saved: first.cancel(); return (host, await ask(host))
                case .directory: continue
                }
            }
            return (saved, .failure(.unreachable))
        } onCancel: { first.cancel(); moved.cancel() }
    }
}

/// One JSON report as served, for the app's own reads and the screens: an unexpected type costs that field alone.
struct LegJSON {
    let object: [String: Any]
    init(_ object: [String: Any]) { self.object = object }
    init?(gatewayReport data: Data) {
        guard let leg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["gateway_attestation"] as? [String: Any] else { return nil }
        object = leg
    }
    func text(_ key: String) -> String? { object[key] as? String }
    func info(_ key: String) -> String? { (object["info"] as? [String: Any])?[key] as? String }
    var tcb: LegJSON? { ModelCandidates.tcbInfo(object["info"] as? [String: Any]).map(LegJSON.init) }
}

// MARK: - Fetcher

/// Fetches the near.ai remote attestation report.
enum AttestationService {

    static func randomNonce() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Awaits `task`'s value, giving up and returning nil after `timeout` nanoseconds or as soon as the caller is
    /// cancelled. Does not cancel `task`. Never race it in a task group: the group waits for the child still awaiting
    /// `task.value`.
    static func awaitValue<T: Sendable>(of task: Task<T?, Never>, timeout: UInt64) async -> T? {
        let state = OSAllocatedUnfairLock<(done: Bool, waiting: CheckedContinuation<T?, Never>?)>(initialState: (false, nil))
        @Sendable func resume(_ value: T?) {
            let waiting = state.withLock { s -> CheckedContinuation<T?, Never>? in
                guard !s.done else { return nil }
                s.done = true
                defer { s.waiting = nil }
                return s.waiting
            }
            waiting?.resume(returning: value)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
                // Cancelled before this ran: nothing else will resume it.
                let cancelled = state.withLock { s -> Bool in
                    if s.done { return true }
                    s.waiting = continuation
                    return false
                }
                if cancelled { continuation.resume(returning: nil); return }
                Task { resume(await task.value) }
                Task {
                    try? await Task.sleep(nanoseconds: timeout)
                    resume(nil)
                }
            }
        } onCancel: { resume(nil) }
    }

    /// The direct node's report request, with the nonce its quote must echo. No API key: the node serves it to anyone,
    /// and a node is no gateway this phone has verified (the maintainer's call, 2026-12-22).
    static func makeNodeRequest(baseURL: URL) -> (request: URLRequest, nonce: String)? {
        let nonce = randomNonce()
        guard var components = URLComponents(url: baseURL.appendingPathComponent("attestation/report"), resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [URLQueryItem(name: "nonce", value: nonce), URLQueryItem(name: "signing_algo", value: "ecdsa")]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        KeyedRedirectGuard.keepToOrigin(&request, followsNone: true)
        return (request, nonce)
    }

    /// How long the list may take, its retries and its wait for a verified gateway included. Over it there is no list.
    static let listLimit: UInt64 = 30_000_000_000

    /// What near.ai says about its gateway and every enclave it lists for the model, and what the direct node says of
    /// itself, as independent claims. Any may be missing; its fields are then nil or empty. Throws only when none came.
    ///
    /// The gateway's report, the list and the node are asked at once. The record is made when the gateway's and every
    /// listed report's own check have ended; NVIDIA is never waited for here (the maintainer's call, 2026-12-22): its
    /// evidence is announced to `FetchLinks.onList` the moment the list lands.
    /// - Parameters:
    ///   - near: who fetches and checks near.ai's reports; the API key goes through it alone.
    ///   - node: the model's direct host; nil asks no node.
    static func fetch(
        baseURL: URL, apiKey: String, model: String = "", providerID: UUID, node: NodeHost? = nil,
        near: any NearReportSource = LiveReports(), http: any HTTPClient = URLSessionHTTP(),
        amd: @escaping SNPRecordCheck.Check = { await SNPRecordCheck.verdict($0) }, clock: NearClock = .system
    ) async throws -> AttestationRecord {
        let apiKey = KeyEntry.usable(apiKey) ?? ""   // near.ai's client makes its own header: nothing that is no key goes in
        let onList = FetchLinks.current?.onList, front = FetchLinks.current?.front ?? AppFront()
        // The check's age starts here, not when its last leg ends: a leg may have waited out hours away.
        let asked = clock.read()
        let gatewayTask = Task { await front.leg(unanswered: { $0?.check.unanswered ?? true }) { await near.gateway(baseURL) } }
        let nodeTask: Task<(host: URL?, leg: Result<GPUNodeData, GPULegFailure>), Never>? = node.map { node in
            Task {
                await front.leg(unanswered: { if case .failure(.unreachable) = $0.leg { true } else { false } }) {
                    await node.leg { await fetchGPULeg(nodeURL: $0, expectedModel: model, http: http) }
                }
            }
        }
        let checksTask: Task<ListLeg, Never>? = model.isEmpty ? nil : Task {
            // The limit is per try: time spent away never uses it up.
            let listed: NearReports.Listed = await front.leg(unanswered: { if case .none(unanswered: true) = $0 { true } else { false } }) {
                let one = Task<NearReports.Listed?, Never> {
                    await near.list(baseURL, model: model, apiKey: apiKey, landed: onList) { await gatewayTask.value?.pin }
                }
                defer { one.cancel() }
                return await awaitValue(of: one, timeout: listLimit) ?? .none(unanswered: true)
            }
            switch listed {
            case .given(let list):
                return ListLeg(list: list, checks: await front.leg(unanswered: { $0.contains(where: \.unanswered) }) { await near.checks(list) })
            // near.ai rejecting the key is read on the request that carried it, to a verified gateway: never on a keyless one.
            case .keyRejected(let status): return ListLeg(rejected: status)
            case .none: return ListLeg()
            }
        }
        // The caller drops what a cancelled fetch returns: every leg stops at once.
        let cancelAll = { @Sendable in gatewayTask.cancel(); nodeTask?.cancel(); checksTask?.cancel() }
        defer { cancelAll() }
        let (gateway, nodeLeg, listLeg) = await withTaskCancellationHandler {
            (await gatewayTask.value, await nodeTask?.value, await checksTask?.value)
        } onCancel: { cancelAll() }
        try Task.checkCancellation()
        let list = listLeg?.list, checks = listLeg?.checks ?? [], rejected = listLeg?.rejected
        let gpu = try? nodeLeg?.leg.get()
        logger.notice("fetch() results: gateway=\(gateway.map { $0.check.outcome == nil ? "verified" : "\($0.check.outcome!)" } ?? "unavailable", privacy: .public), list=\(list?.reports.count ?? -1), gpu=\(gpu != nil)")

        guard gateway != nil || list != nil || gpu != nil else {
            if let rejected { throw AttestationKeyRejected(status: rejected) }
            throw NSError(domain: "AttestationService", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Attestation fetch failed: no evidence from the gateway, the model node, or the GPU node"])
        }

        // C3: every enclave near.ai lists for the model holds the key a request is sealed to; the key is the list's own.
        let entries = list.map { ModelCandidates.list(fromGatewayReport: $0.body) } ?? []
        let key = ModelCandidates.sealedKey(entries, model: model)
        /// The record of these legs, with the list's checks as they ended, and which entry is the model's.
        func made(_ checks: [NearReportCheck]) -> (AttestationRecord, Int?) {
            var candidates: ModelCandidates.Listed?
            if let list, let key { candidates = ModelCandidates.enclaves(body: list.body, nonce: list.nonce, sealedKey: key, checks: checks) }
            let chosen = candidates.map { ModelCandidates.carried($0, readInstance: gpu?.reportJSON) }
            let entry = chosen.map { LegJSON(entries[$0]) }, enclave = chosen.flatMap { candidates?.enclaves[$0] }

            // Every gateway field below reads through `gw`; a missing gateway must leave them nil or empty: never verify or
            // report a quote it did not serve.
            let gw = gateway?.body.flatMap(LegJSON.init(gatewayReport:))
            func parsed(_ quote: String?) -> TDXVerificationResult? { quote.flatMap { $0.isEmpty ? nil : try? TDXQuoteVerifier.verify(quoteHex: $0) } }

            var record = AttestationRecord(
                composeHash:          gw?.info("compose_hash") ?? "",
                mrtd:                 gw?.tcb?.text("mrtd") ?? "",
                osImageHash:          gw?.info("os_image_hash") ?? "",
                // The gateway's own report never carries the model node's hash; only a listed report can supply it.
                modelOSImageHash:     entry?.info("os_image_hash"),
                intelQuote:           gw?.text("intel_quote") ?? "",
                modelIntelQuote:      enclave?.quoteHex.flatMap { $0.isEmpty ? nil : $0 },
                gpuIntelQuote:        gpu?.intelQuote,
                gatewayNonce:         gateway?.nonce,
                modelNonce:           enclave == nil ? nil : list?.nonce,
                gpuNonce:             gpu?.nonce,
                nvidiaPayload:        enclave?.nvidiaPayload,
                composeManifest:      gw?.tcb?.text("app_compose"),
                gpuArch:              enclave?.nvidiaPayload.flatMap(gpuArch(inPayload:)) ?? gpu?.arch,
                gpuNodeComposeHash:   gpu?.composeHash,
                gpuNodeComposeManifest: gpu?.composeManifest,
                modelFileHash:        gpu?.modelFileHash,
                modelComposePath:     gpu?.modelComposePath,
                modelComposeCommit:   gpu?.modelComposeCommit,
                modelComposeTag:      gpu?.modelComposeTag,
                modelDeployedAt:      gpu?.modelDeployedAt,
                modelPreviouslyDeployedAt: gpu?.modelPreviouslyDeployedAt,
                signingAddress:       gw?.text("signing_address"),
                gpuSigningAddress:    gpu?.signingAddress,
                modelEd25519PubKey:   key,
                quoteVerification:    parsed(gw?.text("intel_quote")),
                gpuQuoteVerification: gpu?.quoteVerification,
                modelQuoteVerification: parsed(enclave?.quoteHex),
                fetchedAt:            asked.wall,
                providerID:           providerID,
                model:                model
            )
            record.askedAtBoot = asked.boot
            record.gatewayCheck = gateway?.check
            record.modelCheck = enclave?.check
            record.gpuNodeReportJSON = gpu?.reportJSON
            record.gatewayAdvertisedReportData = gw?.text("report_data")
            if let gateway, let gw {
                record.gatewayTLS = GatewayTLSEvidence(fingerprint: gw.text("tls_cert_fingerprint"), peerSPKI: gateway.peerSPKI)
                record.gatewayBootLog = GatewayBootLog.check(leg: gw.object, sdk: gateway.check)
            }
            record.modelAdvertisedReportData = enclave?.advertisedReportData
            record.gpuAdvertisedReportData = gpu?.advertisedReportData
            record.modelComposeManifest = entry?.tcb?.text("app_compose")
            record.attestedModelName = entry?.text("model_name")
            record.gpuNodeHost = gpu == nil ? nil : nodeLeg?.host?.host
            if case .failure(let failure)? = nodeLeg?.leg { record.gpuLegFailure = failure }
            record.modelCandidates = candidates
            record.modelCandidatesListFailed = !model.isEmpty && candidates == nil
            record.keyRejected = rejected != nil
            record.snpModelLeg = enclave?.snpLeg
            record.snpNodeLeg = gpu?.snpLeg
            return (record, chosen)
        }

        let (unjudged, chosen) = made(checks)
        return await front.leg(unanswered: \.amdUnreached) {
            var record = unjudged
            await judgeAMDLegs(of: &record, listed: checks.map(\.amd), model: chosen, check: amd)
            // The node's leg asks AMD after the list's checks have ended, and may have got what one of them was refused.
            guard let list, checks.contains(where: { $0.busyFor != nil }) else { return record }
            let again = await near.again(list, checks)
            guard again != checks else { return record }
            let (second, chosen) = made(again)
            record = second
            await judgeAMDLegs(of: &record, listed: again.map(\.amd), model: chosen, check: amd)
            return record
        }
    }

    /// The list leg's answer: the list with each report's check, or near.ai's rejection of the key.
    private struct ListLeg: Sendable {
        var list: NearReports.List?
        var checks: [NearReportCheck] = []
        var rejected: Int?
    }

    private static func gpuArch(inPayload payload: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])?["arch"] as? String
    }

    /// AMD's root's verdict on every leg and listed enclave that came with no Intel quote, before the record is handed
    /// out: no gate ever sees an AMD entry without one. A record with no such leg costs nothing here.
    /// `listed`: AMD's verdict on each entry, by position, as the list's own check gave it; `model`: the entry the model leg
    /// is. Only what is not among them is asked here.
    static func judgeAMDLegs(of record: inout AttestationRecord, listed answers: [SNPEnclavePolicy.Verdict?] = [], model index: Int? = nil,
                             check: @escaping SNPRecordCheck.Check = { await SNPRecordCheck.verdict($0) },
                             budget: UInt64 = SNPRecordCheck.budget) async {
        let (model, node) = (record.snpModelLeg, record.snpNodeLeg)
        let listed = record.modelCandidates?.enclaves.map(\.snpLeg) ?? []
        guard model != nil || node != nil || listed.contains(where: { $0 != nil }) else { return }
        let intel = record.listCarriesIntelQuote
        let known = SNPRecordCheck.Known(listed: answers, model: index.flatMap { answers.indices.contains($0) ? answers[$0] : nil })
        let pass = Task<SNPRecordCheck.Verdicts?, Never> {
            await SNPRecordCheck.verdicts(model: model, node: node, listed: listed, besideIntelEntries: intel, known: known, check: check)
        }
        // Past the budget, or when the caller gives up, the pass is cancelled: its module calls must not hold places in near.ai's
        // verifier for the verifies after it.
        defer { pass.cancel() }
        let answer = await withTaskCancellationHandler { await awaitValue(of: pass, timeout: budget) } onCancel: { pass.cancel() }
        let verdicts = answer ?? SNPRecordCheck.unfinished(model: model, node: node, listed: listed)
        record.snp = RecordSNPVerification(model: verdicts.model, node: verdicts.node)
        if let candidates = record.modelCandidates {
            record.modelCandidates = ModelCandidates.adopting(verdicts.listed, in: candidates)
        }
    }
}
