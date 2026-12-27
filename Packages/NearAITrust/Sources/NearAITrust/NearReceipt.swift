import Foundation
import NearAIInferenceSDK

/// One reply's signature against the identity of a report the SDK verified. The kinds, the words and the timing are the
/// app's; whether a signature is genuine, over exactly these bytes, and whose it is, is decided here.
public enum NearReceipt {
    public enum Kind: Sendable, Equatable { case model, gateway }
    public enum Verdict: Sendable, Equatable {
        case signed
        /// The signature doesn't check against the key it was made with, or is over other bytes.
        case mismatch(String)
        /// Genuine, by an identity none of the verified reports binds.
        case otherSigner
    }

    /// The identities a signature may be held to: verified reports only. One that did not verify is no signer.
    public struct Signers: Sendable {
        let reports: [VerifiedAttestation]
        /// Machines whose own GPU evidence nobody sent to NVIDIA: their signature is neither verified nor a mismatch.
        private let unasked: [VerifiedAttestation]
        init(_ reports: [VerifiedAttestation], unasked: [VerifiedAttestation] = []) { self.reports = reports; self.unasked = unasked }
        public init(_ checks: [NearReportCheck?]) { self.init(checks.compactMap { $0?.verified }) }
        public var gpuUnasked: Signers { Signers(unasked) }
        public var isEmpty: Bool { reports.isEmpty }
    }

    /// `model` is the one the signed text names; both hashes are over the wire bytes.
    public static func check(kind: Kind, text: String, signature: String, signingAddress: String, algorithm: String, model: String,
                             requestSHA256: Data, responseSHA256: Data, signers: Signers) -> Verdict {
        guard let algorithm = SigningAlgorithm(rawValue: algorithm.lowercased()) else { return .mismatch("signing algorithm \(algorithm)") }
        let signed = CompletionSignature(kind: kind == .model ? .providerTEE : .gateway, signedText: text, signature: signature,
                                         signer: SigningIdentity(signingAlgorithm: algorithm, signingAddress: signingAddress))
        var worst: Verdict = .otherSigner
        for signer in signers.reports where signer.signer.signingAlgorithm == algorithm {
            do {
                switch kind {
                case .model: try signer.verifyModelResponse(model: model, requestSHA256: requestSHA256, responseSHA256: responseSHA256, signature: signed)
                case .gateway: try signer.verifyGatewayResponse(requestSHA256: requestSHA256, responseSHA256: responseSHA256, signature: signed)
                }
                return .signed
            } catch let error as NearAIError where error.code == .signatureSignerMismatch { continue
            } catch { worst = .mismatch((error as? NearAIError)?.code.rawValue ?? "\(error)") }
        }
        return worst
    }
}
