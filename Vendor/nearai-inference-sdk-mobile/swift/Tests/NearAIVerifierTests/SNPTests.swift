import Foundation
import Testing

@testable import NearAIVerifier

@Suite struct SNPTDXVerifierTests {
    let detached = Repo.bytes(Fixture.turinDetached)
    var detachedReport: [UInt8] { Array(detached[4..<(4 + 1184)]) }

    func edited(_ edit: (inout [UInt8]) -> Void) -> SNPReport {
        var report = detachedReport
        edit(&report)
        return SNPReport(report: Data(report))
    }

    @Test func preparesTurinToItsReportWithNoEmbeddedCertificates() throws {
        let prepared = try Fixture.snpVerifier().prepare(attestation: hex(detached))
        #expect(prepared.kind == "sev-snp")
        #expect(prepared.quote == nil)
        #expect(prepared.snpReport == SNPReport(report: Data(detachedReport), certChain: []))
    }

    @Test func turinCollateralPathsComeFromTheSignedFieldLayout() throws {
        let verifier = try Fixture.snpVerifier()
        let paths = try verifier.snpCollateralPaths(report: try verifier.report(attestation: hex(detached)))
        let chip = hex(detachedReport[0x1a0..<0x1a8])
        #expect(paths == SNPCollateralPaths(
            crlPath: "/vcek/v1/Turin/crl", vcekPath: "/vcek/v1/Turin/\(chip)?fmcSPL=1&blSPL=3&teeSPL=3&snpSPL=8&ucodeSPL=118",
            chainPath: "/vcek/v1/Turin/cert_chain"))
    }

    @Test func collateralPathsRefuseFirmwareBelowTheMinimumTCBAndAnUnsupportedStepping() throws {
        let verifier = try Fixture.snpVerifier()
        for offset in [0x180, 0x1e0, 0x1f0] {
            for component in [0, 1, 2, 3, 7] {
                let below = edited { $0[offset + component] -= 1 }
                #expect(rejectionMessage(failure { try verifier.snpCollateralPaths(report: below) }) == "SNP firmware below minimum TCB",
                        "\(offset)+\(component)")
            }
        }
        let stepping = edited { $0[0x18a] = 2 }
        #expect(rejectionMessage(failure { try verifier.snpCollateralPaths(report: stepping) }) == "unsupported SNP CPU stepping")
    }

    @Test func anEmbeddedChainNeedsTheCRLOnly() throws {
        let verifier = try Fixture.snpVerifier()
        let prepared = try verifier.prepare(attestation: Repo.hexFile(Fixture.turinEmbedded))
        #expect(prepared.kind == "sev-snp")
        let report = try #require(prepared.snpReport)
        #expect(report.certChain.count == 2)
        #expect(try verifier.snpCollateralPaths(report: report) == SNPCollateralPaths(crlPath: "/vcek/v1/Turin/crl"))
    }

    @Test func preparesTDXEnvelopeToTheSignedQuote() throws {
        let prepared = try Fixture.snpVerifier().prepare(attestation: Repo.hexFile(Fixture.tdxEnvelope))
        #expect(prepared.kind == "tdx")
        #expect(prepared.quote == Repo.hexFile(Fixture.tdxQuote))
        #expect(prepared.snpReport == nil)
    }

    @Test func preparesTheCustomSNPEnvelopeToItsBytes() throws {
        let prepared = try Fixture.snpVerifier().prepare(attestation: Repo.hexFile(Fixture.customSNP))
        #expect(prepared.kind == "sev-snp")
        #expect(prepared.snpReport == SNPReport(report: Data([1, 2, 3]), certChain: ([[0xaa, 0xbb], [0xcc]] as [[UInt8]]).map { Data($0) }))
    }

    @Test func extractsMilanVersion3AndThenRefusesIt() throws {
        let verifier = try Fixture.snpVerifier()
        let milan = Repo.bytes(Fixture.milan)
        let report = try verifier.report(attestation: hex(milan))
        #expect(report.report == Data(milan[4..<(4 + 1184)]))
        #expect(!report.certChain.isEmpty)
        #expect(rejectionMessage(failure { try verifier.snpCollateralPaths(report: report) }) == "expected SNP report v5")
        #expect(rejectionMessage(failure {
            try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data(Repo.bytes(Fixture.turinCRL))), now: Fixture.turinNow)
        }) == "expected SNP report v5")
    }

    @Test func admitsOnlyVersionFiveAtTheSNPHeader() throws {
        let verifier = try Fixture.snpVerifier()
        func relabelled(_ version: UInt32) -> SNPReport {
            edited { report in withUnsafeBytes(of: version.littleEndian) { report.replaceSubrange(0..<4, with: $0) } }
        }
        for version in [UInt32(0), 1, 2, 3, 4, 6, 0x105, UInt32.max] {
            #expect(rejectionMessage(failure { try verifier.snpCollateralPaths(report: relabelled(version)) }) == "expected SNP report v5",
                    "\(version)")
        }
        _ = try verifier.snpCollateralPaths(report: relabelled(5))
    }

    @Test func rejectsMilanRelabelledAsVersion5() throws {
        let verifier = try Fixture.snpVerifier()
        var envelope = Repo.bytes(Fixture.milan)
        envelope.replaceSubrange(4..<8, with: [5, 0, 0, 0])
        let report = try verifier.report(attestation: hex(envelope))
        #expect(rejectionMessage(failure { try verifier.snpCollateralPaths(report: report) }) != nil)
        #expect(rejectionMessage(failure {
            try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data(Repo.bytes(Fixture.turinCRL))), now: Fixture.turinNow)
        }) != nil)
    }

    @Test func aDetachedReportWithoutCertificatesIsRefused() throws {
        let verifier = try Fixture.snpVerifier()
        let report = try verifier.report(attestation: hex(detached))
        #expect(rejectionMessage(failure {
            try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data(Repo.bytes(Fixture.turinCRL))), now: Fixture.turinNow)
        }) == "missing AMD signing chain")
    }

    @Test func rejectsTrailingAndUnknownEnvelopes() throws {
        let verifier = try Fixture.snpVerifier()
        for raw in [Repo.bytes(Fixture.milan) + [0], [0, 2], [0xff]] {
            #expect(failure { try verifier.prepare(attestation: hex(raw)) } != nil)
        }
    }

    @Test func verifiesDetachedTurinReport() throws {
        let claims = try Fixture.snpVerifier().verifyAttestation(
            attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinNow)
        expectSignedFields(claims)
    }

    func expectSignedFields(_ claims: HardwareClaims, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(claims.kind == "sev-snp", sourceLocation: sourceLocation)
        #expect(claims.reportData == hex(detached[(4 + 0x50)..<(4 + 0x90)]), sourceLocation: sourceLocation)
        #expect(claims.measurement == hex(detached[(4 + 0x90)..<(4 + 0xC0)]), sourceLocation: sourceLocation)
        #expect(claims.hostData == hex(detached[(4 + 0xC0)..<(4 + 0xE0)]), sourceLocation: sourceLocation)
        #expect(claims.rtmr3 == nil && claims.mrConfigID == nil, sourceLocation: sourceLocation)
    }

    @Test func verifiesEmbeddedChainTurinReport() throws {
        let claims = try Fixture.snpVerifier().verifyAttestation(
            attestation: Repo.hexFile(Fixture.turinEmbedded),
            collateral: SNPCollateral(crl: Data(Repo.bytes(Fixture.turinCRL))), now: Fixture.turinNow)
        expectSignedFields(claims)
    }

    @Test func rejectsExpiredCRL() throws {
        let verifier = try Fixture.snpVerifier()
        let embedded = Repo.hexFile(Fixture.turinEmbedded)
        let expired = "AMD CRL outside validity period"
        #expect(rejectionMessage(failure {
            try verifier.verifyAttestation(
                attestation: embedded, collateral: SNPCollateral(crl: Data(Repo.bytes(Fixture.turinCRL))),
                now: Fixture.turinCRLNextUpdate)
        }) == expired)
        _ = try verifier.verifyAttestation(
            attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinCRLNextUpdate - 1)
        #expect(rejectionMessage(failure {
            try verifier.verifyAttestation(
                attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinCRLNextUpdate)
        }) == expired)
        #expect(rejectionMessage(failure {
            try verifier.verifyAttestation(
                attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinNow + 90 * 86_400)
        }) == expired)
    }

    @Test func rejectsDetachedReportWithoutCertificates() throws {
        let verifier = try Fixture.snpVerifier()
        let crl = Repo.bytes(Fixture.turinCRL)
        #expect(rejectionMessage(failure {
            try verifier.verifyAttestation(attestation: hex(detached), collateral: SNPCollateral(crl: Data(crl)), now: Fixture.turinNow)
        }) == "missing AMD signing chain")
        #expect(rejectionMessage(failure {
            try verifier.verifyAttestation(
                attestation: hex(detached), collateral: SNPCollateral(crl: Data(crl), vcek: Data(Repo.bytes(Fixture.turinVCEK))),
                now: Fixture.turinNow)
        }) == "ASN.1 DER message is incomplete: expected 1, actual 0 at DER byte 0")
    }

    @Test func rejectsWrongCollateral() throws {
        let verifier = try Fixture.snpVerifier()
        let ask = Repo.bytes(Fixture.turinASK)
        var badCRL = Repo.bytes(Fixture.turinCRL)
        badCRL[badCRL.count - 1] ^= 1
        for (collateral, reason) in [
            (SNPCollateral(crl: Data(Repo.bytes(Fixture.turinCRL)), vcek: Data(ask), chain: Data(ask)), "unexpected AMD certificate subject"),
            (SNPCollateral(crl: Data(badCRL), vcek: Data(Repo.bytes(Fixture.turinVCEK)), chain: Data(ask)), "invalid AMD signature"),
        ] {
            let message = rejectionMessage(failure {
                try verifier.verifyAttestation(attestation: hex(detached), collateral: collateral, now: Fixture.turinNow)
            })
            #expect(message?.hasPrefix(reason) == true, "\(String(describing: message))")
        }
        #expect(rejectionMessage(failure {
            try verifier.verifyAttestation(
                attestation: hex(detached), collateral: SNPCollateral(crl: Data([0]), vcek: Data(Repo.bytes(Fixture.turinVCEK)), chain: Data(ask)),
                now: Fixture.turinNow)
        }) == "unknown/unsupported ASN.1 DER tag: 0x00 at DER byte 1")
    }

    @Test func appliesTheTCBPolicyToSEVSNP() throws {
        let verifier = try Fixture.snpVerifier()
        let notAllowed = VerifierError.check(code: "policy.tcb_status_not_allowed", reason: nil, details: ["actual": "UpToDate"])
        for policy in [TCBPolicy(acceptedStatuses: ["OutOfDate"]), TCBPolicy(acceptedStatuses: [])] {
            #expect(failure {
                try verifier.verifyAttestation(
                    attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinNow, policy: policy)
            } == notAllowed)
            #expect(failure {
                try verifier.verifyAttestation(
                    attestation: hex(detached), collateral: SNPCollateral(crl: Data([0])), now: Fixture.turinNow, policy: policy)
            } == notAllowed)
        }
        let expected = try verifier.verifyAttestation(
            attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinNow)
        for policy in [TCBPolicy(), TCBPolicy(acceptedStatuses: ["UpToDate"])] {
            #expect(try verifier.verifyAttestation(
                attestation: hex(detached), collateral: Fixture.detachedCollateral(), now: Fixture.turinNow, policy: policy)
                == expected)
        }
    }

    @Test func rejectsTamperedReport() throws {
        var tampered = detached
        tampered[4 + 0x2a0] ^= 1
        let error = failure {
            try Fixture.snpVerifier().verifyAttestation(
                attestation: hex(tampered), collateral: Fixture.detachedCollateral(), now: Fixture.turinNow)
        }
        #expect(rejectionMessage(error)?.hasPrefix("invalid SNP report signature") == true)
    }

    @Test func verifiesDeploymentFromVerifiedClaims() throws {
        let vector = try DeploymentVector.load()
        let verifier = try Fixture.snpVerifier()
        let measured = try verifier.verifyDeployment(
            attestation: vector.valid.attestation, appCompose: vector.appCompose, claims: vector.claims)
        #expect(measured == RuntimeMeasurements(appID: nil, mrKMS: nil, instanceID: nil, snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))
        #expect(failure {
            try verifier.verifyDeployment(
                attestation: vector.tamperedPreimage.attestation, appCompose: vector.appCompose, claims: vector.claims)
        } != nil)
        for incomplete in [vector.withoutSystemReady, vector.withoutEvents] {
            let error = failure { try verifier.verifyDeployment(attestation: incomplete.attestation, appCompose: vector.appCompose, claims: vector.claims) }
            #expect(error == .check(code: "measurement.rtmr3_mismatch", reason: incomplete.expect))
        }
    }

    @Test func reportsCheckFailuresWithTheirCode() throws {
        let vector = try DeploymentVector.load()
        let claims = HardwareClaims(
            kind: "tdx", reportData: "12" + vector.claims.reportData.dropFirst(2), rtmr3: vector.claims.rtmr3,
            mrConfigID: vector.claims.mrConfigID)
        let error = failure {
            try Fixture.snpVerifier().verifyDeployment(
                attestation: vector.valid.attestation, appCompose: vector.appCompose, claims: claims)
        }
        #expect(error == .check(code: "binding.report_data_mismatch", reason: "stack_report_data"))
    }
}

