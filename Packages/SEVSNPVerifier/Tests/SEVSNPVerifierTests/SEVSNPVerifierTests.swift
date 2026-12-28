//
//  SEVSNPVerifierTests.swift
//  SEVSNPVerifierTests
//
//  protects: an AMD SEV-SNP report is accepted only when it chains to AMD's pinned root, is signed by the VCEK of its
//  own chip and TCB, and carries a non-debug policy; and near.ai's 1214 enclaves (a test phone, 2026-12-17)
//  bind their key, nonce and app identity exactly as captured.
//
//  Accepted vectors: dstack's own (Turin, report version 5, firmware 1.58; Milan, version 3) with the ASK and VCEK
//  AMD issued for each, and near.ai's eight captured 1214 reports with the four VCEKs AMD's key server returned for
//  their chips on 2026-12-17.
//

import Foundation
import Testing
@testable import SEVSNPVerifier

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
        return try Data(contentsOf: url)
    }

    static func turin() throws -> (attestation: DstackSNPAttestation, ask: Data, vcek: Data) {
        (try DstackSNPAttestation(try data("dstack_turin_v5_attestation.bin")), try data("dstack_turin_v5_ask.pem"),
         try data("dstack_turin_v5_vcek.pem"))
    }

    /// Inside the Turin fixture VCEK's validity (2026-12-02 to 2033-12-02).
    static let now = Date(timeIntervalSince1970: 1_797_465_600) // 2026-12-17

    struct NearAIEntry: Decodable {
        let model: String, nonce: String, signing_public_key: String, dstack_attestation: String
        let instance_id: String, app_id: String, app_compose_sha256: String
    }
    struct NearAI: Decodable { let entries: [NearAIEntry] }

    static func nearAI() throws -> [NearAIEntry] {
        try JSONDecoder().decode(NearAI.self, from: try data("nearai_dsv41_1214_snp_20261217.json")).entries
    }

    static func hex(_ text: String) -> Data {
        var out = Data()
        var chars = text.makeIterator()
        while let hi = chars.next(), let lo = chars.next() { out.append(UInt8(String([hi, lo]), radix: 16)!) }
        return out
    }
}

@Suite("AMD chain and report signature")
struct ChainTests {
    @Test func thePublishedTurinVectorVerifies() throws {
        let f = try Fixture.turin()
        let verified = try SEVSNPVerifier.verify(report: f.attestation.report, ask: f.ask, vcek: f.vcek, now: Fixture.now)
        #expect(verified.report.version == 5)
        #expect(verified.report.product == .turin)
        #expect(verified.report.cpuid == "00b00f21")
        #expect(verified.report.reportedTCB == SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 8, microcode: 118))
        #expect(String(decoding: verified.report.reportData.prefix(24), as: UTF8.self) == "attest-test-fixture-2026")
        #expect(verified.tcbStatus == .notJudged, "no requirement was given: nothing was judged")
    }

    @Test func theRootsAreTheOnesPinned() throws {
        for product in AMDProduct.allCases {
            let ark = try X509Certificate(pemOrDER: Data(AMDRootKeys.pem(product).utf8))
            #expect(Fixture.sha256(ark.der) == AMDRootKeys.sha256[product])
            #expect(ark.isCA && ark.subject == ark.issuer)
        }
        #expect(AMDRootKeys.sha256[.turin] == "1f084161a44bb6d93778a904877d4819cafa5d05ef4193b2ded9dd9c73dd3f6a")
    }

