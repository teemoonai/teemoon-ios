import Foundation
import Testing

@testable import NearAIVerifier

@Suite struct DCAPVerifierTests {
    let quote = Repo.bytes(Fixture.tdxQuote)

    @Test func verifiesSignedQuoteToTheNativeBaseline() throws {
        let report = try Fixture.dcapVerifier().verify(
            quote: Data(quote), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow)
        let baseline = try VerifiedReport(json: Data(Repo.bytes(Fixture.tdxBaseline)))
        #expect(report == baseline)
        #expect(report.status == "UpToDate")
        #expect(report.report.type == "TD10")
        #expect(report.report.reportData?.count == 128)
    }

    @Test func verifiesAtIssuance() throws {
        let report = try Fixture.dcapVerifier().verify(
            quote: Data(quote), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxIssued)
        #expect(report.status == "UpToDate")
    }

    @Test(arguments: [Fixture.tdxNow + 2, Fixture.tdxLate])
    func rejectsExpiredCollateral(now: UInt64) throws {
        let error = failure {
            try Fixture.dcapVerifier().verify(quote: Data(quote), collateral: Fixture.tdxCollateralValue(), now: now)
        }
        #expect(rejectionMessage(error) != nil)
    }

    @Test func rejectsTamperedQuote() throws {
        var tampered = quote
        tampered[100] ^= 1
        let error = failure {
            try Fixture.dcapVerifier().verify(quote: Data(tampered), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow)
        }
        #expect(rejectionMessage(error) != nil)
    }

    @Test func rejectsUntrustedRoot() throws {
        let error = failure {
            try Fixture.dcapVerifier().verify(
                quote: Data(quote), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow,
                rootCA: Data(Array("untrusted root".utf8)))
        }
        #expect(rejectionMessage(error) != nil)
    }

    @Test(arguments: [
        ("nothing-revoked", "Failed to verify certificate chain: UnknownIssuer"),
        ("tcb-signer-revoked", "Failed to verify certificate chain: CertRevoked"),
        ("root-revoked", "CertRevoked"),
    ])
    func rejectsARevokedCertificate(crl: String, message: String) throws {
        let folder = "verifier-fixtures/derived/intel-revoked/"
        let collateral = try JSONDecoder().decode(QuoteCollateralV3.self, from: Data(Repo.bytes(folder + "collateral.\(crl).json")))
        let error = failure {
            try Fixture.dcapVerifier().verify(
                quote: Data(quote), collateral: collateral, now: Fixture.tdxIssued, rootCA: Data(Repo.bytes(folder + "root.der")))
        }
        #expect(rejectionMessage(error) == message)
    }

    @Test func aSelfMadeRootIsNotTrustedUnlessItIsHandedIn() throws {
        let folder = "verifier-fixtures/derived/intel-revoked/"
        let collateral = try JSONDecoder().decode(QuoteCollateralV3.self, from: Data(Repo.bytes(folder + "collateral.nothing-revoked.json")))
        let error = failure { try Fixture.dcapVerifier().verify(quote: Data(quote), collateral: collateral, now: Fixture.tdxIssued) }
        #expect(rejectionMessage(error)?.hasPrefix("Failed to parse root CA CRL") == true)
    }

    @Test(arguments: ["TCB Info", "QE Identity"])
    func rejectsCollateralSignerNotIssuedByRoot(signer: String) throws {
        let verifier = try Fixture.dcapVerifier()
        let parsed = try verifier.parseQuote(Data(quote))
        let chain = try #require(parsed.certChainPEM)
        var forged = try Fixture.tdxCollateralValue()
        if signer == "TCB Info" {
            forged.tcbInfoIssuerChain = chain
        } else {
            forged.qeIdentityIssuerChain = chain
        }
        let error = failure { try verifier.verify(quote: Data(quote), collateral: forged, now: Fixture.tdxNow) }
        let message = try #require(rejectionMessage(error))
        #expect(message.contains("\(signer) signer must be issued directly by the root CA"))
    }

    @Test func rejectsMalformedQuote() throws {
        #expect(rejectionMessage(failure { try Fixture.dcapVerifier().parseQuote(Data([0xff])) }) != nil)
    }

    @Test func parsesCollateralLookupFromQuote() throws {
        let parsed = try Fixture.dcapVerifier().parseQuote(Data(quote))
        #expect(parsed.fmspc?.isEmpty == false)
        #expect(parsed.ca?.isEmpty == false)
    }

    @Test func encryptedPPIDQuoteHasNoCollateralLookup() throws {
        let verifier = try Fixture.dcapVerifier()
        if let parsed = try? verifier.parseQuote(Data(Repo.bytes(Fixture.encryptedPPIDQuote))) {
            #expect(parsed.fmspc?.isEmpty ?? true || parsed.ca?.isEmpty ?? true)
        }
    }

