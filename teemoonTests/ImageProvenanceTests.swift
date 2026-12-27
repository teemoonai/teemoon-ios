//
//  ImageProvenanceTests.swift
//  teemoonTests
//
//  Exercises the provenance verifier against a REAL GitHub Artifact
//  Attestation captured from nearai/cloud-api (Fixtures/), so the DSSE
//  signature, Sigstore cert chain, SAN identity, and subject-digest checks
//  all run against genuine production data.
//

import CryptoKit
import Foundation
import os
import Testing
@testable import NearAITrust
@testable import teemoon

@Suite("ImageProvenance")
struct ImageProvenanceTests {

    /// Digest the fixture attestation was issued for.
    static let fixtureDigest = "ac8a539ce1ac9ae3ebd0dfcffdba18effaaedfa69685fce220e3b3a35357e326"

    private func loadFixture(_ name: String, file: String = #filePath) throws -> Data {
        return try TestFixture.data(name, file: file)
    }

    @Test func realAttestation_verifies() throws {
        let json = try loadFixture("nearai_cloudapi_attestation.json")
        let result = ProvenanceVerifier().verify(attestationJSON: json, expectedDigest: Self.fixtureDigest)
        guard case .verified(let repo, let identity, let ref, let commit) = result else {
            Issue.record("expected .verified, got \(result)")
            return
        }
        #expect(repo == "https://github.com/nearai/cloud-api")
        #expect(identity == "https://github.com/nearai/cloud-api/.github/workflows/build.yml@refs/heads/main")
        // Source version + commit come from the signed SLSA payload.
        #expect(ref == "refs/heads/main")
        #expect(commit == "84367f0253fa94aa6816d64210e5812215ee2622")
    }

    @Test func wrongDigest_isDigestMismatch() throws {
        let json = try loadFixture("nearai_cloudapi_attestation.json")
        let result = ProvenanceVerifier().verify(
            attestationJSON: json,
            expectedDigest: String(repeating: "00", count: 32))
        guard case .unverified(.digestMismatch) = result else {
            Issue.record("expected .digestMismatch, got \(result)")
            return
        }
    }

