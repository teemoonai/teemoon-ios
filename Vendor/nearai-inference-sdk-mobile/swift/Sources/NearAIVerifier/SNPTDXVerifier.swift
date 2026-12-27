import Foundation

/// Runs NEAR AI's pinned snp-tdx-verifier.wasm.
public final class SNPTDXVerifier: Sendable {
    let module: any LoadedModule
    private let limits: VerifierLimits

    public convenience init(limits: VerifierLimits = .init()) throws {
        try self.init(engine: WasmKitEngine.shared, limits: limits)
    }

    init(engine: any WasmEngine, limits: VerifierLimits = .init()) throws {
        self.module = try engine.load(.snpTDXVerifier)
        self.limits = limits
    }

    convenience init(moduleBytes: [UInt8], limits: VerifierLimits = .init()) throws {
        try self.init(engine: WasmKitEngine(moduleBytes: { _ in moduleBytes }), limits: limits)
    }

    func call(_ request: Data) throws -> Data {
        try JSONEncoder().encode(reply(request, as: JSONValue.self))
    }

    private struct Reply<T: Decodable>: Decodable {
        struct Check: Decodable { let code: String; let reason: String }
        let result: T?
        let check: Check?
        let error: String?
    }

    private func reply<T: Decodable>(_ request: Data, as type: T.Type) throws -> T {
        let output = try module.callAllocRun(input: [UInt8](request), limits: limits)
        let reply: Reply<T>
        do {
            reply = try JSONDecoder().decode(Reply<T>.self, from: Data(output))
        } catch {
            throw VerifierError.invalidOutput("\(error)")
        }
        if let check = reply.check { throw VerifierError.check(code: check.code, reason: check.reason, details: [:]) }
        if let error = reply.error { throw VerifierError.rejected(error) }
        guard let result = reply.result else { throw VerifierError.invalidOutput("missing result") }
        return result
    }

    /// Reads the evidence out of a dstack attestation. Nothing is verified yet.
    public func prepare(attestation: String) throws -> PreparedEvidence {
        let wire: PreparedEvidence.Wire = try typedCall(Request(op: "prepare", attestation: attestation))
        return try wire.evidence()
    }

    public func snpCollateralPaths(report: SNPReport) throws -> SNPCollateralPaths {
        try typedCall(Request(op: "snp_collateral_paths", report: report))
    }

    /// Verifies an SEV-SNP report against the supplied AMD collateral.
    public func verifySNPReport(
        report: SNPReport, collateral: SNPCollateral, now: UInt64, policy: TCBPolicy = TCBPolicy()
    ) throws -> HardwareClaims {
        let status = TCBStatus.upToDate
        guard policy.acceptedStatuses.contains(status) else {
            throw VerifierError.check(code: "policy.tcb_status_not_allowed", reason: nil, details: ["actual": status.rawValue])
        }
        // The VCEK and the chain go together or not at all.
        let vcek = hex(collateral.vcek ?? Data()), chain = hex(collateral.chain ?? Data())
        let detached = !vcek.isEmpty || !chain.isEmpty
        let wire: HardwareClaims.Wire = try typedCall(Request(
            op: "verify_snp_report", report: report, now: now,
            crl: hex(collateral.crl), vcek: detached ? vcek : nil, chain: detached ? chain : nil))
        guard wire.kind == "sev-snp", let hostData = wire.hostData, let measurement = wire.measurement else {
            throw VerifierError.invalidOutput("reply is not a set of SEV-SNP claims")
        }
        guard unhex(wire.reportData)?.count == 64, unhex(hostData)?.count == 32, unhex(measurement)?.count == 48 else {
            throw VerifierError.check(code: "quote.invalid_result")
        }
        return wire.claims
    }

    /// Checks the deployment against claims from a verified quote or report.
    public func verifyDeployment(attestation: String, appCompose: String, claims: HardwareClaims) throws -> RuntimeMeasurements {
        try typedCall(Request(op: "verify_deployment", attestation: attestation, appCompose: appCompose, claims: claims))
    }

