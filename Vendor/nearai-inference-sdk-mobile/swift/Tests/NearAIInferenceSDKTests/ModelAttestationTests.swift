import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK
@testable import NearAIVerifier

@Suite struct ModelReportRuleTests {
    static let other = TestCloud.Signer(seed: [UInt8](repeating: 9, count: 32))
    static let chat = #"{"id":"chat-1","choices":[{"message":{"content":"answer"}}]}"#

    static func signer(_ base: TestCloud.Signer, _ change: (inout TestCloud.Signer) -> Void) -> TestCloud.Signer {
        var signer = base
        change(&signer)
        return signer
    }

    static func world(_ extra: [TestCloud.Signer], _ change: (inout TestCloud.Options) -> Void = { _ in }) -> ClientWorld {
        var options = TestCloud.Options(tee: true, extraSigners: extra)
        options.signer.instanceID = "last"
        change(&options)
        let world = ClientWorld(options)
        world.cloud.script("chat/completions", [.json(chat)])
        return world
    }

    private func refusedWherever(
        _ expected: ErrorCode, _ change: @escaping (inout TestCloud.Signer) -> Void, _ config: @escaping (inout InferenceConfig) -> Void
    ) async throws {
        for first in [true, false] {
            let world = Self.world([first ? Self.signer(Self.other, change) : Self.other]) { if !first { change(&$0.signer) } }
            let client = try world.client(config)
            await expectCodeAsync(expected, "first: \(first)") { _ = try await client.verify(model: TestCloud.model) }
            #expect(world.cloud.requests(to: "/chat/completions").isEmpty)
            #expect(client.engine.snapshot.sessions.isEmpty)
            await client.close()
        }
    }

    @Test func theCallersPlatformPolicyHoldsForEveryReport() async throws {
        try await refusedWherever(.policyTCBStatusNotAllowed, { $0.tcbStatus = "OutOfDate" }) { $0.modelAcceptedTCBStatuses = [.upToDate] }
        let world = Self.world([Self.signer(Self.other) { $0.tcbStatus = "OutOfDate" }])
        let client = try world.client()
        #expect(try await client.verify(model: TestCloud.model).models.map(\.tcbStatus) == [.outOfDate, .upToDate])
        await client.close()
    }

    @Test func gpuEvidenceIsRequiredOfEveryReport() async throws {
        for first in [true, false] {
            let with = { (s: inout TestCloud.Signer) in s.gpuEvidence = true }
            let world = Self.world([first ? Self.other : Self.signer(Self.other, with)]) { if first { with(&$0.signer) } }
            let client = try world.client {
                $0.requireGPUEvidence = true
                $0.modelGPU = GPUVerifiers(nvidia: NVIDIAGPUVerifier { _ in })
            }
            await expectCodeAsync(.policyGPUEvidenceRequired, "first: \(first)") { _ = try await client.verify(model: TestCloud.model) }
            await client.close()
        }
    }

    @Test func theGPUVerifierIsAskedAboutEveryReportAndOneRefusalRefusesThemAll() async throws {
        let with = { (s: inout TestCloud.Signer) in s.gpuEvidence = true }
        for refusal in [Int?.none, 0, 1] {
            let asked = Mutex(0)
            let world = Self.world([Self.signer(Self.other, with)]) { with(&$0.signer) }
            let client = try world.client {
                $0.modelGPU = GPUVerifiers(nvidia: NVIDIAGPUVerifier { _ in
                    let call = asked.withLock { n -> Int in
                        n += 1
                        return n - 1
                    }
                    if call == refusal { throw NearAIError(.gpuAttestationRejected) }
                })
            }
            if refusal == nil {
                #expect(try await client.verify(model: TestCloud.model).models.map(\.gpuEvidence) == [.verified, .verified])
                #expect(asked.withLock { $0 } == 2)
            } else {
                await expectCodeAsync(.gpuAttestationRejected) { _ = try await client.verify(model: TestCloud.model) }
                #expect(client.engine.snapshot.sessions.isEmpty)
            }
            await client.close()
        }
    }

    @Test func theDeploymentVerifierIsAskedAboutEveryReportAlsoOfInstancesThatShareAKey() async throws {
        let shared = Self.signer(TestCloud.Options().signer) { $0.instanceID = "first" }
        struct No: Error {}
        for refusal in [Int?.none, 0, 1] {
            let asked = Mutex(0)
            let world = Self.world([shared])
            let client = try world.client {
                $0.modelDeploymentVerifier = { _ in
                    let call = asked.withLock { n -> Int in
                        n += 1
                        return n - 1
                    }
                    if call == refusal { throw No() }
                }
            }
            if refusal == nil {
                #expect(try await client.verify(model: TestCloud.model).models.map(\.deploymentProvenance) == [.verified, .verified])
                #expect(asked.withLock { $0 } == 2)
            } else {
                await expectCodeAsync(.provenanceVerificationFailed) { _ = try await client.verify(model: TestCloud.model) }
                #expect(client.engine.snapshot.sessions.isEmpty)
            }
            await client.close()
        }
    }

    @Test func aReceiptNamesEveryReportUnderItsSignerAndNoOther() async throws {
        let named = Self.signer(Self.other) { $0.instanceID = "other" }
        let shared = Self.signer(TestCloud.Options().signer) { $0.instanceID = "first" }
        let world = Self.world([shared, named])
        let client = try world.client()
        let reply = try await client.chat.completions.create(model: TestCloud.model, messages: [.user("review")])
        let receipt = try await client.verifyResponse(reply)
        #expect(receipt.signatureKind == .providerTEE && receipt.attestation.instanceID == "first")
        #expect(receipt.attestations.map(\.instanceID) == ["first", "last"], "every instance under the signer, not one of them")
        await client.close()
        let alone = Self.world([named]) { $0.receiptSigner = Self.other }
        let second = try alone.client()
        _ = try await second.chat.completions.create(model: TestCloud.model, messages: [.user("review")])
        #expect(try await second.verifyResponse(id: "chat-1").attestations.map(\.instanceID) == ["other"])
        await second.close()
    }