    @Test func orgPolicy_extractsRepoOnlyForDirectWorkflowIdentities() {
        let policy = BuildIdentityPolicy(organizationURL: "https://github.com/nearai")
        // Any repo directly under the org, any workflow file, any ref.
        #expect(policy.repository(forIdentity: "https://github.com/nearai/dstack-vpc-client/.github/workflows/build.yml@refs/heads/main")
                == "https://github.com/nearai/dstack-vpc-client")
        // Other orgs — including prefix-crafted names — are rejected.
        #expect(policy.repository(forIdentity: "https://github.com/nearai-evil/x/.github/workflows/build.yml@main") == nil)
        #expect(policy.repository(forIdentity: "https://github.com/someone/else/.github/workflows/build.yml@main") == nil)
        // Non-workflow identities under the org are rejected.
        #expect(policy.repository(forIdentity: "https://github.com/nearai/x") == nil)
        #expect(policy.repository(forIdentity: "https://github.com/nearai//.github/workflows/build.yml@main") == nil)
    }

    @Test func untrustedRepo_isIdentityNotTrusted() throws {
        let json = try loadFixture("nearai_cloudapi_attestation.json")
        let verifier = ProvenanceVerifier(policies: [
            BuildIdentityPolicy(organizationURL: "https://github.com/someone")
        ])
        let result = verifier.verify(attestationJSON: json, expectedDigest: Self.fixtureDigest)
        guard case .unverified(.identityNotTrusted(let got)) = result else {
            Issue.record("expected .identityNotTrusted, got \(result)")
            return
        }
        #expect(got.hasPrefix("https://github.com/nearai/cloud-api"))
    }

    @Test func tamperedSignature_isSignatureInvalid() throws {
        let json = try loadFixture("nearai_cloudapi_attestation.json")
        // Flip a base64 char inside the DSSE signature so it decodes but fails verify.
        var obj = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        var attestations = obj["attestations"] as! [[String: Any]]
        var bundle = attestations[0]["bundle"] as! [String: Any]
        var env = bundle["dsseEnvelope"] as! [String: Any]
        var sigs = env["signatures"] as! [[String: Any]]
        let sig = sigs[0]["sig"] as! String
        let flipped = String(sig.dropLast(4)) + (sig.hasSuffix("AAAA") ? "BBBB" : "AAAA")
        sigs[0]["sig"] = flipped
        env["signatures"] = sigs; bundle["dsseEnvelope"] = env
        attestations[0]["bundle"] = bundle; obj["attestations"] = attestations
        let tampered = try JSONSerialization.data(withJSONObject: obj)

        let result = ProvenanceVerifier().verify(attestationJSON: tampered, expectedDigest: Self.fixtureDigest)
        guard case .unverified = result else {
            Issue.record("tampered signature must not verify, got \(result)")
            return
        }
    }

    @Test func emptyBundle_isMalformed() {
        let result = ProvenanceVerifier().verify(
            attestationJSON: Data(#"{"attestations":[]}"#.utf8),
            expectedDigest: Self.fixtureDigest)
        guard case .unverified(.malformedBundle) = result else {
            Issue.record("expected .malformedBundle, got \(result)")
            return
        }
    }

    // MARK: Proofs made with the SDK's test keys

    private static let madeDigest = "5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b"

    /// What the reader is told of a made bundle, under the root of its keys.
    private static func answer(_ bundle: Data, root: Data) -> String {
        let verifier = ProvenanceVerifier(policies: [BuildIdentityPolicy(organizationURL: "https://github.com/example")],
                                          prove: { bundle, digest throws(BuildProof.Refused) in try BuildProof(bundle: bundle, sha256Digest: digest, trustedRootJSON: root) })
        return ConformanceAttestationVectors.reasonKind(verifier.verify(attestationJSON: Data(#"{"attestations":[{"bundle":"#.utf8) + bundle + Data("}]}".utf8),
                                                                        expectedDigest: madeDigest))
    }

    /// protects: what the reader is told of each of the SDK's made bundles. Asked for near.ai's rule: any workflow of any repository of the organization.
    /// Android's list, but for the two names Java doesn't read as an address (`…/a^b@…`): malformed there, here another signer's as ever.
    @Test func everyMadeBundleGivesItsReason() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/nearai-inference-sdk-mobile/verifier-fixtures/derived/provenance")
        let expected = [
            "verified": """
                good good-slsa-v02 good-legacy-extensions good-no-eku wrong-workflow statement-type predicate-unknown
                predicate-another-workflow predicate-another-repository predicate-another-commit predicate-another-source
                identity-at-another-ref
                """,
            "malformedBundle": """
                no-subjects no-inclusion-proof duplicate-entry unknown-field media-type-v0.4 unsupported-rfc3161-timestamp
                unsupported-second-entry-unknown-log unsupported-media-type-v0.3.1 unsupported-intoto-entry unsupported-p384-leaf
                unsupported-no-promise checkpoint-without-a-tree-id critical-extension-nobody-knows an-extension-twice media-type-twice
                subject-twice entry-body-is-not-what-the-bundle-says unsupported-entry-kind-is-not-the-bodys
                """,
            "signatureInvalid": """
                changed-subject envelope-signed-by-another-key two-signatures promise-for-another-entry promise-for-another-time
                proof-for-another-entry checkpoint-by-another-key checkpoint-with-another-root checkpoint-with-a-second-signature unknown-log
                entry-names-another-signature entry-names-another-certificate entry-names-another-payload unsupported-checkpoint-other-size
                before-the-logs-time checkpoint-by-another-key-with-the-logs-hint checkpoint-by-the-log-with-another-hint
                proof-with-a-hash-too-many promise-with-a-byte-after-it
                """,
            "certificateChainInvalid": """
                expired-certificate certificate-not-yet-valid another-authority server-auth-certificate no-certificate-timestamp
                certificate-timestamp-bad-signature certificate-timestamp-unknown-log certificate-timestamp-for-another-certificate
                after-the-intermediate-expired authority-past-its-time authority-before-its-time issuer-name-with-another-key
                issuer-key-under-another-name certificate-timestamp-before-the-logs-time odd-intermediate-is-not-a-ca
                odd-intermediate-may-not-sign-certificates odd-intermediate-excludes-the-name odd-root-allows-no-intermediate
                unsupported-odd-intermediate-permits-the-name
                """,
            "identityNotTrusted": """
                wrong-repository wrong-issuer identity-not-first-uri identity-go-rewrites-asked-as-written unsupported-identity-go-rewrites
                """,
            // One repository's run of another's workflow, both the organization's: verified until 2026-12-24.
            "identityNotThisBuild": "good-signer-identity",
            "digestMismatch": "good-two-subjects another-subject two-subjects-neither",
        ].flatMap { reason, names in names.split(whereSeparator: \.isWhitespace).map { (String($0), reason) } }
        let index = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("index.json"))) as? [String: Any])
        let bundles = try #require(index["bundles"] as? [[String: Any]])
        #expect(Set(expected.map(\.0)) == Set(bundles.compactMap { $0["name"] as? String }))
        let reasons = Dictionary(uniqueKeysWithValues: expected)
        for bundle in bundles {
            let name = try #require(bundle["name"] as? String), root = try #require(bundle["trusted_root"] as? String)
            #expect(try Self.answer(Data(contentsOf: folder.appendingPathComponent("\(name).bundle.json")), root: Data(contentsOf: folder.appendingPathComponent(root)))
                    == reasons[name], "\(name)")
        }
    }

    /// protects: a reusable workflow signs under its own name for every repository that calls it, so the caller must be the signer's own repository
    /// (review, 2026-12-24). The caller's name says which: one of the organization is not this build, any other is a stranger, none named is no caller.
    @Test func aWorkflowCalledFromAnotherRepositoryIsNotItsBuild() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/nearai-inference-sdk-mobile/verifier-fixtures/derived/provenance")
        let bundle = try Data(contentsOf: folder.appendingPathComponent("good.bundle.json")), root = try Data(contentsOf: folder.appendingPathComponent("trusted-root.json"))
        func verdict(_ caller: String?) -> String {
            let verifier = ProvenanceVerifier(policies: [BuildIdentityPolicy(organizationURL: "https://github.com/example")]) { bundle, digest throws(BuildProof.Refused) in
                try BuildProof(bundle: bundle, sha256Digest: digest, trustedRootJSON: root).called(from: caller)
            }
            return ConformanceAttestationVectors.reasonKind(verifier.verify(attestationJSON: Data(#"{"attestations":[{"bundle":"#.utf8) + bundle + Data("}]}".utf8),
                                                                            expectedDigest: Self.madeDigest))
        }
        #expect(verdict("https://github.com/example/app") == "verified")
        #expect(verdict("https://github.com/example/other") == "identityNotThisBuild")
        #expect(verdict(nil) == "identityNotThisBuild")
        for stranger in ["https://github.com/example-evil/app", "https://github.com/someone/app", "https://github.com/example/app/x", "https://gitlab.com/example/app", ""] {
            #expect(verdict(stranger) == "identityNotTrusted", "\(stranger)")
        }
    }

    /// protects: a DELIBERATE CHANGE OF VERDICT (2026-12-24, the maintainer): a proof dated by a timestamp authority of the trusted root alone verifies, as
    /// near.ai's SDKs have it. Until then teemoon wanted the log's own time and refused all three. An authority the root doesn't name, or a timestamp over
    /// another signature, dates nothing.
    @Test(arguments: [("good", "verified"), ("good-v1", "verified"), ("good-v1-without-any-time-of-the-entry", "verified"),
                      ("timestamp-of-a-stranger", "signatureInvalid"), ("timestamp-over-another-signature", "signatureInvalid")])
    func aTimestampOfATrustedAuthorityDatesAProof(name: String, expected: String) throws {
        #expect(try Self.answer(loadFixture("sigstore-timestamps_\(name).bundle.json"), root: loadFixture("sigstore-timestamps_trusted-root.json")) == expected)
    }

    /// protects: a DELIBERATE CHANGE OF VERDICT (2026-12-24, the maintainer): the log entry's two numbers may be written without quotes, which the format
    /// allows. Until then teemoon read them as text only. The number is still the one the log signed: a fraction, or one no double holds exactly, is refused.
    @Test(arguments: ["logIndex", "integratedTime"])
    func theLogEntrysNumbersMayBeWrittenAsNumbers(name: String) throws {
        let text = String(decoding: try loadFixture("nearai_cloudapi_attestation.json"), as: UTF8.self)
        let written = try #require(try Regex<(Substring, Substring)>("\"\(name)\"\\s*:\\s*\"([0-9]+)\"").firstMatch(in: text))
        let number = try #require(Int64(written.1))
        func verdict(_ value: String) -> ImageProvenance {
            ProvenanceVerifier().verify(attestationJSON: Data(text.replacingCharacters(in: written.range, with: "\"\(name)\":\(value)").utf8), expectedDigest: Self.fixtureDigest)
        }
        #expect(verdict("\(number)").isVerified)
        for other in ["\(number).5", "9007199254740993", "-\(number)", "\(number + 1)"] { #expect(!verdict(other).isVerified, "\(other)") }
    }

    /// protects: a name written twice in GitHub's answer is refused, wherever it stands: two readers could take either. Before 2026-12-24 the first counted.
    @Test func aNameTwiceInTheAnswerIsMalformed() throws {
        let text = String(decoding: try loadFixture("nearai_cloudapi_attestation.json"), as: UTF8.self)
        let twice = text.replacingOccurrences(of: "\"payloadType\"", with: "\"payloadType\":\"x\",\"payloadType\"")
        #expect(twice != text)
        guard case .unverified(.malformedBundle) = ProvenanceVerifier().verify(attestationJSON: Data(twice.utf8), expectedDigest: Self.fixtureDigest) else {
            Issue.record("a name twice was read"); return
        }
    }
}

@Suite("ProvenanceService parsing")
struct ProvenanceServiceTests {

    @Test func imageRefs_extractsAllDigests() {
        let manifest = """
        services:
          cloud-api:
            image: nearaidev/cloud-api@sha256:ac8a539ce1ac9ae3ebd0dfcffdba18effaaedfa69685fce220e3b3a35357e326
          mesh:
            image: nearaidev/dstack-vpc@sha256:03bd4b222d07059af91fc3d2aa851026cecbecf719ba7423616058272db57b2c
        """
        let refs = ProvenanceService.imageRefs(inManifest: manifest)
        #expect(refs.count == 2)
        #expect(refs[0].image == "nearaidev/cloud-api")
        #expect(refs[0].digest == "ac8a539ce1ac9ae3ebd0dfcffdba18effaaedfa69685fce220e3b3a35357e326")
        #expect(refs[1].image == "nearaidev/dstack-vpc")
    }

