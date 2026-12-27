//
//  AttestationService+Reports.swift
//  teemoon
//
//  The direct node's report as served, and what the fetch takes from it. near.ai's own reports are read by its SDK
//  (NearReports) and `LegJSON`.
//

import Foundation
import TDXQuoteVerifier

extension AttestationService {
    /// Flat response format returned by direct GPU inference nodes
    /// (e.g. `https://glm-5.completions.near.ai/v1/attestation/report`).
    struct GPUNodeReport: Decodable {
        let nvidiaPayload: NvidiaPayload?
        let info: GPUNodeInfo?
        let composeManagerAttestation: ComposeManagerAttestation?
        /// Ethereum-style ECDSA signing address of the GPU node TEE.
        let signingAddress: String?
        /// Intel TDX quote hex from the GPU node TEE (same dstack framework as gateway).
        let intelQuote: String?
        /// The model this node says it serves. The load balancer behind a
        /// direct host occasionally hands out a node running a DIFFERENT
        /// model (observed live: glm-5-1 answering with GLM-5.2's stack), so
        /// this must be verified against the requested model before any of
        /// the report's data is trusted.
        let modelName: String?
        /// The report_data the node advertises beside its quote.
        let reportData: String?

        enum CodingKeys: String, CodingKey {
            case reportData                = "report_data"
            case nvidiaPayload             = "nvidia_payload"
            case info
            case composeManagerAttestation = "compose_manager_attestation"
            case signingAddress            = "signing_address"
            case intelQuote                = "intel_quote"
            case modelName                 = "model_name"
        }

        // nvidia_payload arrives as a JSON-encoded string, so we double-decode it.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let payloadStr = try? c.decode(String.self, forKey: .nvidiaPayload),
               let payloadData = payloadStr.data(using: .utf8) {
                nvidiaPayload = try? JSONDecoder().decode(NvidiaPayload.self, from: payloadData)
            } else {
                nvidiaPayload = try? c.decode(NvidiaPayload.self, forKey: .nvidiaPayload)
            }
            info = try? c.decode(GPUNodeInfo.self, forKey: .info)
            composeManagerAttestation = try? c.decode(ComposeManagerAttestation.self,
                                                      forKey: .composeManagerAttestation)
            signingAddress = try? c.decode(String.self, forKey: .signingAddress)
            intelQuote = try? c.decode(String.self, forKey: .intelQuote)
            modelName = try? c.decode(String.self, forKey: .modelName)
            reportData = try? c.decode(String.self, forKey: .reportData)
        }

        struct NvidiaPayload: Decodable {
            /// GPU architecture, e.g. "HOPPER" (H100) or "AMPERE" (A100).
            let arch: String?
        }

        struct GPUNodeInfo: Decodable {
            /// TEE-measured compose hash of the GPU inference node.
            let composeHash: String?
            let tcbInfo: NodeTcbInfo?
            enum CodingKeys: String, CodingKey {
                case composeHash = "compose_hash"
                case tcbInfo     = "tcb_info"
            }
            struct NodeTcbInfo: Decodable {
                /// Raw docker-compose YAML the GPU node measured at boot
                /// (info.tcb_info.app_compose — hashes to info.compose_hash).
                let appCompose: String?
                enum CodingKeys: String, CodingKey { case appCompose = "app_compose" }
            }
        }

        struct ComposeManagerAttestation: Decodable {
            let actions: [CMAction]?
        }

        struct CMAction: Decodable {
            let action:    String?
            /// SHA256 of the model-specific compose YAML file.
            let fileSha256: String?
            /// Repo-relative path of that YAML (e.g. "prod/GLM-5.1-SGL-AWQ-TP4.yaml").
            let file: String?
            /// Git commit of the compose-files repo the YAML was taken from.
            let commit: String?
            /// Git tag corresponding to that commit.
            let tag: String?
            /// ISO8601 time compose-manager recorded for this action — the
            /// operator's clock, inside the signed action log (label it as
            /// such; it is log data, not hardware-proven time).
            let timestamp: String?
            enum CodingKeys: String, CodingKey {
                case action, file, commit, tag, timestamp
                case fileSha256 = "file_sha256"
            }
        }

        /// The most recent compose_up action (the currently running model YAML).
        var latestComposeUp: CMAction? {
            composeManagerAttestation?.actions?.last(where: { $0.action == "compose_up" })
        }

        /// Timestamps of the newest and previous compose_up — the engine
        /// layer's current deployment time and the one before it (deployment
        /// cadence context for the expert sheet).
        var composeUpTimestamps: (latest: String?, previous: String?) {
            let ups = (composeManagerAttestation?.actions ?? [])
                .filter { $0.action == "compose_up" }
                .compactMap(\.timestamp)
            return (ups.last, ups.count >= 2 ? ups[ups.count - 2] : nil)
        }

        /// SHA256 of the most recent compose_up action (the currently running model YAML).
        var latestModelFileHash: String? { latestComposeUp?.fileSha256 }
    }

    /// Data extracted from a GPU inference node attestation report.
    struct GPUNodeData {
        let arch: String?
        let composeHash: String?
        let composeManifest: String?
        let modelFileHash: String?
        let modelComposePath: String?
        let modelComposeCommit: String?
        let modelComposeTag: String?
        let modelDeployedAt: String?
        let modelPreviouslyDeployedAt: String?
        let signingAddress: String?
        let quoteVerification: TDXVerificationResult?
        let intelQuote: String?
        let nonce: String?
        /// The report's own bytes: trust scope (a)(b) read the parsed JSON, never a typed struct.
        var reportJSON: Data? = nil
        var advertisedReportData: String? = nil
        /// The node's AMD evidence when its report carries no Intel quote.
        var snpLeg: SNPLeg? = nil
    }
}