    /// Every signed byte of the report matters: one flipped anywhere in the signed range is refused.
    @Test(arguments: [0x08, 0x50, 0x90, 0xC0, 0x180, 0x1A0, 0x29F])
    func aReportChangedAfterSigningIsRefused(_ offset: Int) throws {
        let f = try Fixture.turin()
        var report = f.attestation.report
        report[report.startIndex + offset] ^= 0x01
        #expect(throws: SEVSNPError.self) {
            try SEVSNPVerifier.verify(report: report, ask: f.ask, vcek: f.vcek, now: Fixture.now)
        }
    }

    @Test func aForgedSignatureIsRefused() throws {
        let f = try Fixture.turin()
        var report = f.attestation.report
        report[report.startIndex + 0x2A0] ^= 0x01
        #expect(throws: SEVSNPError.reportSignature) {
            try SEVSNPVerifier.verify(report: report, ask: f.ask, vcek: f.vcek, now: Fixture.now)
        }
    }

    /// The Milan intermediate is a genuine AMD certificate, but not under the Turin root.
    @Test func anIntermediateFromAnotherFamilyIsRefused() throws {
        let f = try Fixture.turin()
        #expect(throws: SEVSNPError.chain("issuer and subject do not chain")) {
            try SEVSNPVerifier.verify(report: f.attestation.report, ask: try Fixture.data("dstack_milan_v3_ask.pem"), vcek: f.vcek, now: Fixture.now)
        }
    }

    /// Another chip's genuine VCEK: its chain is fine, the report's signature under it is not.
    @Test func anotherChipsVCEKIsRefused() throws {
        let f = try Fixture.turin()
        let ark = try X509Certificate(pemOrDER: Data(AMDRootKeys.pem(.milan).utf8))
        let ask = try X509Certificate(pemOrDER: try Fixture.data("dstack_milan_v3_ask.pem"))
        let vcek = try X509Certificate(pemOrDER: try Fixture.data("dstack_milan_v3_vcek.pem"))
        try SEVSNPVerifier.verifyChain(ark: ark, ask: ask, vcek: vcek, now: Fixture.now)
        #expect(throws: SEVSNPError.reportSignature) {
            try SEVSNPVerifier.verify(report: try SNPReport(f.attestation.report), ark: ark, ask: ask, vcek: vcek, now: Fixture.now)
        }
    }

    @Test func aTamperedCertificateIsRefused() throws {
        let f = try Fixture.turin()
        var der = try X509Certificate(pemOrDER: f.vcek).der
        // Inside the hwID extension's value: the chip the key was issued to.
        let hwID: [UInt8] = [0x7A, 0x1B, 0xCD, 0xF5, 0x14, 0xF6, 0x2D, 0x66]
        let at = try #require(der.indices.first { der[$0...].starts(with: hwID) })
        der[at] ^= 0x01
        #expect(throws: SEVSNPError.chain("the vcek certificate's signature is invalid")) {
            try SEVSNPVerifier.verify(report: f.attestation.report, ask: f.ask, vcek: Data(der), now: Fixture.now)
        }
    }

    @Test func aCertificateOutsideItsValidityIsRefused() throws {
        let f = try Fixture.turin()
        for when in [Date(timeIntervalSince1970: 1_700_000_000), Date(timeIntervalSince1970: 2_100_000_000)] {
            #expect(throws: SEVSNPError.chain("the vcek certificate is outside its validity period")) {
                try SEVSNPVerifier.verify(report: f.attestation.report, ask: f.ask, vcek: f.vcek, now: when)
            }
        }
    }

    /// A second family under its own root: dstack's Milan vector (report version 3, 64-byte chip id, no fmc level).
    @Test func thePublishedMilanVectorVerifies() throws {
        let milan = try DstackSNPAttestation(try Fixture.data("dstack_milan_v3_attestation.bin"))
        let verified = try SEVSNPVerifier.verify(report: milan.report, ask: try Fixture.data("dstack_milan_v3_ask.pem"),
                                                 vcek: try Fixture.data("dstack_milan_v3_vcek.pem"), now: Fixture.now)
        #expect(verified.report.version == 3 && verified.report.product == .milan && verified.report.cpuid == "00a00f11")
        #expect(verified.report.reportedTCB == SNPTCB(fmc: nil, bootloader: 4, tee: 0, snp: 23, microcode: 213))
        #expect(milan.runtimeEventCount == 9)
        _ = try milan.boundMrConfig(report: verified.report)
    }
}

@Suite("VCEK binding, policy and TCB")
struct PolicyTests {
    /// A report with one field rewritten. Unsigned, so only for the checks that run on parsed fields.
    static func report(_ edit: (inout [UInt8]) -> Void) throws -> SNPReport {
        var bytes = [UInt8](try Fixture.turin().attestation.report)
        edit(&bytes)
        return try SNPReport(Data(bytes))
    }