    /// A fully-pinned `repo:tag@sha256:…` ref (Qwen 3.6's sglang engine uses
    /// this form) must resolve to `repo`, NOT the tag. The `:` truncation bug
    /// surfaced it as `v0.5.12-cu129`, so it couldn't be tagged the model server
    /// and the panel fell back to the "built in-enclave" descriptor.
    @Test func imageRefs_stripsTagFromPinnedRef() {
        let d = "9e02c8e1fe2790a1c445bd5f6814305fe43639a4adb01c8ad1e8e21e750bf581"
        let manifest = "image: lmsysorg/sglang:v0.5.12-cu129@sha256:\(d)"
        let refs = ProvenanceService.imageRefs(inManifest: manifest)
        #expect(refs.count == 1)
        #expect(refs[0].image == "lmsysorg/sglang")
        #expect(refs[0].digest == d)
        // Untagged form still resolves identically.
        let untagged = ProvenanceService.imageRefs(inManifest: "image: lmsysorg/sglang@sha256:\(d)")
        #expect(untagged.first?.image == "lmsysorg/sglang")
    }

    /// GLM-5.1's engine is `:local`, built `FROM lmsysorg/sglang@sha256:…` in a
    /// compose `dockerfile_inline`. The base image + digest (where its audit is
    /// keyed) must be recoverable from that FROM line.
    @Test func dockerfileBaseImage_extractsFromInlineDockerfile() {
        let d = "aac6b242680daeb74d2ab1d85f70575357552d7d165d2e5d30eb362797db54a1"
        let compose = """
        x-awq-build: &awq-build
          dockerfile_inline: |
            FROM lmsysorg/sglang:dev-cu12@sha256:\(d)
            RUN python3 - <<'PYEOF'
            print("patch")
            PYEOF
        services:
          model:
            image: glm51-sgl-awq-tp4-patched:local
            build: *awq-build
        """
        let base = ProvenanceService.dockerfileBaseImage(inManifest: compose)
        #expect(base?.image == "lmsysorg/sglang")
        #expect(base?.digest == d)
        // No FROM → nil.
        #expect(ProvenanceService.dockerfileBaseImage(inManifest: "services:\n  m:\n    image: x@sha256:\(d)") == nil)
        #expect(ProvenanceService.hasInEnclaveEngineBuild(inManifest: compose))
    }

    /// REGRESSION: a flat scan for the last `FROM` in the whole document handed
    /// one model's base to another. Production `small-models.yaml` carries three
    /// in-enclave builds — FLUX (`FROM lmsysorg/sglang@8ece90ad…`), whisper
    /// (`FROM vllm/vllm-openai@ccd6a6db…`) and the privacy filter — so every
    /// model on that node was told its engine was built from whisper's base, and
    /// the local-engine row adopted whisper's audit. With several candidates we
    /// cannot tell which build is "the" engine, so fail closed.
    @Test func dockerfileBaseImage_failsClosedWhenSeveralEnginesAreBuiltInEnclave() {
        let flux = "8ece90ad52faa8b56149f0117227d9009db34513213e35990da468aeb6fe0b75"
        let whisper = "ccd6a6dbf4aba4e94c6f7052d1835d6e742082b6a5095276552e9b7a5a47c2e5"
        let compose = """
        services:
          model-sg-flux2-klein-4b-tp1:
            image: sglang-diffusion
            build:
              dockerfile_inline: |
                FROM lmsysorg/sglang@sha256:\(flux)
                RUN pip install diffusers
          model-vllm-whisper-large-v3-tp1:
            image: vllm-with-audio
            build:
              dockerfile_inline: |
                FROM vllm/vllm-openai@sha256:\(whisper)
                RUN pip install openai-whisper
        """
        // Two in-enclave engine builds → ambiguous → no base, rather than
        // confidently naming whisper's for a request served by FLUX.
        #expect(ProvenanceService.dockerfileBaseImage(inManifest: compose) == nil)
        // …but the compose demonstrably DOES build an engine in-enclave.
        #expect(ProvenanceService.hasInEnclaveEngineBuild(inManifest: compose))
    }

    /// REGRESSION: a compose whose engine is a plain digest-pinned registry
    /// image builds nothing in-enclave, so the ladder must not render a
    /// "built in-enclave" row at all (it used to, labelled with the YAML
    /// filename, for gpt-oss / Qwen3-VL / Qwen3.6 and others).
    @Test func hasInEnclaveEngineBuild_falseForPlainRegistryEngine() {
        let d = "6766ce0c459e24b76f3e9ba14ffc0442131ef4248c904efdcbf0d89e38be01fe"
        let compose = """
        services:
          model-vllm-gptoss-120b-mxfp4-tp1-r1:
            image: vllm/vllm-openai@sha256:\(d)
            command: openai/gpt-oss-120b --tensor-parallel-size 1
        """
        #expect(!ProvenanceService.hasInEnclaveEngineBuild(inManifest: compose))
        #expect(ProvenanceService.dockerfileBaseImage(inManifest: compose) == nil)
    }

    @Test func imageRefs_deduplicatesByDigest() {
        let d = "ac8a539ce1ac9ae3ebd0dfcffdba18effaaedfa69685fce220e3b3a35357e326"
        let manifest = "a@sha256:\(d)\nb@sha256:\(d)"
        #expect(ProvenanceService.imageRefs(inManifest: manifest).count == 1)
    }

    @Test func imageRefs_noneWhenNoDigests() {
        #expect(ProvenanceService.imageRefs(inManifest: "image: nearaidev/cloud-api:latest").isEmpty)
    }

    @Test func githubRepo_mapsDockerNamespaceToNearai() {
        #expect(ProvenanceService.githubRepo(forImage: "nearaidev/cloud-api") == "nearai/cloud-api")
        #expect(ProvenanceService.githubRepo(forImage: "cloud-api") == "nearai/cloud-api")
    }

    // MARK: - near.ai vs third-party classification

    @Test func isNearAIImage_classifiesPublisherNamespace() {
        #expect(ProvenanceService.isNearAIImage("nearaidev/cloud-api"))
        #expect(ProvenanceService.isNearAIImage("nearai/cloud-api"))
        #expect(ProvenanceService.isNearAIImage("docker.io/nearaidev/dstack-vpc"))
        #expect(ProvenanceService.isNearAIImage("ghcr.io/nearai/cvm-ingress"))
        // Third-party sidecars from the live compose — no near.ai attestation exists.
        #expect(!ProvenanceService.isNearAIImage("datadog/agent"))
        #expect(!ProvenanceService.isNearAIImage("otel/opentelemetry-collector-contrib"))
        #expect(!ProvenanceService.isNearAIImage("alpine"))
        #expect(!ProvenanceService.isNearAIImage("registry.example.com:5000/alpine"))
    }

    @Test func verifyManifest_thirdPartyOnly_failsClosed() async {
        // A manifest with no near.ai images is nothing this check can vouch for.
        let manifest = "services:\n  a:\n    image: alpine@sha256:\(String(repeating: "1", count: 64))\n"
        let result = await ProvenanceService().verifyManifest(manifest)
        guard case .incomplete(let verified, let failures, let thirdParty) = result else {
            Issue.record("expected .incomplete, got \(result)")
            return
        }
        #expect(verified.isEmpty && failures.isEmpty)
        #expect(thirdParty.count == 1)
    }

    // MARK: - Verified-digest cache