    @Test func aRelaysKeyConfigurationSignedByAModelsKeyIsRefused() async throws {
        let relayConfig: [UInt8] = [1, 0, 32] + [UInt8](repeating: 0x42, count: 32) + [0, 4, 0, 1, 0, 1]
        let world = Self.world([Self.other]) {
            $0.ohttp = OHTTPAttestation(
                signingAlgorithm: .ed25519, signingKey: Self.other.address, keyConfig: hex(relayConfig), signature: Self.other.sign(bytes: relayConfig))
        }
        let client = try world.client { $0.ohttp = true }
        await expectCodeAsync(.ohttpSignerMismatch) { _ = try await client.verify(model: TestCloud.model) }
        await client.close()
    }
}

@Suite struct ModelHardwareTests {
    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/model-hardware.json"))) as! [String: Any]
        func file(_ reference: String) -> [UInt8] { Repo.bytes(String(reference.dropFirst())) }
        func replies(_ scripted: [[String: Any]]) -> [FixtureTransport.Reply] {
            scripted.map { reply in
                let headers = (reply["headers"] as? [String: String] ?? [:]).map { name, value in
                    (name, value.hasPrefix("@") ? String(decoding: file(value), as: UTF8.self) : value)
                }
                return .response(status: reply["status"] as! Int, headers: HTTPHeaders(headers), body: (reply["body"] as? String).map { Data(file($0)) } ?? Data())
            }
        }
        func intel(_ p: IntelCollateralParams) -> [String: Any] { ["fmspc": p.fmspc, "ca": p.ca] }
        func cpu(_ p: CPUCollateralParams) -> [String: Any] {
            switch p {
            case .intel(let v): ["kind": "intel", "fmspc": v.fmspc, "ca": v.ca]
            case .amd(let v): ["kind": "amd", "crl_path": v.crlPath, "vcek_path": v.vcekPath ?? "", "chain_path": v.chainPath ?? ""]
            }
        }
        var results: [[String: Any]] = []
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let fields = c["attestation"] as? [String: String] ?? [:]
            var model = AttestationReport(dstackAttestation: fields["dstack_hex"] ?? "", appCompose: fields["app_compose"] ?? "")
            if let dstack = fields["dstack"] { model.dstackAttestation = hex(file(dstack)) }
            if let quote = fields["intel_quote"] { model.intelQuote = hex(file(quote)) }
            if let quote = fields["compose_manager_quote"] { model.composeManagerAttestation = ComposeManagerAttestation(intelQuote: hex(file(quote))) }
            let quoteHex = (c["quote"] as? String).map { hex(file($0)) } ?? (c["quote_hex"] as? String ?? "")
            let world = KDSWorld(at: Date(timeIntervalSince1970: TimeInterval(c["now"] as? Int ?? 1_751_328_000)))
            var exchanges: [FixtureTransport.Exchange] = []
            for (url, scripted) in c["pccs"] as? [String: [[String: Any]]] ?? [:] {
                exchanges.append(.init("GET", URL(string: url)!, replies(scripted)))
            }
            let kds = c["kds"] as? [String: [[String: Any]]] ?? [:]
            if !kds.isEmpty {
                let paths = Turin.detachedReport.paths
                for (kind, path) in [("crl", paths.crlPath), ("vcek", paths.vcekPath!), ("chain", paths.chainPath!)] {
                    if let scripted = kds[kind] { exchanges.append(.init("GET", URL(string: Turin.kds + path)!, replies(scripted))) }
                }
            }
            let transport = FixtureTransport(exchanges)
            let environment = world.environment(transport)
            var result: [String: Any] = ["id": id]
            do {
                switch c["call"] as! String {
                case "parse_intel_collateral_params":
                    result["intel"] = intel(try await AttestationVerifier(environment: environment).intelCollateralParams(quoteHex: quoteHex))
                case "parse_model_cpu_collateral_params":
                    result["cpu"] = cpu(try await AttestationVerifier(environment: environment).modelCPUCollateralParams(model))
                case "parse_model_collateral_params":
                    let params = try await AttestationVerifier(environment: environment).modelCollateralParams(model)
                    result["cpu"] = cpu(params.cpu)
                    result["compose_manager"] = params.composeManager.map(intel) ?? NSNull()
                case "model_intel_quote":
                    let quote = try await AttestationVerifier(environment: environment).modelIntelQuote(model)
                    result["quote_sha256"] = SDKDigest.hex(SDKDigest.sha256(try #require(IntelCPUVerifier.unhex(quote))))
                case "verify_model_hardware":
                    let policy = (c["accepted_tcb_statuses"] as? [String]).map { TCBPolicy(acceptedStatuses: $0.map(TCBStatus.init(rawValue:))) } ?? TCBPolicy()
                    let intel = IntelCPUVerifier.default(pccsURL: (c["pccs_url"] as? String).flatMap { URL(string: $0) }, environment: environment)
                    let amd = AMDCPUVerifier.default(environment: environment)
                    let verified = try await ModelHardware.verify(
                        model, policy: policy, tdx: { quote, policy in try await intel.verify(quoteHex: quote, policy: policy) },
                        snp: { report, policy in try await amd.verify(report: report, policy: policy) }, limits: environment.verifierLimits)
                    result["report_data"] = verified.claims.reportData
                    let m = verified.measurements
                    result["measurements"] = [
                        "app_id": m.appID ?? "", "mr_kms": m.mrKMS ?? "", "instance_id": m.instanceID ?? "",
                        "snp_launch_measurement": m.snpLaunchMeasurement ?? "", "os_image_hash": m.osImageHash ?? "", "compose_hash": m.composeHash ?? "",
                    ]
                default:
                    Issue.record("\(id): unknown call")
                }
                result["ok"] = true
            } catch let error as NearAIError {
                result = ["id": id, "ok": false, "code": error.code.rawValue, "retryable": error.isRetryable]
            }
            if c["call"] as? String == "verify_model_hardware", c["count_requests"] as? Bool ?? true {
                result["requests"] = transport.requests.map { request -> String in
                    let url = request.url.absoluteString
                    guard url.hasPrefix(Turin.kds) else { return "GET " + url }
                    return "KDS " + (request.url.path.hasSuffix("/crl") ? "crl" : request.url.path.hasSuffix("/cert_chain") ? "chain" : "vcek")
                }.sorted()
                #expect(transport.unexpected.isEmpty, "\(id): \(transport.unexpected.map(\.url))")
            }
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let got = try canonicalJSON(result)
            #expect(try got == canonicalJSON(expected), "\(id): \(got)")
            results.append(result)
        }
        try writeCrossCheck("model-hardware", results)
    }