    @Test func theVCEKMustBeThisChipsAndThisTCBs() throws {
        let vcek = try X509Certificate(pemOrDER: try Fixture.turin().vcek)
        try SEVSNPVerifier.verifyVCEKBindsReport(vcek, try Self.report { _ in })
        #expect(throws: SEVSNPError.vcekBinding("the vcek's hwID is not the report's chip id")) {
            try SEVSNPVerifier.verifyVCEKBindsReport(vcek, try Self.report { $0[0x1A0] ^= 0x01 })
        }
        #expect(throws: SEVSNPError.vcekBinding("the report masks its chip id")) {
            try SEVSNPVerifier.verifyVCEKBindsReport(vcek, try Self.report { $0.replaceSubrange(0x1A0..<0x1E0, with: [UInt8](repeating: 0, count: 64)) })
        }
        // Reported TCB bytes on Turin: fmc, bootloader, tee, snp, …, microcode.
        for (offset, name) in [(0x180, "fmcSPL"), (0x181, "blSPL"), (0x182, "teeSPL"), (0x183, "snpSPL"), (0x187, "ucodeSPL")] {
            #expect(throws: SEVSNPError.self, "\(name)") {
                try SEVSNPVerifier.verifyVCEKBindsReport(vcek, try Self.report { $0[offset] &+= 1 })
            }
        }
    }

    @Test func aDebugGuestIsRefused() throws {
        try Self.report { _ in }.checkPolicy()
        #expect(throws: SEVSNPError.policy("guest policy allows debug")) { try Self.report { $0[0x0A] |= 0x08 }.checkPolicy() }
        #expect(throws: SEVSNPError.policy("guest policy allows a migration agent")) { try Self.report { $0[0x0A] |= 0x04 }.checkPolicy() }
        #expect(throws: SEVSNPError.policy("report was not generated at vmpl0")) { try Self.report { $0[0x30] = 1 }.checkPolicy() }
        #expect(throws: SEVSNPError.policy("report masks the chip signing key")) { try Self.report { $0[0x48] |= 0x02 }.checkPolicy() }
        #expect(throws: SEVSNPError.policy("report is not signed by a vcek (signing key 1)")) { try Self.report { $0[0x48] |= 0x04 }.checkPolicy() }
        #expect(throws: SEVSNPError.policy("platform has smt enabled but the guest policy forbids it")) {
            try Self.report { $0[0x0A] &= ~0x01 }.checkPolicy()
        }
    }

    @Test func theTCBIsJudgedOnlyAgainstItsOwnCPU() throws {
        let report = try Self.report { _ in }
        let reported = SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 8, microcode: 118)
        #expect(SEVSNPVerifier.tcbStatus(report, []) == .notJudged)
        #expect(SEVSNPVerifier.tcbStatus(report, [TCBRequirement(cpuid: "00a00f11", minimum: reported)]) == .notJudged)
        #expect(SEVSNPVerifier.tcbStatus(report, [TCBRequirement(cpuid: "00B00F21", minimum: reported)]) == .upToDate)
        let newer = SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 9, microcode: 118)
        #expect(SEVSNPVerifier.tcbStatus(report, [TCBRequirement(cpuid: "00b00f21", minimum: newer)]) == .outOfDate)
        // A committed TCB below the minimum is a firmware that can still be rolled back.
        let rolledBack = try Self.report { $0[0x1E3] = 7 }
        #expect(SEVSNPVerifier.tcbStatus(rolledBack, [TCBRequirement(cpuid: "00b00f21", minimum: reported)]) == .outOfDate)
        #expect(!SNPTCB(fmc: nil, bootloader: 9, tee: 9, snp: 9, microcode: 255).meets(reported), "a minimum that names an fmc level needs one")
    }

    @Test func anUnknownCPUIsRefused() throws {
        #expect(throws: SEVSNPError.unsupportedCPU(family: 0x17, model: 0x31)) { try Self.report { $0[0x188] = 0x17; $0[0x189] = 0x31 } }
        #expect(throws: SEVSNPError.reportLength(1183)) { try SNPReport(Data(count: 1183)) }
        // Version 2 has no CPUID fields: its product, and so its TCB byte order, would be a guess.
        #expect(throws: SEVSNPError.unsupportedReportVersion(2)) { try Self.report { $0[0] = 2 } }
        #expect(throws: SEVSNPError.unsupportedReportVersion(6)) { try Self.report { $0[0] = 6 } }
    }
}

@Suite("dstack attestation and app identity")
struct AttestationTests {
    @Test func theTurinVectorBindsItsAppIdentity() throws {
        let f = try Fixture.turin()
        let verified = try SEVSNPVerifier.verify(report: f.attestation.report, ask: f.ask, vcek: f.vcek, now: Fixture.now)
        let config = try f.attestation.boundMrConfig(report: verified.report)
        #expect(config.composeHash.map { String(format: "%02x", $0) }.joined() == "d75966d3902db1bf9d7718f092dd35bbf86222972b523cfe78558080360972da")
        #expect(f.attestation.certificateChain.isEmpty)
    }