    private struct Request: Encodable {
        let op: String
        var attestation: String? = nil
        var report: String? = nil
        var certChain: [String]? = nil
        var now: UInt64? = nil
        var crl: String? = nil
        var vcek: String? = nil
        var chain: String? = nil
        var appCompose: String? = nil
        var claims: HardwareClaims? = nil

        enum CodingKeys: String, CodingKey {
            case op, attestation, report, now, crl, vcek, chain, claims, appCompose = "app_compose", certChain = "cert_chain"
        }

        init(op: String, attestation: String, appCompose: String? = nil, claims: HardwareClaims? = nil) {
            self.op = op
            self.attestation = attestation
            self.appCompose = appCompose
            self.claims = claims
        }

        init(op: String, report: SNPReport, now: UInt64? = nil, crl: String? = nil, vcek: String? = nil, chain: String? = nil) {
            self.op = op
            self.report = hex(report.report)
            self.certChain = report.certChain.map(hex)
            self.now = now
            self.crl = crl
            self.vcek = vcek
            self.chain = chain
        }
    }

    private func typedCall<T: Decodable>(_ request: Request) throws -> T {
        try reply(try JSONEncoder().encode(request), as: T.self)
    }
}

public struct SNPCollateral: Sendable, Equatable {
    public var crl: Data
    public var vcek: Data?
    public var chain: Data?

    public init(crl: Data, vcek: Data? = nil, chain: Data? = nil) {
        self.crl = crl
        self.vcek = vcek
        self.chain = chain
    }
}

public struct SNPReport: Sendable, Equatable {
    public let report: Data
    public let certChain: [Data]

    public init(report: Data, certChain: [Data] = []) {
        self.report = report
        self.certChain = certChain
    }
}

/// Relative to the KDS base URL. The VCEK and chain are absent when the report embeds them.
public struct SNPCollateralPaths: Decodable, Sendable, Equatable {
    public let crlPath: String
    public let vcekPath: String?
    public let chainPath: String?

    enum CodingKeys: String, CodingKey {
        case crlPath = "crl_path", vcekPath = "vcek_path", chainPath = "chain_path"
    }

    public init(crlPath: String, vcekPath: String? = nil, chainPath: String? = nil) {
        self.crlPath = crlPath
        self.vcekPath = vcekPath
        self.chainPath = chainPath
    }
}

/// A TDX quote or an SEV-SNP report, unverified.
public struct PreparedEvidence: Sendable, Equatable {
    public let kind: String
    public let quote: String?
    public let snpReport: SNPReport?

    public var quoteBytes: Data? { quote.flatMap(unhex).map { Data($0) } }

    struct Wire: Decodable {
        let kind: String
        let quote: String?
        let report: String?
        let certChain: [String]?

        enum CodingKeys: String, CodingKey {
            case kind, quote, report, certChain = "cert_chain"
        }

        func evidence() throws -> PreparedEvidence {
            switch kind {
            case "tdx":
                guard let quote else { throw VerifierError.invalidOutput("prepare: a tdx reply without a quote") }
                return PreparedEvidence(kind: kind, quote: quote, snpReport: nil)
            case "sev-snp":
                guard let report = report.flatMap(unhex) else {
                    throw VerifierError.invalidOutput("prepare: an sev-snp reply without a report")
                }
                guard let certChain else { throw VerifierError.invalidOutput("prepare: an sev-snp reply without cert_chain") }
                let chain = try certChain.map { cert -> Data in
                    guard let bytes = unhex(cert) else { throw VerifierError.invalidOutput("prepare: a certificate that is not hex") }
                    return Data(bytes)
                }
                return PreparedEvidence(kind: kind, quote: nil, snpReport: SNPReport(report: Data(report), certChain: chain))
            default:
                throw VerifierError.invalidOutput("prepare: unknown kind \(kind.prefix(40))")
            }
        }
    }
}

