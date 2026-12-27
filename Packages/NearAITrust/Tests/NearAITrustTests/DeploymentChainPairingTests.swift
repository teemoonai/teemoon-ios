//  protects: the host glue between module calls. verify_deployment trusts the claims it is handed, so claims verified
//  from one attestation must never be checked against another deployment, nor against another leg's binding. Each
//  case expects `.mispaired` from the glue itself: with the glue's checks removed the module answers something else
//  (or nothing), and these tests go red.

import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import Testing
@testable import NearAITrust

@Suite("Glue pairing: each step is handed what the step before produced")
struct DeploymentChainPairingTests {
    let modules: NearAIModules

    init() throws { modules = try NearAIModules.shared.get() }

    func input(_ path: String) throws -> DstackAttestationInput { DstackAttestationInput(bytes: try Repo.data(path)) }

    func verifiedTurin() throws -> VerifiedHardware {
        let prepared = try DeploymentChain.prepare(try input(SDKFixture.turinDetached), modules: modules)
        let collateral = SNPCollateral(crl: try Repo.data(SDKFixture.turinCRL), vcek: try Repo.data(SDKFixture.turinVCEK),
                                       chain: try Repo.data(SDKFixture.turinASK))
        return try DeploymentChain.verifySNP(prepared, collateral: collateral, now: SDKFixture.turinNow, modules: modules)
    }

    func verifiedTDXEnvelope() throws -> VerifiedHardware {
        let prepared = try DeploymentChain.prepare(try input(SDKFixture.tdxEnvelope), modules: modules)
        let collateral = try JSONDecoder().decode(QuoteCollateralV3.self, from: try Repo.data(SDKFixture.tdxCollateral))
        return try DeploymentChain.verifyTDX(prepared, collateral: collateral, now: SDKFixture.tdxNow, policy: TCBPolicy(), modules: modules)
    }

    func deploymentFailure(_ body: () throws(ChainFailure) -> RuntimeMeasurements) -> ChainFailure? {
        do {
            _ = try body()
            Issue.record("a mispaired deployment was checked")
            return nil
        } catch {
            return error
        }
    }

    @Test func aGenuineAMDReportBesideAnotherAttestationFailsClosed() throws {
        let verified = try verifiedTurin()
        let other = try input(SDKFixture.tdxEnvelope)
        let failure = deploymentFailure { () throws(ChainFailure) -> RuntimeMeasurements in
            try DeploymentChain.verifyDeployment(verified, attestation: other, expectedReportData: unhex(verified.claims.reportData),
                                                 appCompose: "{}", modules: modules)
        }
        #expect(failure == .mispaired("the claims were verified from another attestation"))
    }

    /// Another attestation from the same kind of chip: the digest refuses it before the module is asked.
    @Test func aGenuineAMDReportBesideAnotherTurinAttestationFailsClosed() throws {
        let verified = try verifiedTurin()
        let other = try input(SDKFixture.turinEmbedded)
        #expect(other.sha256 != verified.input.sha256)
        let failure = deploymentFailure { () throws(ChainFailure) -> RuntimeMeasurements in
            try DeploymentChain.verifyDeployment(verified, attestation: other, expectedReportData: unhex(verified.claims.reportData),
                                                 appCompose: "{}", modules: modules)
        }
        #expect(failure == .mispaired("the claims were verified from another attestation"))
    }

    @Test func aGenuineIntelQuoteBesideAnotherAttestationFailsClosed() throws {
        let verified = try verifiedTDXEnvelope()
        let other = try input(SDKFixture.turinDetached)
        let failure = deploymentFailure { () throws(ChainFailure) -> RuntimeMeasurements in
            try DeploymentChain.verifyDeployment(verified, attestation: other, expectedReportData: unhex(verified.claims.reportData),
                                                 appCompose: "{}", modules: modules)
        }
        #expect(failure == .mispaired("the claims were verified from another attestation"))
    }

    @Test func claimsBoundToAnotherLegsKeyFailClosed() throws {
        for verified in [try verifiedTurin(), try verifiedTDXEnvelope()] {
            var otherLeg = unhex(verified.claims.reportData)
            otherLeg[0] ^= 1
            let failure = deploymentFailure { () throws(ChainFailure) -> RuntimeMeasurements in
                try DeploymentChain.verifyDeployment(verified, attestation: verified.input, expectedReportData: otherLeg,
                                                     appCompose: "{}", modules: modules)
            }
            #expect(failure == .mispaired("the verified report_data is not this leg's binding"))
            let short = deploymentFailure { () throws(ChainFailure) -> RuntimeMeasurements in
                try DeploymentChain.verifyDeployment(verified, attestation: verified.input, expectedReportData: Data(),
                                                     appCompose: "{}", modules: modules)
            }
            #expect(short == .mispaired("the verified report_data is not this leg's binding"))
        }
    }

    @Test func eachHardwareStepTakesOnlyItsOwnKind() throws {
        let amd = try DeploymentChain.prepare(try input(SDKFixture.turinDetached), modules: modules)
        let intel = try DeploymentChain.prepare(try input(SDKFixture.tdxEnvelope), modules: modules)
        let collateral = try JSONDecoder().decode(QuoteCollateralV3.self, from: try Repo.data(SDKFixture.tdxCollateral))
        #expect(throws: ChainFailure.wrongKind(expected: "tdx", actual: "sev-snp")) {
            try DeploymentChain.verifyTDX(amd, collateral: collateral, now: SDKFixture.tdxNow, policy: TCBPolicy(), modules: modules)
        }
        #expect(throws: ChainFailure.wrongKind(expected: "sev-snp", actual: "tdx")) {
            try DeploymentChain.verifySNP(intel, collateral: SNPCollateral(crl: Data()), now: SDKFixture.turinNow, modules: modules)
        }
    }

    /// Correctly paired, the glue hands the claims on and the module itself judges the deployment.
    @Test func aCorrectPairReachesTheModule() throws {
        let verified = try verifiedTurin()
        do {
            _ = try DeploymentChain.verifyDeployment(verified, attestation: verified.input,
                                                     expectedReportData: unhex(verified.claims.reportData), appCompose: "{}", modules: modules)
        } catch {
            guard case .verifier = error else { Issue.record("the glue refused a correct pair: \(error)"); return }
        }
    }
}
