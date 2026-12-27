import Foundation
import NearAIInferenceSDKTestSupport
import SigstoreBundleVerification
import Synchronization
import Testing

@testable import NearAIInferenceSDK
@testable import NearAIVerifier

final class ScriptedTransport: HTTPTransport {
    private let answer: @Sendable (Int, TransportRequest) throws -> TransportResponse
    private let seen = Mutex<[TransportRequest]>([])
    init(_ answer: @escaping @Sendable (Int, TransportRequest) throws -> TransportResponse) { self.answer = answer }
    var requests: [TransportRequest] { seen.withLock { $0 } }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        let n = seen.withLock { requests in
            requests.append(request)
            return requests.count - 1
        }
        let response = try answer(n, request)
        if response.body.count > request.maxResponseBytes { throw NearAIError(.apiBodyTooLarge, details: ["limit": .int(request.maxResponseBytes)]) }
        return response
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { fatalError("not used") }
}

@Suite struct ProvenanceTests {
    static let digest = "sha256:" + String(repeating: "ab", count: 32)
    static let empty = Data(#"{"attestations":[]}"#.utf8)

    static func verifier(_ transport: any HTTPTransport, apiURL: String? = "http://github.test", token: String? = nil, root: SigstoreTrustedRoot? = nil)
        -> ImageProvenanceVerifier
    {
        ImageProvenanceVerifier(options: ProvenanceOptions(apiURLText: apiURL, trustedRoot: root, gitHubToken: token), environment: SDKEnvironment(transport: transport))
    }

    static func failure(_ call: () async throws -> Any) async -> NearAIError? {
        do {
            _ = try await call()
            return nil
        } catch {
            return error as? NearAIError
        }
    }

    @Test func thePinnedRootIsUpstreamsFile() throws {
        let file = Repo.bytes("test-fixtures/provenance/trusted-root.json")
        #expect(TrustedRoot.builtInJSON == Data(file))
        #expect(try SigstoreTrustedRoot(json: Data(file)) == SigstoreTrustedRoot.pinned)
    }

    @Test func signedProvenanceFixtures() async throws {
        let root = try SigstoreTrustedRoot(json: Data(Repo.bytes("test-fixtures/provenance/trusted-root.json")))
        let provenance = Self.verifier(BlockingTransport(), root: root)
        let listed = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/derived/provenance/upstream-fixtures.json"))) as! [String: Any]
        let fixtures = (listed["fixtures"] as! [[String: Any]]).map { fixture -> (String, String, ImageProvenancePolicy) in
            let p = fixture["policy"] as! [String: String]
            return (
                fixture["file"] as! String, fixture["digest"] as! String,
                ImageProvenancePolicy(repository: p["repository"]!, workflow: p["workflow"]!, ref: p["ref"], commit: p["commit"], signerIdentity: p["signer_identity"])
            )
        }
        for (file, digest, policy) in fixtures {
            let bundle = Data(Repo.bytes("test-fixtures/provenance/\(file)"))
            let verified = try await provenance.verifyImageProvenance(bundles: [bundle], digest: digest, policy: policy)
            #expect(verified.repository == policy.repository && verified.digest == digest, "\(file)")
            #expect(verified.issuer == ImageProvenanceVerifier.gitHubActionsIssuer && verified.predicateType == "https://slsa.dev/provenance/v1")
            var wrong = policy
            wrong.repository = "attacker/repo"
            #expect(await Self.failure { try await provenance.verifyImageProvenance(bundles: [bundle], digest: digest, policy: wrong) }?.code == .provenanceVerificationFailed)
            wrong = policy
            wrong.commit = String(repeating: "0", count: 40)
            #expect(await Self.failure { try await provenance.verifyImageProvenance(bundles: [bundle], digest: digest, policy: wrong) }?.code == .provenanceVerificationFailed)
            let other = await Self.failure { try await provenance.verifyImageProvenance(bundles: [bundle], digest: "sha256:" + String(repeating: "0", count: 64), policy: policy) }
            #expect(other?.cause as? SigstoreRefusal == SigstoreRefusal(reason: "subject_mismatch") && !(other?.cause is BundleRefusal), "the cause is the SDK's own type")
            #expect(other?.code == .provenanceVerificationFailed && other?.details["sigstore"] == "subject_mismatch", "wrong digest accepted")
        }
        let first = try await Self.verifier(BlockingTransport()).verifyImageProvenance(
            bundles: [Data("{}".utf8), Data(Repo.bytes("test-fixtures/provenance/\(fixtures[0].0)"))], digest: fixtures[0].1, policy: fixtures[0].2)
        #expect(first.certificateIdentity == "https://github.com/nearai/compose-manager/.github/workflows/build.yml@\(first.ref)")
    }

    @Test func aSignatureOverAFileAttestsNoImage() async throws {
        let digest = "sha256:" + hex(SDKDigest.sha256(Array("a file somebody signed\n".utf8)))
        let policy = ImageProvenancePolicy(repository: "example/app", workflow: ".github/workflows/release.yml")
        for name in ["sigstore/good", "sigstore/good-timestamp", "sigstore/expired-certificate", "sigstore/no-digest", "sigstore/an-envelope-as-well", "sigstore-timestamps/file-good", "sigstore-timestamps/file-good-v1"] {
            let folder = name.split(separator: "/")[0]
            let root = try SigstoreTrustedRoot(json: Data(Repo.bytes("verifier-fixtures/derived/\(folder)/trusted-root.json")))
            let bundle = Data(Repo.bytes("verifier-fixtures/derived/\(name).bundle.json"))
            let error = await Self.failure { try await Self.verifier(BlockingTransport(), root: root).verifyImageProvenance(bundles: [bundle], digest: digest, policy: policy) }
            #expect(error?.code == .provenanceVerificationFailed && error?.details["sigstore"] == "bundle_unsupported", "\(name)")
        }
    }

    @Test func anSlsaV02PredicateMustNameTheSourceTheWorkflowAndTheCommit() throws {
        let root = try TrustedRoot(json: Data(Repo.bytes("verifier-fixtures/derived/provenance/trusted-root.json")))
        let verified = try Verifier(trustedRoot: root).verify(
            SigstoreBundle(json: Data(Repo.bytes("verifier-fixtures/derived/provenance/good-slsa-v02.bundle.json"))),
            sha256Digest: Data(try #require(Hex.decodePlain("5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b"))),
            policy: .gitHubWorkflow(repository: "example/app", workflow: ".github/workflows/release.yml"))
        guard case .statement(let signed) = verified.content else { throw BundleRefusal.bundleUnsupported }
        let payload = String(decoding: signed, as: UTF8.self)
        func check(_ statement: String) throws -> VerifiedImageProvenance {
            try ImageProvenanceVerifier.checkImageStatement(
                Array(statement.utf8), of: verified, digest: Self.digest,
                policy: ImageProvenancePolicy(repository: "example/app", workflow: ".github/workflows/release.yml"))
        }
        #expect(try check(payload).predicateType == "https://slsa.dev/provenance/v0.2")
        for (from, to) in [
            (#""entryPoint":".github/workflows/release.yml""#, #""entryPoint":".github/workflows/other.yml""#),
            (#""entryPoint":".github/workflows/release.yml","#, ""),
            ("github.com/example/app@", "github.com/example/other@"),
            (#"@refs/tags/v1.2.3""#, #"@refs/tags/v1.2.4""#),
            (#""sha1":"0123"#, #""sha1":"1123"#),
        ] {
            let changed = payload.replacingOccurrences(of: from, with: to)
            try #require(changed != payload, "\(from)")
            #expect(throws: BundleRefusal.sourceMismatch, "\(from) to \(to)") { _ = try check(changed) }
        }
    }

    @Test func aTimePastWhatNanosecondsHoldIsRefused() async throws {
        let good = String(decoding: Repo.bytes("verifier-fixtures/derived/provenance/good.bundle.json"), as: UTF8.self)
        let root = try SigstoreTrustedRoot(json: Data(Repo.bytes("verifier-fixtures/derived/provenance/trusted-root.json")))
        let policy = ImageProvenancePolicy(repository: "example/app", workflow: ".github/workflows/release.yml")
        for time in ["9223372036", "9223372037", "10000000000", "999999999999999999"] {
            let bundle = good.replacingOccurrences(of: "\"integratedTime\": \"1783918860\"", with: "\"integratedTime\": \"\(time)\"")
            try #require(bundle != good)
            let error = await Self.failure {
                try await Self.verifier(BlockingTransport(), root: root).verifyImageProvenance(
                    bundles: [Data(bundle.utf8)], digest: "sha256:5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b", policy: policy)
            }
            #expect(error?.code == .provenanceVerificationFailed && error?.details["sigstore"] == "log_entry_invalid", "\(time): \(String(describing: error))")
        }
    }

    @Test func aCertificateTimeThatIsNotDigitsIsARefusedBundleNotAThrow() async throws {
        let good = String(decoding: Repo.bytes("verifier-fixtures/derived/provenance/good.bundle.json"), as: UTF8.self)
        let root = try SigstoreTrustedRoot(json: Data(Repo.bytes("verifier-fixtures/derived/provenance/trusted-root.json")))
        let policy = ImageProvenancePolicy(repository: "example/app", workflow: ".github/workflows/release.yml")
        let digest = "sha256:5f6d0f3b4c1e2a9d8b7c6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d8e7f6a5b"
        let marker = "\"rawBytes\": \""
        let start = try #require(good.range(of: marker)).upperBound
        let encoded = String(good[start...].prefix { $0 != "\"" })
        let der = [UInt8](try #require(Data(base64Encoded: encoded)))
        let at = try #require((0..<der.count - 1).first { der[$0] == 0x17 && der[$0 + 1] == 0x0d })
        for text in ["ZZ0101000000Z", "26071305000ZZ", "2607130500000", "+60713050000Z", "26 713050000Z"] {
            var patched = der
            patched.replaceSubrange((at + 2)..<(at + 15), with: Array(text.utf8))
            let bundle = good.replacingOccurrences(of: encoded, with: Data(patched).base64EncodedString())
            try #require(bundle != good)
            let error = await Self.failure {
                try await Self.verifier(BlockingTransport(), root: root).verifyImageProvenance(bundles: [Data(bundle.utf8)], digest: digest, policy: policy)
            }
            #expect(error?.code == .provenanceVerificationFailed && error?.details["sigstore"] != nil, "\(text): \(String(describing: error))")
            let verified = try await Self.verifier(BlockingTransport(), root: root)
                .verifyImageProvenance(bundles: [Data(bundle.utf8), Data(good.utf8)], digest: digest, policy: policy)
            #expect(verified.digest == digest, "\(text)")
        }
    }

    @Test func aPageThatNeverEndsIsEndedByItsBudget() async throws {
        struct NeverAnswers: HTTPTransport {
            func send(_ request: TransportRequest) async throws -> TransportResponse {
                try await Task.sleep(for: .seconds(86_400))
                return TransportResponse(status: 200)
            }
            func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw CancellationError() }
        }
        let clock = FixedClock()
        let environment = SDKEnvironment(transport: NeverAnswers(), clock: clock, caches: VerifiedCaches(clock: clock))
        let provenance = ImageProvenanceVerifier(options: ProvenanceOptions(apiURLText: "http://github.test", trustedRoot: nil, gitHubToken: nil), environment: environment)
        let fetching = Task { await Self.failure { try await provenance.fetchImageProvenance(repository: "nearai/compose-manager", digest: Self.digest) } }
        await eventually("the budget of the page is running") { clock.pendingWaits == 1 }
        clock.advance(by: environment.timeouts.provenance - .milliseconds(1))
        #expect(clock.pendingWaits == 1, "the budget ended early")
        clock.advance(by: .milliseconds(1))
        let error = try await within("the budget ended the page") { await fetching.value }
        #expect(error?.code == .apiTransportFailed && error?.details["reason"] == "timeout" && error?.isRetryable == true, "\(String(describing: error))")
    }

    @Test func malformedInputIsRefusedBeforeAnything() async throws {
        let provenance = Self.verifier(BlockingTransport())
        let policy = ImageProvenancePolicy(repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml")
        for (digest, bad) in [
            ("sha256:abc", policy), (Self.digest, ImageProvenancePolicy(repository: "../x", workflow: "w")), (Self.digest, ImageProvenancePolicy(repository: "a/b", workflow: "")),
            (Self.digest, ImageProvenancePolicy(repository: "a/b", workflow: "w", commit: "abc")),
        ] {
            #expect(await Self.failure { try await provenance.verifyImageProvenance(bundles: [], digest: digest, policy: bad) }?.code == .inputInvalid)
        }
        let none = await Self.failure { try await provenance.verifyImageProvenance(bundles: [], digest: Self.digest, policy: policy) }
        #expect(none?.code == .provenanceVerificationFailed && none?.details["sigstore"] == nil)
        #expect(throws: NearAIError.self) { try SigstoreTrustedRoot(json: Data("{}".utf8)) }
    }

    @Test func invalidInputNeverReachesTheNetwork() async throws {
        let transport = BlockingTransport()
        for url in ["http://github.test/github?", "http://github.test/x?a=b", "http://user@github.test", "http://github.test/#f", "ftp://github.test", "github.test"] {
            let error = await Self.failure { try await Self.verifier(transport, apiURL: url).fetchImageProvenance(repository: "nearai/compose-manager", digest: Self.digest) }
            #expect(error?.code == .apiInvalidInput && error?.details["field"] == "github_api_url", "\(url)")
        }
        for (repository, digest) in [("nearai", Self.digest), ("nearai/..", Self.digest), ("nearai/x", "sha256:12")] {
            #expect(await Self.failure { try await Self.verifier(transport).fetchImageProvenance(repository: repository, digest: digest) }?.code == .apiInvalidInput)
        }
        let policies = ["example/image": ImageProvenancePolicy(repository: "example/repo", workflow: ".github/workflows/build.yml")]
        for compose in ["services: {}", "services:\n  app:\n    image: example/image:latest", "services:\n  app:\n    image: ${IMAGE}", "", "services:", "- a"] {
            let app = String(decoding: try JSONSerialization.data(withJSONObject: ["docker_compose_file": compose]), as: UTF8.self)
            #expect(await Self.failure { try await Self.verifier(transport).verifyDeploymentImageProvenance(appCompose: app, policies: policies) }?.code == .provenanceDeploymentImagesInvalid, "\(compose)")
        }
        for app in ["{}", "not json", #"{"docker_compose_file":5}"#] {
            #expect(await Self.failure { try await Self.verifier(transport).verifyDeploymentImageProvenance(appCompose: app, policies: policies) }?.code == .provenanceDeploymentImagesInvalid)
        }
        #expect(transport.attempts.isEmpty, "invalid input reached the network")
    }

    @Test func theGitHubTokenIsOnlySentToGitHubsAPI() async throws {
        let github = ScriptedTransport { n, _ in
            TransportResponse(status: 200, headers: n == 0 ? ["Link": "<https://attacker.test/steal?after=2>; rel=\"next\""] : [:], body: Self.empty)
        }
        _ = try await Self.verifier(github, apiURL: nil, token: "ghp_secret").fetchImageProvenance(repository: "a/b", digest: Self.digest)
        #expect(github.requests.count == 2)
        for request in github.requests {
            #expect(request.url.absoluteString.hasPrefix("https://api.github.com/repos/a/b/attestations/"))
            #expect(request.headers["Authorization"] == "Bearer ghp_secret" && request.headers["Accept"] == "application/vnd.github+json")
            #expect(request.headers["X-GitHub-Api-Version"] == "2022-11-28" && request.purpose == .provenance)
        }
        #expect(github.requests[1].url.absoluteString == "https://api.github.com/repos/a/b/attestations/\(Self.digest)?per_page=100&after=2")
        let proxy = ScriptedTransport { _, _ in TransportResponse(status: 200, body: Self.empty) }
        for url in ["https://backend.test/github", "https://api.github.com", "https://api.github.com.attacker.test"] {
            _ = try await Self.verifier(proxy, apiURL: url, token: "ghp_secret").fetchImageProvenance(repository: "a/b", digest: Self.digest)
        }
        #expect(proxy.requests.count == 3 && proxy.requests.allSatisfy { $0.headers["Authorization"] == nil }, "the token left for a base URL the caller named")
        let redirect = ScriptedTransport { _, _ in TransportResponse(status: 302, headers: ["Location": "https://attacker.test/"]) }
        let error = await Self.failure { try await Self.verifier(redirect, apiURL: nil, token: "ghp_secret").fetchImageProvenance(repository: "a/b", digest: Self.digest) }
        #expect(error?.code == .apiHTTPStatus && error?.details["status"] == 302 && redirect.requests.count == 1)
        let options = ProvenanceOptions(gitHubToken: "ghp_secret")
        #expect(!"\(options)".contains("ghp_secret") && !String(reflecting: options).contains("ghp_secret"))
        var dumped = ""
        dump(options, to: &dumped)
        #expect(!dumped.contains("ghp_secret"))
    }

    @Test func aPageThatNeverEndsStops() async throws {
        let same = ScriptedTransport { _, _ in TransportResponse(status: 200, headers: ["Link": "<https://x.test/?after=1>; rel=\"next\""], body: Self.empty) }
        #expect(await Self.failure { try await Self.verifier(same).fetchImageProvenance(repository: "a/b", digest: Self.digest) }?.code == .apiInvalidResponse)
        #expect(same.requests.count == 2)
        let fresh = ScriptedTransport { n, _ in TransportResponse(status: 200, headers: ["Link": "<https://x.test/?after=\(n + 2)>; rel=\"next\""], body: Self.empty) }
        let error = await Self.failure { try await Self.verifier(fresh).fetchImageProvenance(repository: "a/b", digest: Self.digest) }
        #expect(error?.code == .apiInvalidResponse && error?.details["reason"] == "page_limit" && fresh.requests.count == 32)
        let big = ScriptedTransport { _, _ in TransportResponse(status: 200, body: Data(repeating: 0x20, count: (16 << 20) + 1)) }
        #expect(await Self.failure { try await Self.verifier(big).fetchImageProvenance(repository: "a/b", digest: Self.digest) }?.code == .apiBodyTooLarge)
        #expect(big.requests.first?.maxResponseBytes == 16 << 20)
    }

    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/provenance.json"))) as! [String: Any]
        var results: [[String: Any]] = []
        var roots: [String: SigstoreTrustedRoot] = [:]
        func policy(_ p: [String: Any]) -> ImageProvenancePolicy {
            ImageProvenancePolicy(
                repository: p["repository"] as? String ?? "", workflow: p["workflow"] as? String ?? "", ref: p["ref"] as? String, commit: p["commit"] as? String,
                signerIdentity: p["signer_identity"] as? String, issuer: p["issuer"] as? String)
        }
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let call = c["call"] as! String
            let replies = (c["replies"] as? [[String: Any]] ?? []).map { reply -> Reply in
                Reply(
                    status: reply["status"] as? Int ?? 200, links: reply["links"] as? [String] ?? [], body: reply["body"] as? String, file: reply["file"] as? String,
                    bundles: reply["bundles"] as? [String] ?? [], padTo: reply["pad_to"] as? Int ?? 0, failure: reply["failure"] as? Bool ?? false)
            }
            let repeatLast = c["repeat_last"] as? Bool ?? false
            let script = ScriptedTransport { n, _ in
                struct Failed: Error {}
                guard let reply = n < replies.count ? replies[n] : (repeatLast ? replies.last : nil), !reply.failure else { throw Failed() }
                return TransportResponse(status: reply.status, headers: HTTPHeaders(reply.links.map { ("Link", Reply.fill($0, n)) }), body: reply.data(n))
            }
            var root: SigstoreTrustedRoot?
            if let path = c["trusted_root"] as? String {
                if roots[path] == nil { roots[path] = try SigstoreTrustedRoot(json: Data(Repo.bytes(path))) }
                root = roots[path]
            }
            let apiURL = (c["api_url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let verifier = ImageProvenanceVerifier(
                options: ProvenanceOptions(apiURLText: apiURL, trustedRoot: root, gitHubToken: c["token"] as? String), environment: SDKEnvironment(transport: script))
            let policies = (c["policies"] as? [String: [String: Any]] ?? [:]).mapValues(policy)
            var result: [String: Any] = ["id": id]
            do {
                switch call {
                case "verify":
                    let bundles = (c["bundles"] as? [String] ?? []).map { Data(Repo.bytes($0)) } + (c["bundle_text"] as? [String] ?? []).map { Data($0.utf8) }
                    let v = try await verifier.verifyImageProvenance(bundles: bundles, digest: c["digest"] as? String ?? "", policy: policy(c["policy"] as! [String: Any]))
                    result["ok"] = [
                        "digest": v.digest, "repository": v.repository, "workflow": v.workflow, "ref": v.ref, "commit": v.commit,
                        "certificate_identity": v.certificateIdentity, "issuer": v.issuer, "predicate_type": v.predicateType,
                    ]
                case "fetch":
                    result["bundles"] = try await verifier.fetchImageProvenance(repository: c["repository"] as? String ?? "", digest: c["digest"] as? String ?? "").count
                case "deployment":
                    let app: String
                    if let given = c["app_compose"] as? String {
                        app = given
                    } else {
                        app = String(decoding: try JSONSerialization.data(withJSONObject: ["docker_compose_file": c["compose"] as? String ?? ""]), as: UTF8.self)
                    }
                    try await verifier.verifyDeploymentImageProvenance(appCompose: app, policies: policies)
                    result["ok"] = true
                case "compose_manager":
                    let actions = (c["actions"] as? [[String: Any]] ?? []).map { action in
                        ComposeManagerAction(fields: action.mapValues { ($0 as? [String]).map(ComposeManagerAction.Value.strings) ?? .string($0 as! String) })
                    }
                    let manager =
                        c["no_manager"] as? Bool == true
                        ? nil : VerifiedComposeManagerAttestation(actions: actions, tcbStatus: "UpToDate", advisoryIDs: [], runtimeMeasurements: RuntimeMeasurements(appID: nil, snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))
                    let settings = c["manager"] as! [String: Any]
                    try await verifier.verifyComposeManagerDeploymentImageProvenance(
                        deployment: MeasuredDeployment(
                            composeManager: manager, composeManagerEvidence: manager == nil ? .notProvided : .verified, appCompose: "{}", runtimeMeasurements: RuntimeMeasurements(appID: nil, snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil)),
                        policies: policies,
                        composeManagerImagePolicy: ComposeManagerImagePolicy(
                            imageRepository: settings["image_repository"] as? String ?? "", build: policy(settings["build"] as! [String: Any])),
                        composeRepository: settings["compose_repository"] as? String, composeFile: settings["compose_file"] as? String)
                    result["ok"] = true
                default: Issue.record("\(id): unknown call \(call)")
                }
                #expect(c["sigstore"] == nil, "\(id): accepted, and the case names a reason")
            } catch let error as NearAIError {
                result["code"] = error.code.rawValue
                result["retryable"] = error.isRetryable
                if call == "verify" { #expect(error.details["sigstore"] == (c["sigstore"] as? String).map(DetailValue.string), "\(id)") }
                if call == "deployment" || call == "compose_manager" {
                    #expect(error.details["reason"] == (c["reason"] as? String).map(DetailValue.string), "\(id): \(String(describing: error.details["reason"]))")
                }
            }
            if call != "verify" {
                result["requests"] = script.requests.map { request -> [String: Any] in
                    ["url": request.url.absoluteString, "accept": request.headers["Accept"] ?? "", "authorization": request.headers["Authorization"] as Any? ?? NSNull()]
                }
            }
            results.append(result)
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let named = try canonicalJSON(result)
            #expect(try named == canonicalJSON(expected), "\(id): \(named.prefix(600))")
        }
        try writeCrossCheck("provenance", results)
    }

    struct Reply: Sendable {
        let status: Int
        let links: [String]
        let body: String?
        let file: String?
        let bundles: [String]
        let padTo: Int
        let failure: Bool
        static func fill(_ text: String, _ n: Int) -> String { text.replacingOccurrences(of: "{n}", with: "\(n + 2)") }
        func data(_ n: Int) -> Data {
            var out: Data
            if let body {
                out = Data(Self.fill(body, n).utf8)
            } else if let file {
                out = Data(Repo.bytes(file))
            } else {
                out = Data(#"{"attestations":["#.utf8)
                for (j, name) in bundles.enumerated() {
                    if j > 0 { out.append(UInt8(ascii: ",")) }
                    out.append(contentsOf: #"{"bundle":"#.utf8)
                    out.append(contentsOf: Repo.bytes(name))
                    out.append(UInt8(ascii: "}"))
                }
                out.append(contentsOf: "]}".utf8)
            }
            if padTo > out.count { out.append(Data(repeating: 0x20, count: padTo - out.count)) }
            return out
        }
    }
}

@Suite struct ComposeYAMLTests {
    static func services(_ text: String) -> [String: Any]? {
        guard let services = try? ComposeYAML.services(text) else { return nil }
        var out: [String: Any] = [:]
        for (name, image) in services {
            switch image {
            case .none: out[name] = NSNull()
            case .image(let reference): out[name] = reference
            case .invalid: out[name] = false
            case .notRead: return nil
            }
        }
        return out
    }

    @Test(arguments: ["compose", "compose-recorded"]) func crossCheckCasesGiveTheExpectedResults(_ name: String) throws {
        let json = Data(Repo.bytes("verifier-fixtures/high-level/cases/\(name).json"))
        let doc = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        struct Texts: Decodable {
            struct Case: Decodable { let compose: String }
            let cases: [Case]
        }
        let texts = try JSONDecoder().decode(Texts.self, from: json).cases
        var results: [[String: Any]] = []
        for (c, text) in zip(doc["cases"] as! [[String: Any]], texts) {
            let id = c["id"] as! String
            let services: Any = Self.services(text.compose) ?? NSNull()
            #expect((["services": services] as NSDictionary).isEqual(to: c["expect"] as! [String: Any]), "\(id): \(services)")
            results.append(["id": id, "services": services])
        }
        #expect(results.count > 40)
        try writeCrossCheck(name, results)
    }

    @Test func hostileFilesEndSoonOnASmallStack() async throws {
        let start = "services:\n  a:\n    image: x\n"
        var grow = "a: &a [x,x,x,x,x,x,x,x,x]\n"
        for (name, before) in zip("bcdefghij", "abcdefghi") { grow += "\(name): &\(name) [" + Array(repeating: "*\(before)", count: 9).joined(separator: ",") + "]\n" }
        let files: [(String, Bool)] = [
            (start + "# " + String(repeating: "x", count: 7 << 20) + "\n", false),
            (start + "# " + String(repeating: "x", count: 60_000) + "\n", true),
            (start + String(repeating: "\n", count: 1 << 20), true),
            (start + "    x: " + String(repeating: "[", count: 100_000), false),
            (start + "    x: " + String(repeating: "[", count: 200) + String(repeating: "]", count: 200) + "\n", false),
            (grow + start, false),
            (grow + "*j : 1\n" + start, false),
            (grow + "? *j\n: 1\n" + start, false),
            (grow + "[*j, *j]: 1\n" + start, false),
            (start + "# " + String(repeating: "x\n# ", count: 3 << 20), false),
            (start + "    x:\n" + (1...60_000).map { "      k\($0): 1\n" }.joined(), false),
        ]
        for (index, (text, read)) in files.enumerated() {
            let got = try await within("file \(index)", seconds: 20) {
                await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                    let thread = Thread { done.resume(returning: (try? ComposeYAML.services(text)) != nil) }
                    thread.stackSize = 512 * 1024
                    thread.start()
                }
            }
            #expect(got == read, "file \(index)")
        }
    }
}