public struct TDXBootMeasurements: Sendable, Equatable {
    public let mrTD: String
    public let rtmr0: String
    public let rtmr1: String
    public let rtmr2: String

    init(mrTD: String, rtmr0: String, rtmr1: String, rtmr2: String) {
        self.mrTD = mrTD
        self.rtmr0 = rtmr0
        self.rtmr1 = rtmr1
        self.rtmr2 = rtmr2
    }
}

/// Signed hardware fields. Build them only from a verified report.
public struct HardwareClaims: Encodable, Sendable, Equatable {
    public let kind: String
    public let reportData: String
    public let rtmr3: String?
    public let mrConfigID: String?
    public let hostData: String?
    public let measurement: String?
    public let bootMeasurements: TDXBootMeasurements?
    public let tcbStatus: TCBStatus
    public let advisoryIDs: [String]

    enum CodingKeys: String, CodingKey {
        case kind, rtmr3, measurement
        case reportData = "report_data", mrConfigID = "mr_config_id", hostData = "host_data"
    }

    public init(verifiedTDX report: VerifiedReport, policy: TCBPolicy = TCBPolicy()) throws {
        let fields = report.report
        guard ["TD10", "TD15", "TD15Ex"].contains(fields.type), let attributes = fields.tdAttributes.flatMap(unhex),
            attributes.count == 8
        else {
            throw VerifierError.check(code: "quote.unsupported_report_type")
        }
        guard let reportData = fields.reportData, unhex(reportData)?.count == 64,
            let mrConfigID = fields.mrConfigID, unhex(mrConfigID)?.count == 48,
            let rtmr3 = fields.rtMr3, unhex(rtmr3)?.count == 48
        else {
            throw VerifierError.check(code: "quote.invalid_result")
        }
        guard TCBPolicy.knownStatuses.contains(report.status) else {
            throw VerifierError.check(code: "quote.invalid_result")
        }
        guard attributes[0] & 1 == 0 else {
            throw VerifierError.check(code: "policy.debug_enabled")
        }
        guard policy.acceptedStatuses.contains(report.status) else {
            throw VerifierError.check(code: "policy.tcb_status_not_allowed", reason: nil, details: ["actual": report.status.rawValue])
        }
        self.init(
            kind: "tdx", reportData: reportData, rtmr3: rtmr3, mrConfigID: mrConfigID, bootMeasurements: report.bootMeasurements,
            tcbStatus: report.status, advisoryIDs: report.advisoryIDs)
    }

    init(
        kind: String, reportData: String, rtmr3: String? = nil, mrConfigID: String? = nil,
        hostData: String? = nil, measurement: String? = nil, bootMeasurements: TDXBootMeasurements? = nil,
        tcbStatus: TCBStatus = .upToDate, advisoryIDs: [String] = []
    ) {
        self.kind = kind
        self.reportData = reportData
        self.rtmr3 = rtmr3
        self.mrConfigID = mrConfigID
        self.hostData = hostData
        self.measurement = measurement
        self.bootMeasurements = bootMeasurements
        self.tcbStatus = tcbStatus
        self.advisoryIDs = advisoryIDs
    }

    struct Wire: Decodable {
        let kind: String
        let reportData: String
        let rtmr3: String?
        let mrConfigID: String?
        let hostData: String?
        let measurement: String?

        enum CodingKeys: String, CodingKey {
            case kind, rtmr3, measurement
            case reportData = "report_data", mrConfigID = "mr_config_id", hostData = "host_data"
        }

        var claims: HardwareClaims {
            HardwareClaims(
                kind: kind, reportData: reportData, rtmr3: rtmr3, mrConfigID: mrConfigID, hostData: hostData,
                measurement: measurement)
        }
    }
}

