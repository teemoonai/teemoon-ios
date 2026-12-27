import Foundation
import Testing

@testable import SigstoreBundleVerification

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

@Suite struct VerifierTests {
    @Test func sharedCasesGiveTheSharedReasons() throws {
        let predicateIsWrong: Set = [
            "verify-statement-type", "verify-predicate-unknown", "verify-predicate-another-workflow", "verify-predicate-another-repository",
            "verify-predicate-another-commit", "verify-predicate-another-source",
        ]
        let cases = try Fixtures.json("verifier-fixtures/high-level/cases/provenance.json")["cases"] as! [[String: Any]]
        var verifiers: [String: Verifier] = [:]
        var accepted = 0, refused = 0, reasons: Set<BundleRefusal> = [], wrongPredicates: Set<String> = []
        for c in cases where c["call"] as? String == "verify" {
            let id = c["id"] as! String, expect = c["expect"] as! [String: Any]
            if expect["code"] as? String == "input.invalid" { continue }
            let path = c["trusted_root"] as? String ?? Fixtures.recorded + "trusted-root.json"
            if verifiers[path] == nil { verifiers[path] = try Fixtures.verifier(path) }
            let bundles = (c["bundles"] as? [String] ?? []).map(Fixtures.data) + (c["bundle_text"] as? [String] ?? []).map { Data($0.utf8) }
            let digest = Fixtures.bytes(String((c["digest"] as! String).dropFirst(7)).lowercased())
            let policy = Fixtures.policy(c["policy"] as! [String: Any])
            var last: BundleRefusal?
            var verified: VerifiedBundle?
            for bundle in bundles where verified == nil {
                do { verified = try verifiers[path]!.verify(bundle, sha256Digest: digest, policy: policy) } catch { last = error }
            }
            if predicateIsWrong.contains(id) {
                #expect(verified != nil && c["sigstore"] as? String == "source_mismatch", "\(id)")
                wrongPredicates.insert(id)
            } else if let ok = expect["ok"] as? [String: String] {
                accepted += 1
                let v = try #require(verified, "\(id): \(String(describing: last))")
                #expect([v.certificateIdentity, v.issuer, v.source?.ref, v.source?.commit] == [ok["certificate_identity"], ok["issuer"], ok["ref"], ok["commit"]], "\(id)")
                let statement = try JSONSerialization.jsonObject(with: v.statement ?? Data()) as! [String: Any]
                #expect(statement["predicateType"] as? String == ok["predicate_type"], "\(id)")
            } else {
                refused += 1
                #expect(verified == nil && last?.rawValue == c["sigstore"] as? String, "\(id): \(String(describing: last))")
                if let last { reasons.insert(last) }
            }
        }
        #expect(accepted >= 13 && refused >= 83 && wrongPredicates == predicateIsWrong, "\(accepted) accepted, \(refused) refused")
        #expect(reasons == Set(BundleRefusal.allCases).subtracting([.trustedRootInvalid]), "a reason no case shows")
    }

    @Test func recordedAttestationsVerify() throws {
        let verifier = try Fixtures.verifier(Fixtures.recorded + "trusted-root.json")
        let fixtures = try Fixtures.json(Fixtures.made + "upstream-fixtures.json")["fixtures"] as! [[String: Any]]
        #expect(fixtures.count == 2)
        for fixture in fixtures {
            let bundle = Fixtures.data(Fixtures.recorded + (fixture["file"] as! String)), digest = Fixtures.bytes(String((fixture["digest"] as! String).dropFirst(7)))
            var asked = fixture["policy"] as! [String: Any]
            let policy = Fixtures.policy(asked), expected = fixture["verified"] as! [String: String]
            let verified = try verifier.verify(bundle, sha256Digest: digest, policy: policy)
            #expect([verified.source?.ref, verified.source?.commit, verified.certificateIdentity] == [expected["ref"], expected["commit"], expected["certificate_identity"]])
            asked["commit"] = String(repeating: "0", count: 40)
            let other = Fixtures.policy(asked)
            #expect(refusal { try verifier.verify(bundle, sha256Digest: digest, policy: other) } == .sourceMismatch)
            #expect(refusal { try verifier.verify(bundle, sha256Digest: Data(count: 32), policy: policy) } == .subjectMismatch)
            #expect(refusal { try Fixtures.verifier().verify(bundle, sha256Digest: digest, policy: policy) } == .logUnknown, "under another root")
        }
    }