    /// protects: a verdict an older version kept although the proof's log entry didn't hold is not a verdict now.
    @Test func aKeptVerdictWithoutItsLogEntryIsAskedAgain() throws {
        let suite = "provenance-cache-log-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (entry, held) in [(["r", "i", "true"], true), (["r", "i", "false"], false), (["r", "i", "", "", "true"], true), (["r", "i", "", "", "false"], false),
                              (["r", "i", "", "", "false", "1000"], false)] {
            defaults.set(["aa": entry], forKey: "ai.teemoon.provenance.verified")
            #expect((ProvenanceService.cachedVerification(digest: "aa", defaults: defaults) != nil) == held, "\(entry)")
        }
    }

    @Test func legacyThreeFieldCacheEntry_decodesWithNilSourceInfo() throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-cache-legacy-test"))
        defaults.removePersistentDomain(forName: "provenance-cache-legacy-test")
        let digest = String(repeating: "b", count: 64)
        defaults.set([digest: ["https://github.com/nearai/cloud-api", "identity", "true"]],
                     forKey: "ai.teemoon.provenance.verified")
        let cached = ProvenanceService.cachedVerification(digest: digest, defaults: defaults)
        guard case .verified(let repo, _, let ref, let commit) = cached else {
            Issue.record("expected legacy entry to decode, got \(String(describing: cached))")
            return
        }
        #expect(repo == "https://github.com/nearai/cloud-api")
        #expect(ref == nil)
        #expect(commit == nil)
    }

    /// protects: past the bound the newest answers stay. One more used to drop every other, and GitHub was asked for them all again.
    @Test func pastItsBoundTheCacheKeepsTheNewest() throws {
        let suite = "provenance-cache-bound-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let outcome = ImageProvenance.verified(repositoryURL: "https://github.com/nearai/cloud-api", workflowIdentity: "w", sourceRef: "r", sourceCommit: "c")
        func digest(_ i: Int) -> String { String(format: "%064x", i) }
        // An entry from before the times were kept is the oldest.
        defaults.set([digest(999): ["https://github.com/nearai/cloud-api", "w", "r", "c", "true"]], forKey: "ai.teemoon.provenance.verified")
        #expect(ProvenanceService.cachedVerification(digest: digest(999), defaults: defaults) == outcome)
        let most = ProvenanceService.mostVerified
        for i in 0..<(most + 10) {
            ProvenanceService.cacheVerification(digest: digest(i), outcome: outcome, defaults: defaults, now: Date(timeIntervalSince1970: 1_000 + Double(i)))
        }
        #expect(ProvenanceService.cachedVerification(digest: digest(999), defaults: defaults) == nil)
        for i in 0..<(most + 10) {
            #expect((ProvenanceService.cachedVerification(digest: digest(i), defaults: defaults) == outcome) == (i >= 10), "\(i)")
        }
    }

    @Test func verifiedDigestCache_roundTrips() throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-cache-test"))
        defaults.removePersistentDomain(forName: "provenance-cache-test")
        let digest = String(repeating: "a", count: 64)
        #expect(ProvenanceService.cachedVerification(digest: digest, defaults: defaults) == nil)

        let outcome = ImageProvenance.verified(
            repositoryURL: "https://github.com/nearai/cloud-api",
            workflowIdentity: "https://github.com/nearai/cloud-api/.github/workflows/build.yml@refs/heads/main",
            sourceRef: "refs/heads/main",
            sourceCommit: "84367f0253fa94aa6816d64210e5812215ee2622")
        ProvenanceService.cacheVerification(digest: digest, outcome: outcome, defaults: defaults)
        #expect(ProvenanceService.cachedVerification(digest: digest, defaults: defaults) == outcome)
        // Unverified outcomes are never cached.
        ProvenanceService.cacheVerification(
            digest: "ff", outcome: .unverified(.fetchFailed("x")), defaults: defaults)
        #expect(ProvenanceService.cachedVerification(digest: "ff", defaults: defaults) == nil)
        defaults.removePersistentDomain(forName: "provenance-cache-test")
    }
}

// MARK: - Manifest parsing

@Suite("ProvenanceService manifest parsing")
struct ProvenanceManifestParsingTests {

    /// Compose shell-default syntax leaks a "-" into the image match:
    /// `${VAR:-nearaidev/img@sha256:…}`. It must still classify as near.ai.
    @Test func shellDefaultSyntax_stripsLeadingDash() {
        let digest = String(repeating: "b", count: 64)
        let manifest = "services:\n  cm:\n    image: ${COMPOSE_MANAGER_IMAGE:-nearaidev/compose-manager@sha256:\(digest)}"
        let refs = ProvenanceService.imageRefs(inManifest: manifest)
        #expect(refs.count == 1)
        #expect(refs.first?.image == "nearaidev/compose-manager")
        #expect(ProvenanceService.isNearAIImage(refs.first?.image ?? "") == true)
    }

    /// The gateway and model-node manifests share mesh images — the combined
    /// ref set counts each digest once, with host membership merged.
    @Test func multipleManifests_dedupeByDigestAndMergeHosts() {
        let shared = String(repeating: "c", count: 64)
        let gwOnly = String(repeating: "d", count: 64)
        let nodeOnly = String(repeating: "e", count: 64)
        let gateway = "image: nearaidev/dstack-vpc@sha256:\(shared)\nimage: nearaidev/cloud-api@sha256:\(gwOnly)"
        let node = "image: nearaidev/dstack-vpc@sha256:\(shared)\nimage: nearaidev/compose-manager@sha256:\(nodeOnly)"
        let refs = ProvenanceService.imageRefs(inManifests: [
            (host: "gateway", manifest: gateway), (host: "model", manifest: node)])
        #expect(refs.count == 3)
        let sharedRef = refs.first { $0.digest == shared }
        #expect(sharedRef?.hosts == ["gateway", "model"])
        #expect(refs.first { $0.digest == gwOnly }?.hosts == ["gateway"])
        #expect(refs.first { $0.digest == nodeOnly }?.hosts == ["model"])
    }

    /// The launcher image's attestations are published by the compose-manager
    /// repo (verified against GitHub's API).
    @Test func launcherImage_queriesComposeManagerRepo() {
        #expect(ProvenanceService.githubRepo(forImage: "nearaidev/compose-manager-launcher") == "nearai/compose-manager")
        #expect(ProvenanceService.githubRepo(forImage: "nearaidev/compose-manager-otelcol") == "nearai/compose-manager")
        #expect(ProvenanceService.githubRepo(forImage: "nearaidev/cloud-api") == "nearai/cloud-api")
    }
}

// MARK: - Legacy cache upgrade

/// Serves a canned response for the GitHub attestations endpoint.
private final class StubGitHub: URLProtocol {
    nonisolated(unsafe) static var responseData: Data?
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var requestCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requestCount += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.statusCode,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let data = Self.responseData { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Legacy 3-field cache entries (no source ref/commit) must upgrade via one
/// re-fetch — and must never downgrade to failed when that re-fetch fails.
/// Serialized: the stub's canned response is shared mutable state.
@Suite("ProvenanceService legacy cache upgrade", .serialized)
struct ProvenanceCacheUpgradeTests {

    private func makeService(defaults: UserDefaults) -> ProvenanceService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubGitHub.self]
        return ProvenanceService(session: URLSession(configuration: config), defaults: defaults)
    }

    private func seedLegacyEntry(digest: String, defaults: UserDefaults) {
        defaults.set([digest: ["https://github.com/nearai/cloud-api",
                               "https://github.com/nearai/cloud-api/.github/workflows/build.yml@refs/heads/main",
                               "true"]],
                     forKey: "ai.teemoon.provenance.verified")
    }

    private func loadFixture(_ name: String, file: String = #filePath) throws -> Data {
        return try TestFixture.data(name, file: file)
    }

    @Test func legacyEntry_upgradesToSourceInfoOnRefetch() async throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-upgrade-test"))
        defaults.removePersistentDomain(forName: "provenance-upgrade-test")
        let digest = ImageProvenanceTests.fixtureDigest
        seedLegacyEntry(digest: digest, defaults: defaults)
        StubGitHub.responseData = try loadFixture("nearai_cloudapi_attestation.json")
        StubGitHub.statusCode = 200