    /// near.ai's eight captured entries: one blob each, key ‖ nonce in REPORT_DATA, HOST_DATA committing to the
    /// compose, app and instance the gateway advertised, debug off. Their signatures need AMD's VCEKs: not checked.
    @Test func nearAIsEnclavesBindKeyNonceAndAppIdentity() throws {
        let entries = try Fixture.nearAI()
        #expect(entries.count == 8)
        for entry in entries {
            let attestation = try DstackSNPAttestation(Fixture.hex(entry.dstack_attestation))
            let report = try SNPReport(attestation.report)
            #expect(report.version == 5 && report.product == .turin && report.cpuid == "00b00f21")
            #expect(report.reportData == Fixture.hex(entry.signing_public_key) + Fixture.hex(entry.nonce))
            try report.checkPolicy()
            let config = try attestation.boundMrConfig(report: report)
            #expect(config.composeHash == Fixture.hex(entry.app_compose_sha256))
            #expect(config.instanceID == Fixture.hex(entry.instance_id))
            #expect(config.appID == Fixture.hex(entry.app_id))
            #expect(config.keyProvider == "kms")
            #expect(config.keyProviderID == nil, "near.ai's launch config names no key service: nothing here pins which one released the key")
            #expect(attestation.certificateChain.isEmpty && attestation.runtimeEventCount == 0)
            #expect(report.reportedTCB == SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 8, microcode: 118))
        }
        #expect(Set(entries.map(\.instance_id)).count == 4, "four guests, each listed for both models")
        #expect(Set(try entries.map { try SNPReport(try DstackSNPAttestation(Fixture.hex($0.dstack_attestation)).report).chipID }).count == 4)
    }

    @Test func aChangedAppIdentityIsRefused() throws {
        let entry = try #require(try Fixture.nearAI().first)
        let original = Fixture.hex(entry.dstack_attestation)
        let attestation = try DstackSNPAttestation(original)
        let report = try SNPReport(attestation.report)
        // The same-length compose hash swapped inside the mr_config document.
        let needle = Data(entry.app_compose_sha256.utf8)
        var forged = original
        let range = try #require(forged.range(of: needle))
        forged.replaceSubrange(range, with: Data(String(repeating: "ab", count: 32).utf8))
        #expect(throws: SEVSNPError.mrConfig("host_data does not commit to the mr_config document")) {
            try DstackSNPAttestation(forged).boundMrConfig(report: report)
        }
        #expect(throws: SEVSNPError.attestation("not this attestation's report")) {
            try attestation.boundMrConfig(report: try SNPReport(try Fixture.turin().attestation.report))
        }
    }

    @Test func malformedAttestationsAreRefused() throws {
        let good = try Fixture.data("dstack_turin_v5_attestation.bin")
        #expect(throws: SEVSNPError.attestation("attestation is truncated")) { try DstackSNPAttestation(good.dropLast(1)) }
        #expect(throws: SEVSNPError.attestation("trailing bytes after the attestation")) { try DstackSNPAttestation(good + Data([0])) }
        var tdx = good; tdx[tdx.startIndex + 1] = 0
        #expect(throws: SEVSNPError.attestation("not an amd sev-snp attestation (variant 0)")) { try DstackSNPAttestation(tdx) }
        #expect(throws: SEVSNPError.mrConfig("mr_config has an unknown field extra")) {
            try MrConfigV3(document: #"{"version":3,"compose_hash":"\#(String(repeating: "00", count: 32))","key_provider":"kms","extra":1}"#)
        }
        #expect(throws: SEVSNPError.mrConfig("mr_config is not version 3")) {
            try MrConfigV3(document: #"{"version":2,"compose_hash":"\#(String(repeating: "00", count: 32))","key_provider":"kms"}"#)
        }
    }
}

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

extension Fixture {
    static func sha256(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
    }
}

