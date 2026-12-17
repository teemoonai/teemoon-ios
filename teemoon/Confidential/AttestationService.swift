//
//  AttestationService.swift
//  teemoon
//
//  Orchestrates the near.ai remote attestation report. Wire envelopes
//  live in +Reports, host routing in +Routing, GPU node fetch in +GPU,
//  model Ed25519 race in +Model. The resulting data model is AttestationRecord.
//

import Foundation
import os
import TDXQuoteVerifier

private let logger = Logger(subsystem: "ai.teemoon", category: "attestation")

// MARK: - Fetch failures

/// Why a near.ai attestation or enclave-list fetch gave nothing. Typed, never read off a message: sendgate.json pins it.
enum AttestationFetchFailure: Equatable {
    case keyRejected, unavailable

    /// A 401/403 is the key only when the request carried one; a keyless 401 keeps the list-failed path.
    init(status: Int, keyed: Bool) {
        self = keyed && (status == 401 || status == 403) ? .keyRejected : .unavailable
    }
}

/// fetch() had no evidence from any leg, and near.ai rejected the key on the gateway or the list.
struct AttestationKeyRejected: Error, Equatable { let status: Int }

/// The first key rejection any of one fetch's legs saw (the legs run concurrently).
final class KeyRejection: Sendable {
    private let seen = OSAllocatedUnfairLock<Int?>(initialState: nil)
    var status: Int? { seen.withLock { $0 } }
    func note(status: Int, keyed: Bool) {
        guard AttestationFetchFailure(status: status, keyed: keyed) == .keyRejected else { return }
        seen.withLock { if $0 == nil { $0 = status } }
    }
}

// MARK: - Fetcher

/// Fetches the near.ai remote attestation report.
enum AttestationService {

