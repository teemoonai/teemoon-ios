import Foundation
import Testing
@testable import SEVSNPVerifier

//  protects: an AMD enclave passes only under teemoon's own rules: its guest policy, the key and nonce in its report, its
//  compose hash, and the firmware floor on each of its three TCBs. Security review, 2026-12-23: `EnclavePolicyTests` runs the
//  test target's reference `evaluate`; the rules the app runs (`SNPEnclavePolicy.judge`, `tcbStatus`) were called by no test
//  here, and each could be taken out unnoticed.
@Suite("teemoon's own rules, as shipped")
struct ShippedJudgeTests {
    typealias Policy = SNPEnclavePolicy

    private static func judge(_ c: EnclavePolicyTests.Case, key: Data? = nil, nonce: Data? = nil, compose: String? = nil, floor: [TCBRequirement] = Policy.tcbFloor,
                              report edit: ((inout [UInt8]) -> Void)? = nil) throws -> Policy.Verdict {
        let attestation = try DstackSNPAttestation(c.attestation)
        var bytes = [UInt8](attestation.report)
        edit?(&bytes)
        return Policy.judge(attestation, report: try SNPReport(Data(bytes)), key: key ?? Fixture.hex(c.entry.signing_public_key), nonce: nonce ?? Fixture.hex(c.entry.nonce),
                            appCompose: compose ?? c.compose, tcbFloor: floor)
    }

    @Test func theDaysEnclavePassesAndEachBrokenRuleIsItsOwnEvidence() throws {
        let c = try EnclavePolicyTests.first()
        #expect(try Self.judge(c).isVerified)
        let key = Fixture.hex(c.entry.signing_public_key), nonce = Fixture.hex(c.entry.nonce)
        #expect(try Self.judge(c, nonce: Data(repeating: 7, count: 32)) == .evidence(.keyOrNonceNotBound))
        #expect(try Self.judge(c, key: Data(repeating: 7, count: 32)) == .evidence(.keyOrNonceNotBound))
        // The 64 bytes split elsewhere are the same REPORT_DATA and another key.
        #expect(try Self.judge(c, key: key + nonce.prefix(1), nonce: Data(nonce.dropFirst())) == .evidence(.keyOrNonceNotBound))
        #expect(try Self.judge(c, compose: c.compose + " ") == .evidence(.composeNotBound))
        let stricter = TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 9, microcode: 118))
        #expect(try Self.judge(c, floor: [stricter]) == .evidence(.tcbBelowFloor))
        #expect(try Self.judge(c, floor: []) == .tcbNotJudged(cpuid: "00b00f21"))
    }

    @Test func aGuestPolicyLooserThanTheFleetsIsEvidence() throws {
        let c = try EnclavePolicyTests.first()
        for (name, edit) in [("vmpl", { $0[0x30] = 1 }), ("masked chip key", { $0[0x48] |= 0x02 }), ("debug", { $0[0x0A] |= 0x08 }), ("migration agent", { $0[0x0A] |= 0x04 }),
                             ("cxl", { $0[0x0A] |= 0x20 })] as [(String, (inout [UInt8]) -> Void)] {
            if case .evidence(.guestPolicy) = try Self.judge(c, report: edit) {} else { Issue.record("\(name): \(try Self.judge(c, report: edit))") }
        }
    }

    @Test func theFloorHoldsForEachOfTheThreeTCBsAndEveryRequirement() throws {
        let floor = Policy.tcbFloor
        func status(_ edit: (inout [UInt8]) -> Void, _ needs: [TCBRequirement] = floor) throws -> TCBStatus { Policy.tcbStatus(try PolicyTests.report(edit), needs) }
        #expect(try status { _ in } == .upToDate)
        #expect(try status { $0[0x183] = 7 } == .outOfDate, "reported")
        #expect(try status { $0[0x1E3] = 7 } == .outOfDate, "committed: a firmware that can still be rolled back")
        #expect(try status { $0[0x1F3] = 7 } == .outOfDate, "launch")
        #expect(try status({ _ in }, []) == .notJudged)
        let newer = TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 200, microcode: 118))
        #expect(try status({ _ in }, floor + [newer]) == .outOfDate, "every requirement, not any")
    }
}