    @Test func theDeploymentCheckIsGivenTheReportsAppCompose() async throws {
        let vector = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/derived/tdx-runtime-events-v2.json"))) as! [String: Any]
        let fields = vector["claims"] as! [String: String]
        let claims = HardwareClaims(kind: fields["kind"]!, reportData: fields["report_data"]!, rtmr3: fields["rtmr3"], mrConfigID: fields["mr_config_id"])
        let envelope = (vector["valid"] as! [String: String])["attestation"]!
        let compose = vector["app_compose"] as! String
        let asked = Mutex<[String]>([])
        @Sendable func verify(_ envelope: String, _ appCompose: String) async throws -> (claims: HardwareClaims, measurements: RuntimeMeasurements) {
            try await ModelHardware.verify(
                AttestationReport(dstackAttestation: envelope, appCompose: appCompose), policy: TCBPolicy(),
                tdx: { quote, _ in
                    asked.withLock { $0.append(quote) }
                    return claims
                }, snp: { _, _ in throw NearAIError(.inputInvalid) }, limits: Turin.limits)
        }
        let verified = try await verify(envelope, compose)
        #expect(verified.claims == claims && asked.withLock { $0 } == ["aa"])
        for other in ["", compose + " ", "{\"a\":1}"] {
            do {
                _ = try await verify(envelope, other)
                Issue.record("verified with the app compose \(other.debugDescription)")
            } catch let error as NearAIError {
                #expect(error.code == .measurementAppComposeMRConfigIDMismatch, "\(other.debugDescription): \(error) \(String(describing: error.cause))")
            }
        }
        let tampered = (vector["tampered_preimage"] as! [String: String])["attestation"]!
        await #expect(throws: NearAIError.self) { _ = try await verify(tampered, compose) }
    }

    @Test func theLookupFunctionsMakeNoRequest() async throws {
        let blocked = BlockingTransport()
        let environment = KDSWorld().environment(blocked)
        let model = AttestationReport(dstackAttestation: hex(Repo.bytes(Turin.detached)))
        let params = try await AttestationVerifier(environment: environment).modelCollateralParams(model)
        guard case .amd(let amd) = params.cpu else {
            Issue.record("expected AMD lookup inputs")
            return
        }
        #expect(amd.crlPath == Turin.detachedReport.paths.crlPath && amd.vcekPath == Turin.detachedReport.paths.vcekPath && params.composeManager == nil)
        #expect(blocked.attempts.isEmpty)
    }
}

final class Happenings: Sendable {
    private let state = Mutex<(began: [String], ended: [String], running: Int, most: Int, lines: [(String, Duration, Duration?)])>(([], [], 0, 0, []))
    private let zero = ContinuousClock.now

    func begin(_ what: String) {
        let at = zero.duration(to: .now)
        state.withLock { s in
            s.began.append(what)
            s.running += 1
            s.most = max(s.most, s.running)
            s.lines.append((what, at, nil))
        }
    }

    func end(_ what: String) {
        let at = zero.duration(to: .now)
        state.withLock { s in
            s.ended.append(what)
            s.running -= 1
            if let index = s.lines.lastIndex(where: { $0.0 == what && $0.2 == nil }) { s.lines[index].2 = at }
        }
    }

    var began: [String] { state.withLock { $0.began } }
    var ended: [String] { state.withLock { $0.ended } }
    var mostAtOnce: Int { state.withLock { $0.most } }

    func table(scale: Double) -> String {
        func seconds(_ d: Duration) -> String {
            let c = d.components
            return String(format: "%4.1f", (Double(c.seconds) + Double(c.attoseconds) / 1e18) * scale)
        }
        return state.withLock { s in
            s.lines.map { "\($0.0.padding(toLength: 34, withPad: " ", startingAt: 0)) \(seconds($0.1)) to \($0.2.map(seconds) ?? "  --")" }.joined(separator: "\n")
        }
    }
}

final class Staged: HTTPTransport, Sendable {
    let base: any HTTPTransport
    let happenings: Happenings
    let name: @Sendable (TransportRequest) -> String?
    let before: @Sendable (String) async throws -> Void