@Suite("Launch measurement and OS image")
struct LaunchTests {
    static func nearAIFirst() throws -> (attestation: DstackSNPAttestation, report: SNPReport) {
        let attestation = try DstackSNPAttestation(Fixture.hex(try #require(try Fixture.nearAI().first).dstack_attestation))
        return (attestation, try SNPReport(attestation.report))
    }

    /// Unverified reports (no VCEK here), so this pins only that the recipe near.ai serves recomputes to the
    /// MEASUREMENT those reports carry, for all eight entries, and names the dstack 0.6.8 image.
    @Test func nearAIsMeasurementIsTheDstackImageItNames() throws {
        for entry in try Fixture.nearAI() {
            let attestation = try DstackSNPAttestation(Fixture.hex(entry.dstack_attestation))
            let launch = try SNPLaunch(report: try SNPReport(attestation.report), vmConfig: attestation.vmConfig)
            #expect(launch.osImageHash == Fixture.hex("c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b"))
            #expect(launch.rootfsHash == Fixture.hex("9f8be83ae030c2837f42961d157a00754e6c12fd8c844985cde5db32d7583ee0"))
            #expect(launch.vcpus == 192)
            #expect(launch.mrConfig.instanceID == Fixture.hex(entry.instance_id))
        }
    }

    @Test func thePublishedTurinVectorsLaunchRecomputes() throws {
        let f = try Fixture.turin()
        let verified = try SEVSNPVerifier.verify(report: f.attestation.report, ask: f.ask, vcek: f.vcek, now: Fixture.now)
        let launch = try SNPLaunch(report: verified.report, vmConfig: f.attestation.vmConfig)
        #expect(launch.osImageHash.count == 32 && launch.vcpus >= 1)
    }

    /// Each launch input changes the digest: a different vCPU count or type, kernel, command line or firmware is
    /// another measurement, so it is refused against this report.
    @Test func anyOtherLaunchInputIsRefused() throws {
        let (attestation, report) = try Self.nearAIFirst()
        func config(_ edit: (inout [String: Any]) -> Void) throws -> String {
            var vm = try #require(try JSONSerialization.jsonObject(with: Data(attestation.vmConfig.utf8)) as? [String: Any])
            var document = try #require(try JSONSerialization.jsonObject(with: Data((vm["sev_snp_measurement"] as! String).utf8)) as? [String: Any])
            edit(&document)
            vm["sev_snp_measurement"] = String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
            return String(decoding: try JSONSerialization.data(withJSONObject: vm), as: UTF8.self)
        }
        _ = try SNPLaunch(report: report, vmConfig: try config { _ in })
        let wrong = SEVSNPError.launch("the launch measurement is not this image's")
        #expect(throws: wrong) { try SNPLaunch(report: report, vmConfig: try config { $0["vcpus"] = 191 }) }
        #expect(throws: wrong) { try SNPLaunch(report: report, vmConfig: try config { $0["vcpu_type"] = "EPYC-Milan" }) }
        #expect(throws: wrong) { try SNPLaunch(report: report, vmConfig: try config { $0["guest_features"] = 513 }) }
        #expect(throws: SEVSNPError.launch("unsupported guest features")) { try SNPLaunch(report: report, vmConfig: try config { $0["guest_features"] = 3 }) }
        // A JSON true is not the number 1.
        #expect(throws: SEVSNPError.launch("sev_snp_measurement is missing a field")) { try SNPLaunch(report: report, vmConfig: try config { $0["guest_features"] = true }) }
        // A recipe the image's checksum file doesn't list never reaches the digest.
        #expect(throws: SEVSNPError.launch("the measurement recipe is not the one the image's checksum file lists")) {
            try SNPLaunch(report: report, vmConfig: try config {
                var recipe = [UInt8](Data(base64Encoded: $0["measurement"] as! String)!)
                recipe[recipe.count - 1] ^= 1
                $0["measurement"] = Data(recipe).base64EncodedString()
            })
        }
        #expect(throws: SEVSNPError.launch("os_image_hash is not the hash of the image's checksum file")) {
            try SNPLaunch(report: report, vmConfig: try config {
                $0["checksum_file"] = (Data(base64Encoded: $0["checksum_file"] as! String)! + Data("\n".utf8)).base64EncodedString()
            })
        }
    }

    /// The recipe's own fields, bypassing the checksum file: each one moves the digest.
    @Test func everyRecipeFieldMovesTheDigest() throws {
        let (attestation, report) = try Self.nearAIFirst()
        let vm = try #require(try JSONSerialization.jsonObject(with: Data(attestation.vmConfig.utf8)) as? [String: Any])
        let document = try #require(try JSONSerialization.jsonObject(with: Data((vm["sev_snp_measurement"] as! String).utf8)) as? [String: Any])
        let cbor = [UInt8](Data(base64Encoded: document["measurement"] as! String)!)
        let recipe = try SNPImageRecipe(cbor: cbor)
        let good = try recipe.launchDigest(vcpus: 192, vcpuType: "EPYC-v4", guestFeatures: 1)
        #expect(Data(good) == report.measurement)
        func flipped(after marker: String, skip: Int) throws -> [UInt8] {
            var bytes = cbor
            let at = try #require(bytes.indices.first { bytes[$0...].starts(with: Array(marker.utf8)) }) + marker.utf8.count + skip
            bytes[at] ^= 1
            return try SNPImageRecipe(cbor: bytes).launchDigest(vcpus: 192, vcpuType: "EPYC-v4", guestFeatures: 1)
        }
        for (marker, skip) in [("ovmf_hash", 3), ("kernel_hash", 3), ("initrd_hash", 3), ("cmdline", 4)] {
            #expect(try flipped(after: marker, skip: skip) != good, "\(marker)")
        }
        #expect(recipe.sections.count == 7 && recipe.sections.contains { $0.type == 0x10 })
    }
}