        let result = await makeService(defaults: defaults)
            .verify(.init(image: "nearaidev/cloud-api", digest: digest))
        guard case .verified(_, _, let ref, let commit) = result else {
            Issue.record("expected .verified, got \(result)")
            return
        }
        #expect(ref == "refs/heads/main")
        #expect(commit == "84367f0253fa94aa6816d64210e5812215ee2622")
        // and the upgraded entry is persisted with its source
        guard case .verified(_, _, .some, .some) =
            ProvenanceService.cachedVerification(digest: digest, defaults: defaults) else {
            Issue.record("expected the upgraded cache entry")
            return
        }
        defaults.removePersistentDomain(forName: "provenance-upgrade-test")
    }

    /// Rate limits (403) are transient — the manifest result must read as
    /// inconclusive, never as evidence of compromise. A 404 (no attestation
    /// exists) stays a definitive, fail-closed failure.
    @Test func rateLimit_isInconclusive_missingAttestation_isNot() async throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-transient-test"))
        defaults.removePersistentDomain(forName: "provenance-transient-test")
        let manifest = "services:\n  a:\n    image: nearaidev/cloud-api@sha256:\(String(repeating: "d", count: 64))\n"

        StubGitHub.responseData = nil
        StubGitHub.statusCode = 403
        let rateLimited = await makeService(defaults: defaults).verifyManifest(manifest)
        #expect(rateLimited.isInconclusive)
        #expect(!rateLimited.isFullyVerified)

        StubGitHub.statusCode = 404
        let missing = await makeService(defaults: defaults).verifyManifest(manifest)
        #expect(!missing.isInconclusive)
        #expect(missing.isUnpublishedOnly)
        defaults.removePersistentDomain(forName: "provenance-transient-test")
    }

    /// A legacy entry's upgrade re-fetch happens once per launch — repeated
    /// verifications while rate-limited must not burn quota on it again.
    @Test func legacyUpgrade_attemptedOncePerLaunch() async throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-throttle-test"))
        defaults.removePersistentDomain(forName: "provenance-throttle-test")
        let digest = String(repeating: "f", count: 64)
        seedLegacyEntry(digest: digest, defaults: defaults)
        StubGitHub.responseData = nil
        StubGitHub.statusCode = 403
        let service = makeService(defaults: defaults)

        _ = await service.verify(.init(image: "nearaidev/cloud-api", digest: digest))
        let after1 = StubGitHub.requestCount
        let second = await service.verify(.init(image: "nearaidev/cloud-api", digest: digest))
        #expect(StubGitHub.requestCount == after1)   // no second fetch
        guard case .verified = second else {
            Issue.record("legacy verification must be preserved, got \(second)")
            return
        }
        defaults.removePersistentDomain(forName: "provenance-throttle-test")
    }

    @Test func modelLayerManifest_triStateDistinguishesMatchMismatchAndFetchFailure() async throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-model-layer-test"))
        defaults.removePersistentDomain(forName: "provenance-model-layer-test")
        let yaml = "services:\n  proxy:\n    image: nearaidev/vllm-proxy-rs@sha256:\(String(repeating: "a", count: 64))\n"
        StubGitHub.responseData = Data(yaml.utf8)
        StubGitHub.statusCode = 200
        let sha = SHA256.hash(data: Data(yaml.utf8)).map { String(format: "%02x", $0) }.joined()

        let service = makeService(defaults: defaults)
        // hash match → .verified carrying the exact YAML
        let ok = await service.fetchModelLayerManifest(
            path: "prod/x.yaml", commit: "c545c95545dba47d8bea293aaae317089ea52f4d", expectedSHA256: sha)
        #expect(ok == .verified(yaml))

        // hash mismatch → .hashMismatch (adversarial), NEVER unverified content.
        // Must be distinct from a fetch failure so the UI can fail LOUD on tamper
        // while staying quiet on a transient network error.
        let mismatch = await service.fetchModelLayerManifest(
            path: "prod/x.yaml", commit: "c545c95545dba47d8bea293aaae317089ea52f4d", expectedSHA256: String(repeating: "0", count: 64))
        guard case .hashMismatch = mismatch else {
            Issue.record("expected .hashMismatch, got \(mismatch)"); return
        }

        // non-200 (throttled/unreachable) → .fetchFailed — transient, NOT tamper.
        StubGitHub.responseData = nil
        StubGitHub.statusCode = 403
        let transient = await service.fetchModelLayerManifest(
            path: "prod/x.yaml", commit: "c545c95545dba47d8bea293aaae317089ea52f4d", expectedSHA256: sha)
        #expect(transient == .fetchFailed)
        defaults.removePersistentDomain(forName: "provenance-model-layer-test")
    }

    /// Audit 1.1.1 B15: a hostile attested commit or path is the fetch-failed outcome, and nothing is fetched.
    @Test func modelLayerManifest_hostileCommitOrPathIsNeverFetched() async throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-model-layer-hostile"))
        defaults.removePersistentDomain(forName: "provenance-model-layer-hostile")
        let yaml = "services: {}\n"
        StubGitHub.responseData = Data(yaml.utf8)
        StubGitHub.statusCode = 200
        StubGitHub.requestCount = 0
        let sha = SHA256.hash(data: Data(yaml.utf8)).map { String(format: "%02x", $0) }.joined()
        let service = makeService(defaults: defaults)
        let commit = "c545c95545dba47d8bea293aaae317089ea52f4d"
        for c in ["c545c95", commit.uppercased(), "main", "../../evil/repo/" + commit] {
            #expect(await service.fetchModelLayerManifest(path: "prod/x.yaml", commit: c, expectedSHA256: sha) == .fetchFailed, "\(c)")
        }
        for p in ["../../evil/repo/main/x.yaml", "/x.yaml", "https://evil.example/x.yaml", "prod/x.yaml?a", "prod/x.yaml#a",
                  "prod/%2e%2e/x.yaml", "prod\\x.yaml"] {
            #expect(await service.fetchModelLayerManifest(path: p, commit: commit, expectedSHA256: sha) == .fetchFailed, "\(p)")
        }
        #expect(StubGitHub.requestCount == 0)
        #expect(await service.fetchModelLayerManifest(path: "prod/x.yaml", commit: commit, expectedSHA256: sha) == .verified(yaml))
        defaults.removePersistentDomain(forName: "provenance-model-layer-hostile")
    }

    @Test func legacyEntry_failedRefetch_staysVerified() async throws {
        let defaults = try #require(UserDefaults(suiteName: "provenance-upgrade-fail-test"))
        defaults.removePersistentDomain(forName: "provenance-upgrade-fail-test")
        let digest = String(repeating: "c", count: 64)
        seedLegacyEntry(digest: digest, defaults: defaults)
        StubGitHub.responseData = nil
        StubGitHub.statusCode = 403  // rate-limited

        let result = await makeService(defaults: defaults)
            .verify(.init(image: "nearaidev/cloud-api", digest: digest))
        guard case .verified(let repo, _, let ref, let commit) = result else {
            Issue.record("expected legacy verification preserved, got \(result)")
            return
        }
        #expect(repo == "https://github.com/nearai/cloud-api")
        #expect(ref == nil)
        #expect(commit == nil)
        defaults.removePersistentDomain(forName: "provenance-upgrade-fail-test")
    }
}

// MARK: - 404 classification under rate pressure (live regression 2026-07-19)

