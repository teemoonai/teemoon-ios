//
//  GatewayTLS.swift
//  teemoon
//
//  The gateway's attested TLS key and boot log (docs/NEARAI_SDK_C.md C1, C2; inference-sdk 9cc67f72
//  attestation_gateway.py). Pure: the fetch supplies the evidence, the session reads the verdict.
//

import CryptoKit
import Foundation
import NearAITrust
import TDXQuoteVerifier

/// What the gateway leg said about its TLS key, and the key of the connection that answered.
struct GatewayTLSEvidence: Equatable, Sendable {
    /// `gateway_attestation.tls_cert_fingerprint`: SHA-256 of the certificate's SPKI, hex. nil when the leg omitted it.
    let fingerprint: String?
    /// SHA-256 of the SPKI of the leaf that served the leg, hex. nil when teemoon could not capture it.
    let peerSPKI: String?
}

enum GatewayTLSBinding: Equatable, Sendable {
    case bound
    case mismatch(Mismatch)

    enum Mismatch: String, Equatable, Sendable {
        case fingerprintAbsent
        case fingerprintMalformed
        case notInReportData
        case peerDiffers
    }

    /// Approved 2026-11-18 (review card gateway-pin-mismatch).
    static let reasonLine = "near.ai's gateway certificate doesn't match its attestation."

    /// report_data[0:32] must be SHA256(signer ‖ fingerprint), and the fingerprint must be the peer's when the peer
    /// was captured. Never accept on the peer alone: anyone can name the key of the connection they serve.
    static func check(reportData: Data, signingAddress: String?, fingerprintHex: String?, peerSPKIHex: String?) -> GatewayTLSBinding {
        guard let fingerprintHex else { return .mismatch(.fingerprintAbsent) }
        let fpHex = fingerprintHex.hasPrefix("0x") ? String(fingerprintHex.dropFirst(2)) : fingerprintHex
        guard let fp = try? Data(hexString: fpHex), fp.count == 32 else { return .mismatch(.fingerprintMalformed) }
        let addrHex = signingAddress.map { $0.hasPrefix("0x") ? String($0.dropFirst(2)) : $0 } ?? ""
        guard let addr = try? Data(hexString: addrHex), addr.count == 20, reportData.count >= 32,
              reportData.prefix(32) == Data(SHA256.hash(data: addr + fp)) else { return .mismatch(.notInReportData) }
        if let peerSPKIHex, peerSPKIHex.caseInsensitiveCompare(fp.hexString) != .orderedSame { return .mismatch(.peerDiffers) }
        return .bound
    }
}

/// C2: the gateway leg's boot event log against its own quote's RTMR3, as the model node's is checked.
enum GatewayBootLog {
    /// Approved 2026-11-18 (card gateway-pin-mismatch): the model node's banner names the model; this one names the gateway.
    static let reasonLine = "the boot event log doesn't match the gateway's hardware quote."

    /// Reads only `info.tcb_info.event_log`, the list the quote proves; the leg's top-level `event_log` string differs.
    /// `sdk`: near.ai's SDK's check of the same report, whose reading counts when it verified it.
    static func check(leg: [String: Any], sdk: NearReportCheck? = nil) -> BootLogReplay.Result {
        guard let quoteHex = leg["intel_quote"] as? String, let quote = try? Data(hexString: quoteHex),
              let node = TDReport(quote: quote) else { return .absent }
        let info = leg["info"] as? [String: Any]
        var tcb = info?["tcb_info"] as? [String: Any]
        if tcb == nil, let s = info?["tcb_info"] as? String, let d = s.data(using: .utf8) {
            tcb = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        let osImage = (info?["os_image_hash"] as? String).flatMap { try? Data(hexString: $0) }
        return BootLogReplay.result(sdk, list: tcb?["event_log"], nodeRTMR3: node.rtmr3, osImageHash: osImage) ?? BootLogReplay.check(
            entries: BootLogReplay.entries(from: tcb?["event_log"]), nodeRTMR3: node.rtmr3, appCompose: tcb?["app_compose"] as? String, osImageHash: osImage)
    }
}

/// teemoon's own reading of a gateway's report that near.ai's SDK passed, before the API key may go to that gateway: on a
/// check, on the list, and when a key is saved (`NearReports.gateway`). What `AttestationRecord.gatewayEvidenceBroken` says of
/// the record, and nothing missing.
enum GatewayOwnCheck {
    static func takes(report: Data, peerSPKI: String) -> Bool {
        guard let leg = LegJSON(gatewayReport: report), let quote = leg.text("intel_quote").flatMap({ try? TDXQuoteVerifier.verify(quoteHex: $0) }), quote.isVerified,
              GatewayTLSBinding.check(reportData: quote.measurements.reportData, signingAddress: leg.text("signing_address"),
                                      fingerprintHex: leg.text("tls_cert_fingerprint"), peerSPKIHex: peerSPKI) == .bound else { return false }
        if case .mismatch = GatewayBootLog.check(leg: leg.object) { return false }
        return true
    }
}

/// A chat request's pin failed in the TLS handshake (formal/GatewayPin.tla Send's refused branch): that request sent nothing.
/// Never a hard verdict.
struct GatewayPinRefused: Error {
    /// A later request of the turn was refused: an earlier one left, so the turn keeps its sealed mark. The record is
    /// refetched either way.
    var afterBytes = false

    /// Approved 2026-11-18 (review card gateway-pin-mismatch).
    static let userMessage = "near.ai's gateway presented a certificate its attestation doesn't cover, so nothing was sent. send again to recheck."
}

extension TEEContext {
    /// The attested gateway key a sealed request, and the fetch of its reply's signature, is pinned to; nil when the gateway's binding didn't hold (the gate
    /// blocks that record) or there was no gateway leg (NEARAI_SDK_C.md rule 7).
    var pinnedFingerprint: String? {
        guard attestation.gatewayTLSBinding == .bound, let fp = attestation.gatewayTLS?.fingerprint else { return nil }
        return (fp.hasPrefix("0x") ? String(fp.dropFirst(2)) : fp).lowercased()
    }
}

/// Rule 7 (the maintainer's call, 2026-11-18: b): no gateway evidence, so no pin. A soft ask before a sealed send.
enum GatewayNoEvidence {
    /// Approved 2026-11-18 (card gateway-no-evidence-ask, v2).
    static let reasonLine = "teemoon couldn't check near.ai's gateway."
    static let title = "couldn't check near.ai's gateway"
    static let message = "your message would still be sealed to the model's enclave key, but teemoon couldn't get near.ai's gateway proof, so the connection carrying it isn't locked to near.ai's gateway."
}

extension ConfidentialSession {
    /// Rule 7: a near.ai record that seals to a model key but carries no bound gateway: no pin, so it asks.
    var gatewayUnchecked: Bool {
        guard let att = attestation, activeProvider?.isNearAI == true, att.modelEd25519PubKey != nil else { return false }
        return att.gatewayTLSBinding == nil
    }

    /// The rule 7 sheet, when it is the only reason the send asks. Never on a hard block.
    var e2eeAskGatewayUnchecked: E2EEAsk? {
        guard sendPolicy == .confirm, !degradeIsHardFailure, e2eeDegradedReason == GatewayNoEvidence.reasonLine else { return nil }
        return E2EEAsk(title: GatewayNoEvidence.title, message: GatewayNoEvidence.message,
                       choices: [.sendSealedUnconfirmed, .dontSend])
    }
}