/// A TCB status as Intel names it.
public struct TCBStatus: RawRepresentable, Hashable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let unknown = TCBStatus(rawValue: "Unknown")
    public static let upToDate = TCBStatus(rawValue: "UpToDate")
    public static let outOfDate = TCBStatus(rawValue: "OutOfDate")
    public static let revoked = TCBStatus(rawValue: "Revoked")
    public static let configurationNeeded = TCBStatus(rawValue: "ConfigurationNeeded")
    public static let swHardeningNeeded = TCBStatus(rawValue: "SWHardeningNeeded")
    public static let configurationAndSWHardeningNeeded = TCBStatus(rawValue: "ConfigurationAndSWHardeningNeeded")
    public static let outOfDateConfigurationNeeded = TCBStatus(rawValue: "OutOfDateConfigurationNeeded")
    public static let tdRelaunchAdvised = TCBStatus(rawValue: "TDRelaunchAdvised")
    public static let tdRelaunchAdvisedConfigurationNeeded = TCBStatus(rawValue: "TDRelaunchAdvisedConfigurationNeeded")
}

/// The TCB statuses a caller accepts.
public struct TCBPolicy: Sendable, Equatable {
    public static let defaultAcceptedStatuses: [TCBStatus] = [.upToDate, .outOfDate, .tdRelaunchAdvised]

    public static let knownStatuses: Set<TCBStatus> = [
        .unknown, .upToDate, .outOfDate, .revoked, .configurationNeeded, .swHardeningNeeded,
        .configurationAndSWHardeningNeeded, .outOfDateConfigurationNeeded, .tdRelaunchAdvised,
        .tdRelaunchAdvisedConfigurationNeeded,
    ]

    public let acceptedStatuses: [TCBStatus]

    public init(acceptedStatuses: [TCBStatus] = TCBPolicy.defaultAcceptedStatuses) {
        self.acceptedStatuses = acceptedStatuses
    }
}

public struct RuntimeMeasurements: Codable, Sendable, Equatable {
    public let appID: String?
    public let mrKMS: String?
    public let instanceID: String?
    public let snpLaunchMeasurement: String?
    public let osImageHash: String?
    public let composeHash: String?

    enum CodingKeys: String, CodingKey {
        case appID = "app_id", mrKMS = "mr_kms", instanceID = "instance_id"
        case snpLaunchMeasurement = "snp_launch_measurement", osImageHash = "os_image_hash", composeHash = "compose_hash"
    }

    public init(
        appID: String? = nil, mrKMS: String? = nil, instanceID: String? = nil,
        snpLaunchMeasurement: String?, osImageHash: String?, composeHash: String?
    ) {
        self.appID = appID
        self.mrKMS = mrKMS
        self.instanceID = instanceID
        self.snpLaunchMeasurement = snpLaunchMeasurement
        self.osImageHash = osImageHash
        self.composeHash = composeHash
    }
}

func hex(_ bytes: some Collection<UInt8>) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var out = [UInt8]()
    out.reserveCapacity(bytes.count * 2)
    for byte in bytes {
        out.append(digits[Int(byte >> 4)])
        out.append(digits[Int(byte & 15)])
    }
    return String(decoding: out, as: UTF8.self)
}

func unhex(_ text: String) -> [UInt8]? {
    let chars = Array(text.utf8)
    guard chars.count % 2 == 0 else { return nil }
    func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: c - 48
        case 97...102: c - 87
        case 65...70: c - 55
        default: nil
        }
    }
    var out = [UInt8]()
    out.reserveCapacity(chars.count / 2)
    for index in stride(from: 0, to: chars.count, by: 2) {
        guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else { return nil }
        out.append(high << 4 | low)
    }
    return out
}

/// JSON as Go's `any` holds it, with numbers kept as text.
enum JSONValue: Codable, Equatable {
    case null, bool(Bool), number(Double), integer(Int64), unsigned(UInt64), string(String)
    case array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(UInt64.self) {
            self = .unsigned(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .unsigned(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