/// Serves a scripted sequence of (status, headers) responses.
private final class ScriptedGitHub: URLProtocol {
    nonisolated(unsafe) static var script: [(status: Int, headers: [String: String])] = []
    nonisolated(unsafe) static var requestCount = 0
    /// Both candidate repos, each retried once, all clean (un-throttled) misses.
    static let fourClean404s: [(status: Int, headers: [String: String])] =
        (34...37).reversed().map { (404, ["X-RateLimit-Remaining": "\($0)"]) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let idx = Self.requestCount
        Self.requestCount += 1
        let step = idx < Self.script.count ? Self.script[idx] : Self.script.last ?? (404, [:])
        let response = HTTPURLResponse(url: request.url!, statusCode: step.status,
                                       httpVersion: nil, headerFields: step.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Observed live: a digest 404'd on-device while the same URL served 200
/// elsewhere — the attestation existed; the device had exhausted GitHub's
/// anonymous quota re-verifying. A 404 must only fail closed when GitHub
/// actually answered: throttled 404s are transient, and a clean 404 gets one
/// retry before it is believed.
@Suite("ProvenanceService — 404 classification", .serialized)
struct Provenance404ClassificationTests {

    private func makeService() -> ProvenanceService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedGitHub.self]
        let suite = "prov404-\(UUID().uuidString)"
        return ProvenanceService(session: URLSession(configuration: config),
                                 defaults: UserDefaults(suiteName: suite)!)
    }

    @Test func rateLimited404IsTransientNotDefinitive() async {
        ScriptedGitHub.script = [(404, ["X-RateLimit-Remaining": "0"])]
        ScriptedGitHub.requestCount = 0
        let outcome = await makeService().verify(.init(image: "nearaidev/compose-manager-launcher",
                                                       digest: String(repeating: "1", count: 64)))
        guard case .unverified(.fetchTransient(let why, _)) = outcome else {
            Issue.record("expected transient, got \(outcome)"); return
        }
        #expect(why.contains("rate limit"))
        #expect(ScriptedGitHub.requestCount == 1)   // no pointless retry against a dry quota
        #expect(outcome.failureReason == "couldn\u{2019}t reach GitHub (rate-limited or offline)")
    }

    /// Two candidates (the guessed repo, then the compose repo), one retry
    /// each: a clean 404 is believed only after four answers.
    @Test func clean404RetriesOnceThenFailsClosed() async {
        ScriptedGitHub.script = ScriptedGitHub.fourClean404s
        ScriptedGitHub.requestCount = 0
        let outcome = await makeService().verify(.init(image: "nearaidev/vllm-proxy-rs",
                                                       digest: String(repeating: "2", count: 64)))
        guard case .unverified(.fetchFailed(let why)) = outcome else {
            Issue.record("expected definitive fetchFailed, got \(outcome)"); return
        }
        #expect(why.contains("404"))
        #expect(ScriptedGitHub.requestCount == 4)   // both repos, each retried once
    }

    /// A clean miss is remembered for an hour: the next pass asks nothing,
    /// so an unpublished image cannot drain the anonymous GitHub quota — and
    /// draining it is what used to flip an orange session green.
    @Test func aCleanMissIsNotAskedAgainWithinTheHour() async {
        ProvenanceService.forgetMisses()
        ScriptedGitHub.script = ScriptedGitHub.fourClean404s
        ScriptedGitHub.requestCount = 0
        let digest = String(repeating: "9", count: 64)
        let service = makeService()
        let first = await service.verify(.init(image: "nearaidev/vllm-proxy-rs", digest: digest))
        guard case .unverified(.fetchFailed) = first else { Issue.record("expected a definitive miss, got \(first)"); return }
        #expect(ScriptedGitHub.requestCount == 4)

        let second = await service.verify(.init(image: "nearaidev/vllm-proxy-rs", digest: digest))
        guard case .unverified(.fetchFailed) = second else { Issue.record("expected the remembered miss, got \(second)"); return }
        #expect(ScriptedGitHub.requestCount == 4, "no request for a digest missed within the hour")
        ProvenanceService.forgetMisses()
    }

    /// protects: a refusal for the limit stops every lookup until the time GitHub names, and reads as couldn't-check.
    @Test func aLimitAnswerStopsTheNextLookupsUntilItsReset() async {
        let clock = LockedBox(Date(timeIntervalSince1970: 1_800_000_000))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedGitHub.self]
        ScriptedGitHub.script = [(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800001200"])]
        ScriptedGitHub.requestCount = 0
        let service = ProvenanceService(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: "limit-\(UUID().uuidString)")!,
                                        limits: HostLimits { clock.value })
        let manifest = "services:\n" + (4...7).map { "  s\($0):\n    image: nearaidev/cloud-api\($0)@sha256:\(String(repeating: "\($0)", count: 64))\n" }.joined()
        #expect(await service.verifyManifest(manifest).isInconclusive, "a limit is no evidence")
        #expect(ScriptedGitHub.requestCount == 1, "\(ScriptedGitHub.requestCount) lookups after the refusal")
        clock.value = clock.value.addingTimeInterval(1199)
        #expect(await service.verifyManifest(manifest).isInconclusive)
        #expect(ScriptedGitHub.requestCount == 1, "asked before the reset")
        clock.value = clock.value.addingTimeInterval(1)
        _ = await service.verifyManifest(manifest)
        #expect(ScriptedGitHub.requestCount == 2, "not asked after the reset")
    }

    /// At least a minute, at most the hour the limit lasts, whatever a header says; an ordinary answer stops nothing.
    @Test(arguments: [(429, ["Retry-After": "90"], 90.0), (429, ["Retry-After": "5"], 60), (403, [:], 60), (403, ["Retry-After": "99999999999"], 3600),
                      (200, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000300"], 300), (403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "-1"], 60),
                      (404, ["X-RateLimit-Remaining": "12"], 0), (500, [:], 0)] as [(Int, [String: String], TimeInterval)])
    func aLimitLastsWhatTheHostNames(_ row: (status: Int, headers: [String: String], wait: TimeInterval)) throws {
        let clock = LockedBox(Date(timeIntervalSince1970: 1_800_000_000)), url = try #require(URL(string: "https://api.github.com/x"))
        let limits = HostLimits { clock.value }
        limits.heard(try #require(HTTPURLResponse(url: url, statusCode: row.status, httpVersion: nil, headerFields: row.headers)), from: url)
        #expect(limits.mayAsk(url) == (row.wait == 0))
        #expect(limits.mayAsk(URL(string: "https://raw.githubusercontent.com/x")!), "another host has its own limit")
        guard row.wait > 0 else { return }
        clock.value = clock.value.addingTimeInterval(row.wait - 1)
        #expect(!limits.mayAsk(url))
        clock.value = clock.value.addingTimeInterval(1)
        #expect(limits.mayAsk(url))
    }

    @Test func transient404ThenSuccessIsRescuedByTheRetry() async {
        ScriptedGitHub.script = [(404, ["X-RateLimit-Remaining": "37"]),
                                 (200, ["X-RateLimit-Remaining": "36"])]
        ScriptedGitHub.requestCount = 0
        let outcome = await makeService().verify(.init(image: "nearaidev/compose-manager-launcher",
                                                       digest: String(repeating: "3", count: 64)))
        // The `{}` body won't pass Sigstore verification, but the point is the
        // 404 must NOT be believed: the retry reached the 200 and the outcome
        // is a verification verdict, not a fetch-404 failure.
        if case .unverified(.fetchFailed(let why)) = outcome {
            #expect(!why.contains("404"), "retry should have rescued the fetch, got \(why)")
        }
        #expect(ScriptedGitHub.requestCount == 2)
    }
}

// MARK: - fetch: the guessed repo is not the only place near.ai publishes

/// GitHub, as the app sees it: 404 for the guessed `nearai/sglang`, the real
/// fixture bundle under `nearai/cvm-compose-files`. Records every URL asked.
private final class AttestationHostStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var asked: [String] = []
    nonisolated(unsafe) static var bundle = Data()

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.github.com"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.asked.append(path)
        let hit = path.hasPrefix("/repos/nearai/cvm-compose-files/")
        let response = HTTPURLResponse(url: request.url!, statusCode: hit ? 200 : 404,
                                       httpVersion: "HTTP/1.1", headerFields: ["X-RateLimit-Remaining": "40"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: hit ? Self.bundle : Data("{\"message\":\"Not Found\"}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("ProvenanceService fetch", .serialized)
struct ProvenanceServiceFetchTests {

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AttestationHostStub.self]
        return URLSession(configuration: config)
    }

    private func freshDefaults() -> UserDefaults {
        let name = "provenance.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func repoCandidatesStartWithTheGuessAndEndWithTheComposeRepo() {
        #expect(ProvenanceService.githubRepos(forImage: "docker.io/nearaidev/sglang")
                == ["nearai/sglang", "nearai/cvm-compose-files"])
        // The compose repo itself is asked once, not twice.
        #expect(ProvenanceService.githubRepos(forImage: "nearaidev/cvm-compose-files")
                == ["nearai/cvm-compose-files"])
    }

    /// GLM-5.3 flash, 2026-09-12: `nearai/sglang` does not exist, and the
    /// image's two SLSA attestations live under the compose repo's workflow.
    /// The guessed repo's clean 404 used to be the final answer — "image
    /// unpublished" for an image that is published.
    @Test func aCleanMissAtTheGuessedRepoFallsThroughToTheComposeRepo() async throws {
        AttestationHostStub.asked = []
        AttestationHostStub.bundle = try TestFixture.data("nearai_cloudapi_attestation.json", file: #filePath)
        let service = ProvenanceService(session: stubbedSession(), defaults: freshDefaults())

        let ref = ProvenanceService.ImageRef(image: "docker.io/nearaidev/sglang",
                                             digest: ImageProvenanceTests.fixtureDigest)
        let outcome = await service.verify(ref)

        guard case .verified(let repo, _, _, _) = outcome else {
            Issue.record("expected .verified via the fallback repo, got \(outcome)")
            return
        }
        #expect(repo == "https://github.com/nearai/cloud-api")   // whatever the bundle says
        #expect(AttestationHostStub.asked == [
            "/repos/nearai/sglang/attestations/sha256:\(ImageProvenanceTests.fixtureDigest)",
            "/repos/nearai/sglang/attestations/sha256:\(ImageProvenanceTests.fixtureDigest)",
            "/repos/nearai/cvm-compose-files/attestations/sha256:\(ImageProvenanceTests.fixtureDigest)",
        ], "the guess retried once, then the compose repo answered: \(AttestationHostStub.asked)")
    }
}


/// T2 (the maintainer's state-machine sweep, 2026-11-06; also in 1.0.6, audit: LOW, display only): a re-verify that
/// landed on another node and then hit a GitHub rate limit restored the OLD node's provenance — green, with
/// the old node's digests. A transient pass now keeps the last verdict only for the same record.
@Suite("Provenance carry-over is per record", .serialized)
@MainActor
struct ProvenanceCarryOverTests {
    private func session() -> ConfidentialSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RateLimitedGitHub.self]
        let defaults = UserDefaults(suiteName: "carry-over-\(UUID().uuidString)")!
        let s = ConfidentialSession(providers: ProviderStore(inMemory: true),
                                    provenanceService: ProvenanceService(session: URLSession(configuration: config), defaults: defaults))
        s.attestationTask?.cancel()
        return s
    }

    private func settle(_ s: ConfidentialSession) async {
        for _ in 0..<200 where !s.provenanceSettled { try? await Task.sleep(for: .milliseconds(25)) }
    }

    @Test func anInconclusiveRecheckOfAnotherNodeLeavesProvenancePending() async {
        await NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session()
            let old = AttestationRecord.preview
            s.provenanceKey = ConfidentialSession.provenanceKey(for: old)
            s.imageProvenance = .allVerified(verified: [], thirdParty: [])
            var other = AttestationRecord.preview
            other.gpuNodeComposeManifest = "services:\n  vllm:\n    image: nearaidev/other@sha256:" + String(repeating: "c", count: 64) + "\n"
            s.verifyImageProvenance(for: other)
            await settle(s)
            #expect(RateLimitedGitHub.requests > 0, "precondition: the re-check reached the (rate-limited) source")
            #expect(s.imageProvenance == nil, "another node's verdict must not stand in for this one")
        }
    }

    @Test func anInconclusiveRecheckOfTheSameNodeKeepsItsVerdict() async {
        await NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = session()
            let record = AttestationRecord.preview
            s.provenanceKey = ConfidentialSession.provenanceKey(for: record)
            s.imageProvenance = .allVerified(verified: [], thirdParty: [])
            s.verifyImageProvenance(for: record)
            await settle(s)
            #expect(s.imageProvenance == .allVerified(verified: [], thirdParty: []))
        }
    }

    /// T2b, trust-provenance-unchecked (the maintainer 2026-11-06): a rate-limited first pass settles with nothing to
    /// keep. It must not read as checked: the trust screen says GitHub didn't answer. The chip stays "end-to-end
    /// encrypted" (the seal holds) and sending is untouched.
    @MainActor
    @Test func aRateLimitedFirstPassDoesNotReadVerified() async {
        await NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [RateLimitedGitHub.self]
            let defaults = UserDefaults(suiteName: "t2b-\(UUID().uuidString)")!
            let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord(),
                                        provenanceService: ProvenanceService(session: URLSession(configuration: config),
                                                                             defaults: defaults))
            s.attestationTask?.cancel()
            s.attestation = .preview
            s.lastRequestUsedE2EE = true
            s.imageProvenance = .allVerified(verified: [], thirdParty: [])
            #expect(s.attestationState == .ok, "precondition: the baseline record reads verified")

            s.verifyImageProvenance(for: .preview)
            #expect(s.attestationState == .ok, "in flight: provenance is information only and never holds (1.1.2)")
            await settle(s)
            #expect(RateLimitedGitHub.requests > 0, "precondition: the pass reached the (rate-limited) source")
            #expect(s.imageProvenance == nil && s.provenanceSettled, "settled inconclusive, nothing to keep")
            #expect(s.provenanceInconclusive, "the code wasn't checked, and the session knows it")
            #expect(s.attestationState == .ok, "the chip keeps its words")
            s.verifyImageProvenance(for: .preview)
            #expect(!s.provenanceInconclusive, "a new pass starts unanswered, not inconclusive")
        }
    }
}

