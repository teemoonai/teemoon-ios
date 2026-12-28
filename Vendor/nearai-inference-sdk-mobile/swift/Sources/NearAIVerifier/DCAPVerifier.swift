import Foundation

/// Runs NEAR AI's pinned dcap.wasm.
public final class DCAPVerifier: Sendable {
    let module: any LoadedModule
    private let limits: VerifierLimits

    public convenience init(limits: VerifierLimits = .init()) throws {
        try self.init(engine: WasmKitEngine.shared, limits: limits)
    }

    init(engine: any WasmEngine, limits: VerifierLimits = .init()) throws {
        self.module = try engine.load(.dcap)
        self.limits = limits
    }

    convenience init(moduleBytes: [UInt8], limits: VerifierLimits = .init()) throws {
        try self.init(engine: WasmKitEngine(moduleBytes: { _ in moduleBytes }), limits: limits)
    }

    func call(_ request: Data) throws -> Data {
        try JSONEncoder().encode(reply(request, as: JSONValue.self))
    }

    public func parseQuote(_ quote: Data) throws -> Quote {
        try typedCall(Request(operation: "parse", input: hex(quote)))
    }

    public func parsePCKExtension(pem: Data) throws -> PCKExtension {
        try typedCall(Request(operation: "pck", input: hex(pem)))
    }

    /// Verifies a quote against the supplied collateral. The caller applies the TCB policy.
    public func verify(quote: Data, collateral: QuoteCollateralV3, now: UInt64) throws -> VerifiedReport {
        try verify(quote: quote, collateral: collateral, now: now, rootCA: nil)
    }

    func verify(quote: Data, collateral: QuoteCollateralV3, now: UInt64, rootCA: Data?) throws -> VerifiedReport {
        if let rootCA, rootCA.isEmpty { throw VerifierError.rejected("empty root CA input") }
        let wire: VerifiedReport.Wire = try typedCall(Request(
            operation: "verify", input: hex(quote), collateral: collateral, now: now, root: rootCA.map(hex)))
        return wire.verified
    }

    public func verify(quote: Data, collateralJSON: Data, now: UInt64) throws -> VerifiedReport {
        guard collateralJSON.count <= limits.maxInputBytes else {
            throw VerifierError.inputTooLarge(limit: limits.maxInputBytes, actual: collateralJSON.count)
        }
        let collateral: QuoteCollateralV3
        do {
            collateral = try JSONDecoder().decode(QuoteCollateralV3.self, from: collateralJSON)
        } catch {
            throw VerifierError.invalidInput("collateral is not one QuoteCollateralV3 JSON object: \(error)")
        }
        return try verify(quote: quote, collateral: collateral, now: now)
    }

    private struct Request: Encodable {
        let operation: String
        let input: String
        var collateral: QuoteCollateralV3? = nil
        var now: UInt64 = 0
        var root: String? = nil
    }

    private struct Reply<T: Decodable>: Decodable {
        let result: T?
        let error: String?
    }

    private func reply<T: Decodable>(_ request: Data, as type: T.Type) throws -> T {
        let output = try module.runCommand(stdin: [UInt8](request), limits: limits)
        let reply: Reply<T>
        do {
            reply = try JSONDecoder().decode(Reply<T>.self, from: Data(output))
        } catch {
            throw VerifierError.invalidOutput("\(error)")
        }
        if let error = reply.error, !error.isEmpty { throw VerifierError.rejected(error) }
        guard let result = reply.result else { throw VerifierError.invalidOutput("missing result") }
        return result
    }

    private func typedCall<T: Decodable>(_ request: Request) throws -> T {
        try reply(try JSONEncoder().encode(request), as: T.self)
    }
}

public struct QuoteCollateralV3: Codable, Sendable, Equatable {
    public var pckCRLIssuerChain: String
    public var rootCACRL: String
    public var pckCRL: String
    public var tcbInfoIssuerChain: String
    public var tcbInfo: String
    public var tcbInfoSignature: String
    public var qeIdentityIssuerChain: String
    public var qeIdentity: String
    public var qeIdentitySignature: String
    public var pckCertificateChain: String?

    enum CodingKeys: String, CodingKey {
        case pckCRLIssuerChain = "pck_crl_issuer_chain", rootCACRL = "root_ca_crl", pckCRL = "pck_crl"
        case tcbInfoIssuerChain = "tcb_info_issuer_chain", tcbInfo = "tcb_info", tcbInfoSignature = "tcb_info_signature"
        case qeIdentityIssuerChain = "qe_identity_issuer_chain", qeIdentity = "qe_identity"
        case qeIdentitySignature = "qe_identity_signature", pckCertificateChain = "pck_certificate_chain"
    }

    public init(
        pckCRLIssuerChain: String, rootCACRL: String, pckCRL: String, tcbInfoIssuerChain: String,
        tcbInfo: String, tcbInfoSignature: String, qeIdentityIssuerChain: String, qeIdentity: String,
        qeIdentitySignature: String, pckCertificateChain: String? = nil
    ) {
        self.pckCRLIssuerChain = pckCRLIssuerChain
        self.rootCACRL = rootCACRL
        self.pckCRL = pckCRL
        self.tcbInfoIssuerChain = tcbInfoIssuerChain
        self.tcbInfo = tcbInfo
        self.tcbInfoSignature = tcbInfoSignature
        self.qeIdentityIssuerChain = qeIdentityIssuerChain
        self.qeIdentity = qeIdentity
        self.qeIdentitySignature = qeIdentitySignature
        self.pckCertificateChain = pckCertificateChain
    }
}