    init(
        _ base: any HTTPTransport, _ happenings: Happenings, name: @escaping @Sendable (TransportRequest) -> String?,
        before: @escaping @Sendable (String) async throws -> Void = { _ in }
    ) {
        self.base = base
        self.happenings = happenings
        self.name = name
        self.before = before
    }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        guard let name = name(request) else { return try await base.send(request) }
        happenings.begin(name)
        defer { happenings.end(name) }
        try await before(name)
        return try await base.send(request)
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        guard let name = name(request) else { return try await base.stream(request) }
        happenings.begin(name)
        defer { happenings.end(name) }
        try await before(name)
        return try await base.stream(request)
    }
}

func gatewayStep(_ request: TransportRequest) -> String? {
    let path = request.url.path
    let query = request.url.query ?? ""
    if path.contains("/model/") { return "model metadata" }
    if path.hasSuffix("/attestation/report") { return query.contains("model=") ? "model reports" : "gateway report" }
    return nil
}

@Suite struct VerifySideBySideTests {
    static func signer(ofQuote text: String) -> String {
        let q = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        return String((q["report_data"] as? String ?? "").prefix(64))
    }

    static func engine(
        _ world: ClientWorld, change: (inout InferenceConfig) -> Void = { _ in }, intel: @escaping @Sendable (String) async throws -> Void
    ) throws -> InferenceEngine {
        try InferenceEngine(
            config: world.config(change), environment: world.environment,
            verifier: AttestationVerifier(
                environment: world.environment, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil,
                fixedIntel: { text in
                    try await intel(text)
                    return try await TestCloud.fixedIntel(text)
                }, fixedEnvelope: nil),
            random: { 0 }, choose: { _ in 0 })
    }

    static func signers(_ count: Int) -> [TestCloud.Signer] {
        (0..<count).map { TestCloud.Signer(seed: [UInt8](repeating: UInt8(20 + $0), count: 32)) }
    }

