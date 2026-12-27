//
//  DocsClaimsTests.swift
//  teemoonTests
//
//  The public security docs (ATTESTATION.md, README.md, SECURITY.md, Packages/NearAITrust/README.md) against the
//  code. An overstated or stale claim there is a security bug (SECURITY.md), so each claim is tied to a constant or a
//  behaviour here, and the test fails when the two disagree. In 1.2.1 the docs still named E2EE v2 and "ordinary
//  CA-validated TLS" for chat while the app sent v4 over a pinned connection, and the README's algorithm list
//  missed P-384/ES384, SHA-384 and HMAC.
//
//  The docs are read from the source tree, like the other source-reading tests: skipped where there is none (a device).
//

import CryptoKit
import Foundation
import NearAITrust
import Security
import Testing
@testable import teemoon

@Suite(.enabled(if: TestFixture.sourceTreeAvailable()))
struct DocsClaimsTests {

    // MARK: Reading

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    static let attestation = "ATTESTATION.md"
    static let readme = "README.md"
    static let security = "SECURITY.md"
    static let trustReadme = "Packages/NearAITrust/README.md"
    static let securityDocs = [attestation, readme, security]

    /// The file with every run of whitespace collapsed to one space, so a claim may wrap anywhere.
    static func doc(_ path: String) throws -> String {
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Shipping Swift only: the app, the share extension, the local packages' Sources and near.ai's vendored SDK. Comment lines dropped.
    static func shippingSources() throws -> [(path: String, code: String)] {
        var dirs = ["teemoon", "teemoonShare"].map { root.appendingPathComponent($0) }
        let packages = root.appendingPathComponent("Packages")
        for name in try FileManager.default.contentsOfDirectory(atPath: packages.path) {
            let sources = packages.appendingPathComponent(name).appendingPathComponent("Sources")
            if FileManager.default.fileExists(atPath: sources.path) { dirs.append(sources) }
        }
        for vendored in ["Sources/NearAIInferenceSDK", "Packages/SigstoreBundleVerification/Sources"] {
            dirs.append(root.appendingPathComponent("Vendor/nearai-inference-sdk-mobile/swift/" + vendored))
        }
        var out: [(path: String, code: String)] = []
        for dir in dirs {
            guard let walk = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where url.pathExtension == "swift" {
                let code = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                let rootPath = root.resolvingSymlinksInPath().path
                out.append((path: url.resolvingSymlinksInPath().path.replacingOccurrences(of: rootPath + "/", with: ""), code: code))
            }
        }
        return out
    }

    static func matches(_ pattern: String, in text: String) throws -> [String] {
        let re = try NSRegularExpression(pattern: pattern)
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: E2EE version

    /// What a sealed request carries, from the code that builds it.
    static func sentE2EEVersion() throws -> String? {
        try sealed().headers["X-Encryption-Version"]
    }

    /// One request, sealed as the app seals it.
    static func sealed(to peer: E2EEPeer? = nil) throws -> NearSealedChat {
        try (peer ?? .sealing(to: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
            .seal(Data(#"{"model":"m","messages":[{"role":"user","content":"hi"}]}"#.utf8), to: URL(string: "https://cloud-api.near.ai/v1/chat/completions")!)
    }

    /// Any version number within a short clause after "E2EE" or "encryption", in digits or words: "E2EE v2",
    /// "E2EE protocol version 2", "X-Encryption-Version: `2`", "encryption (version two)".
    static let versionPattern = #"(?i)\b(?:E2EE|encryption)\b[^.;]{0,40}?\b(?:v|version)[\s:`="-]*(\d+|one|two|three|four|five|six)\b"#
    static let versionWords = ["one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6"]

    static func namedE2EEVersions(in text: String) throws -> [String] {
        try matches(versionPattern, in: text).map { versionWords[$0.lowercased()] ?? $0 }
    }

    @Test func versionPatternCatchesOtherWordings() throws {
        for phrase in ["E2EE version 2", "near.ai's E2EE protocol v3", "X-Encryption-Version: `2`",
                       "the encryption (version two) seal", "E2EE, version 3,"] {
            #expect(try Self.namedE2EEVersions(in: phrase).count == 1, "missed: \(phrase)")
        }
        #expect(try Self.namedE2EEVersions(in: "E2EE version two") == ["2"])
        #expect(try Self.namedE2EEVersions(in: "`E2EEV4`, `E2EEPeer`").isEmpty, "type names are not claims")
    }

    @Test func e2eeVersionNamedInEverySecurityDocIsTheOneSent() throws {
        let sent = try #require(try Self.sentE2EEVersion())
        for path in Self.securityDocs {
            let named = try Self.namedE2EEVersions(in: try Self.doc(path))
            #expect(!named.isEmpty, "\(path) doesn't name the E2EE version")
            for v in named { #expect(v == sent, "\(path) names E2EE v\(v); the app sends v\(sent)") }
        }
    }

    /// v4 sends one envelope; v3's per-field headers and per-field ephemerals are gone from the send path.
    @Test func noV3WireClaims() throws {
        let sealed = try Self.sealed()
        #expect(sealed.headers["X-Encrypt-All-Fields"] == nil)
        let outer = try #require(try JSONSerialization.jsonObject(with: sealed.body) as? [String: Any])
        #expect(Set(outer.keys).subtracting(["stream"]) == ["model", "encrypted_request"])
        for path in Self.securityDocs {
            let text = try Self.doc(path)
            #expect(!text.contains("X-Encrypt-All-Fields"), "\(path) names a v3 header")
            #expect(!text.contains("each sealed field carries its own ephemeral"), "\(path) describes v3's per-field seal")
            #expect(!text.contains("encryptRequestBody"), "\(path) cites the v3 field sealer")
        }
        #expect(try Self.doc(Self.attestation).contains("one envelope"))
    }

    @Test func paddingBlockMatchesTheDocs() throws {
        #expect(E2EEV4.requestBlock == 256)   // teemoon's reference copy, held to near.ai's own vectors (E2EEV4ConformanceTests)
        #expect(try Self.doc(Self.attestation).contains("256-byte blocks"))
    }

    /// The "does not prove" list must say the model key is static: v4 replies are keyed from the request's ECDH with it.
    @Test func noForwardSecrecyIsStated() throws {
        let text = try Self.doc(Self.attestation)
        #expect(text.contains("No forward secrecy"))
        #expect(text.contains("model's key is static"))
        // The fact: the model's static private key plus the recorded request — the ephemeral public key in
        // `encrypted_request`, the reply key in `X-Client-Pub-Key` — re-derive the request's secret, open the request
        // (which carries its nonce) and give the very reply key the client uses. No client secret enters it.
        let modelKey = Curve25519.Signing.PrivateKey()
        let sealed = try E2EEV4.sealChat(["model": "m", "messages": [["role": "user", "content": "hi"]]],
                                         peer: try ReferencePeer(modelEd25519PubKey: modelKey.publicKey.rawRepresentation))
        let outer = try #require(try JSONSerialization.jsonObject(with: sealed.body) as? [String: Any])
        let blob = try Data(hexString: try #require(outer["encrypted_request"] as? String))
        let ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: blob.prefix(32))
        let modelX25519 = try Ed25519ToX25519.privateKey(seed: modelKey.rawRepresentation)
        let shared = try modelX25519.sharedSecretFromKeyAgreement(with: ephemeral)
        #expect(shared.withUnsafeBytes { Data($0) } == sealed.session.sharedSecret)

        let replyKey = try Data(hexString: try #require(sealed.headers["X-Client-Pub-Key"]))
        let requestKey = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(),
                                                        sharedInfo: Data("ed25519_encryption".utf8), outputByteCount: 32)
        let aad = E2EEV4.requestAAD(suite: .ed25519, replyKey: replyKey, path: E2EEV4.chatPath, model: "m", stream: false)
        let frame = try XChaChaPoly.open(try XChaChaPoly.SealedBox(combined: blob.dropFirst(32)), using: requestKey,
                                         authenticating: aad)
        let nonce = Data(frame.dropFirst(9).prefix(16))   // 0x04 ‖ unix_secs_u64 ‖ nonce_16 (E2EEV4.requestFrame)
        #expect(nonce == sealed.session.requestNonce)

        let salt = Data(repeating: 1, count: 16)
        let recorder = E2EEV4.responseKey(sharedSecret: shared.withUnsafeBytes { Data($0) }, salt: salt, suite: .ed25519,
                                          replyKey: replyKey, requestNonce: nonce)
        let client = E2EEV4.responseKey(sharedSecret: sealed.session.sharedSecret, salt: salt, suite: .ed25519,
                                        replyKey: sealed.session.replyKey, requestNonce: sealed.session.requestNonce)
        #expect(recorder.withUnsafeBytes { Data($0) } == client.withUnsafeBytes { Data($0) })
    }

    // MARK: Chat TLS

    @MainActor
    @Test func chatTLSIsDescribedAsPinned() async throws {
        // The fact is GatewayPinTests.theMessageAndItsSignatureArePinnedToTheAttestedKey.
        for path in Self.securityDocs {
            #expect(!(try Self.doc(path)).contains("ordinary CA-validated TLS"), "\(path) says chat is unpinned")
        }
        for path in [Self.attestation, Self.readme] {
            #expect(try Self.doc(path).contains("pinned to the gateway's attested TLS key"), "\(path) omits the pin")
        }
        #expect(try Self.doc(Self.security).contains("NearWire"))
    }

    // MARK: Algorithm list

    /// A crypto API token in shipping code → the words the README's cryptography notice must use for it.
    static let algorithms: [(token: String, term: String)] = [
        ("Curve25519.KeyAgreement", "X25519"),
        ("Curve25519.Signing", "Ed25519"),
        ("HKDF<", "HKDF-SHA256"),
        ("XChaCha20Poly1305", "XChaCha20-Poly1305"),
        ("SHA256", "SHA-256"),
        ("SHA384", "SHA-384"),
        ("SHA512", "SHA-512"),
        ("P256.", "P-256 ECDSA"),
        ("P384.", "P-384 ECDSA"),
        ("\"ES384\"", "ES384"),
        ("libsecp256k1", "secp256k1"),
        ("Keccak", "Keccak-256"),
        ("HMAC<SHA256>", "HMAC-SHA256"),
        ("Insecure.SHA1", "SHA-1"),
    ]

    /// Every file that calls the Security framework's `SecTrust*`/`SecKey*` → the README words for what it checks.
    /// A new call site fails until it is listed here and the README names its algorithm.
    static let securityFrameworkUses: [(path: String, term: String)] = [
        ("Vendor/nearai-inference-sdk-mobile/swift/Sources/NearAIInferenceSDK/Environment/URLSessionTransport.swift", "TLS via the OS"),
        ("teemoon/Confidential/TLSAttestationVerifier.swift", "TLS via the OS"),
        ("Packages/TDXQuoteVerifier/Sources/TDXQuoteVerifier/TDXQuoteVerifier.swift", "P-256 ECDSA for Intel TDX quotes"),
    ]

    @Test func securityFrameworkCallsAreInTheReadme() throws {
        let notice = try Self.cryptoNotice()
        let users = Set(try Self.shippingSources().filter { $0.code.range(of: #"\bSec(Trust|Key)\w*\("#,
                                                                           options: .regularExpression) != nil }.map(\.path))
        #expect(users == Set(Self.securityFrameworkUses.map(\.path)), "SecTrust/SecKey callers changed: \(users.sorted())")
        for (path, term) in Self.securityFrameworkUses {
            #expect(notice.contains(term), "\(path) uses the Security framework; the README lacks \"\(term)\"")
        }
        #expect(notice.contains("P-384 ECDSA with SHA-384 for Sigstore's certificate chain"))
    }

    /// protects: the one thing that may contact Sigstore is `SigstoreKeys`, made once, asked with a build proof in hand, and only at the one host (the maintainer
    /// allowed that much, 2026-12-24; before it, never at all). Another use is another network destination or another occasion: his decision.
    @Test func onlyTheAppsOneKeeperAsksSigstoreAndOnlyForAProof() throws {
        let sources = try Self.shippingSources()
        func users(_ words: String..., vendored: Bool = false) -> Set<String> {
            Set(sources.filter { s in s.path.hasPrefix("Vendor/") == vendored && words.contains { s.code.contains($0) } }.map { String($0.path.split(separator: "/").last!) })
        }
        #expect(users("tuf-repo-cdn.sigstore.dev", vendored: true) == ["TrustedRootUpdater.swift", "SigstoreRootUpdates.swift"])
        #expect(users("tuf-repo-cdn.sigstore.dev", "TrustedRootUpdater") == [])
        #expect(users("TrustedRootKeeper", "SigstoreRootUpdates(", "SigstoreRootDownload") == ["SigstoreKeys.swift"])
        #expect(users("SigstoreKeys(", "SigstoreKeys.live(") == ["SigstoreKeys.swift", "NearAIServices.swift"])
        #expect(users("NearAI.sigstoreKeys") == ["ProvenanceService.swift"])
        #expect(users("BuildProof.check(") == ["ImageProvenance.swift"])
        #expect(users("keys: sigstoreKeys") == ["ProvenanceService.swift"])
        // The README sends the reader to ATTESTATION.md for this, so the claim is held there.
        #expect(try Self.doc(Self.readme).contains("](ATTESTATION.md)"), "the README no longer links the limits")
        for name in ["ATTESTATION.md", "SECURITY.md"] {
            let text = try Self.doc(name)
            #expect(text.contains("tuf-repo-cdn.sigstore.dev"), "\(name) doesn't name the server")
            // What the SDK's own documents say the server can see.
            #expect(["IP address, the time and which version of the keys"].allSatisfy(text.contains), "\(name) doesn't say what the server can see")
        }
    }

    /// The README section from "## cryptography notice" to the next heading.
    static func cryptoNotice() throws -> String {
        let parts = try doc(readme).components(separatedBy: "## cryptography notice")
        guard parts.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        return parts[1].components(separatedBy: " ## ").first ?? parts[1]
    }

    @Test func readmeAlgorithmListMatchesTheCode() throws {
        let notice = try Self.cryptoNotice()
        let code = try Self.shippingSources()
        for (token, term) in Self.algorithms {
            let used = code.contains { $0.code.contains(token) }
            let named = notice.contains(term)
            #expect(used == named, "\(term): code uses it \(used), README names it \(named)")
        }
    }

    /// No CryptoKit/Security family the table doesn't know, so a new primitive can't skip the README.
    @Test func everyCryptoPrimitiveInShippingCodeIsInTheTable() throws {
        let family = #"\b(P256\.|P384\.|P521\.|SHA256|SHA384|SHA512|Insecure\.\w+|HMAC<\w+>|HKDF<\w+>|AES\.\w+|ChaChaPoly|XChaChaPoly|_RSA\.\w+|Curve25519\.\w+|rsaSignature\w+|ecdsaSignature\w+)"#
        let known = Self.algorithms.map(\.token) + ["AES.GCM", "ChaChaPoly", "_RSA.Signing", "rsaSignatureMessagePSSSHA384"]
        for (path, code) in try Self.shippingSources() {
            for hit in Set(try Self.matches(family, in: code)) {
                #expect(known.contains { hit.hasPrefix($0) || $0.hasPrefix(hit) }, "\(path) uses \(hit), not in the docs table")
            }
        }
    }

    /// AMD's certificate chain is checked in near.ai's wasm module, which no Swift token shows; the README still names it.
    @Test func amdsChainIsStillNamed() throws { #expect(try Self.cryptoNotice().contains("RSA-PSS")) }

    /// AES-GCM is only v4's ECDSA-suite reply branch in the vendored SDK; the app seals to Ed25519 keys alone, so it is
    /// unreachable and the README must not list it.
    @Test func aesGCMIsUnreachableAndUnlisted() throws {
        let users = try Self.shippingSources().filter { $0.code.contains("AES.") }.map(\.path)
        #expect(users.count == 1 && users.allSatisfy { $0.hasPrefix("Vendor/") }, "\(users)")
        #expect(try Self.sealed().headers["X-Signing-Algo"] == "ed25519")
        #expect(!(try Self.cryptoNotice()).contains("AES"))
    }

    // MARK: Other numbers and wording

    @Test func dcapAcceptedStatusesMatchTheDocs() throws {
        let accepted = ["UpToDate", "OutOfDate", "ConfigurationNeeded", "Revoked", "SWHardeningNeeded"]
            .filter { DCAPTcbStatus(rawStatus: $0).isAccepted }
        #expect(accepted == ["UpToDate", "OutOfDate"])
        #expect(try Self.doc(Self.attestation).contains("teemoon accepts only UpToDate and OutOfDate"))
    }

    @Test func verifierDeadlineMatchesTheDocs() throws {
        // Grep, not a code fact: `VerifierLimits` lives in the vendored SDK, a dependency of NearAITrust that the test
        // target doesn't link, and `NearAIModules.limits` is package-internal.
        let sdk = try Self.source("Vendor/nearai-inference-sdk-mobile/swift/Sources/NearAIVerifier/VerifierModule.swift")
        #expect(sdk.contains("static var mobile: VerifierLimits { VerifierLimits(deadline: .seconds(15)) }"))
        #expect(try Self.doc(Self.attestation).contains("15-second limit per call"))
        #expect(try Self.doc(Self.trustReadme).contains("`VerifierLimits.mobile` (15 s)"))
    }

    @Test func routingIDSecretSizeMatchesTheDocs() throws {
        #expect(SessionAffinity.secretByteCount == 32)
        #expect(try Self.doc(Self.attestation).contains("HMAC-SHA256 under a 32-byte secret"))
    }

    /// Model-node measurements are bound (MRCONFIGID + boot-log replay); the docs must not call them unbound.
    @Test func modelNodeBindingIsNotUnderstated() throws {
        #expect(TrustScope(binding: .unchecked, boot: .absent).hardBreak, "a missing boot log must block")
        let text = try Self.doc(Self.attestation)
        #expect(!text.contains("not yet bound to a config"))
        #expect(!text.contains("not yet bound to its quote"))
        #expect(text.contains("BootLogReplay"))
    }

    // MARK: Claims added in round 2

    /// The AMD reasons the docs quote are the ones the app shows.
    @Test func amdReasonsMatchTheDocs() throws {
        let text = try Self.doc(Self.attestation)
        for line in [SNPReason.amdUnreachable, SNPReason.tcbNotJudged, SNPReason.failed, SNPReason.keyServicesDisagree,
                     SNPApprovedCopy.keyServiceLimit] {
            #expect(text.contains(line), "ATTESTATION.md doesn't quote: \(line)")
        }
        #expect(text.contains("Intel TDX and AMD SEV-SNP"))
    }

    @Test func keyServiceWordingMatchesTheCode() throws {
        let text = try Self.doc(Self.attestation)
        #expect(text.contains(ListedEnclaveReason.otherKeyService))
        #expect(text.contains("ModelCandidates.sameKeyService"))
        #expect(text.contains("SNPEnclavePolicy.sameKeyService"))
        #expect(text.contains("On AMD hardware, which key service gave the enclave its key is not confirmed"))
    }

    /// The signed text formats the docs give, from the code that builds them.
    @Test func perResponseSignatureTextMatchesTheDocs() throws {
        let body = Data(#"{"model":"m"}"#.utf8)
        let exchange = SignedExchange(requestBodyCandidates: [body], responseText: "r")
        let req = Data(SHA256.hash(data: body)).hexString, resp = Data(SHA256.hash(data: Data("r".utf8))).hexString
        #expect(SignedText.expected(kind: .providerTEE, exchange: exchange) == ["m:\(req):\(resp)"])
        #expect(SignedText.expected(kind: .gateway, exchange: exchange) == ["\(req):\(resp)"])
        #expect(SignedText.expected(kind: .unknown, exchange: exchange).isEmpty)
        let text = try Self.doc(Self.attestation)
        #expect(text.contains("`<model>:<request sha256>:<response sha256>`"))
        #expect(text.contains("with no model prefix for a gateway one"))
        #expect(text.contains("`.unverified(.gatewayTrustOnly)`"))
    }

    /// NVIDIA computes the GPU verdict off the phone; the phone checks the token. Every other check is on the phone.
    @Test func nrasIsTheOneCheckOffThePhone() throws {
        #expect(NRASService.endpoint.host == "nras.attestation.nvidia.com")
        let text = try Self.doc(Self.attestation)
        #expect(text.contains("Every check above runs on the phone except the GPU evidence"))
        #expect(text.contains("NVIDIA computes the GPU verdict off the phone"))
        #expect(text.contains("ES384 against NVIDIA's published JWKS"))
        #expect(!text.contains("Every check above runs on the phone."), "the unqualified claim is back")
    }

    /// No gateway report asks; one that came and could not be checked, or names no fingerprint, blocks.
    @Test func noEvidenceAskAndAbsentFingerprintBlock() throws {
        #expect(GatewayTLSBinding.check(reportData: Data(count: 64), signingAddress: nil, fingerprintHex: nil,
                                        peerSPKIHex: nil) == .mismatch(.fingerprintAbsent))
        var record = AttestationRecord.preview
        record.gatewayTLS = nil
        #expect(record.gatewayTLSBinding == nil, "no gateway leg gives no binding: the ask, not a block")
        let text = try Self.doc(Self.attestation)
        #expect(text.contains("When near.ai gave no gateway report at all"))
        #expect(text.contains("the app asks first"))
        // A gateway quote that FAILS Intel's check is a hard failure (the send gate's block), not the ask.
        var dcap = RecordDCAPVerification()
        dcap.gateway = .failed("quote rejected")
        #expect(dcap.gateway?.isHardFailure == true && dcap.hasHardFailure)
        #expect(text.contains("A gateway quote that **fails** Intel's check blocks the send"))
        // One that couldn't be checked is no evidence, and no "send anyway" either (`hardwareUncheckedAsks`).
        // The record a bad answer leaves: AttestationLegIndependenceTests.aGatewayAnswerThatIsNoReportIsKeptAsACheckThatBlocks.
        var unchecked = RecordDCAPVerification()
        unchecked.gateway = .notCheckedHere("no report")
        #expect(unchecked.neverSends && !unchecked.hasHardFailure)
        #expect(text.contains("A report that came and couldn't be checked is not that case"))
        #expect(text.contains("holds the send, with no \"send anyway\" (`ConfidentialSession.hardwareUncheckedAsks`)"))
        // The same sentence continues: "So does a gateway leg that omits the TLS fingerprint" blocks too.
        #expect(text.contains("blocks the send (`ConfidentialSession.hardFailure` via `dcapVerification.hasHardFailure`). So does a gateway leg that omits the TLS fingerprint, and a binding that fails"))
        #expect(!text.contains("carries no TLS evidence at all"))
    }

    /// With a TLS fingerprint the gateway's report_data commits to SHA-256(signer ‖ fingerprint), not the bare address.
    @Test func signingAddressBindingMatchesTheDocs() throws {
        let addr = Data(repeating: 0x11, count: 20), fp = Data(repeating: 0x22, count: 32)
        let bound = Data(SHA256.hash(data: addr + fp)) + Data(count: 32)
        #expect(GatewayTLSBinding.check(reportData: bound, signingAddress: addr.hexString, fingerprintHex: fp.hexString,
                                        peerSPKIHex: nil) == .bound)
        #expect(GatewayTLSBinding.check(reportData: addr + Data(count: 44), signingAddress: addr.hexString,
                                        fingerprintHex: fp.hexString, peerSPKIHex: nil) == .mismatch(.notInReportData))
        let text = try Self.doc(Self.attestation)
        #expect(text.contains("the first 32 bytes must be SHA-256(signing address ‖ fingerprint)"))
        #expect(!text.contains("matched against the first 20 bytes of the gateway/GPU quote"))
    }

    @Test func identityAndOperatorLimitsAreStated() throws {
        let text = try Self.doc(Self.attestation)
        #expect(text.contains("near.ai sees who you are"))
        #expect(text.contains("your near.ai API key"))
        #expect(text.contains("your IP address"))
        #expect(text.contains("Every request has its own reply key"))
        #expect(text.contains("near.ai operates the hosts and the key service"))
        #expect(text.contains("physical or side-channel attacks"))
        // One model key, two requests: two reply keys, so near.ai can't tie them together by one.
        let peer = try E2EEPeer.sealing(to: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        #expect(try Self.sealed(to: peer).headers["X-Client-Pub-Key"] != Self.sealed(to: peer).headers["X-Client-Pub-Key"])
    }

    /// End-to-end encryption is near.ai's own-fleet tier only; third-party-attested and proxied are plain TLS.
    @Test func e2eeTierWording() throws {
        typealias C = NearAIModelCatalog.Confidentiality
        #expect(C.teeOwn.label == "end-to-end encrypted")
        for tier in [C.teeThirdParty, .proxied, .unknown] { #expect(!tier.label.contains("end-to-end")) }
        let readme = try Self.doc(Self.readme)
        #expect(readme.contains("end-to-end encryption is near.ai's end-to-end encrypted tier only"))
        #expect(readme.contains("near.ai's third-party-attested and proxied models, and every other cloud provider, are plain TLS"))
        #expect(!readme.contains("near.ai's attested TEE fleet only"), "third-party-attested models are attested but not sealed")
    }
}