@Suite("ASK revocation list")
struct RevocationTests {
    static let inAMDsWindow = Date(timeIntervalSince1970: 1_795_000_000) // 2026-11-18, inside 2026-10-27 … 2026-12-09
    static let inSyntheticWindow = Date(timeIntervalSince1970: 1_797_465_600) // 2026-12-17, inside 2026-12-01 … 2027-01-15

    static func synthetic(_ list: String, now: Date = inSyntheticWindow) throws -> Bool {
        try SEVSNPVerifier.askIsRevoked(crl: [UInt8](try Fixture.data(list)), ark: X509Certificate(pemOrDER: try Fixture.data("synthetic_root.pem")),
                                        ask: X509Certificate(pemOrDER: try Fixture.data("synthetic_intermediate.pem")), now: now)
    }

    @Test func amdsMilanListIsSignedByThePinnedRootAndRevokesNothing() throws {
        let ask = try Fixture.data("dstack_milan_v3_ask.pem")
        #expect(try SEVSNPVerifier.askIsRevoked(crl: try Fixture.data("amd_milan_20261027.crl"), ask: ask, product: .milan, now: Self.inAMDsWindow) == false)
        // A list for one family says nothing about another's intermediate.
        #expect(throws: SEVSNPError.revocation("the list is not issued by this root")) {
            try SEVSNPVerifier.askIsRevoked(crl: try Fixture.data("amd_milan_20261027.crl"), ask: try Fixture.data("dstack_turin_v5_ask.pem"), product: .turin, now: Self.inAMDsWindow)
        }
    }

    /// A stale list can hide a revocation, so it proves nothing: before its window, or at and after nextUpdate.
    @Test(arguments: [1_790_000_000.0, 1_796_778_000.0, 1_800_000_000.0])
    func aListOutsideItsWindowIsRefused(_ at: Double) throws {
        #expect(throws: SEVSNPError.revocation("the list is not current")) {
            try SEVSNPVerifier.askIsRevoked(crl: try Fixture.data("amd_milan_20261027.crl"), ask: try Fixture.data("dstack_milan_v3_ask.pem"),
                                            product: .milan, now: Date(timeIntervalSince1970: at))
        }
    }

    @Test func aChangedListIsRefused() throws {
        var crl = try Fixture.data("amd_milan_20261027.crl")
        crl[crl.startIndex + 210] ^= 0x01 // inside thisUpdate
        #expect(throws: SEVSNPError.revocation("the list's signature is invalid")) {
            try SEVSNPVerifier.askIsRevoked(crl: crl, ask: try Fixture.data("dstack_milan_v3_ask.pem"), product: .milan, now: Self.inAMDsWindow)
        }
    }

    @Test func aRevokedIntermediateIsFound() throws {
        #expect(try Self.synthetic("synthetic_crl_clean.der") == false, "other serials are revoked, not this one")
        #expect(try Self.synthetic("synthetic_crl_revoking.der") == true)
    }

    @Test func aListThatCannotBeTrustedThrowsInsteadOfAnswering() throws {
        #expect(throws: SEVSNPError.revocation("the list has a critical extension")) { try Self.synthetic("synthetic_crl_critical_extension.der") }
        #expect(throws: SEVSNPError.revocation("the list's signature is invalid")) { try Self.synthetic("synthetic_crl_other_signer.der") }
        #expect(throws: SEVSNPError.revocation("the list is not current")) {
            try Self.synthetic("synthetic_crl_revoking.der", now: Date(timeIntervalSince1970: 1_810_000_000))
        }
    }
}

@Suite("near.ai's 1214 enclaves, end to end")
struct NearAIEndToEndTests {
    static func vcek(for report: SNPReport) throws -> Data {
        try Fixture.data("amd_turin_vcek_\(report.chipID.prefix(8).map { String(format: "%02x", $0) }.joined()).der")
    }