    static func randomNonce() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Awaits `task`'s value, giving up after `timeout` nanoseconds and
    /// returning nil. Does not cancel `task`. Never race it in a task group:
    /// the group waits for the child still awaiting `task.value`.
    static func awaitValue<T: Sendable>(of task: Task<T?, Never>, timeout: UInt64) async -> T? {
        let resumed = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            @Sendable func resume(_ value: T?) {
                let first = resumed.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: value) }
            }
            Task { resume(await task.value) }
            Task {
                try? await Task.sleep(nanoseconds: timeout)
                resume(nil)
            }
        }
    }

    /// Builds an attestation request carrying a fresh random nonce, returning
    /// the nonce so the caller can verify its echo in the quote's
    /// report_data[32..64] (anti-replay — Phase 2 of the verification plan).
    static func makeAttestationRequest(baseURL: URL, apiKey: String,
                                       includeTLSFingerprint: Bool = false) -> (request: URLRequest, nonce: String)? {
        let nonce = randomNonce()
        guard var components = URLComponents(url: baseURL.appendingPathComponent("attestation/report"),
                                              resolvingAgainstBaseURL: false) else {
            logger.error("Failed to build URLComponents from base URL: \(baseURL.absoluteString)")
            return nil
        }
        components.queryItems = [
            URLQueryItem(name: "nonce",        value: nonce),
            URLQueryItem(name: "signing_algo", value: "ecdsa"),
        ]
        // The gateway's report_data then commits to its TLS key (C1): SHA256(signer ‖ fingerprint) ‖ nonce.
        if includeTLSFingerprint {
            components.queryItems?.append(URLQueryItem(name: "include_tls_fingerprint", value: "true"))
        }
        guard let url = components.url else {
            logger.error("Failed to construct attestation URL from components")
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return (request, nonce)
    }

    /// Quickly fetches just the signing address from a GPU node's attestation endpoint.
    #if DEBUG
    /// Test hook: extract the model node's `os_image_hash` from a raw
    /// model-attestation response body, exercising the same `Ed25519Report`
    /// decode + `resolvedOSImageHash` resolution the live path uses. Covers both
    /// wire shapes — the flat direct-host report (`info.os_image_hash`) and the
    /// gateway-with-model envelope (`model_attestations[0].info.os_image_hash`).
    static func _testModelOSImageHash(fromModelReport data: Data) -> String? {
        (try? JSONDecoder().decode(Ed25519Report.self, from: data))?.resolvedOSImageHash
    }
    #endif

    /// Fetches the attestation report as three independent claims — the
    /// gateway's own quote, the model node's quote + Ed25519 key, the GPU
    /// node's evidence. Any leg may be missing; its fields are then nil/empty.
    /// Throws only when no leg produced anything.
    /// - Parameters:
    ///   - baseURL: The provider's OpenAI-compatible base URL (e.g. `https://cloud-api.near.ai/v1`).
    ///   - apiKey:  Bearer token used to authenticate the request.
    ///   - model:   Model identifier for E2EE key fetch.
    ///   - providerID: Stored in the returned record for stale-detection at the call site.
    ///   - gpuNodeURL: Optional direct GPU inference node URL for NVIDIA attestation.
    static func fetch(
        baseURL: URL, apiKey: String, model: String = "", providerID: UUID,
        gpuNodeURL: URL? = nil, http: any HTTPClient = URLSessionHTTP()
    ) async throws -> AttestationRecord {
        let gpuTask: Task<GPUNodeData?, Never>? = gpuNodeURL.map { url in
            Task { await fetchGPUData(nodeURL: url, apiKey: apiKey, expectedModel: model, http: http) }
        }
        let modelAttTask: Task<ModelAttestationData?, Never>? = model.isEmpty ? nil : Task {
            await fetchModelAttestation(baseURL: baseURL, model: model, apiKey: apiKey, http: http)
        }

        let rejection = KeyRejection()
        // The list is asked the moment a key arrives, beside the gateway and GPU legs; its rejection counts only if
        // the record adopts it below, so a list asked for a key the record drops changes nothing.
        let listRejection = KeyRejection()
        let listTask: Task<(body: Data, nonce: String)?, Never>? = modelAttTask.map { modelAttTask in
            Task {
                guard await modelAttTask.value?.ed25519PubKey != nil, !Task.isCancelled else { return nil }
                return await candidateList(baseURL: baseURL, model: model, apiKey: apiKey, http: http,
                                           rejection: listRejection)
            }
        }
        defer { listTask?.cancel() }
        let gateway = await withTaskCancellationHandler {
            await fetchGatewayAttestation(baseURL: baseURL, apiKey: apiKey, http: http, rejection: rejection)
        } onCancel: { listTask?.cancel() }
        let gpu = await gpuTask?.value
        // Do not block the record on the model leg's full retry budget: what
        // the other legs proved is usable now; refreshAttestationIfStale refetches.
        var modelAtt: ModelAttestationData?
        if let modelAttTask {
            modelAtt = await Self.awaitValue(of: modelAttTask, timeout: 15_000_000_000)
            if modelAtt == nil { modelAttTask.cancel() }
        }
        logger.notice("fetch() results: gateway=\(gateway != nil ? "ok" : "unavailable", privacy: .public), modelAtt=\(modelAtt != nil ? "key present" : "unavailable", privacy: .public), gpu=\(gpu != nil)")

        guard gateway != nil || modelAtt != nil || gpu != nil else {
            if let status = rejection.status { throw AttestationKeyRejected(status: status) }
            throw NSError(domain: "AttestationService", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "Attestation fetch failed: no evidence from the gateway, the model node, or the GPU node"])
        }

        // Every gateway field below reads through `gw`; a missing gateway must
        // leave them nil/empty — never verify or report a quote it did not serve.
        let gw = gateway?.report.gatewayAttestation
        let quoteVerification = gw?.intelQuote.flatMap { try? TDXQuoteVerifier.verify(quoteHex: $0) }
        let gpuArch = modelAtt?.gpuArch ?? gpu?.arch

        var record = AttestationRecord(
            composeHash:          gw?.info?.composeHash  ?? "",
            mrtd:                 gw?.info?.tcbInfo?.mrtd ?? "",
            osImageHash:          gw?.info?.osImageHash   ?? "",
            // The gateway's own report never carries the model node's hash
            // (no `model=` param is sent); only the model leg can supply it.
            modelOSImageHash:     modelAtt?.osImageHash,
            intelQuote:           gw?.intelQuote          ?? "",
            modelIntelQuote:      modelAtt?.intelQuote,
            gpuIntelQuote:        gpu?.intelQuote,
            gatewayNonce:         gateway?.nonce,
            modelNonce:           modelAtt?.nonce,
            gpuNonce:             gpu?.nonce,
            nvidiaPayload:        modelAtt?.nvidiaPayload,
            composeManifest:      gw?.info?.tcbInfo?.appCompose,
            gpuArch:              gpuArch,
            gpuNodeComposeHash:   gpu?.composeHash,
            gpuNodeComposeManifest: gpu?.composeManifest,
            modelFileHash:        gpu?.modelFileHash,
            modelComposePath:     gpu?.modelComposePath,
            modelComposeCommit:   gpu?.modelComposeCommit,
            modelComposeTag:      gpu?.modelComposeTag,
            modelDeployedAt:      gpu?.modelDeployedAt,
            modelPreviouslyDeployedAt: gpu?.modelPreviouslyDeployedAt,
            signingAddress:       gw?.signingAddress,
            gpuSigningAddress:    gpu?.signingAddress,
            modelEd25519PubKey:   modelAtt?.ed25519PubKey,
            quoteVerification:    quoteVerification,
            gpuQuoteVerification: gpu?.quoteVerification,
            modelQuoteVerification: modelAtt?.quoteVerification,
            fetchedAt:            Date(),
            providerID:           providerID,
            model:                model
        )
        record.gpuNodeReportJSON = gpu?.reportJSON
        record.gatewayAdvertisedReportData = gw?.reportData
        if let gateway {
            record.gatewayTLS = GatewayTLSEvidence(fingerprint: gw?.tlsCertFingerprint, peerSPKI: gateway.peerSPKI)
            record.gatewayBootLog = gateway.leg.map(GatewayBootLog.check(leg:))
        }
        record.modelAdvertisedReportData = modelAtt?.advertisedReportData
        record.gpuAdvertisedReportData = gpu?.advertisedReportData
        record.modelComposeManifest = modelAtt?.appCompose
        record.attestedModelName = modelAtt?.servedModel
        record.gpuNodeHost = gpu == nil ? nil : gpuNodeURL?.host
        // C3: every enclave near.ai lists for the model holds the key the request is sealed to.
        // Asked only once a key exists to check against: a leg that gave nothing costs no extra request.
        if !model.isEmpty, let key = modelAtt?.ed25519PubKey {
            let listed = await withTaskCancellationHandler { await listTask?.value } onCancel: { listTask?.cancel() }
            if let status = listRejection.status { rejection.note(status: status, keyed: !apiKey.isEmpty) }
            if let (body, nonce) = listed ?? nil {
                record.modelCandidates = adoptCandidates(body: body, nonce: nonce, sealedKey: key)
            }
            record.modelCandidatesListFailed = record.modelCandidates == nil
        }
        record.keyRejected = rejection.status != nil
        return record
    }

    /// The gateway's own attestation and the nonce it must echo, or nil when
    /// the gateway gave nothing usable. Up to 3 attempts (1s, 2s backoff) for
    /// a thrown transport error or a 5xx; a 4xx or an undecodable body is
    /// final on the first answer — retrying a 401 cannot succeed. Never throw
    /// from here: a gateway failure must not discard the other legs.
    static func fetchGatewayAttestation(
        baseURL: URL, apiKey: String, http: any HTTPClient, rejection: KeyRejection? = nil
    ) async -> (report: Report, nonce: String, peerSPKI: String?, leg: [String: Any]?)? {
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: UInt64(1_000_000_000 * (1 << (attempt - 1))))
            }
            guard let (request, nonce) = makeAttestationRequest(baseURL: baseURL, apiKey: apiKey,
                                                                includeTLSFingerprint: true) else {
                return nil
            }
            let data: Data
            let status: Int
            let peerSPKI: String?
            do {
                let (body, response, peer) = try await http.dataCapturingPeer(for: request)
                data = body
                peerSPKI = peer
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            } catch {
                logger.warning("Gateway fetch attempt \(attempt+1) failed: \(error.localizedDescription)")
                continue
            }
            if status >= 500 {
                logger.warning("Gateway fetch attempt \(attempt+1) HTTP \(status): server error — \(data.previewForLog(), privacy: .private)")
                continue
            }
            if status >= 400 {
                logger.warning("Gateway fetch HTTP \(status): no gateway attestation — \(data.previewForLog(), privacy: .private)")
                rejection?.note(status: status, keyed: !apiKey.isEmpty)
                return nil
            }
            guard let report = try? JSONDecoder().decode(Report.self, from: data) else {
                logger.warning("Gateway fetch HTTP \(status): decode failed — \(data.previewForLog(), privacy: .private)")
                return nil
            }
            let leg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["gateway_attestation"] as? [String: Any]
            return (report, nonce, peerSPKI, leg)
        }
        logger.error("Gateway attestation unavailable after 3 attempt(s)")
        return nil
    }
}
