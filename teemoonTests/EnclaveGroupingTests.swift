import Foundation
import Testing
import TDXQuoteVerifier
@testable import teemoon

@Suite("EnclaveGrouping")
@MainActor
struct EnclaveGroupingTests {

    private static let digest = String(repeating: "ab", count: 32)
    private static let datadogDigest = "5556fb80b952832719a76b016f905616c76ee0989a239c4680c6220148e865d6"

    private func emptyAudit() -> AuditIndex {
        AuditIndex(fixedIndex: .init(
            schema: 1,
            images: [:],
            sources: nil,
            projects: nil,
            tagAudits: nil,
            manifests: [:],
            measured: [],
            os: [],
            verdicts: nil))
    }

    private func datadogAudit() -> AuditIndex {
        AuditIndex(fixedIndex: .init(
            schema: 1,
            images: ["docker.io/datadog/agent": [Self.datadogDigest]],
            sources: nil,
            projects: nil,
            tagAudits: nil,
            manifests: [:],
            measured: [],
            os: [],
            verdicts: nil))
    }

    private func record(
        gpuHash: String? = "gpu-hash",
        osHash: String? = nil
    ) -> AttestationRecord {
        var rec = AttestationRecord(
            composeHash: "gateway-hash",
            mrtd: "mrtd",
            osImageHash: "gateway-os",
            intelQuote: "",
            composeManifest: nil,
            gpuArch: nil,
            gpuNodeComposeHash: gpuHash,
            modelFileHash: nil,
            signingAddress: nil,
            gpuSigningAddress: nil,
            modelEd25519PubKey: nil,
            quoteVerification: nil,
            gpuQuoteVerification: nil,
            modelQuoteVerification: nil,
            fetchedAt: Date(),
            providerID: UUID()
        )
        rec.modelOSImageHash = osHash
        return rec
    }

    private func ref(
        _ image: String,
        digest: String = Self.digest,
        hosts: [String]
    ) -> ProvenanceService.ImageRef {
        .init(image: image, digest: digest, hosts: hosts)
    }

    private func grouping(
        attestation: AttestationRecord? = nil,
        provenance: ProvenanceService.ManifestProvenance? = nil,
        inner: String? = nil,
        audit: AuditIndex? = nil
    ) -> EnclaveGrouping {
        EnclaveGrouping(
            attestation: attestation ?? record(),
            imageProvenance: provenance,
            modelLayerManifest: inner,
            modelLayerVerification: nil,
            audit: audit ?? emptyAudit()
        )
    }

    /// Audit 1.1.1 B15: the attested compose commit and path are the operator's strings. Only a 40-hex commit and a
    /// plain relative path become a github.com link; otherwise the yaml has no link and the engine row stays, unlinked.
    @Test func aHostileComposeCommitOrPathGivesNoLink() throws {
        let inner = """
        services:
          model-sglang:
            image: sglang-local
            build:
              dockerfile_inline: |
                FROM lmsysorg/sglang@sha256:\(Self.digest)
        """
        let commit = "c545c95545dba47d8bea293aaae317089ea52f4d"
        func run(_ c: String, _ p: String) -> (RunLink?, ImageEntry?) {
            var rec = record()
            rec.modelComposeCommit = c
            rec.modelComposePath = p
            let g = grouping(attestation: rec, inner: inner)
            return (g.modelComposeYAMLLink(), g.localEngineEntry())
        }
        let (link, engine) = run(commit, "prod/GLM.yaml")
        #expect(link?.url == "https://github.com/nearai/cvm-compose-files/blob/\(commit)/prod/GLM.yaml")
        #expect(try #require(engine).links.contains { $0.url.contains("/blob/\(commit)/prod/GLM.yaml") })
        let hostile = ["main", "c545c95", commit.uppercased(), "../../evil/x/" + commit].map { ($0, "prod/GLM.yaml") }
            + ["../../evil/x.yaml", "/x.yaml", "https://evil.example/x", "prod/x.yaml?a", "prod/x.yaml#a", "prod/%2e%2e/x",
               "prod\\x.yaml"].map { (commit, $0) }
        for (c, p) in hostile {
            let (link, engine) = run(c, p)
            #expect(link == nil, "\(c) \(p)")
            let row = try #require(engine, "the row stays: \(c) \(p)")
            #expect(!row.links.contains { $0.url.contains("cvm-compose-files") }, "\(c) \(p)")
        }
    }

    @Test func noProvenanceAndNoMrConfigIsEmpty() {
        #expect(grouping(attestation: record(gpuHash: nil), provenance: nil).groups().isEmpty)
    }

    @Test func emptyHostFallsToTheModelGroupOnce() {
        let image = ref("nearaidev/engine", hosts: [])
        let groups = grouping(
            provenance: .allVerified(verified: [image], thirdParty: [])
        ).groups()
        let model = groups.first { $0.primary }
        let gateway = groups.first { !$0.primary }
        #expect(model?.images.contains { $0.name == "nearaidev/engine" } == true)
        #expect(gateway?.images.contains { $0.name == "nearaidev/engine" } != true)
    }

    @Test func gatewayHostDoesNotAppearOnTheModel() {
        let image = ref("nearaidev/gateway-api", hosts: ["gateway"])
        let groups = grouping(
            provenance: .allVerified(verified: [image], thirdParty: [])
        ).groups()
        #expect(groups.first { $0.primary }?.images.contains { $0.name == "nearaidev/gateway-api" } != true)
        #expect(groups.first { !$0.primary }?.images.contains { $0.name == "nearaidev/gateway-api" } == true)
    }