public struct Quote: Codable, Sendable, Equatable {
    public let header: QuoteHeader
    public let report: QuoteReport
    public let certType: UInt16
    public let certChainPEM: String?
    public let fmspc: String?
    public let ca: String?
    public let quoteType: String
    public let qeID: String?
    public let encryptedPPID: String?
    public let certCPUSVN: String?
    public let certPCESVN: UInt16?
    public let certPCEID: String?

    enum CodingKeys: String, CodingKey {
        case header, report, fmspc, ca
        case certType = "cert_type", certChainPEM = "cert_chain_pem", quoteType = "quote_type"
        case qeID = "qe_id", encryptedPPID = "encrypted_ppid", certCPUSVN = "cert_cpusvn"
        case certPCESVN = "cert_pcesvn", certPCEID = "cert_pceid"
    }
}

public struct QuoteHeader: Codable, Sendable, Equatable {
    public let version: UInt16
    public let attestationKeyType: UInt16
    public let teeType: UInt32
    public let qeSVN: UInt16
    public let pceSVN: UInt16
    public let qeVendorID: String
    public let userData: String

    enum CodingKeys: String, CodingKey {
        case version, attestationKeyType = "attestation_key_type", teeType = "tee_type", qeSVN = "qe_svn"
        case pceSVN = "pce_svn", qeVendorID = "qe_vendor_id", userData = "user_data"
    }
}

public struct QuoteReport: Codable, Sendable, Equatable {
    public let type: String
    public let reportData: String?
    public let teeTCBSVN: String?
    public let mrSeam: String?
    public let mrSignerSeam: String?
    public let seamAttributes: String?
    public let tdAttributes: String?
    public let xfam: String?
    public let mrTD: String?
    public let mrConfigID: String?
    public let mrOwner: String?
    public let mrOwnerConfig: String?
    public let rtMr0: String?
    public let rtMr1: String?
    public let rtMr2: String?
    public let rtMr3: String?
    public let teeTCBSVN2: String?
    public let mrServiceTD: String?
    public let cpuSVN: String?
    public let miscSelect: UInt32?
    public let attributes: String?
    public let mrEnclave: String?
    public let mrSigner: String?
    public let isvProdID: UInt16?
    public let isvSVN: UInt16?

    enum CodingKeys: String, CodingKey {
        case type, xfam, attributes
        case reportData = "report_data", teeTCBSVN = "tee_tcb_svn", mrSeam = "mr_seam"
        case mrSignerSeam = "mr_signer_seam", seamAttributes = "seam_attributes", tdAttributes = "td_attributes"
        case mrTD = "mr_td", mrConfigID = "mr_config_id", mrOwner = "mr_owner", mrOwnerConfig = "mr_owner_config"
        case rtMr0 = "rt_mr0", rtMr1 = "rt_mr1", rtMr2 = "rt_mr2", rtMr3 = "rt_mr3"
        case teeTCBSVN2 = "tee_tcb_svn2", mrServiceTD = "mr_service_td", cpuSVN = "cpu_svn"
        case miscSelect = "misc_select", mrEnclave = "mr_enclave", mrSigner = "mr_signer"
        case isvProdID = "isv_prod_id", isvSVN = "isv_svn"
    }
}

public struct VerifiedReport: Sendable, Equatable {
    public let status: TCBStatus
    public let advisoryIDs: [String]
    public let report: QuoteReport
    public let ppid: String?
    public let qeStatus: TCBStatusWithAdvisory
    public let platformStatus: TCBStatusWithAdvisory

    package var bootMeasurements: TDXBootMeasurements {
        TDXBootMeasurements(mrTD: report.mrTD ?? "", rtmr0: report.rtMr0 ?? "", rtmr1: report.rtMr1 ?? "", rtmr2: report.rtMr2 ?? "")
    }

    struct Wire: Decodable {
        let status: String
        let advisoryIDs: [String]
        let report: QuoteReport
        let ppid: String?
        let qeStatus: TCBStatusWithAdvisory
        let platformStatus: TCBStatusWithAdvisory

        enum CodingKeys: String, CodingKey {
            case status, report, ppid
            case advisoryIDs = "advisory_ids", qeStatus = "qe_status", platformStatus = "platform_status"
        }

        var verified: VerifiedReport {
            VerifiedReport(
                status: TCBStatus(rawValue: status), advisoryIDs: advisoryIDs, report: report, ppid: ppid, qeStatus: qeStatus,
                platformStatus: platformStatus)
        }
    }

    init(json: Data) throws {
        self = try JSONDecoder().decode(Wire.self, from: json).verified
    }

    init(
        status: TCBStatus, advisoryIDs: [String], report: QuoteReport, ppid: String?, qeStatus: TCBStatusWithAdvisory,
        platformStatus: TCBStatusWithAdvisory
    ) {
        self.status = status
        self.advisoryIDs = advisoryIDs
        self.report = report
        self.ppid = ppid
        self.qeStatus = qeStatus
        self.platformStatus = platformStatus
    }
}

public struct TCBStatusWithAdvisory: Codable, Sendable, Equatable {
    public let status: String
    public let advisoryIDs: [String]

    enum CodingKeys: String, CodingKey {
        case status, advisoryIDs = "advisory_ids"
    }
}

public struct PCKExtension: Codable, Sendable, Equatable {
    public let ppid: String
    public let cpuSVN: String
    public let pceSVN: UInt16
    public let pceID: String
    public let fmspc: String
    public let sgxType: UInt64
    public let platformInstanceID: String?
    public let rawExtension: String

    enum CodingKeys: String, CodingKey {
        case ppid, fmspc
        case cpuSVN = "cpu_svn", pceSVN = "pce_svn", pceID = "pce_id", sgxType = "sgx_type"
        case platformInstanceID = "platform_instance_id", rawExtension = "raw_extension"
    }
}