private final class RateLimitedGitHub: URLProtocol {
    nonisolated(unsafe) static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil,
                                       headerFields: ["Retry-After": "60"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}


/// The model layer's YAML (scope + artifact parse) runs off the main actor, and a result for a record that is
/// no longer current is still dropped.
@Suite("Model-layer parse is off the main actor", .serialized)
@MainActor
struct ModelLayerParseOffMainTests {
    static let yaml = "services:\n  sglang:\n    image: lmsysorg/sglang@sha256:" + String(repeating: "d", count: 64) + "\n"

    /// One machine with two models, each behind its own proxy.
    static let combined = {
        let at = "@sha256:" + String(repeating: "a", count: 64)
        func proxy(_ name: String, _ to: String) -> String { "  \(name):\n    image: nearaidev/vllm-proxy-rs\(at)\n    environment: [OHTTP_ENABLED=true, 'VLLM_BASE_URL=http://\(to):8000']\n" }
        return "services:\n" + proxy("proxy-glm", "glm") + proxy("proxy-whisper", "whisper")
            + "  glm:\n    image: nearaidev/sglang\(at)\n    command: sglang serve --model-path x/y --served-model-name zai-org/GLM-5.1-FP8\n"
            + "  whisper:\n    image: nearaidev/vllm\(at)\n    command: vllm serve openai/whisper-large-v3 --served-model-name openai/whisper-large-v3\n"
    }()

