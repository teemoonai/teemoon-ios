//
//  GuestOSProvenanceTests.swift
//  teemoonTests
//
//  Two regressions for the guest-OS row:
//   1. The model node's `os_image_hash` must be extracted from the model
//      attestation — in BOTH wire shapes it arrives in — not from the gateway
//      report (the app's gateway request sends no `model=`, so that envelope
//      has no model node data). This was a live bug: the row silently didn't
//      render because the hash came back nil.
//   2. The verified hash→source map is fail-closed: only a hash we actually
//      matched to a published release yields a link.
//

import Foundation
import SEVSNPVerifier
import Testing
@testable import teemoon

@Suite("GuestOSProvenance")
struct GuestOSProvenanceTests {

    static let modelOSHash = "9b69bb1698bacbb6985409a2c272bcb892e09cdcea63d5399c6768b67d3ff677"

    /// The model enclave's guest OS comes from the listed entry the model's fields come from; none given, none made up.
    @Test func theListedEntryNamesTheModelsGuestOS() async throws {
        func record(_ info: [String: Any]) async throws -> AttestationRecord {
            let entry: [String: Any] = ["model_name": "zai-org/GLM-5.1-FP8", "signing_public_key": String(repeating: "ab", count: 32), "info": info]
            return try await AttestationService.fetch(baseURL: URL(string: "https://cloud-api.near.ai/v1")!, apiKey: "", model: "zai-org/GLM-5.1-FP8",
                                                      providerID: UUID(), near: PlantedReports(list: try JSONSerialization.data(withJSONObject: ["model_attestations": [entry]])))
        }
        #expect(try await record(["compose_hash": "0fccab4eb7ff", "os_image_hash": Self.modelOSHash]).modelOSImageHash == Self.modelOSHash)
        #expect(try await record([:]).modelOSImageHash == nil)
    }

    // MARK: verified hash → source map (fail-closed)

    @Test func knownHash_mapsToPublishedRelease() {
        let src = GuestOSProvenance.source(forOSImageHash: Self.modelOSHash)
        #expect(src?.tag == "v0.5.5")
        #expect(src?.commit == "25c25025c556ab2f797eeda3bab433f38a8ffb7a")
        #expect(src?.releaseURL == "https://github.com/nearai/private-ml-sdk/releases/tag/v0.5.5")
    }

    /// protects: the dstack 0.6.8 row is the hash its release publishes (digest.txt of dstack-0.6.8.tar.gz, matched
    /// 2026-12-17), and the one the SEV-SNP launch measurement of near.ai's 1214 hosts recomputes to.
    @Test func dstack068_mapsToItsPublishedRelease() {
        let src = GuestOSProvenance.source(forOSImageHash: "c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b")
        #expect(src?.tag == "os-v0.6.8")
        #expect(src?.commit == "5c93a28b3ee73f0da5c74686d4d80425afcf78bf")
        #expect(src?.releaseURL == "https://github.com/Dstack-TEE/dstack/releases/tag/os-v0.6.8")
    }

    /// protects: the images near.ai's Intel nodes boot lead to the dstack release whose digest.txt is their hash (matched
    /// 2026-12-24), and a release's dev image, which no near.ai node may boot, to none.
    @Test func theImagesOfTheLiveFleetMapToTheirPublishedReleases() {
        for (hash, tag, commit) in [
            ("3bb7d262416f47db06855d7b7cf7d380538747206014b3c0adcddfef9b7c4ef2", "v0.5.15", "ee82bd6a4fb5a33cb0cfe52df54b31d665f0488a"),
            ("4597735f1a38ad8ec9f781356b88737fc052062deb7c9aaa4be89bf1b35643ca", "v0.5.15", "ee82bd6a4fb5a33cb0cfe52df54b31d665f0488a"),
            ("91fd5d69ccee3e5ea4f2aeb8c9b632c4358c4ecfc29ba1aa6fb1e402af209829", "v0.5.12", "7f7b2762d4353943eb2c004d89025977794d7d24"),
            ("8db40cb23008d6213668b5816702d100b37b859a8a5bfd18d938ae3a1b3715bd", "v0.5.12", "7f7b2762d4353943eb2c004d89025977794d7d24"),
        ] {
            let src = GuestOSProvenance.source(forOSImageHash: hash)
            #expect(src?.tag == tag && src?.commit == commit && src?.releaseURL == "https://github.com/Dstack-TEE/meta-dstack/releases/tag/\(tag)", "\(hash)")
        }
        #expect(GuestOSProvenance.source(forOSImageHash: "8ca5a74519d2229acf7d5439cd9d5ca08e8eb89f41060e1f04ef8c8a8e0c7894") == nil, "dstack-nvidia-dev-0.5.15")
    }

    @Test func sha256PrefixAndCaseAreNormalized() {
        #expect(GuestOSProvenance.source(forOSImageHash: "sha256:\(Self.modelOSHash)")?.tag == "v0.5.5")
        #expect(GuestOSProvenance.source(forOSImageHash: Self.modelOSHash.uppercased())?.tag == "v0.5.5")
    }