    @Test func aFailureThatArrivesLastStillFailsTheWhole() async throws {
        let all = Self.signers(3)
        let bad = TestCloud.Signer(seed: [UInt8](repeating: 9, count: 32), failsVerification: true)
        let world = ClientWorld(.init(tee: true, signer: all[1], extraSigners: [all[0], bad]))
        world.cloud.script("chat/completions", [.json(#"{"id":"chat-1","choices":[]}"#)])
        let hold = TestGate()
        let verified = Mutex(0)
        let badKey = hex(bad.publicKey)
        let good = Set([hex(all[0].publicKey), hex(all[1].publicKey)])
        let engine = try Self.engine(world) { text in
            let signer = Self.signer(ofQuote: text)
            if signer == badKey { try await hold.wait() }
            if good.contains(signer) { verified.withLock { $0 += 1 } }
        }
        let client = InferenceClient(engine: engine)
        let sending = Task { try await client.send(inferenceRequest()) }
        await eventually("the other reports were verified first") { verified.withLock { $0 } == 2 }
        #expect(engine.snapshot.sessions.isEmpty && world.cloud.requests(to: "/chat/completions").isEmpty)
        hold.open()
        await expectCodeAsync(.policyDebugEnabled) { _ = try await within("sending ended") { try await sending.value } }
        #expect(engine.snapshot.sessions.isEmpty && engine.snapshot.pending == 0)
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty)
        await closed(client)
    }

    @Test func aFailureThatArrivesLastStillFailsTheWholeWithinOneReport() async throws {
        for hardwareFailsLast in [true, false] {
            let world = ClientWorld(.init(tee: true))
            let api = try AttestationClient(apiKey: "test", baseURL: URL(string: TestCloud.base)!, environment: world.environment)
            let fetched = try await api.fetchModelAttestations(model: TestCloud.model)
            var report = try #require(fetched.attestations.first)
            report.nvidiaPayload = #"{"nonce":"\#(fetched.clientBinding.nonce)"}"#
            let hold = TestGate()
            let otherDone = Mutex(false)
            let verifier = AttestationVerifier(
                environment: world.environment, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil,
                fixedIntel: { text in
                    if hardwareFailsLast {
                        try await hold.wait()
                        throw NearAIError(.quoteVerificationFailed)
                    }
                    otherDone.withLock { $0 = true }
                    return try await TestCloud.fixedIntel(text)
                }, fixedEnvelope: nil)
            let base = verifier.defaultSources(gateway: false)
            let sources = AttestationVerifier.Sources(
                tdx: base.tdx, snp: base.snp,
                gpu: { _, _ in
                    if !hardwareFailsLast {
                        try await hold.wait()
                        throw NearAIError(.gpuJWTVerificationFailed)
                    }
                    otherDone.withLock { $0 = true }
                }, managerTDX: nil, managerNeedsReport: false)
            let checked = report
            let verifying = Task {
                try await verifier.verify(
                    checked, fetched.clientBinding, gateway: false, ephemeralModel: nil, policy: TCBPolicy(), requireGPUEvidence: true, sources: sources,
                    deploymentVerifier: nil)
            }
            await eventually("the check that passes has passed") { otherDone.withLock { $0 } }
            hold.open()
            await expectCodeAsync(hardwareFailsLast ? .quoteVerificationFailed : .gpuJWTVerificationFailed, "hardware fails last: \(hardwareFailsLast)") {
                _ = try await within("verifying ended") { try await verifying.value }
            }
        }
    }

    @Test func modelReportsAreVerifiedSideBySideAndTheFirstFailureInTheirOrderIsTheAnswer() async throws {
        let earlier = TestCloud.Signer(seed: [UInt8](repeating: 9, count: 32), failsVerification: true)
        let later = TestCloud.Signer(seed: [UInt8](repeating: 10, count: 32))
        let world = ClientWorld(.init(tee: true, signer: later, extraSigners: [earlier]))
        let hold = TestGate()
        let laterFailed = Mutex(false)
        let earlierKey = hex(earlier.publicKey), laterKey = hex(later.publicKey)
        let engine = try Self.engine(world) { text in
            let signer = Self.signer(ofQuote: text)
            if signer == earlierKey { try await hold.wait() }
            if signer == laterKey {
                laterFailed.withLock { $0 = true }
                throw NearAIError(.quoteVerificationFailed)
            }
        }
        let verifying = Task { try await engine.verify(model: TestCloud.model, forceRefresh: false) }
        await eventually("the later report has failed") { laterFailed.withLock { $0 } }
        hold.open()
        await expectCodeAsync(.policyDebugEnabled) { _ = try await within("verifying ended") { try await verifying.value } }
        await closed(engine)
        let six = Self.signers(6)
        let many = ClientWorld(.init(tee: true, signer: six[5], extraSigners: Array(six[..<5])))
        let gate = TestGate()
        let running = Mutex<(now: Int, most: Int)>((0, 0))
        let keys = Set(six.map { hex($0.publicKey) })
        let second = try Self.engine(many) { text in
            guard keys.contains(Self.signer(ofQuote: text)) else { return }
            running.withLock { r in
                r.now += 1
                r.most = max(r.most, r.now)
            }
            try await gate.wait()
            running.withLock { $0.now -= 1 }
        }
        let all = Task { try await second.verify(model: TestCloud.model, forceRefresh: false) }
        await eventually("four reports are being verified at once") { running.withLock { $0.now } == InferenceEngine.reportsVerifiedAtOnce }
        try await Task.sleep(for: .milliseconds(50))
        #expect(running.withLock { $0.most } == 4)
        gate.open()
        #expect(try await within("all ended") { try await all.value }.models.count == 6)
        #expect(running.withLock { $0.most } == 4)
        await closed(second)
        let failing = TestCloud.Signer(seed: [UInt8](repeating: 9, count: 32), failsVerification: true)
        let third = ClientWorld(.init(tee: true, signer: six[5], extraSigners: [failing] + Array(six[..<5])))
        let asked = Mutex<Set<String>>([])
        let neverAnswered = TestGate()
        let stopping = try Self.engine(third) { text in
            let signer = Self.signer(ofQuote: text)
            if keys.contains(signer) {
                asked.withLock { _ = $0.insert(signer) }
                try await neverAnswered.wait()
            }
        }
        let stopped = Task { await expectCodeAsync(.policyDebugEnabled) { _ = try await stopping.verify(model: TestCloud.model, forceRefresh: false) } }
        _ = try await within("the failure ended the verification", seconds: 180) { await stopped.value }
        #expect(asked.withLock { $0.count } <= 3, "reports were started after the first one had failed: \(asked.withLock { $0.count })")
        await closed(stopping)
    }

    @Test func theModelsMetadataAndReportsAreAskedForTogetherAndTheMetadataIsJudgedFirst() async throws {
        let happenings = Happenings()
        let gate = TestGate()
        let world = ClientWorld(.init(tee: true), transport: { cloud in
            Staged(cloud, happenings, name: gatewayStep) { name in if name != "gateway report" { try await gate.wait() } }
        })
        let client = try world.client()
        let verifying = Task { try await client.verify(model: TestCloud.model) }
        await eventually("the metadata and the reports are both asked for") { Set(happenings.began).isSuperset(of: ["model metadata", "model reports"]) }
        #expect(happenings.ended == ["gateway report"], "they left before the gateway's report was in: \(happenings.ended)")
        gate.open()
        #expect(try await within("verifying ended") { try await verifying.value }.models.count == 1)
        await closed(client)
        struct MetadataDown: Error {}
        let reportsIn = Mutex(false)
        let second = ClientWorld(.init(tee: true), transport: { cloud in
            Staged(cloud, Happenings(), name: gatewayStep) { name in
                if name == "model metadata" {
                    for _ in 0..<2_000 where !reportsIn.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
                    throw NearAIError(.apiHTTPStatus, details: ["status": 500])
                }
            }
        })
        let counting = second.cloud
        let failing = try second.client()
        let watch = Task {
            for _ in 0..<2_000 where counting.modelReports == 0 { try? await Task.sleep(for: .milliseconds(1)) }
            reportsIn.withLock { $0 = true }
        }
        let error = await expectCodeAsync(.apiHTTPStatus) { _ = try await failing.verify(model: TestCloud.model) }
        #expect(error?.details["status"] == 500 && failing.engine.snapshot.sessions.isEmpty)
        await watch.value
        await closed(failing)
        let third = ClientWorld(.init(tee: false), transport: { cloud in
            Staged(cloud, Happenings(), name: gatewayStep) { name in
                if name == "model reports" { throw NearAIError(.apiHTTPStatus, details: ["status": 500]) }
            }
        })
        third.cloud.script("chat/completions", [.json(#"{"id":"chat-1","choices":[]}"#)])
        let plain = try third.client()
        let result = try await plain.verify(model: TestCloud.model)
        #expect(result.models.isEmpty)
        #expect(try await plain.send(inferenceRequest()).status == 200)
        await closed(plain)
    }

    @Test func theGPUAndManagerLookupsStartWithTheReportAndAreJudgedInUpstreamsOrder() async throws {
        let world = ClientWorld(.init(tee: true))
        let api = try AttestationClient(apiKey: "test", baseURL: URL(string: TestCloud.base)!, environment: world.environment)
        let fetched = try await api.fetchModelAttestations(model: TestCloud.model)
        let nonce = fetched.clientBinding.nonce
        let other = String(repeating: "ab", count: 32)
        func run(managerNonce: String, gpuNonce: String, hardwareFails: Bool) async -> (began: [String], error: (any Error)?) {
            var report = fetched.attestations[0]
            report.nvidiaPayload = #"{"nonce":"\#(gpuNonce)"}"#
            report.composeManagerAttestation = ComposeManagerAttestation(nonce: managerNonce, intelQuote: "the manager's quote")
            let happenings = Happenings()
            let hold = TestGate()
            let verifier = AttestationVerifier(
                environment: world.environment, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil,
                fixedIntel: { text in
                    if text == "the manager's quote" {
                        happenings.begin("manager")
                        throw NearAIError(.quoteVerificationFailed)
                    }
                    happenings.begin("hardware")
                    try await hold.wait()
                    if hardwareFails { throw NearAIError(.quoteInvalidResult) }
                    return try await TestCloud.fixedIntel(text)
                }, fixedEnvelope: nil)
            let base = verifier.defaultSources(gateway: false)
            let sources = AttestationVerifier.Sources(
                tdx: base.tdx, snp: base.snp,
                gpu: { _, _ in
                    happenings.begin("gpu")
                    throw NearAIError(.gpuJWTVerificationFailed)
                }, managerTDX: base.tdx, managerNeedsReport: false)
            let checked = report
            let verifying = Task {
                try await verifier.verify(
                    checked, fetched.clientBinding, gateway: false, ephemeralModel: nil, policy: TCBPolicy(), requireGPUEvidence: false, sources: sources,
                    deploymentVerifier: nil)
            }
            let wanted = ["hardware"] + (managerNonce == nonce ? ["manager"] : []) + (gpuNonce == nonce ? ["gpu"] : [])
            await eventually("\(wanted) are asked for") { Set(happenings.began).isSuperset(of: wanted) }
            try? await Task.sleep(for: .milliseconds(50))
            let began = happenings.began
            hold.open()
            do {
                _ = try await within("verifying ended") { try await verifying.value }
                return (began, nil)
            } catch {
                return (began, error)
            }
        }
        let first = await run(managerNonce: nonce, gpuNonce: nonce, hardwareFails: true)
        #expect(Set(first.began) == ["hardware", "manager", "gpu"])
        #expect((first.error as? NearAIError)?.code == .quoteInvalidResult)
        let second = await run(managerNonce: nonce, gpuNonce: nonce, hardwareFails: false)
        #expect((second.error as? NearAIError)?.code == .quoteVerificationFailed)
        let third = await run(managerNonce: other, gpuNonce: other, hardwareFails: false)
        #expect(third.began == ["hardware"], "a lookup began for evidence under another nonce: \(third.began)")
        #expect((third.error as? NearAIError)?.code == .bindingNonceMismatch)
        let fourth = await run(managerNonce: other, gpuNonce: nonce, hardwareFails: true)
        #expect(Set(fourth.began) == ["hardware", "gpu"] && (fourth.error as? NearAIError)?.code == .quoteInvalidResult)
    }

    @Test func intelsDocumentsAreAskedForTogetherAndTakenInUpstreamsOrder() async throws {
        @Sendable func step(_ request: TransportRequest) -> String? {
            let url = request.url.absoluteString
            return [(IntelFixture.pckCRL, "pck_crl"), (IntelFixture.tcb, "tcb_info"), (IntelFixture.qeIdentity, "qe_identity"), (IntelFixture.rootCRL, "root_ca_crl")]
                .first { $0.0 == url }?.1
        }
        let happenings = Happenings()
        let gate = TestGate()
        let world = KDSWorld(at: IntelFixture.now)
        let staged = Staged(IntelFixture.pccs(), happenings, name: step) { _ in try await gate.wait() }
        let verifier = world.intel(staged)
        let verifying = Task { try await verifier.verify(quote: Data(IntelFixture.quote)) }
        await eventually("the four documents are asked for at once") { happenings.began.count == 4 }
        #expect(happenings.ended.isEmpty && happenings.mostAtOnce == 4)
        gate.open()
        IntelCPUVerifierTests.expectFixtureClaims(try await within("verifying ended", seconds: 1200) { try await verifying.value })
        let tcbFailed = Mutex(false)
        let failing = Staged(
            IntelFixture.pccs([
                IntelFixture.pckCRL: [.response(status: 503, headers: [:], body: Data())], IntelFixture.tcb: [.response(status: 500, headers: [:], body: Data())],
            ]), Happenings(), name: step
        ) { name in
            if name == "pck_crl" { for _ in 0..<2_000 where !tcbFailed.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) } }
            if name == "tcb_info" { tcbFailed.withLock { $0 = true } }
        }
        do {
            _ = try await KDSWorld(at: IntelFixture.now).intel(failing).verify(quote: Data(IntelFixture.quote), policy: TCBPolicy())
            Issue.record("verified without its documents")
        } catch let error as NearAIError {
            #expect(error.details["collateral"] == "pck_crl" && error.details["status"] == 503, "\(error.details)")
        }
    }
}

@Suite struct VerifyTimelineTests {
    static let scale = 10.0
    static func delay(_ seconds: Double) async throws { try await Task.sleep(for: .milliseconds(Int(seconds * 1000 / scale))) }

    @Test(arguments: [1, 3]) func whatWaitsForWhatInOneVerification(reports: Int) async throws {
        let happenings = Happenings()
        let signers = VerifySideBySideTests.signers(reports)
        let world = ClientWorld(.init(tee: true, signer: signers[reports - 1], extraSigners: Array(signers.dropLast())), transport: { cloud in
            Staged(cloud, happenings, name: gatewayStep) { name in
                switch name {
                case "gateway report": try await Self.delay(1.7)
                case "model metadata": try await Self.delay(1.0)
                default: try await Self.delay(2.3)
                }
            }
        })
        let keys = signers.map { hex($0.publicKey) }
        let engine = try VerifySideBySideTests.engine(world) { text in
            let signer = VerifySideBySideTests.signer(ofQuote: text)
            let name = keys.firstIndex(of: signer).map { "report \($0 + 1): CPU evidence" } ?? "gateway quote"
            happenings.begin(name)
            try await Self.delay(name == "gateway quote" ? 0.3 : 1.4)
            happenings.end(name)
        }
        let start = ContinuousClock.now
        let result = try await engine.verify(model: TestCloud.model, forceRefresh: false)
        let took = start.duration(to: .now)
        #expect(result.models.count == reports)
        if ProcessInfo.processInfo.environment["NEARAI_PRINT_TIMELINE"] != nil {
            let c = took.components
            print("verify(model:), \(reports) model report(s), seconds at the live services' speed:\n\(happenings.table(scale: Self.scale))")
            print(String(format: "total %.1f", (Double(c.seconds) + Double(c.attoseconds) / 1e18) * Self.scale))
        }
        let began = happenings.began, ended = happenings.ended
        #expect(began.firstIndex(of: "model metadata")! > began.firstIndex(of: "gateway quote")!)
        #expect(ended.firstIndex(of: "gateway quote")! < ended.firstIndex(of: "model reports")!)
        #expect(abs(began.firstIndex(of: "model metadata")! - began.firstIndex(of: "model reports")!) == 1)
        #expect(happenings.mostAtOnce >= min(reports, 4))
        _ = took
        await closed(engine)
    }
}

@Suite struct RecordedReportsTests {
    static let environment = ProcessInfo.processInfo.environment

    final class Replay: HTTPTransport {
        struct Missing: Error, CustomStringConvertible { let description: String }
        let report: Data
        let amd: URL
        let http: URL
        let missing = Mutex<[String]>([])
        init(report: Data, amd: URL, http: URL) {
            self.report = report
            self.amd = amd
            self.http = http
        }
        func send(_ request: TransportRequest) async throws -> TransportResponse {
            let url = request.url.absoluteString
            if request.purpose == .attestation { return TransportResponse(status: 200, body: report) }
            if request.url.host == "kdsintf.amd.com" {
                let path = request.url.path
                var name = "kds_turin_vcek_" + String(path.split(separator: "/").last ?? "").prefix(16) + ".der"
                if path.hasSuffix("/cert_chain") { name = "kds_turin_cert_chain_20261217.pem" }
                if path.hasSuffix("/crl") { name = "kds_turin_crl_20261217.der" }
                guard let body = try? Data(contentsOf: amd.appendingPathComponent(name)) else { return TransportResponse(status: 404) }
                return TransportResponse(status: 200, body: body)
            }
            let key = Hex.encode(Bytes.sha256(Array((request.method + "\n" + url + "\n").utf8) + [UInt8](request.body ?? Data())).prefix(16))
            guard let data = try? Data(contentsOf: http.appendingPathComponent(key + ".json")),
                let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                missing.withLock { $0.append(request.method + " " + url) }
                throw Missing(description: "not recorded: \(request.method) \(url)")
            }
            let headers = (entry["headers"] as? [String: String] ?? [:]).map { ($0.key, $0.value) }
            return TransportResponse(
                status: entry["status"] as? Int ?? 0, headers: HTTPHeaders(headers), body: Data(base64Encoded: entry["body_b64"] as? String ?? "") ?? Data())
        }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw Missing(description: "no streams") }
    }

    static func flip(_ text: String, at index: Int) -> String {
        var bytes = Array(text.utf8)
        bytes[index] = bytes[index] == UInt8(ascii: "0") ? UInt8(ascii: "1") : UInt8(ascii: "0")
        return String(decoding: bytes, as: UTF8.self)
    }

    static func tamper(_ report: AttestationReport, _ how: String) -> AttestationReport {
        var a = report
        switch how {
        case "nonce": a.nonce = flip(a.nonce, at: 0)
        case "key":
            let address = flip(a.signer!.signingAddress, at: 0)
            a.signer = SigningIdentity(signingAlgorithm: a.signer!.signingAlgorithm, signingAddress: address)
            if !a.signingPublicKey.isEmpty { a.signingPublicKey = address }
        case "quote":
            if a.dstackAttestation.isEmpty {
                a.intelQuote = flip(a.intelQuote, at: 1300)
            } else {
                a.dstackAttestation = flip(a.dstackAttestation, at: 200)
            }
        case "envelope":
            if !a.dstackAttestation.isEmpty { a.dstackAttestation = flip(a.dstackAttestation, at: a.dstackAttestation.utf8.count / 2) }
        case "compose": a.appCompose += " "
        case "gpu":
            if let payload = a.nvidiaPayload {
                var bytes = Array(payload.utf8)
                let marker = Array("\"evidence\"".utf8)
                var at = bytes.count / 2
                for i in 0..<(bytes.count - marker.count) where Array(bytes[i..<(i + marker.count)]) == marker {
                    at = i
                    break
                }
                bytes[at + 40] = bytes[at + 40] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
                a.nvidiaPayload = String(decoding: bytes, as: UTF8.self)
            }
        case "nogpu": a.nvidiaPayload = nil
        case "manager":
            if var manager = a.composeManagerAttestation {
                manager.actions = Array((manager.actions ?? []).dropLast())
                a.composeManagerAttestation = manager
            }
        default: break
        }
        return a
    }

    static func record(_ run: () async throws -> VerifiedAttestation) async -> [String: Any] {
        do {
            let v = try await run()
            let m = v.deployment.runtimeMeasurements
            var manager: Any = NSNull()
            if let c = v.deployment.composeManager { manager = ["actions": c.actions.count, "tcb_status": c.tcbStatus.rawValue] }
            return [
                "ok": true, "tcb_status": v.tcbStatus.rawValue, "advisory_ids": v.advisoryIDs.sorted(), "gpu_evidence": v.gpuEvidence?.rawValue ?? "",
                "signer": v.signer.signingAddress, "signing_public_key": v.signingPublicKey ?? "", "model_name": v.modelName,
                "measurements": [
                    "app_id": m.appID ?? "", "mr_kms": m.mrKMS ?? "", "instance_id": m.instanceID ?? "",
                    "snp_launch_measurement": m.snpLaunchMeasurement ?? "", "os_image_hash": m.osImageHash ?? "", "compose_hash": m.composeHash ?? "",
                ], "compose_sha256": Hex.encode(Bytes.sha256(Array(v.deployment.appCompose.utf8))), "compose_manager": manager,
                "boot_mrtd": v.bootMeasurements?.mrTD ?? "",
            ]
        } catch let error as NearAIError {
            return ["ok": false, "code": error.code.rawValue, "retryable": error.isRetryable, "could_not_check": error.couldNotCheck, "error": "\(error) \(error.details) \(String(describing: error.cause))"]
        } catch {
            return ["ok": false, "code": "", "retryable": false, "error": "\(error)"]
        }
    }

    @Test func recordedReportsVerifyAsUpstreamVerifiesThem() async throws {
        guard let reports = Self.environment["NEARAI_RECORDED_REPORTS"], let http = Self.environment["NEARAI_RECORDED_HTTP"],
            let now = Self.environment["NEARAI_RECORDED_NOW"].flatMap({ ISO8601DateFormatter().date(from: $0) })
        else { return }
        let how = Self.environment["NEARAI_RECORDED_TAMPER"] ?? ""
        let root = URL(fileURLWithPath: reports)
        let calls = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("calls.json"))) as! [[String: Any]]
        var results: [String: Any] = [:]
        var missing: [String] = []
        let names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("reports").path).filter { $0.hasSuffix(".json") }.sorted()
        for file in names {
            let name = String(file.dropLast(5))
            if let only = Self.environment["NEARAI_RECORDED_ONLY"], !only.isEmpty, !only.split(separator: ",").contains(where: { name.hasPrefix($0) }) { continue }
            let call = calls.first { $0["n"] as? Int == Int(name.prefix(2)) }!
            let query = call["query"] as! String
            let nonce = String(query.split(separator: "&").first { $0.hasPrefix("nonce=") }!.dropFirst(6))
            let body = try Data(contentsOf: root.appendingPathComponent("reports/" + file))
            let transport = Replay(report: body, amd: root.appendingPathComponent("amd"), http: URL(fileURLWithPath: http))
            let clock = FixedClock(start: now)
            let environment = SDKEnvironment(transport: transport, clock: clock, caches: VerifiedCaches(clock: clock), verifierLimits: Turin.limits)
            let verifier = AttestationVerifier(environment: environment)
            let top = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            if top["gateway_attestation"] != nil {
                let client = try AttestationClient(
                    apiKey: "test", baseURL: AttestationClient.defaultBaseURL.absoluteString, headers: [:], environment: environment,
                    entropy: FixedEntropy(Hex.decode(nonce + nonce)!))
                let gateway = try await client.fetchGatewayAttestation(signingAlgorithm: .ed25519, tlsBinding: false)
                #expect(gateway.clientBinding.nonce == nonce)
                results[name + "/gateway"] = await Self.record {
                    try await verifier.verifyGatewayAttestation(Self.tamper(gateway.attestation, how), binding: gateway.clientBinding)
                }
                let model = String(query.split(separator: "&").first { $0.hasPrefix("model=") }!.dropFirst(6)).removingPercentEncoding!
                let fetched = try await client.fetchModelAttestations(model: model, signingAlgorithm: .ed25519)
                for (i, report) in fetched.attestations.enumerated() {
                    results["\(name)/model\(i)"] = await Self.record {
                        try await verifier.verifyModelAttestation(Self.tamper(report, how), binding: fetched.clientBinding, requireGPUEvidence: true)
                    }
                }
            } else {
                let report = try AttestationDecoding.decode(GoJSON.read([UInt8](body)), model: true)
                results[name + "/model"] = await Self.record {
                    try await verifier.verifyModelAttestation(Self.tamper(report, how), binding: ClientBinding(nonce: nonce), requireGPUEvidence: true)
                }
            }
            missing += transport.missing.withLock { $0 }
        }
        if let out = Self.environment["NEARAI_RECORDED_OUT"] {
            try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: out))
        }
        if how.isEmpty {
            #expect(missing.isEmpty, "requests with no recorded reply: \(missing)")
            for (name, result) in results { #expect((result as? [String: Any])?["ok"] as? Bool == true, "\(name): \(result)") }
        }
    }
}