    @Test func everyPartOfThePolicyIsCompared() throws {
        let verifier = try Fixtures.verifier()
        struct Asked {
            var repository = "example/app", workflow = ".github/workflows/release.yml", issuer = VerificationPolicy.gitHubActionsIssuer
            var signerIdentity: String?, ref: String?, commit: String?
        }
        func answer(_ change: (inout Asked) -> Void) -> BundleRefusal? {
            var a = Asked()
            change(&a)
            let policy = VerificationPolicy.gitHubWorkflow(
                repository: a.repository, workflow: a.workflow, ref: a.ref, commit: a.commit, signerIdentity: a.signerIdentity, issuer: a.issuer)
            return refusal { try verifier.verify(Fixtures.good, sha256Digest: Fixtures.digest, policy: policy) }
        }
        let identity = Fixtures.identity
        #expect(answer { _ in } == nil)
        #expect(answer { $0.ref = "refs/tags/v1.2.3"; $0.commit = "0123456789ABCDEF0123456789abcdef01234567"; $0.signerIdentity = identity } == nil)
        for text in ["", "example", "example/ap", "example/app/", "example/other", "Example/app"] {
            #expect(answer { $0.repository = text } == .identityMismatch, "repository \(text)")
            #expect(answer { $0.repository = text; $0.signerIdentity = identity } == .sourceMismatch, "repository \(text), with the signer's identity")
        }
        #expect(answer { $0.repository = "example"; $0.workflow = "app/.github/workflows/release.yml" } == .sourceMismatch)
        for text in ["", "release.yml", ".github/workflows/release.ym", ".github/workflows/release.yml@refs/tags/v1.2.3"] {
            #expect(answer { $0.workflow = text } == .identityMismatch, "workflow \(text)")
        }
        for text in ["", "https://token.actions.githubusercontent.com/", "https://accounts.example.test"] { #expect(answer { $0.issuer = text } == .identityMismatch, "issuer \(text)") }
        for text in ["", "https://github.com/example/app/.github/workflows/release.yml@refs/tags/v1.2.4", String(identity.dropLast())] {
            #expect(answer { $0.signerIdentity = text } == .identityMismatch, "signer \(text)")
        }
        for text in ["", "refs/tags/v1.2", "v1.2.3", "refs/heads/main"] { #expect(answer { $0.ref = text } == .sourceMismatch, "ref \(text)") }
        for text in ["", "0123456", String(repeating: "0", count: 40)] { #expect(answer { $0.commit = text } == .sourceMismatch, "commit \(text)") }
    }

    @Test func anySignerIsAskedForByExactIdentityAndIssuer() throws {
        let gitHub = VerificationPolicy.gitHubActionsIssuer
        let gitLab = "https://gitlab.example.test/group/app//.gitlab-ci.yml@refs/heads/main", gitLabIssuer = "https://gitlab.example.test"
        for (root, file, identity, issuer) in [
            (Fixtures.made + "trusted-root.json", Fixtures.made + "good.bundle.json", Fixtures.identity, gitHub),
            (Fixtures.made + "trusted-root.json", Fixtures.made + "wrong-issuer.bundle.json", Fixtures.identity, "https://accounts.example.test"),
            ("signers/trusted-root.json", "signers/other-signer.bundle.json", gitLab, gitLabIssuer),
        ] {
            let verifier = try Fixtures.verifier(root), bundle = try SigstoreBundle(json: Fixtures.data(file))
            func answer(_ identity: String, _ issuer: String) -> BundleRefusal? {
                refusal { try verifier.verify(bundle, sha256Digest: Fixtures.digest, policy: VerificationPolicy(identity: identity, issuer: issuer)) }
            }
            let verified = try verifier.verify(bundle, sha256Digest: Fixtures.digest, policy: VerificationPolicy(identity: identity, issuer: issuer))
            #expect(verified.certificateIdentity == identity && verified.issuer == issuer, "\(file)")
            let wrongIdentities = [
                "", "https://github.com/attacker/app/.github/workflows/x.yml@refs/heads/main", String(identity.dropLast()), String(identity.prefix(1)), String(identity.dropFirst()), identity + "0", identity + " ",
                identity + "\n", identity + "\0", identity.uppercased(), "H" + identity.dropFirst(), identity.replacingOccurrences(of: "example", with: "Example"), "*", ".*", issuer,
            ]
            for wrong in wrongIdentities { #expect(answer(wrong, issuer) == .identityMismatch, "\(file): identity \(wrong)") }
            for wrong in ["", "https://accounts.google.com", String(issuer.dropLast()), issuer + "/", issuer.uppercased(), "H" + issuer.dropFirst(), "*", ".*", identity] {
                #expect(answer(identity, wrong) == .identityMismatch, "\(file): issuer \(wrong)")
            }
            #expect(answer("", "") == .identityMismatch && answer(issuer, identity) == .identityMismatch, "\(file)")
        }
        let nameless = Fixtures.data("signers/empty-issuer-signer.bundle.json"), verifier = try Fixtures.verifier("signers/trusted-root.json")
        #expect(refusal { try verifier.verify(nameless, sha256Digest: Fixtures.digest, policy: VerificationPolicy(identity: Fixtures.identity, issuer: "")) } == .identityMismatch)
    }

    @Test func onlyTheFirstOfTwoNamesIsTheSigner() throws {
        let bundle = Fixtures.data(Fixtures.made + "identity-not-first-uri.bundle.json"), verifier = try Fixtures.verifier()
        let first = "https://github.com/attacker/app/.github/workflows/x.yml@refs/heads/main"
        func answer(_ policy: VerificationPolicy) -> BundleRefusal? { refusal { try verifier.verify(bundle, sha256Digest: Fixtures.digest, policy: policy) } }
        #expect(answer(VerificationPolicy(identity: first, issuer: VerificationPolicy.gitHubActionsIssuer)) == nil)
        #expect(answer(VerificationPolicy(identity: Fixtures.identity, issuer: VerificationPolicy.gitHubActionsIssuer)) == .identityMismatch)
        #expect(answer(Fixtures.policy) == .identityMismatch)
    }

    @Test func theSourceIsTheCertificatesAndOnlyTheGitHubPolicyComparesIt() throws {
        let verifier = try Fixtures.verifier()
        for policy in [Fixtures.policy, VerificationPolicy(identity: Fixtures.identity, issuer: VerificationPolicy.gitHubActionsIssuer)] {
            let source = try #require(try verifier.verify(Fixtures.good, sha256Digest: Fixtures.digest, policy: policy).source)
            #expect([source.repository, source.ref, source.commit] == ["https://github.com/example/app", "refs/tags/v1.2.3", String(repeating: "0123456789abcdef", count: 2) + "01234567"])
        }
        let other = Fixtures.data(Fixtures.made + "wrong-repository.bundle.json")
        let signer = try #require(try Fixtures.names(other).first)
        let issuer = VerificationPolicy.gitHubActionsIssuer
        let source = try verifier.verify(other, sha256Digest: Fixtures.digest, policy: VerificationPolicy(identity: signer, issuer: issuer)).source
        #expect(source != nil && source?.repository != "https://github.com/example/app")
        #expect(refusal { try verifier.verify(other, sha256Digest: Fixtures.digest, policy: .gitHubWorkflow(repository: "example/app", workflow: "w", signerIdentity: signer)) } == .sourceMismatch)
        let elsewhere = try Fixtures.verifier("signers/trusted-root.json"), bundle = Fixtures.data("signers/other-signer.bundle.json")
        let name = "https://gitlab.example.test/group/app//.gitlab-ci.yml@refs/heads/main", gitLab = "https://gitlab.example.test"
        #expect(try elsewhere.verify(bundle, sha256Digest: Fixtures.digest, policy: VerificationPolicy(identity: name, issuer: gitLab)).source == nil)
        #expect(refusal { try elsewhere.verify(bundle, sha256Digest: Fixtures.digest, policy: .gitHubWorkflow(repository: "a/b", workflow: "w", signerIdentity: name, issuer: gitLab)) } == .sourceMismatch)
    }

    @Test func aBundleIsRefusedWhenItIsRead() throws {
        for (file, reason) in [
            ("signers/email-signer.bundle.json", BundleRefusal.certificateInvalid), (Fixtures.made + "unknown-field.bundle.json", .bundleInvalid), (Fixtures.made + "media-type-twice.bundle.json", .bundleInvalid),
            (Fixtures.made + "unsupported-rfc3161-timestamp.bundle.json", .bundleUnsupported), (Fixtures.made + "two-signatures.bundle.json", .signatureInvalid),
        ] {
            #expect(throws: reason, "\(file)") { try SigstoreBundle(json: Fixtures.data(file)) }
        }
        for text in ["", "{}", "[]", "not a bundle"] { #expect(throws: BundleRefusal.bundleInvalid) { try SigstoreBundle(json: Data(text.utf8)) } }
        _ = try SigstoreBundle(json: Fixtures.data(Fixtures.made + "unknown-log.bundle.json"))
    }

    @Test func aDigestIsThirtyTwoBytes() throws {
        let verifier = try Fixtures.verifier()
        for digest in [Data(), Fixtures.digest.dropLast(), Fixtures.digest + [0], Data(count: 32)] {
            #expect(refusal { try verifier.verify(Fixtures.good, sha256Digest: digest, policy: Fixtures.policy) } == .subjectMismatch, "\(digest.count) bytes")
        }
        let stranger = Fixtures.data(Fixtures.made + "unknown-log.bundle.json")
        for digest in [Data(), Fixtures.digest.dropLast(), Fixtures.digest + [0]] {
            #expect(refusal { try verifier.verify(stranger, sha256Digest: digest, policy: Fixtures.policy) } == .subjectMismatch, "\(digest.count) bytes")
        }
        #expect(refusal { try verifier.verify(stranger, sha256Digest: Fixtures.digest, policy: Fixtures.policy) } == .logUnknown)
        #expect(refusal { try verifier.verify(([0] + Fixtures.good).dropFirst(), sha256Digest: ([0] + Fixtures.digest).dropFirst(), policy: Fixtures.policy) } == nil)
    }

    @Test func aVerifierThatRequiresTheLogsTimeRefusesAnAuthoritys() throws {
        let policy = VerificationPolicy(identity: Fixtures.identity, issuer: VerificationPolicy.gitHubActionsIssuer)
        let dated = Fixtures.data(Fixtures.dated + "good.bundle.json")
        let root = try Fixtures.verifier(Fixtures.dated + "trusted-root.json").trustedRoot
        #expect(refusal { try Verifier(trustedRoot: root).verify(dated, sha256Digest: Fixtures.digest, policy: policy) } == nil)
        #expect(refusal { try Verifier(trustedRoot: root, requiresLogTime: true).verify(dated, sha256Digest: Fixtures.digest, policy: policy) } == .bundleUnsupported)
        let logged = try Verifier(trustedRoot: Fixtures.verifier().trustedRoot, requiresLogTime: true)
        #expect(refusal { try logged.verify(Fixtures.good, sha256Digest: Fixtures.digest, policy: policy) } == nil)
    }

    @Test func aWitnessWithoutANameSpoilsTheCheckpoint() throws {
        let verifier = try Fixtures.verifier(Fixtures.dated + "trusted-root.json")
        let policy = VerificationPolicy(identity: Fixtures.identity, issuer: VerificationPolicy.gitHubActionsIssuer)
        let named = String(decoding: Fixtures.data(Fixtures.dated + "good-witness.bundle.json"), as: UTF8.self)
        let nameless = named.replacingOccurrences(of: "witness.test/w1 ", with: " ")
        #expect(refusal { try verifier.verify(Data(named.utf8), sha256Digest: Fixtures.digest, policy: policy) } == nil)
        #expect(nameless != named)
        #expect(refusal { try verifier.verify(Data(nameless.utf8), sha256Digest: Fixtures.digest, policy: policy) } == .inclusionProofInvalid)
    }

    @Test func aTrustedRootIsReadStrictly() throws {
        let good = String(decoding: Fixtures.data(Fixtures.made + "trusted-root.json"), as: UTF8.self)
        let surprise = try #require(good.range(of: "\"tlogs\"")).lowerBound
        for text in ["", "{}", "[]", good + "x", good.replacingOccurrences(of: "version=0.1", with: "version=0.2"), String(good[..<surprise]) + "\"surprise\": 1, " + String(good[surprise...])] {
            #expect(throws: BundleRefusal.trustedRootInvalid) { try TrustedRoot(json: Data(text.utf8)) }
        }
    }
}

@Suite struct SharedCasesTests {
    @Test func everyCaseGetsTheSharedAnswerAndReason() throws {
        let cases = try Fixtures.json("verifier-fixtures/high-level/cases/sigstore.json")["cases"] as! [[String: Any]]
        #expect(cases.count >= 177)
        func canonical(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: .sortedKeys) }
        var verifiers: [String: Verifier] = [:], results: [[String: Any]] = []
        for c in cases {
            let id = c["id"] as! String, path = c["trusted_root"] as! String
            if verifiers[path] == nil { verifiers[path] = try Fixtures.verifier(path) }
            let verifier = verifiers[path]!, file = c["bundle"] as! String
            let json = file.isEmpty ? Data((c["bundle_text"] as! String).utf8) : Fixtures.data(file)
            let policy = VerificationPolicy(identity: c["identity"] as! String, issuer: c["issuer"] as! String)
            var result: [String: Any], reason: String?
            do throws(BundleRefusal) {
                let bundle = try SigstoreBundle(json: json), verified: VerifiedBundle
                if let artifact = c["artifact"] as? String {
                    verified = try verifier.verify(bundle, artifact: Data(artifact.utf8), policy: policy)
                } else {
                    verified = try verifier.verify(bundle, sha256Digest: Fixtures.bytes(c["sha256"] as! String), policy: policy)
                }
                let content = verified.statement == nil ? "artifact_signature" : "statement"
                result = ["ok": ["content": content, "identity": verified.certificateIdentity, "issuer": verified.issuer]]
            } catch {
                result = ["refused": true]
                reason = error.rawValue
            }
            #expect(reason == c["refusal"] as? String, "\(id): \(reason ?? "accepted")")
            #expect(try canonical(result) == canonical(c["expect"]!), "\(id): \(result)")
            result["id"] = id
            results.append(result)
        }
        guard let out = ProcessInfo.processInfo.environment["CROSS_CHECK_HIGH_LEVEL_OUT"] else { return }
        let folder = URL(fileURLWithPath: out).appendingPathComponent("swift")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["name": "sigstore", "results": results], options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appendingPathComponent("sigstore.json"))
    }

    @Test func theFileAndItsDigestAskTheSame() throws {
        let verifier = try Fixtures.verifier("verifier-fixtures/derived/sigstore/trusted-root.json"), file = Data("a file somebody signed\n".utf8)
        let bundle = try SigstoreBundle(json: Fixtures.data("verifier-fixtures/derived/sigstore/good.bundle.json"))
        let policy = VerificationPolicy(identity: Fixtures.identity, issuer: VerificationPolicy.gitHubActionsIssuer)
        let verified = try verifier.verify(bundle, artifact: file, policy: policy)
        #expect(verified.statement == nil && verified.source?.ref == "refs/tags/v1.2.3")
        _ = try verifier.verify(bundle, artifact: ([0] + file).dropFirst(), policy: .gitHubWorkflow(repository: "example/app", workflow: ".github/workflows/release.yml"))
        for at in file.indices {
            var changed = file
            changed[at] ^= 1
            #expect(refusal { try verifier.verify(bundle, artifact: changed, policy: policy) } == .subjectMismatch, "byte \(at)")
        }
    }
}

@Suite struct ReaderTests {
    @Test func strictJSONHoldsSixtyFourLevelsAndNotOneMore() {
        #expect(StrictJSON.maxDepth == 64)
        func nested(_ open: String, _ inner: String, _ close: String, _ depth: Int) -> [UInt8] {
            Array((String(repeating: open, count: depth - 1) + inner + String(repeating: close, count: depth - 1)).utf8)
        }
        for (open, close) in [("[", "]"), ("{\"a\":", "}")] {
            for inner in ["[]", "{}", "[1]", "{\"a\":\"x\"}"] {
                #expect(StrictJSON.parse(nested(open, inner, close, 64)) != nil, "64 levels of \(open) around \(inner)")
                #expect(StrictJSON.parse(nested(open, inner, close, 65)) == nil, "65 levels of \(open) around \(inner)")
            }
        }
    }

    @Test func aRefBeginsWithRefsAndACommitIsFortyHexDigits() throws {
        let commit = String(repeating: "0123456789abcdef", count: 2) + "01234567"
        func source(_ ref: String?, _ commit: String?, repository: String? = "https://github.com/example/app") -> VerifiedBundle.Source? {
            VerifiedBundle.Source(repository: repository, ref: ref, commit: commit)
        }
        let good = try #require(source("refs/tags/v1.2.3", commit.uppercased()))
        #expect(good.ref == "refs/tags/v1.2.3" && good.commit == commit)
        #expect(source(nil, commit) == nil)
        for ref in ["", "refs", "ref/tags/v1.2.3", "Refs/tags/v1.2.3", "v1.2.3", " refs/tags/v1.2.3"] { #expect(source(ref, commit) == nil, "ref \(ref)") }
        let odd: [String] = ["", "\(commit.dropLast())", "\(commit.dropLast(2))", "\(commit)89", "\(commit)\n", "\(commit.dropLast())g", "0x\(commit.dropLast(2))", "\(commit)\(commit.prefix(24))"]
        #expect(source("refs/tags/v1.2.3", nil) == nil)
        for other in odd {
            #expect(source("refs/tags/v1.2.3", other) == nil, "commit \(other)")
        }
        #expect(source("refs/tags/v1.2.3", commit, repository: nil) == nil)
    }

    @Test func ecdsaSignaturesAreStrictDER() throws {
        let parsed = try BundleVerifier.parse([UInt8](Fixtures.good))
        let key = parsed.certificate.key
        guard case .statement(let payload) = parsed.signed else { throw BundleRefusal.bundleInvalid }
        let message = BundleVerifier.pae("application/vnd.in-toto+json", payload)
        let signature = parsed.signature
        #expect(ECDSA.verify(key, message: message, signature: signature))
        let content = Array(signature[2...])
        try #require(signature[0] == 0x30 && Int(signature[1]) == content.count && content[0] == 2, "the fixture's signature is not in the short form")
        let r = Array(content[2..<(2 + Int(content[1]))])
        let rest = Array(content[(2 + Int(content[1]))...])
        let other = try BundleVerifier.parse([UInt8](Fixtures.data(Fixtures.made + "good-slsa-v02.bundle.json"))).signature
        let variants: [(String, [UInt8])] = [
            ("a byte after the sequence", signature + [0]),
            ("a third element in the sequence", [0x30, UInt8(content.count + 3)] + content + [2, 1, 0]),
            ("a zero in front of r", [0x30, UInt8(content.count + 1), 2, UInt8(r.count + 1), 0] + r + rest),
            ("the length in its long form", [0x30, 0x81, UInt8(content.count)] + content),
            ("r without its sign byte, or cut", [0x30, UInt8(content.count - 1), 2, UInt8(r.count - 1)] + r.dropFirst() + rest),
            ("nothing", []), ("another message's", other),
        ]
        for (name, candidate) in variants { #expect(!ECDSA.verify(key, message: message, signature: candidate), "\(name)") }
        #expect(!ECDSA.verify(key, message: message + [0], signature: signature), "another message")
    }

    @Test func anUnknownMemberIsRefusedAtEveryLevelOfABundle() throws {
        let good = String(decoding: [UInt8](Fixtures.good), as: UTF8.self)
        for name in ["mediaType", "payloadType", "sig", "certificate", "rawBytes", "canonicalizedBody", "signedEntryTimestamp", "treeSize", "envelope", "kind", "keyId"] {
            let at = try #require(good.range(of: "\"\(name)\":"), "\(name)")
            let bundle = good.replacingCharacters(in: at, with: "\"surprise\": 1, \"\(name)\":")
            #expect(throws: BundleRefusal.bundleInvalid, "beside \(name)") { try BundleVerifier.parse(Array(bundle.utf8)) }
        }
    }

    @Test func hostileTimesAreRefusals() throws {
        let good = String(decoding: Fixtures.good, as: UTF8.self)
        for time in ["9223372036", "9223372037", "10000000000", "999999999999999999"] {
            let bundle = good.replacingOccurrences(of: "\"integratedTime\": \"1783918860\"", with: "\"integratedTime\": \"\(time)\"")
            try #require(bundle != good)
            #expect(throws: BundleRefusal.logEntryInvalid, "\(time)") { try Fixtures.verifier().verify(Data(bundle.utf8), sha256Digest: Fixtures.digest, policy: Fixtures.policy) }
        }
        let der = try BundleVerifier.parse([UInt8](Fixtures.good)).certificate.der
        let at = try #require((0..<der.count - 1).first { der[$0] == 0x17 && der[$0 + 1] == 0x0d })
        #expect(SigstoreCertificate(der: der) != nil)
        for text in ["ZZ0101000000Z", "26071305000ZZ", "2607130500000", "+60713050000Z", "26 713050000Z"] {
            var patched = der
            patched.replaceSubrange((at + 2)..<(at + 15), with: Array(text.utf8))
            #expect(SigstoreCertificate(der: patched) == nil, "\(text)")
        }
    }

    @Test func aCertificateIsStrictDERThroughout() throws {
        let der = try BundleVerifier.parse([UInt8](Fixtures.good)).certificate.der
        try #require(der[0] == 0x30 && der[1] == 0x82)
        let length = Array(der[2..<4]), content = Array(der[4...])
        let name = try #require((0..<der.count - 5).first { Array(der[$0..<($0 + 5)]) == [0x06, 0x03, 0x55, 0x04, 0x0a] })
        var overrun = der
        overrun[name + 1] = 0x7f
        for (what, bytes) in [
            ("nothing", []), ("cut short", der.dropLast()), ("a byte after it", der + [0]), ("a length with a zero in front", [0x30, 0x83, 0] + length + content),
            ("an indefinite length", [0x30, 0x80] + content + [0, 0]), ("a primitive sequence", [0x10] + der.dropFirst()), ("a tag of two octets", [0x3f, 0x10] + der.dropFirst()),
            ("a length past the end inside a name", overrun),
        ] as [(String, [UInt8])] {
            #expect(SigstoreCertificate(der: bytes) == nil, "\(what)")
        }
        func list(_ content: [UInt8]) -> [UInt8] { content.count < 0x80 ? [0x30, UInt8(content.count)] + content : [0x30, 0x81, UInt8(content.count)] + content }
        func nested(_ depth: Int) -> [UInt8] { (1..<depth).reduce([5, 0]) { inner, _ in list(inner) } }
        #expect(DERReader.single(nested(50), 0x30) != nil && DERReader.single(nested(51), 0x30) == nil)
        for tag in [[0x9f, 0x01], [0x9f, 0x21], [0x1f, 0x21], [0xbf, 0x21], [0x5f, 0x81, 0]] as [[UInt8]] { #expect(DERReader.single(tag + [0], tag[0]) == nil && DERReader.single(list(tag + [0]), 0x30) == nil) }
        #expect(DERReader.single([4, 1, 7], 4)?.content == [7] && DERReader.single([4, 1, 7], 0x0c) == nil)
        #expect(DERReader.single([0xa0, 3, 2, 1, 2], 0xa0)?.only(2)?.content == [2])
        for more: [UInt8] in [[0xa0, 0], [0xa0, 6, 2, 1, 2, 2, 1, 2], [0xa0, 3, 4, 1, 2]] { #expect(try #require(DERReader.single(more, 0xa0)).only(2) == nil) }
    }

    @Test func aPEMCertificateIsOneBlock() {
        let der = [UInt8](0..<100), base64 = Data(der).base64EncodedString()
        let first = String(base64.prefix(64)), rest = String(base64.dropFirst(64))
        let begin = "-----BEGIN CERTIFICATE-----\n", end = "\n-----END CERTIFICATE-----"
        func read(_ text: String) -> [UInt8]? { PEM.certificate(Array(text.utf8)) }
        let good = "\(begin)\(first)\n\(rest)\(end)"
        for text: String in [good, "\(good)\n", "\(begin)\(base64)\(end)"] { #expect(read(text) == der, "\(text)") }
        let bad: [String] = [
            "", begin, "\(begin)\(end)", "\n\(good)", "x\(good)", "\(good)\n\n", "\(good)x", "\(good)\n\(good)", "\(begin)\(base64)-----END CERTIFICATE-----",
            good.replacingOccurrences(of: "BEGIN CERTIFICATE", with: "BEGIN CERTIFICATF"), good.replacingOccurrences(of: "END CERTIFICATE", with: "END CERTIFICATF"),
            "-----BEGIN CERTIFICATE-----\(base64)\(end)", "\(begin)\(first)$\(rest)\(end)", "\(begin)\(first)\r\n\(rest)\(end)", "\(begin)\(first) \(rest)\(end)", "\(begin)a: b\n\n\(base64)\(end)",
        ]
        for text in bad { #expect(read(text) == nil, "\(text)") }
    }

    @Test func aTextIsReadOnceForEveryLevel() {
        let read = Counter()
        func parse(_ text: String) -> JSONValue? { GoJSON.$onRead.withValue({ read.add($0) }) { StrictJSON.parse(Array(text.utf8)) } }
        for text in [String(repeating: "[", count: 64) + String(repeating: "]", count: 64), "[" + String(repeating: "[[[[[[1]]]]]],", count: 1000) + "{\"a\":{\"a\":[{\"b\":1}]}}]"] {
            read.reset()
            #expect(parse(text) != nil)
            #expect(read.total == text.utf8.count)
        }
        for text in [
            #"{"a":1,"a":1}"#, #"{"a":1,"\u0061":2}"#, #"[[{"b":[{"a":1,"c":{},"a":[]}]}]]"#, String(repeating: "[", count: 65) + String(repeating: "]", count: 65),
            String(repeating: #"{"a":"#, count: 64) + "{}" + String(repeating: "}", count: 64), "[1", "",
        ] { #expect(parse(text) == nil, "\(text)") }
        #expect(StrictJSON.parse([0x22, 0xff, 0x22]) == nil && StrictJSON.parse([0x7b, 0x22, 0xc0, 0x80, 0x22, 0x3a, 0x31, 0x7d]) == nil)
        #expect(parse("{\"\u{e9}\":1,\"e\u{301}\":2}")?.objectOrNil?.fields.count == 2)
    }

    @Test func aLogsNameIsTheHostOfItsURL() {
        for url in ["https://log.test", "https://log.test/", "https://log.test:8443/a/b", "http://log.test"] { #expect(BundleVerifier.host(of: url) == "log.test", "\(url)") }
        for url in ["", "log.test", "https://", "https:///a", "https://:8443", "https://log+x.test", "https://a@log.test", "https://a:b@log.test", "https://log.test?a", "https://log.test#a", "https://l%6fg.test", "https://log test"] {
            #expect(BundleVerifier.host(of: url) == nil, "\(url)")
        }
    }

    @Test func aTimestampStatesItsTimeOnlyWhenItIsOne() throws {
        let doc = try Fixtures.json("verifier-fixtures/derived/sigstore/good-timestamp.bundle.json")["verificationMaterial"] as! [String: Any]
        let text = ((doc["timestampVerificationData"] as! [String: Any])["rfc3161Timestamps"] as! [[String: String]])[0]["signedTimestamp"]!
        let response = [UInt8](try #require(Data(base64Encoded: text)))
        let time = (doc["tlogEntries"] as! [[String: Any]])[0]["integratedTime"] as! String
        #expect(TimestampResponse.stated(response).map(String.init) == time)
        #expect(TimestampResponse.stated([]) == nil && TimestampResponse.stated(response + [0]) == nil && TimestampResponse.stated(response.dropLast()) == nil)
        for (what, bytes, to) in [
            ("signed data", [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02], [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x03]),
            ("TSTInfo", [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x10, 0x01, 0x04], [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x10, 0x01, 0x05]),
            ("the time", [0x18, 0x0f, 0x32, 0x30], [0x17, 0x0f, 0x32, 0x30]),
        ] as [(String, [UInt8], [UInt8])] {
            let at = try #require((0..<(response.count - bytes.count)).first { Array(response[$0..<($0 + bytes.count)]) == bytes }, "\(what)")
            #expect(TimestampResponse.stated(Array(response[..<at]) + to + response[(at + bytes.count)...]) == nil, "\(what)")
        }
    }

    @Test func aLoggedHashSaysItIsSHA256() throws {
        for file in [Fixtures.made, "verifier-fixtures/derived/sigstore/"].map({ $0 + "good.bundle.json" }) {
            let parsed = try BundleVerifier.parse([UInt8](Fixtures.data(file)))
            func check(_ body: String) throws { try Rekor.verifyBody(Array(body.utf8), signed: parsed.signed, signature: parsed.signature, certificateDER: parsed.certificate.der) }
            let body = String(decoding: parsed.entry.body, as: UTF8.self)
            try check(body)
            var from = body.startIndex, changed = 0
            while let at = body.range(of: "sha256", range: from..<body.endIndex) {
                #expect(throws: BundleRefusal.logEntryInvalid, "\(file)") { try check(body.replacingCharacters(in: at, with: "sha512")) }
                (from, changed) = (at.upperBound, changed + 1)
            }
            #expect(changed >= 1)
        }
    }

    @Test func aBundleAndARootAreAMebibyteAtMost() throws {
        func padded(_ data: Data, _ size: Int) -> Data { data + Data(repeating: 0x20, count: size - data.count) }
        let root = Fixtures.data(Fixtures.made + "trusted-root.json")
        _ = try SigstoreBundle(json: padded(Fixtures.good, 1 << 20))
        _ = try TrustedRoot(json: padded(root, 1 << 20))
        #expect(throws: BundleRefusal.bundleInvalid) { try SigstoreBundle(json: padded(Fixtures.good, (1 << 20) + 1)) }
        #expect(throws: BundleRefusal.trustedRootInvalid) { try TrustedRoot(json: padded(root, (1 << 20) + 1)) }
    }
}

extension TimestampResponse {
    fileprivate static func stated(_ response: [UInt8]) -> Int64? { TimestampResponse(response)?.statedTime }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var sum = 0
    var total: Int { lock.withLock { sum } }
    func add(_ n: Int) { lock.withLock { sum += n } }
    func reset() { lock.withLock { sum = 0 } }
}

@Suite struct PlatformCryptoTests {
    struct Vector: Decodable, Sendable, CustomTestStringConvertible {
        let id, op, hash, key, message, signature: String
        let go: Bool
        var testDescription: String { id }
        var answer: Bool {
            func bytes(_ hex: String) -> [UInt8] { Hex.decodePlain(hex)! }
            let message = bytes(message), signature = bytes(signature)
            if op == "ed25519" { return TrustedRootData.LogKey.ed25519(bytes(key)).verifies(signature, message) }
            guard let key = ECDSA.publicKey(spki: bytes(key)) else { return false }
            return switch (op, hash) {
            case ("key", _): true
            case ("digest", _): ECDSA.verify(key, sha256Digest: message, signature: signature)
            case (_, "sha256"): ECDSA.verify(key, digest: SHA256.hash(data: message), signature: signature)
            case (_, "sha384"): ECDSA.verify(key, digest: SHA384.hash(data: message), signature: signature)
            default: ECDSA.verify(key, digest: SHA512.hash(data: message), signature: signature)
            }
        }
    }

    static let vectors: [Vector] = {
        do { return try JSONDecoder().decode([Vector].self, from: Fixtures.data("platform-crypto/vectors.json")) } catch { fatalError("vectors.json: \(error)") }
    }()

    static let refusedByCryptoKit: Set<String> = [
        "ed25519/key-of-identity-sign-bit/zero-s-identity-r", "ed25519/key-of-identity-sign-bit/zero-s-identity-r-and-it-holds",
        "ed25519/key-of-identity-not-reduced/zero-s-identity-r", "ed25519/key-of-identity-not-reduced/zero-s-identity-r-and-it-holds",
        "ed25519/key-of-order-4-not-reduced/zero-s-identity-r", "ed25519/key-of-order-4-not-reduced/zero-s-identity-r-and-it-holds",
    ]

    @Test func everyKeyAndSignatureGetsTheSharedAnswer() {
        #expect(Self.vectors.count == 231)
        #expect(Set(Self.vectors.filter(\.go).map(\.id)).isSuperset(of: Self.refusedByCryptoKit))
        for vector in Self.vectors {
            #if canImport(CryptoKit)
            #expect(vector.answer == (vector.go && !Self.refusedByCryptoKit.contains(vector.id)), "\(vector.id)")
            #else
            #expect(vector.answer == vector.go, "\(vector.id)")
            #endif
        }
    }
}
