// Ported from nearai/inference-sdk go/local_attestation.go and go/snp.go, localSNPReport
// (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// One PCS or PCCS reply as received, headers included.
public struct IntelPCSResponse: Sendable {
    public var body: Data
    public var headers: HTTPHeaders

    public init(body: Data, headers: HTTPHeaders = [:]) {
        self.body = body
        self.headers = headers
    }
}

/// Caller-supplied collateral for one TDX quote.
public struct IntelTDXCollateral: Sendable {
    public var pckCRL: IntelPCSResponse
    public var tcbInfo: IntelPCSResponse
    public var qeIdentity: IntelPCSResponse
    public var rootCACRL: Data
    public var pckCertificate: IntelPCSResponse?

    public init(pckCRL: IntelPCSResponse, tcbInfo: IntelPCSResponse, qeIdentity: IntelPCSResponse, rootCACRL: Data, pckCertificate: IntelPCSResponse? = nil) {
        self.pckCRL = pckCRL
        self.tcbInfo = tcbInfo
        self.qeIdentity = qeIdentity
        self.rootCACRL = rootCACRL
        self.pckCertificate = pckCertificate
    }
}

/// A caller-supplied NVIDIA verdict and the keys to check it with.
public struct GPUCollateral: Sendable {
    /// The exact request body the verdict was obtained for.
    public var requestPayload: String
    public var attestationJWT: String
    /// Obtain this independently: whoever supplies it decides which verdicts verify.
    public var trustedJWKS: Data

    public init(requestPayload: String, attestationJWT: String, trustedJWKS: Data) {
        self.requestPayload = requestPayload
        self.attestationJWT = attestationJWT
        self.trustedJWKS = trustedJWKS
    }
}

public enum CPUCollateral: Sendable {
    case intel(IntelTDXCollateral)
    case amd(SNPCollateral)
}

/// Everything one model report needs. Supplying it disables the SDK's lookups.
public struct ModelCollateral: Sendable {
    public var cpu: CPUCollateral
    public var gpu: GPUCollateral?
    public var composeManager: IntelTDXCollateral?

    public init(cpu: CPUCollateral, gpu: GPUCollateral? = nil, composeManager: IntelTDXCollateral? = nil) {
        self.cpu = cpu
        self.gpu = gpu
        self.composeManager = composeManager
    }
}

enum LocalCollateral {
    struct Invalid: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static func invalid(_ why: String, cause: (any Error)? = nil) -> NearAIError {
        NearAIError(.inputInvalid, cause: cause ?? Invalid(why))
    }

    static func crlBytes(_ body: Data) -> [UInt8]? {
        let raw = [UInt8](body)
        if let text = Utf8.decode(raw), let decoded = Hex.decodePlain(Utf8.trimGoSpace(text)), !decoded.isEmpty { return decoded }
        if raw.first == 0x30 { return raw }
        return nil
    }

    static func decode(_ supplied: IntelTDXCollateral, quote: Quote, environment: SDKEnvironment) throws -> QuoteCollateralV3 {
        func chain(_ response: IntelPCSResponse, _ names: String...) throws -> String {
            guard let found = try IntelPCSClient.issuerChain(response.headers, names) else { throw Invalid("missing header \"\(names[0])\"") }
            return found
        }
        let pck = try chain(supplied.pckCRL, "SGX-PCK-CRL-Issuer-Chain")
        let tcb = try chain(supplied.tcbInfo, "SGX-TCB-Info-Issuer-Chain", "TCB-Info-Issuer-Chain")
        let qe = try chain(supplied.qeIdentity, "SGX-Enclave-Identity-Issuer-Chain")
        guard let rootCRL = crlBytes(supplied.rootCACRL), let pckCRL = crlBytes(supplied.pckCRL.body) else { throw Invalid("invalid CRL encoding") }
        guard let tcbInfo = IntelPCSClient.signedDocument([UInt8](supplied.tcbInfo.body), field: "tcbInfo") else { throw Invalid("failed to parse TCB info JSON") }
        guard let identity = IntelPCSClient.signedDocument([UInt8](supplied.qeIdentity.body), field: "enclaveIdentity") else {
            throw Invalid("failed to parse QE identity JSON")
        }
        var collateral = QuoteCollateralV3(
            pckCRLIssuerChain: pck, rootCACRL: Hex.encode(rootCRL), pckCRL: Hex.encode(pckCRL), tcbInfoIssuerChain: tcb, tcbInfo: tcbInfo.document,
            tcbInfoSignature: Hex.encode(tcbInfo.signature), qeIdentityIssuerChain: qe, qeIdentity: identity.document,
            qeIdentitySignature: Hex.encode(identity.signature), pckCertificateChain: nil)
        if let certificate = supplied.pckCertificate {
            let client = IntelPCSClient(pccsURL: NearAIHosts.intelPCS.absoluteString, environment: environment)
            collateral.pckCertificateChain = try client.decodePCKCertificate(
                quote: quote, TransportResponse(status: 200, headers: certificate.headers, body: certificate.body))
        }
        return collateral
    }

    static func tdx(quoteHex: String, collateral supplied: IntelTDXCollateral, policy: TCBPolicy, environment: SDKEnvironment) async throws -> HardwareClaims {
        guard let raw = Hex.decode(quoteHex) else {
            throw NearAIError(.quoteVerificationFailed, cause: VerifierError.invalidInput("the quote is not hex"))
        }
        let quote = Data(raw)
        let verifier: DCAPVerifier
        let parsed: Quote
        do {
            verifier = try DCAPVerifier(limits: environment.verifierLimits)
            let core = verifier
            parsed = try await VerifierCall.run { try core.parseQuote(quote) }
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
        let collateral: QuoteCollateralV3
        do {
            collateral = try decode(supplied, quote: parsed, environment: environment)
        } catch {
            throw invalid("the supplied Intel collateral is not collateral", cause: error)
        }
        do {
            let now = UInt64(max(0, environment.clock.now().timeIntervalSince1970))
            let report = try await VerifierCall.run { try verifier.verify(quote: quote, collateral: collateral, now: now) }
            return try HardwareClaims(verifiedTDX: report, policy: policy)
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
    }

    static func snp(report: SNPReport, collateral: SNPCollateral, policy: TCBPolicy, environment: SDKEnvironment) async throws -> HardwareClaims {
        let detached = report.certChain.isEmpty
        let vcek = collateral.vcek ?? Data(), chain = collateral.chain ?? Data()
        if collateral.crl.isEmpty || (detached && (vcek.isEmpty || chain.isEmpty)) || (!detached && (collateral.vcek != nil || collateral.chain != nil)) {
            throw invalid("invalid AMD SNP collateral")
        }
        do {
            let verifier = try SNPTDXVerifier(limits: environment.verifierLimits)
            let now = UInt64(max(0, environment.clock.now().timeIntervalSince1970))
            return try await VerifierCall.run { try verifier.verifySNPReport(report: report, collateral: collateral, now: now, policy: policy) }
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
    }

    static func gpu(payload: String, nonce: String, collateral: GPUCollateral?, environment: SDKEnvironment) async throws {
        guard let collateral, sameBytes(collateral.requestPayload, payload) else { throw invalid("missing or mismatched GPU collateral") }
        guard let keys = NVIDIAJWKS.parse([UInt8](collateral.trustedJWKS)) else { throw NearAIError(.gpuNRASResponseInvalid) }
        try await NVIDIAGPUVerifier.verifyVerdict(token: collateral.attestationJWT, nonce: nonce, now: environment.clock.now()) { _ in keys }
    }
}
