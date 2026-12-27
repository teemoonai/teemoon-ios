//
//  AttestationService+GPU.swift
//  teemoon
//
//  Direct GPU-node attestation: the
//  compose/artifact report. Kept off AttestationService.swift so the
//  orchestrator is not also the node retry loop.
//

import Foundation
import os
import SEVSNPVerifier
import TDXQuoteVerifier

private let logger = Logger(subsystem: "ai.teemoon", category: "attestation")

/// Why the direct GPU-node leg gave no report. Every kind reads as `readReportUnreached` at the send gate.
enum GPULegFailure: Error, Equatable, Sendable {
    /// No answer, a 5xx or an undecodable body, on every try.
    case unreachable
    /// A 4xx: final on the first answer.
    case rejected(status: Int)
    /// Every answer named another model than the one asked for.
    case misrouted
}

extension AttestationService {

    /// Fetches GPU attestation data from a direct model inference node.
    /// Retries up to 3 times with exponential backoff (1s, 2s) to handle
    /// cold-start delays. `lookup` is the directory's host map (the alias check).
    static func fetchGPULeg(
        nodeURL: URL, expectedModel: String, http: any HTTPClient,
        lookup: @Sendable (String) async -> URL? = { await EndpointDirectory.shared.directBase(forModel: $0) },
        backoff: Duration = .seconds(1)
    ) async -> Result<GPUNodeData, GPULegFailure> {
        // The last try's kind: a node that misrouted, then timed out, reads as unreachable.
        var failure = GPULegFailure.unreachable
        var retry = ReportRetry()
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(for: retry.wait(orBackoff: backoff * (1 << (attempt - 1))))
            }
            // Given up, or the directory named another host: start no further attempt.
            if Task.isCancelled { return .failure(failure) }
            guard let (request, nonce) = makeNodeRequest(baseURL: nodeURL) else { return .failure(.unreachable) }
            let result: (Data, URLResponse)
            do {
                result = try await http.data(for: request)
            } catch {
                logger.warning("GPU fetch attempt \(attempt+1) failed for \(nodeURL.host ?? "", privacy: .public): \(error.localizedDescription)")
                failure = .unreachable
                continue
            }
            let data = result.0
            let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
            // Same taxonomy as the gateway and model legs. Check the status
            // BEFORE decoding: every field of GPUNodeReport is optional, so an
            // error body decodes cleanly into empty "evidence".
            if status >= 500 {
                logger.warning("GPU fetch attempt \(attempt+1) HTTP \(status): server error — \(data.previewForLog(), privacy: .private)")
                failure = .unreachable
                continue
            }
            if attempt < 2, retry.takes(result.1) {
                logger.warning("GPU fetch attempt \(attempt+1) HTTP \(status): asked once more")
                continue
            }
            if status >= 400 {
                logger.warning("GPU fetch HTTP \(status): no GPU attestation — \(data.previewForLog(), privacy: .private)")
                return .failure(.rejected(status: status))
            }
            guard let report = try? JSONDecoder().decode(GPUNodeReport.self, from: data) else {
                logger.warning("GPU fetch attempt \(attempt+1) HTTP \(status) — decode failed: \(data.previewForLog(), privacy: .private)")
                failure = .unreachable
                continue
            }
            // Reject a misrouted node before trusting anything in the report.
            // A retry re-rolls the load balancer, so the next attempt usually
            // lands on a correct node; if all attempts misroute, returning nil
            // leaves the model-layer fields empty (provenance stays pending —
            // honest) rather than displaying another model's attested stack.
            if report.modelName != nil,
               report.modelName?.caseInsensitiveCompare(expectedModel) != .orderedSame {
                // Anchor on the EXPECTED model's host, not the host we queried:
                // a misroute/fallback that reached a different model's host must
                // not authenticate that model just because its id maps there.
                let servedHost = await lookup(report.modelName ?? "")?.host
                let expectedHost = await lookup(expectedModel)?.host
                if !gpuReportServesExpectedModel(served: report.modelName, expected: expectedModel,
                                                 expectedModelHost: expectedHost, servedModelHost: servedHost) {
                    logger.warning("GPU node \(nodeURL.host ?? "?", privacy: .public) attempt \(attempt+1) serves \(report.modelName ?? "?", privacy: .public), expected \(expectedModel, privacy: .public) — rejected (misrouted node)")
                    failure = .misrouted
                    continue
                }
            }
            logger.debug("GPU fetch attempt \(attempt+1) HTTP \(status) — signingAddress: \(report.signingAddress ?? "nil", privacy: .public), intelQuote: \(report.intelQuote != nil ? "present" : "nil"), arch: \(report.nvidiaPayload?.arch ?? "nil", privacy: .public)")
            let gpuQuoteVerification = report.intelQuote.flatMap { hex in
                try? TDXQuoteVerifier.verify(quoteHex: hex)
            }
            var resolvedAddr = report.signingAddress
            if resolvedAddr == nil, let hex = report.intelQuote,
               let quote = try? QuoteParser.parse(hex: hex) {
                let rd = quote.body.reportData
                if rd.count >= 20, rd.prefix(20) != Data(count: 20) {
                    resolvedAddr = "0x" + rd.prefix(20).map { String(format: "%02x", $0) }.joined()
                    logger.debug("GPU signing address extracted from report_data: \(resolvedAddr ?? "", privacy: .public)")
                }
            }
            return .success(GPUNodeData(
                arch:              report.nvidiaPayload?.arch,
                composeHash:       report.info?.composeHash,
                composeManifest:   report.info?.tcbInfo?.appCompose,
                modelFileHash:     report.latestModelFileHash,
                modelComposePath:   report.latestComposeUp?.file,
                modelComposeCommit: report.latestComposeUp?.commit,
                modelComposeTag:    report.latestComposeUp?.tag,
                modelDeployedAt:    report.composeUpTimestamps.latest,
                modelPreviouslyDeployedAt: report.composeUpTimestamps.previous,
                signingAddress:    resolvedAddr,
                quoteVerification: gpuQuoteVerification,
                intelQuote:        report.intelQuote,
                nonce:             nonce,
                reportJSON:        data,
                advertisedReportData: report.reportData,
                snpLeg: (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap {
                    SNPLeg(report: $0, prefix: SNPLeg.address(resolvedAddr).flatMap(SNPBinding.ecdsa(address:)), nonceHex: nonce)
                }
            ))
        }
        return .failure(failure)
    }

}
