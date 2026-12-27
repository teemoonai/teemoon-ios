import Foundation
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct ComposeManagerActionTests {
    @Test func memberNamesAreComparedByTheirBytes() throws {
        let raw = "{\"action\":\"x\",\"timestamp\":\"t\",\"\u{e9}\":\"composed\",\"e\u{301}\":\"decomposed\"}"
        let action = try #require(GoJSON.read(Array(raw.utf8)).flatMap(ComposeManagerAction.decode))
        let canonical = String(decoding: try #require(ComposeManagerAction.canonical([action])), as: UTF8.self)
        #expect(canonical.utf8.elementsEqual("[{\"action\":\"x\",\"e\u{301}\":\"decomposed\",\"timestamp\":\"t\",\"\u{e9}\":\"composed\"}]".utf8))
        #expect(action.action == "x" && action["missing"] == nil)
        #expect(GoJSON.read(Array(#"{"action":7,"timestamp":"t","action":"a"}"#.utf8)).flatMap(ComposeManagerAction.decode)?.action == "a")
        #expect(GoJSON.read(Array(#"{"action":"a","timestamp":"t","action":7}"#.utf8)).flatMap(ComposeManagerAction.decode) == nil)
        #expect(ComposeManagerAction(fields: ["action": .string("x"), "services": .strings(["m"])]).services == ["m"])
    }
}

@Suite struct ComposeManagerEvidenceTests {
    @Test func theResultSaysWhetherComposeManagerEvidenceWasChecked() async throws {
        let expected: [(String, ComposeManagerEvidence)] = [
            ("model-ok", .notProvided), ("manager-ok", .verified), ("manager-on-a-gateway-report-is-not-verified", .notChecked),
            ("collateral-without-manager-collateral-skips-the-manager", .notChecked), ("collateral-manager-verified", .verified),
        ]
        for (id, evidence) in expected {
            let c = AttestationVerifierTests.named(id)
            let v = try #require(await AttestationVerifierTests.run(c).verified, "\(id)")
            #expect(v.deployment.composeManagerEvidence == evidence, "\(id)")
            #expect((v.deployment.composeManager != nil) == (evidence == .verified), "\(id)")
            #expect((v.report.composeManagerAttestation != nil) == (evidence != .notProvided), "\(id)")
        }
        let unchecked = AttestationVerifierTests.named("collateral-without-manager-collateral-skips-the-manager")
        var refusing = unchecked
        refusing["deployment_verifier"] = "reject-unchecked-manager"
        let refused = await AttestationVerifierTests.run(refusing)
        #expect((refused.error as? NearAIError)?.code == .provenanceVerificationFailed && refused.verified == nil)
        #expect(ComposeManagerEvidence.notProvided.rawValue == "not_provided" && ComposeManagerEvidence.notChecked.rawValue == "not_checked" && ComposeManagerEvidence.verified.rawValue == "verified")
    }

    @Test func anEmptyMeasurementOfTheComposeManagerIsNilInTheResult() async throws {
        let v = try #require(await AttestationVerifierTests.run(AttestationVerifierTests.named("manager-boot-mr-kms-empty-on-both")).verified)
        #expect(v.deployment.composeManager != nil && v.deployment.composeManager?.runtimeMeasurements.mrKMS == nil)
        #expect(v.deployment.runtimeMeasurements.mrKMS == "0x")
    }
}
