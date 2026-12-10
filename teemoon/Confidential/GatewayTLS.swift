//
//  GatewayTLS.swift
//  teemoon
//
//  The gateway's attested TLS key and boot log (docs/NEARAI_SDK_C.md C1, C2; inference-sdk 9cc67f72
//  attestation_gateway.py). Pure: the fetch supplies the evidence, the session reads the verdict.
//

import CryptoKit
import Foundation
import os
import Security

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
    static func check(leg: [String: Any]) -> BootLogReplay.Result {
        guard let quoteHex = leg["intel_quote"] as? String, let quote = try? Data(hexString: quoteHex),
              let node = TDReport(quote: quote) else { return .absent }
        let info = leg["info"] as? [String: Any]
        var tcb = info?["tcb_info"] as? [String: Any]
        if tcb == nil, let s = info?["tcb_info"] as? String, let d = s.data(using: .utf8) {
            tcb = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        let osImage = (info?["os_image_hash"] as? String).flatMap { try? Data(hexString: $0) }
        return BootLogReplay.check(entries: BootLogReplay.entries(from: tcb?["event_log"]), nodeRTMR3: node.rtmr3,
                                   appCompose: tcb?["app_compose"] as? String, osImageHash: osImage)
    }
}

/// Records the leaf SPKI hash of the connection and leaves trust to the system: CA and hostname checks stay on.
final class PeerSPKICapture: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var captured: String?
    var spki: String? { lock.withLock { captured } }

    /// The evidence belongs to the host that answered: never follow a redirect.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first {
            let hash = TLSAttestationVerifier.spkiSHA256(certDER: SecCertificateCopyData(leaf) as Data)
            lock.withLock { captured = hash }
        }
        return (.performDefaultHandling, nil)
    }
}

/// A chat request's pin failed: nothing was sent (formal/GatewayPin.tla Send's refused branch). Never a hard verdict.
struct GatewayPinRefused: Error {
    /// Approved 2026-11-18 (review card gateway-pin-mismatch).
    static let userMessage = "near.ai's gateway presented a certificate its attestation doesn't cover, so nothing was sent. send again to recheck."
}

/// The chat connection pinned to the gateway's attested key (C1b). CA and hostname checks stay on; the pin is on top.
enum GatewayPin {
    enum Decision: Equatable, Sendable { case accept, refuseUntrusted, refuseOutsidePin }

    /// The system's trust first, the pin second: a pinned key never excuses a chain the system refuses.
    static func decide(trustPassed: Bool, leafSPKI: String?, pins: Set<String>) -> Decision {
        guard trustPassed else { return .refuseUntrusted }
        guard let leafSPKI, pins.contains(leafSPKI.lowercased()) else { return .refuseOutsidePin }
        return .accept
    }

    private static let registry = OSAllocatedUnfairLock(initialState: [String: (URLSession, Delegate)]())

    /// One session per pin, for the app's life: a renewed key gets a new session, never a re-pinned old one.
    static func session(for fingerprint: String) -> URLSession {
        let key = fingerprint.lowercased()
        return registry.withLock { map in
            if let (session, _) = map[key] { return session }
            let delegate = Delegate(pins: [key])
            let session = URLSession(configuration: .chatLike, delegate: delegate, delegateQueue: nil)
            map[key] = (session, delegate)
            return session
        }
    }

    private static func delegate(of session: URLSession) -> Delegate? {
        session.delegate as? Delegate
    }

    /// Refusals this session's pin has made; a caller snapshots it before a request.
    static func refusals(of session: URLSession) -> Int { delegate(of: session)?.refusals ?? 0 }

    /// What URLSession reports for a server-trust challenge the delegate cancelled.
    static let refusedChallengeCodes: Set<URLError.Code> = [
        .cancelled, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
        .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
    ]

    /// Test seam and the delegate's own bookkeeping.
    static func noteRefusal(on session: URLSession) { delegate(of: session)?.noteRefusal() }

    /// The refusal needs both: this session's pin refused a connection, and the error is what a cancelled TLS
    /// challenge reports. The counter is per session, so a concurrent refusal never relabels an unrelated failure.
    static func transportError(_ error: Error, session: URLSession, refusalsBefore: Int, provider: Provider, url: URL?) -> Error {
        guard refusals(of: session) > refusalsBefore, let code = (error as? URLError)?.code,
              refusedChallengeCodes.contains(code) else { return error }
        return LLMError(source: .provider(name: provider.name), userMessage: GatewayPinRefused.userMessage,
                        httpStatus: nil, url: url, requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil,
                        responseBody: nil, underlyingError: GatewayPinRefused())
    }

    final class Delegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let pins: Set<String>
        private let count = OSAllocatedUnfairLock(initialState: 0)
        var refusals: Int { count.withLock { $0 } }
        func noteRefusal() { count.withLock { $0 += 1 } }

        init(pins: Set<String>) { self.pins = pins }

        /// The pin is about one host: a redirect could only lead off it.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
            let trusted = SecTrustEvaluateWithError(trust, nil)
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
                .flatMap { TLSAttestationVerifier.spkiSHA256(certDER: SecCertificateCopyData($0) as Data) }
            switch GatewayPin.decide(trustPassed: trusted, leafSPKI: leaf, pins: pins) {
            case .accept: return (.useCredential, URLCredential(trust: trust))
            case .refuseOutsidePin: noteRefusal(); return (.cancelAuthenticationChallenge, nil)
            case .refuseUntrusted: return (.cancelAuthenticationChallenge, nil)
            }
        }
    }
}

extension TEEContext {
    /// The attested gateway key a sealed request is pinned to; nil when the gateway's binding didn't hold (the gate
    /// blocks that record) or there was no gateway leg (NEARAI_SDK_C.md rule 7).
    var pinnedFingerprint: String? {
        guard attestation.gatewayTLSBinding == .bound, let fp = attestation.gatewayTLS?.fingerprint else { return nil }
        return (fp.hasPrefix("0x") ? String(fp.dropFirst(2)) : fp).lowercased()
    }
}

/// Rule 7 (the maintainer 2026-11-18: b): no gateway evidence, so no pin. A soft ask before a sealed send.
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