    @Test func parsesPCKExtensionOfTheEmbeddedChain() throws {
        let verifier = try Fixture.dcapVerifier()
        let parsed = try verifier.parseQuote(Data(quote))
        let extensionValue = try verifier.parsePCKExtension(pem: Data(Array(try #require(parsed.certChainPEM).utf8)))
        #expect(extensionValue.fmspc.lowercased() == parsed.fmspc?.lowercased())
    }

    @Test func concurrentVerificationsAgree() async throws {
        let verifier = try Fixture.dcapVerifier()
        let collateral = try Fixture.tdxCollateralValue()
        let quote = self.quote
        let first = try verifier.verify(quote: Data(quote), collateral: collateral, now: Fixture.tdxNow)
        try await withThrowingTaskGroup(of: VerifiedReport.self) { group in
            for _ in 0..<4 {
                group.addTask { try verifier.verify(quote: Data(quote), collateral: collateral, now: Fixture.tdxNow) }
            }
            for try await report in group {
                #expect(report == first)
            }
        }
    }
}

@Suite struct VerifiedValueHandOffTests {
    @Test func preparedQuoteIsTheSignedQuote() throws {
        let prepared = try Fixture.snpVerifier().prepare(attestation: Repo.hexFile(Fixture.tdxEnvelope))
        let quote = try #require(prepared.quoteBytes)
        let dcap = try Fixture.dcapVerifier()
        let fromEnvelope = try dcap.parseQuote(quote)
        let direct = try dcap.parseQuote(Data(Repo.bytes(Fixture.tdxQuote)))
        #expect(fromEnvelope.fmspc?.lowercased() == direct.fmspc?.lowercased())
        #expect(fromEnvelope.ca == direct.ca)
        let report = try dcap.verify(quote: quote, collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow)
        #expect(report.status == "UpToDate")
    }

    @Test func claimsFromVerifiedReportCarryTheSignedFields() throws {
        let report = try Fixture.dcapVerifier().verify(
            quote: Data(Repo.bytes(Fixture.tdxQuote)), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow)
        let claims = try HardwareClaims(verifiedTDX: report)
        #expect(claims.kind == "tdx")
        #expect(claims.reportData == report.report.reportData)
        #expect(claims.rtmr3 == report.report.rtMr3)
        #expect(claims.mrConfigID == report.report.mrConfigID)
    }

    @Test func claimsFromVerifiedReportCarryTheBootRegisters() throws {
        let report = try Fixture.dcapVerifier().verify(
            quote: Data(Repo.bytes(Fixture.tdxQuote)), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow)
        let boot = try #require(try HardwareClaims(verifiedTDX: report).bootMeasurements)
        let baseline = try #require(try JSONSerialization.jsonObject(with: Data(Repo.bytes(Fixture.tdxBaseline))) as? [String: Any])
        let fields = try #require(baseline["report"] as? [String: Any])
        let expected = try ["mr_td", "rt_mr0", "rt_mr1", "rt_mr2"].map { try #require(fields[$0] as? String) }
        #expect([boot.mrTD, boot.rtmr0, boot.rtmr1, boot.rtmr2] == expected)
        #expect(expected.allSatisfy { $0.count == 96 })
        #expect(Set(expected).count == 4, "the fixture's registers differ, so a swapped field would show")
    }

    @Test func theBootRegistersAreNotSentToTheModule() throws {
        let report = try Fixture.dcapVerifier().verify(
            quote: Data(Repo.bytes(Fixture.tdxQuote)), collateral: Fixture.tdxCollateralValue(), now: Fixture.tdxNow)
        let claims = try HardwareClaims(verifiedTDX: report)
        #expect(claims.bootMeasurements != nil)
        let wire = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(claims)) as? [String: Any])
        #expect(Set(wire.keys) == ["kind", "report_data", "rtmr3", "mr_config_id"])
    }
}

@Suite struct TCBPolicyTests {
    static func baseline() throws -> VerifiedReport {
        try VerifiedReport(json: Data(Repo.bytes(Fixture.tdxBaseline)))
    }

    static func report(status: String? = nil, tdAttributes: String? = nil, type: String? = nil) throws -> VerifiedReport {
        var json = try #require(JSONSerialization.jsonObject(with: Data(Repo.bytes(Fixture.tdxBaseline))) as? [String: Any])
        var report = try #require(json["report"] as? [String: Any])
        if let status { json["status"] = status }
        if let tdAttributes { report["td_attributes"] = tdAttributes }
        if let type { report["type"] = type }
        json["report"] = report
        return try VerifiedReport(json: JSONSerialization.data(withJSONObject: json))
    }

    func check(_ body: () throws -> HardwareClaims) -> (String, String?)? {
        if case .check(let code, let reason, _) = failure(body) { return (code, reason) }
        return nil
    }

    @Test(arguments: ["UpToDate", "OutOfDate", "TDRelaunchAdvised"])
    func acceptedByDefault(status: String) throws {
        let claims = try HardwareClaims(verifiedTDX: Self.report(status: status))
        #expect(claims.kind == "tdx")
    }

    @Test(arguments: ["TDRelaunchAdvisedConfigurationNeeded", "Unknown", "Revoked", "OutOfDateConfigurationNeeded"])
    func rejectedByDefault(status: String) throws {
        let report = try Self.report(status: status)
        #expect(failure { try HardwareClaims(verifiedTDX: report) }
            == .check(code: "policy.tcb_status_not_allowed", reason: nil, details: ["actual": status]))
        _ = try HardwareClaims(verifiedTDX: report, policy: TCBPolicy(acceptedStatuses: [TCBStatus(rawValue: status)]))
        let narrow = check { try HardwareClaims(verifiedTDX: report, policy: TCBPolicy(acceptedStatuses: ["UpToDate"])) }
        #expect(narrow?.0 == "policy.tcb_status_not_allowed")
    }

    @Test func aNarrowPolicyRejectsOutOfDate() throws {
        let report = try Self.report(status: "OutOfDate")
        let rejected = check { try HardwareClaims(verifiedTDX: report, policy: TCBPolicy(acceptedStatuses: ["UpToDate"])) }
        #expect(rejected?.0 == "policy.tcb_status_not_allowed")
    }

    @Test func unknownStatusIsAnInvalidResult() throws {
        let report = try Self.report(status: "Bogus")
        #expect(failure { try HardwareClaims(verifiedTDX: report, policy: TCBPolicy(acceptedStatuses: ["Bogus"])) }
            == .check(code: "quote.invalid_result"))
    }