    /// The whole offline chain for each listed entry: AMD's root to the report's signature, the key and nonce in
    /// REPORT_DATA, the dstack 0.6.8 image in MEASUREMENT, the app in HOST_DATA, and an intermediate AMD has not revoked.
    @Test func everyListedEnclaveVerifiesUnderAMDsRoot() throws {
        let ask = try Fixture.data("dstack_turin_v5_ask.pem")
        let floor = TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 8, microcode: 118))
        for entry in try Fixture.nearAI() {
            let attestation = try DstackSNPAttestation(Fixture.hex(entry.dstack_attestation))
            let unverified = try SNPReport(attestation.report)
            let verified = try SEVSNPVerifier.verify(report: attestation.report, ask: ask, vcek: try Self.vcek(for: unverified),
                                                     now: Fixture.now, tcbRequirements: [floor])
            #expect(verified.tcbStatus == .upToDate, "against the fleet's own level only: no bulletin floor is pinned yet")
            #expect(verified.report.reportData == Fixture.hex(entry.signing_public_key) + Fixture.hex(entry.nonce))
            let launch = try SNPLaunch(report: verified.report, vmConfig: attestation.vmConfig)
            #expect(launch.osImageHash == Fixture.hex("c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b"))
            #expect(launch.mrConfig.composeHash == Fixture.hex(entry.app_compose_sha256))
            #expect(launch.mrConfig.instanceID == Fixture.hex(entry.instance_id))
        }
        #expect(try SEVSNPVerifier.askIsRevoked(crl: try Fixture.data("amd_turin_20261217.crl"), ask: ask, product: .turin, now: Fixture.now) == false)
    }

    /// One fleet chip's VCEK never vouches for another chip's report, though both are genuine and at the same TCB.
    @Test func aSiblingChipsVCEKIsRefused() throws {
        let entries = try Fixture.nearAI()
        let first = try DstackSNPAttestation(Fixture.hex(entries[0].dstack_attestation))
        let second = try SNPReport(try DstackSNPAttestation(Fixture.hex(entries[1].dstack_attestation)).report)
        #expect(throws: SEVSNPError.reportSignature) {
            try SEVSNPVerifier.verify(report: first.report, ask: try Fixture.data("dstack_turin_v5_ask.pem"), vcek: try Self.vcek(for: second), now: Fixture.now)
        }
    }

    /// A nonce from another request: the signature still holds, the binding the app checks does not.
    @Test func aReplayedReportDoesNotCarryAnotherNonce() throws {
        let entries = try Fixture.nearAI()
        let report = try SNPReport(try DstackSNPAttestation(Fixture.hex(entries[0].dstack_attestation)).report)
        let other = try #require(entries.first { $0.nonce != entries[0].nonce })
        #expect(report.reportData != Fixture.hex(entries[0].signing_public_key) + Fixture.hex(other.nonce))
    }
}

@Suite("One verdict per listed enclave")
struct EnclavePolicyTests {
    typealias Policy = SNPEnclavePolicy
    struct Case { let entry: Fixture.NearAIEntry; let attestation: Data; let compose: String; var collateral: Policy.Collateral }

    static func first() throws -> Case {
        let entry = try #require(try Fixture.nearAI().first)
        let attestation = Fixture.hex(entry.dstack_attestation)
        let report = try SNPReport(try DstackSNPAttestation(attestation).report)
        return Case(entry: entry, attestation: attestation, compose: String(decoding: try Fixture.data("nearai_dsv41_1214_app_compose.json"), as: UTF8.self),
                    collateral: .init(ask: try Fixture.data("dstack_turin_v5_ask.pem"), vcek: try NearAIEndToEndTests.vcek(for: report),
                                      revocationList: try Fixture.data("amd_turin_20261217.crl")))
    }

    static func verdict(_ c: Case, key: Data? = nil, nonce: Data? = nil, compose: String? = nil, now: Date = Fixture.now,
                        floor: [TCBRequirement] = Policy.tcbFloor) -> Policy.Verdict {
        Policy.evaluate(attestation: c.attestation, key: key ?? Fixture.hex(c.entry.signing_public_key), nonce: nonce ?? Fixture.hex(c.entry.nonce),
                        appCompose: compose ?? c.compose, collateral: c.collateral, now: now, tcbFloor: floor)
    }

    /// near.ai's 1214 enclaves today: genuine hardware, the dstack 0.6.8 image, the listed compose, a key from the
    /// key service, and no signed name for which one. A pass with that limit (KeyServiceTests has the list rule).
    @Test func nearAIsEnclavesAreGenuineAndNameNoKeyService() throws {
        for entry in try Fixture.nearAI() {
            let attestation = Fixture.hex(entry.dstack_attestation)
            let report = try SNPReport(try DstackSNPAttestation(attestation).report)
            var c = try Self.first()
            c = Case(entry: entry, attestation: attestation, compose: c.compose,
                     collateral: .init(ask: c.collateral.ask, vcek: try NearAIEndToEndTests.vcek(for: report), revocationList: c.collateral.revocationList))
            guard case .verified(let launch) = Self.verdict(c) else { Issue.record("\(Self.verdict(c))"); continue }
            #expect(launch.mrConfig.instanceID == Fixture.hex(entry.instance_id))
            #expect(launch.keyService == nil)
        }
    }