    /// protects: a shared machine's file is cut to the requested model, and the session remembers that it was: the other model's proxy names an
    /// engine that is gone, and without the memory every shared machine would read "couldn't determine" (2026-12-24).
    @Test func theSessionRemembersThatTheFileWasCut() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelLayerStub.self]
        let s = ConfidentialSession(providers: ProviderStore(inMemory: true),
                                    provenanceService: ProvenanceService(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: "layer-cut-\(UUID().uuidString)")!))
        s.attestationTask?.cancel()
        s.verifyImageProvenance(for: record(commit: String(repeating: "c", count: 40), hash: ComposeDigest.sha256Hex(Self.combined), path: "prod/combined.yaml"))
        for _ in 0..<200 where s.modelLayerManifest == nil { try? await Task.sleep(for: .milliseconds(25)) }
        let cut = try #require(s.modelLayerManifest)
        #expect(ActionLogReading.serviceNames(inCompose: cut) == ["proxy-glm", "proxy-whisper", "glm"], "precondition")
        #expect(s.modelLayerIsCut && TrustHero.grouping(s, audit: .shared).exposure.isWhole)
        s.modelLayerManifest = cut
        #expect(!s.modelLayerIsCut && !TrustHero.grouping(s, audit: .shared).exposure.isWhole, "another text is not a cut one until something says so")
    }

    private func record(commit: String, hash: String?, path: String?) -> AttestationRecord {
        var r = AttestationRecord(
            composeHash: "", mrtd: "", osImageHash: "", intelQuote: "",
            composeManifest: nil, gpuArch: nil, gpuNodeComposeHash: nil, modelFileHash: hash,
            signingAddress: nil, gpuSigningAddress: nil, modelEd25519PubKey: nil,
            quoteVerification: nil, gpuQuoteVerification: nil, modelQuoteVerification: nil,
            fetchedAt: Date(), providerID: UUID())
        r.modelComposePath = path
        r.modelComposeCommit = commit
        r.model = "zai-org/GLM-5.1-FP8"
        return r
    }

    @Test func theHelperParsesOffTheMainThread() async {
        let onMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let out = await ConfidentialSession.scopeModelLayer(Self.yaml, model: "zai-org/GLM-5.1-FP8", parse: { yaml, model in
            onMain.withLock { $0 = Thread.isMainThread }
            return ModelArtifact.parse(fromComposeYAML: yaml, servingModel: model)
        })
        #expect(onMain.withLock { $0 } == false, "the parse ran on the main thread")
        #expect(out.scoped == PlaintextExposure.scoped(Self.yaml, toModel: "zai-org/GLM-5.1-FP8"))
        #expect(out.artifact == ModelArtifact.parse(fromComposeYAML: out.scoped, servingModel: "zai-org/GLM-5.1-FP8"))
    }

    @Test func aParseForARecordNoLongerCurrentIsDropped() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelLayerStub.self]
        let defaults = UserDefaults(suiteName: "layer-off-main-\(UUID().uuidString)")!
        let s = ConfidentialSession(providers: ProviderStore(inMemory: true),
                                    provenanceService: ProvenanceService(session: URLSession(configuration: config), defaults: defaults))
        s.attestationTask?.cancel()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let onMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        let gate = DispatchSemaphore(value: 0)
        s.modelLayerParse = { yaml, model in
            onMain.withLock { $0 = Thread.isMainThread }
            entered.withLock { $0 = true }
            gate.wait()
            return ModelArtifact.parse(fromComposeYAML: yaml, servingModel: model)
        }
        let a = record(commit: String(repeating: "a", count: 40), hash: ComposeDigest.sha256Hex(Self.yaml),
                       path: "prod/a.yaml")
        s.verifyImageProvenance(for: a)
        for _ in 0..<200 where !entered.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(entered.withLock { $0 }, "precondition: record A's layer reached the parse")
        #expect(onMain.withLock { $0 } == false, "the parse ran on the main thread")

        let b = record(commit: String(repeating: "b", count: 40), hash: nil, path: nil)
        s.verifyImageProvenance(for: b)
        gate.signal()
        for _ in 0..<200 where !s.provenanceSettled { try? await Task.sleep(for: .milliseconds(25)) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(s.provenanceKey == ConfidentialSession.provenanceKey(for: b))
        #expect(s.modelLayerManifest == nil, "record A's layer was written over record B")
        #expect(s.modelArtifact == nil)
    }
}

/// raw.githubusercontent.com answers the model-layer YAML; everything else is rate-limited.
private final class ModelLayerStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let raw = request.url?.host == "raw.githubusercontent.com"
        let response = HTTPURLResponse(url: request.url!, statusCode: raw ? 200 : 429, httpVersion: nil,
                                       headerFields: raw ? [:] : ["Retry-After": "60"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if raw { client?.urlProtocol(self, didLoad: Data((request.url!.path.hasSuffix("combined.yaml") ? ModelLayerParseOffMainTests.combined : ModelLayerParseOffMainTests.yaml).utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

// MARK: - Every alias row resolves to a real attestation

/// GitHub as the app sees it: each aliased repo serves its saved bundle for one digest; every other URL is a clean 404.
private final class AliasedRepoStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var asked: [String] = []
    nonisolated(unsafe) static var routes: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.github.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.asked.append(path)
        let body = Self.routes[path]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200,
                                       httpVersion: "HTTP/1.1", headerFields: ["X-RateLimit-Remaining": "40"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data("{\"message\":\"Not Found\"}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Audit C5 (1.1.1): `nearaidev/compose-manager-otelcol` read "GitHub 404" because its attestations live on
/// nearai/compose-manager. Fixtures are GitHub's keyless repo-level answers, fetched 2026-11-22.
@Suite("ProvenanceService repo aliases", .serialized)
struct ProvenanceRepoAliasTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let name, digest, repo: String
        var testDescription: String { name }
    }

    /// One row per `ProvenanceService.repoAliases` entry; digests are ones near.ai's fleet ran.
    static let rows: [Row] = [
        Row(name: "compose-manager-otelcol",
            digest: "ac9b349081fc86413c2e25b44558daa14e8b33669f9e50fc0fec92dc77ce768a", repo: "nearai/compose-manager"),
        Row(name: "compose-manager-launcher",
            digest: "69055bd12da3d2f065768a8551e73750f095662212beb4190f3c16859cd7dd9b", repo: "nearai/compose-manager"),
        Row(name: "vllm-proxy-rs",
            digest: "b183677a5d32267539b9b21ec45327a4f3be0a013afeb608c68c4d76e9472e36", repo: "nearai/inference-proxy"),
    ]

    @Test func everyAliasRowHasAFixtureRow() {
        #expect(Dictionary(uniqueKeysWithValues: Self.rows.map { ($0.name, String($0.repo.dropFirst("nearai/".count))) })
                == ProvenanceService.repoAliases)
    }

    @Test(arguments: rows)
    func theAliasedRepoIsAskedAndItsAttestationVerifies(_ row: Row) async throws {
        let path = "/repos/\(row.repo)/attestations/sha256:\(row.digest)"
        AliasedRepoStub.asked = []
        AliasedRepoStub.routes = [path: try TestFixture.data("github_attestation_\(row.name).json", file: #filePath)]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AliasedRepoStub.self]
        let suite = "alias-\(UUID().uuidString)"
        let service = ProvenanceService(session: URLSession(configuration: config), defaults: UserDefaults(suiteName: suite)!)

        let outcome = await service.verify(.init(image: "docker.io/nearaidev/\(row.name)", digest: row.digest))

        #expect(AliasedRepoStub.asked.first == path, "asked \(AliasedRepoStub.asked)")
        guard case .verified(let repo, let identity, _, _) = outcome else {
            Issue.record("expected .verified for \(row.name), got \(outcome)")
            return
        }
        #expect(repo == "https://github.com/\(row.repo)")
        #expect(identity.hasPrefix("https://github.com/\(row.repo)/.github/workflows/"))
    }
}