    @Test func debugTDIsRejected() throws {
        let report = try Self.report(tdAttributes: "0100001000000000")
        #expect(failure { try HardwareClaims(verifiedTDX: report) } == .check(code: "policy.debug_enabled"))
    }

    @Test func nonTDXReportIsUnsupported() throws {
        #expect(failure { try HardwareClaims(verifiedTDX: Self.report(type: "SgxEnclave")) } == .check(code: "quote.unsupported_report_type"))
        #expect(failure { try HardwareClaims(verifiedTDX: Self.report(tdAttributes: "00")) } == .check(code: "quote.unsupported_report_type"))
    }

    @Test func wrongLengthIsAnInvalidResult() throws {
        var json = try #require(JSONSerialization.jsonObject(with: Data(Repo.bytes(Fixture.tdxBaseline))) as? [String: Any])
        var report = try #require(json["report"] as? [String: Any])
        report["rt_mr3"] = "00"
        json["report"] = report
        let short = try VerifiedReport(json: JSONSerialization.data(withJSONObject: json))
        #expect(failure { try HardwareClaims(verifiedTDX: short) } == .check(code: "quote.invalid_result"))
    }

    static func report(with fields: [String: String]) throws -> VerifiedReport {
        var json = try #require(JSONSerialization.jsonObject(with: Data(Repo.bytes(Fixture.tdxBaseline))) as? [String: Any])
        var report = try #require(json["report"] as? [String: Any])
        for (name, value) in fields { report[name] = value }
        json["report"] = report
        return try VerifiedReport(json: JSONSerialization.data(withJSONObject: json))
    }

    @Test(arguments: ["report_data", "mr_config_id", "rt_mr3"])
    func eachOfTheThreeLengthsIsChecked(field: String) throws {
        let right = field == "report_data" ? 64 : 48
        for bytes in [right - 1, right + 1, 0] {
            let report = try Self.report(with: [field: String(repeating: "ab", count: bytes)])
            #expect(failure { try HardwareClaims(verifiedTDX: report) } == .check(code: "quote.invalid_result"), "\(field) of \(bytes) bytes")
        }
        _ = try HardwareClaims(verifiedTDX: Self.report(with: [field: String(repeating: "ab", count: right)]))
    }

    @Test func rtmr3AndMRConfigIDAreNotSwapped() throws {
        let reportData = String(repeating: "1d", count: 64)
        let mrConfigID = String(repeating: "c0", count: 48)
        let rtmr3 = String(repeating: "a3", count: 48)
        let claims = try HardwareClaims(verifiedTDX: Self.report(with: ["report_data": reportData, "mr_config_id": mrConfigID, "rt_mr3": rtmr3]))
        #expect(claims.reportData == reportData)
        #expect(claims.mrConfigID == mrConfigID)
        #expect(claims.rtmr3 == rtmr3)
        let wire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(claims)) as? [String: String])
        #expect(wire == ["kind": "tdx", "report_data": reportData, "mr_config_id": mrConfigID, "rtmr3": rtmr3])
    }

    @Test func defaultPolicyIsUpstreams() {
        #expect(TCBPolicy().acceptedStatuses == ["UpToDate", "OutOfDate", "TDRelaunchAdvised"])
    }
}

@Suite struct UnhexTests {
    @Test func acceptsASCIIHexInEitherCase() {
        #expect(unhex("0aFf09") == [0x0a, 0xff, 0x09])
        #expect(unhex("") == [])
    }

    @Test(arguments: ["\u{0660}\u{0660}", "0\u{0967}", "\u{FF21}\u{FF21}", "\u{FF10}a", "0g", "0"])
    func refusesNonASCIIDigits(text: String) {
        #expect(unhex(text) == nil)
    }
}