    @Test func eachMissingProofIsItsOwnVerdictAndNeverAPass() throws {
        let c = try Self.first()
        #expect(Self.verdict(c, nonce: Data(repeating: 7, count: 32)) == .evidence(.keyOrNonceNotBound))
        #expect(Self.verdict(c, key: Data(repeating: 7, count: 32)) == .evidence(.keyOrNonceNotBound))
        #expect(Self.verdict(c, compose: c.compose + " ") == .evidence(.composeNotBound))
        let stricter = TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 9, microcode: 118))
        #expect(Self.verdict(c, floor: [stricter]) == .evidence(.tcbBelowFloor))
        #expect(Self.verdict(c, floor: []) == .tcbNotJudged(cpuid: "00b00f21"))
        var other = c; other.collateral.vcek = try Fixture.data("amd_turin_vcek_dd236ab4c0f4db4b.der")
        #expect(Self.verdict(other) == .evidence(.reportSignature))
        var forged = c; forged.collateral.ask = try Fixture.data("dstack_milan_v3_ask.pem")
        #expect(Self.verdict(forged) == .evidence(.chain("issuer and subject do not chain")))
    }

    /// An outage is not evidence and not a pass: no certificates, no list, or a list past its nextUpdate.
    @Test func missingOrStaleCollateralCouldntCheck() throws {
        let c = try Self.first()
        var noVCEK = c; noVCEK.collateral.vcek = nil
        #expect(Self.verdict(noVCEK) == .couldntCheck("amd's certificates for this chip are not available"))
        var noList = c; noList.collateral.revocationList = nil
        #expect(Self.verdict(noList) == .couldntCheck("amd's revocation list is not available"))
        // 2027-01-09 01:00 UTC is the Turin list's nextUpdate; the VCEKs are still valid then.
        #expect(Self.verdict(c, now: Date(timeIntervalSince1970: 1_799_456_400)) == .couldntCheck("amd's revocation list is out of date"))
        var wrongList = c; wrongList.collateral.revocationList = try Fixture.data("amd_milan_20261027.crl")
        #expect(Self.verdict(wrongList) == .couldntCheck("amd's revocation list could not be read"))
    }

    @Test func theFloorAndTheKeyServerAddressAreWhatWasDecided() throws {
        #expect(Policy.tcbFloor == [TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 8, microcode: 118))])
        let report = try SNPReport(try DstackSNPAttestation(try Self.first().attestation).report)
        #expect(SNPCollateral.vcekURL(for: report)?.absoluteString
                == "https://kdsintf.amd.com/vcek/v1/Turin/f1a074e894fc1867?fmcSPL=1&blSPL=3&teeSPL=3&snpSPL=8&ucodeSPL=118")
        #expect(Policy.grantsRefused & 0x30000 == 0, "the fleet's own policy is not refused")
        #expect(report.policy == 0x30000)
    }

    /// The leg the app reads first: each model's own host, asked with its own nonce. Same shape as a listed entry
    /// (empty `intel_quote`), one of the four listed guests, and the same verdict.
    @Test func theDirectHostLegIsOneOfTheListedGuestsAndGetsTheSameVerdict() throws {
        struct Direct: Decodable { let entries: [Entry]; struct Entry: Decodable {
            let nonce: String, signing_public_key: String, intel_quote: String, dstack_attestation: String, instance_id: String } }
        let direct = try JSONDecoder().decode(Direct.self, from: try Fixture.data("nearai_dsv41_1214_direct_20261217.json")).entries
        let listed = Set(try Fixture.nearAI().map(\.instance_id))
        let base = try Self.first()
        #expect(direct.count == 2)
        for entry in direct {
            #expect(entry.intel_quote.isEmpty && listed.contains(entry.instance_id))
            let attestation = Fixture.hex(entry.dstack_attestation)
            let report = try SNPReport(try DstackSNPAttestation(attestation).report)
            let collateral = Policy.Collateral(ask: base.collateral.ask, vcek: try NearAIEndToEndTests.vcek(for: report), revocationList: base.collateral.revocationList)
            let verdict = Policy.evaluate(attestation: attestation, key: Fixture.hex(entry.signing_public_key), nonce: Fixture.hex(entry.nonce),
                                          appCompose: base.compose, collateral: collateral, now: Fixture.now)
            guard case .verified(let launch) = verdict else { Issue.record("\(verdict)"); continue }
            #expect(launch.mrConfig.instanceID == Fixture.hex(entry.instance_id))
        }
    }
}