    @Test func unknownHash_yieldsNoSource() {
        // The gateway node's hash (da9a3d5c…) is NOT a dstack-nvidia release —
        // it must not resolve to a source link.
        #expect(GuestOSProvenance.source(
            forOSImageHash: "da9a3d5cc196a1a76d953fb27069be428ddf60a1ce10b0534c3cf968d3053fde") == nil)
        #expect(GuestOSProvenance.source(forOSImageHash: "deadbeef") == nil)
    }

    /// The os-v0.6.8 row is an AMD guest's. Its report's own `os_image_hash` is unsigned, so the recorded release is
    /// named only once AMD's root verified a launch measurement that recomputes to that hash (2026-12-17 review).
    @Test func anAMDGuestsRowNamesTheReleaseOnlyOnceItsMeasurementVerified() throws {
        let hash = "c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b"
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        let launch = SNPVerification.Launch(instanceID: "i", osImageHash: hash)
        var record = AttestationRecord.preview
        #expect(record.osImageIsMeasured(hash), "a TDX record's row is unchanged")
        record.modelQuoteVerification = nil
        record.snpModelLeg = try #require(SNPLeg(report: c.list[0], prefix: c.key, nonceHex: c.nonce))
        let unverified = GuestOSProvenance.source(forOSImageHash: hash, measured: false)
        #expect(GuestOSCopy.name(unverified) == "guest os" && !GuestOSCopy.note(unverified, recomputed: false).contains("dstack"), "no maker on an unsigned word")
        let unmeasuredCases: [SNPVerification?] = [nil, .amdUnreachable("x"), .evidence(.launchNotThisImage("x")), .evidence(.reportSignature), .tcbNotJudged,
                                                   .evidence(.keyServicePartlyNamed)]
        for unmeasured in unmeasuredCases {
            record.snp.model = unmeasured
            #expect(!record.osImageIsMeasured(hash))
            #expect(GuestOSProvenance.source(forOSImageHash: hash, measured: record.osImageIsMeasured(hash)) == nil)
        }
        // Named key service or not, a verified launch measurement names the image.
        var named = launch
        named.keyService = String(repeating: "a1", count: 32)
        for measured in [SNPVerification.verified(launch), .verified(named)] {
            record.snp.model = measured
            #expect(GuestOSProvenance.source(forOSImageHash: "sha256:\(hash.uppercased())", measured: record.osImageIsMeasured("sha256:\(hash.uppercased())"))?.tag == "os-v0.6.8")
            #expect(!record.osImageIsMeasured(Self.modelOSHash), "another hash than the measured one names nothing")
        }
    }

    /// protects: on Intel hardware nothing on the lock page says what was booted, only what the enclave reports: teemoon compares no
    /// boot register with a published build (final review, 2026-12-24). AMD's launch measurement is recomputed: there it may.
    @Test @MainActor func onlyAMDsRecomputedLaunchSaysWhatWasBooted() throws {
        let hash = "c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b", c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        var record = AttestationRecord.preview
        #expect(!record.launchRecomputed(forOSImageHash: Self.modelOSHash) && !record.modelLaunchRecomputed)
        record.snpModelLeg = try #require(SNPLeg(report: c.list[0], prefix: c.key, nonceHex: c.nonce))
        record.snp.model = .amdUnreachable("x")
        #expect(!record.launchRecomputed(forOSImageHash: hash) && !record.modelLaunchRecomputed, "not verified")
        record.snp.model = .verified(.init(instanceID: "i", osImageHash: hash))
        #expect(record.launchRecomputed(forOSImageHash: hash) && record.modelLaunchRecomputed)
        #expect(!record.launchRecomputed(forOSImageHash: Self.modelOSHash))
        for source in [GuestOSProvenance.source(forOSImageHash: Self.modelOSHash), GuestOSProvenance.source(forOSImageHash: hash), nil] {
            #expect(GuestOSCopy.note(source, recomputed: false).contains("this enclave reports") && !GuestOSCopy.note(source, recomputed: false).contains("measured"))
            #expect(GuestOSCopy.note(source, recomputed: true).contains("recomputed for this image"))
        }
        let claims = [RunningCodeDraftCopy.binding, RunningCodeDraftCopy.bindingWithScript, RunningCodeDraftCopy.claim, RunningCodeDraftCopy.claimWithScript]
        #expect(claims.allSatisfy { $0.contains("depends on the guest system being the one") && !$0.contains("can't") && !$0.contains("booted") })
        #expect(EnclaveGrouping.binding(startScript: false, amd: true) == RunningCodeDraftCopy.bindingAMD)
        #expect(EnclaveGrouping.binding(startScript: true, amd: true) == RunningCodeDraftCopy.bindingWithScript)
        #expect(EnclaveGrouping.binding(startScript: false, amd: false) == RunningCodeDraftCopy.binding)
    }
}