struct DeploymentVector {
    struct Case: Decodable { let attestation: String, expect: String }

    struct Wire: Decodable {
        let appCompose: String
        let claims: [String: String]
        let valid: Case
        let tamperedPreimage: Case
        let withoutSystemReady: Case
        let withoutEvents: Case
        enum CodingKeys: String, CodingKey {
            case appCompose = "app_compose", claims, valid, tamperedPreimage = "tampered_preimage", withoutSystemReady = "without_system_ready", withoutEvents = "without_events"
        }
    }

    let appCompose: String
    let claims: HardwareClaims
    let valid: Case
    let tamperedPreimage: Case
    let withoutSystemReady: Case
    let withoutEvents: Case

    static func load() throws -> DeploymentVector {
        let wire = try JSONDecoder().decode(Wire.self, from: Data(Repo.bytes(Fixture.deploymentVector)))
        let claims = HardwareClaims(
            kind: try #require(wire.claims["kind"]), reportData: try #require(wire.claims["report_data"]),
            rtmr3: wire.claims["rtmr3"], mrConfigID: wire.claims["mr_config_id"])
        return DeploymentVector(
            appCompose: wire.appCompose, claims: claims, valid: wire.valid, tamperedPreimage: wire.tamperedPreimage,
            withoutSystemReady: wire.withoutSystemReady, withoutEvents: wire.withoutEvents)
    }
}