    @Test func guestOSIsModelOnlyAndFirst() {
        let image = ref("nearaidev/engine", hosts: ["model"])
        let groups = grouping(
            attestation: record(osHash: "oshashoshashoshashoshashoshashoshashoshashoshashoshashoshash12"),
            provenance: .allVerified(verified: [image], thirdParty: [])
        ).groups()
        let modelImages = groups.first { $0.primary }?.images ?? []
        #expect(modelImages.first?.kind == .guestOS)
        #expect(groups.first { !$0.primary }?.images.contains { $0.kind == .guestOS } != true)
    }

    /// protects: the trust page names an image's maker only by the release its hash matches: never near.ai for one dstack
    /// published, and nobody for one that matches none.
    @Test(arguments: [("9b69bb1698bacbb6985409a2c272bcb892e09cdcea63d5399c6768b67d3ff677", "nearai/private-ml-sdk", "near.ai's private-ml-sdk release"),
                      ("3bb7d262416f47db06855d7b7cf7d380538747206014b3c0adcddfef9b7c4ef2", "dstack guest os", "dstack's published release"),
                      ("da9a3d5cc196a1a76d953fb27069be428ddf60a1ce10b0534c3cf968d3053fde", "guest os", nil)] as [(String, String, String?)])
    func theGuestOSRowNamesOnlyTheMakerItsHashMatches(hash: String, name: String, built: String?) throws {
        let groups = grouping(attestation: record(osHash: hash),
                              provenance: .allVerified(verified: [ref("nearaidev/engine", hosts: ["model"])], thirdParty: [])).groups()
        let row = try #require(groups.first { $0.primary }?.images.first)
        let note = try #require(row.note)
        #expect(row.kind == .guestOS && row.name == name)
        #expect(note.contains("this enclave reports"), "an Intel guest says itself what it booted")
        #expect(ImageRowPresentation.capsuleLabel(row) == "sees your message")
        for maker in ["near.ai", "dstack"] { #expect(note.contains(maker) == (built?.contains(maker) ?? false), "\(maker): \(note)") }
        if let built { #expect(note.contains(built)) }
        #expect(!GuestOSDraftCopy.unmatchedCaution.contains("near.ai") && !GuestOSDraftCopy.unmatchedCaution.contains("dstack"))
    }

    @Test func unverifiedOutranksVerifiedInTheModelGroup() {
        let digest = Self.digest
        let bad = ProvenanceService.Failure(
            ref: ref("nearaidev/broken", digest: digest, hosts: ["model"]),
            reason: .unverified(.fetchFailed("404")))
        let good = ref("nearaidev/engine", digest: String(repeating: "cd", count: 32), hosts: ["model"])
        let groups = grouping(
            provenance: .incomplete(verified: [good], failures: [bad], thirdParty: [])
        ).groups()
        let names = groups.first { $0.primary }?.images.map(\.kind) ?? []
        #expect(names.first == .unverified)
        #expect(names.contains(.registry))
    }

    @Test func gatewaySameDigestDoesNotCarryTheModelAudit() {
        let image = ProvenanceService.ImageRef(
            image: "datadog/agent",
            digest: Self.datadogDigest,
            hosts: ["gateway", "model"])
        let groups = grouping(
            provenance: .allVerified(verified: [], thirdParty: [image]),
            audit: datadogAudit()
        ).groups()
        let modelRow = groups.first { $0.primary }?.images.first { $0.name == "datadog/agent" }
        let gatewayRow = groups.first { !$0.primary }?.images.first { $0.name == "datadog/agent" }
        #expect(modelRow?.auditURL != nil)
        #expect(gatewayRow?.auditURL == nil)
    }

    @Test func belongsEmptyHostIsPrimaryOnly() {
        let empty = ref("x", hosts: [])
        #expect(EnclaveGrouping.belongs(empty, host: "model", primary: true))
        #expect(!EnclaveGrouping.belongs(empty, host: "gateway", primary: false))
        let both = ref("x", hosts: ["model", "gateway"])
        #expect(EnclaveGrouping.belongs(both, host: "model", primary: true))
        #expect(EnclaveGrouping.belongs(both, host: "gateway", primary: false))
    }
}

/// Android's pending expert view showed green seals while DCAP ran: a quote signature
/// is not the seal until DCAP (and the other hardware verdicts) settle.
@Suite("EnclaveGrouping — seal")
@MainActor
struct EnclaveGroupingSealTests {
    private func groups(pending: Bool, dcap: RecordDCAPVerification? = nil) -> [EnclaveGroup] {
        EnclaveGrouping(
            attestation: .preview,
            imageProvenance: .allVerified(
                verified: [.init(image: "nearaidev/engine", digest: String(repeating: "ab", count: 32), hosts: ["model"])],
                thirdParty: []),
            modelLayerManifest: nil,
            modelLayerVerification: nil,
            hardwarePending: pending,
            dcapVerification: dcap
        ).groups()
    }

    @Test func sealStaysPendingWhileHardwareVerdictsRun() {
        let model = groups(pending: true).first { $0.primary }
        #expect(AttestationRecord.preview.modelQuoteVerification?.isVerified == true)
        #expect(model != nil)
        #expect(model?.quoteVerified == nil)
    }

    @Test func sealGoesGreenOnceDCAPSettlesClean() {
        let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        let model = groups(pending: false, dcap: RecordDCAPVerification(gateway: ok, model: ok)).first { $0.primary }
        #expect(model?.quoteVerified == true)
    }

    @Test func sealIsRedWhenDCAPRejectsThatEnclavesQuote() {
        let ok = DCAPVerification.verified(tcbStatus: .upToDate, mrConfigIdHex: "", reportDataHex: "")
        let all = groups(pending: false, dcap: RecordDCAPVerification(gateway: ok, model: .failed("bad chain")))
        #expect(all.first { $0.primary }?.quoteVerified == false)
        #expect(all.first { !$0.primary }?.quoteVerified != false)
    }
}
