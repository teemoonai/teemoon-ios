import Foundation
import NearAIInferenceSDKTestSupport
import Testing

@testable import NearAIInferenceSDK
@testable import NearAIVerifier

enum MadeResults {
    static func intel(
        _ tcbStatus: String, reportData: String, mrConfigID: String, rtmr3: String, advisoryIDs: [String] = [], debug: Bool = false,
        type: String = "TD10", boot: [String: String]? = nil
    ) throws -> QuoteVerificationResult {
        var json = TDXResultChecksTests.baseline
        var report = json["report"] as! [String: Any]
        report["type"] = type
        report["report_data"] = reportData
        report["mr_config_id"] = mrConfigID
        report["rt_mr3"] = rtmr3
        report["td_attributes"] = (debug ? "01" : "00") + (report["td_attributes"] as! String).dropFirst(2)
        if let boot {
            for (field, name) in ["mr_td": "mr_td", "rt_mr0": "rtmr0", "rt_mr1": "rtmr1", "rt_mr2": "rtmr2"] { report[field] = boot[name] ?? NSNull() }
        }
        json["report"] = report
        json["status"] = tcbStatus
        json["advisory_ids"] = advisoryIDs
        return try QuoteVerificationResult(verified: VerifiedReport(json: JSONSerialization.data(withJSONObject: json)))
    }

    static func intel(_ q: [String: Any]) throws -> QuoteVerificationResult {
        try intel(
            q["tcb_status"] as! String, reportData: q["report_data"] as! String, mrConfigID: q["mr_config_id"] as! String, rtmr3: q["rtmr3"] as! String,
            advisoryIDs: q["advisory_ids"] as? [String] ?? [], debug: q["debug_enabled"] as? Bool ?? false, boot: q["boot"] as? [String: String])
    }

    static func boot(_ named: [String: String]) -> TDXBootMeasurements {
        try! intel("UpToDate", reportData: "", mrConfigID: "", rtmr3: "", boot: named).bootMeasurements
    }

    static func intelOfCloud(_ quote: String, debug: Bool = false) throws -> QuoteVerificationResult {
        var q = try JSONSerialization.jsonObject(with: Data(quote.utf8)) as! [String: Any]
        q["debug_enabled"] = debug || q["debug"] as? Bool ?? false
        return try intel(q)
    }

    static func amd(reportData: String, hostData: String, measurement: String) -> SNPReportVerificationResult {
        SNPReportVerificationResult(claims: HardwareClaims(kind: "sev-snp", reportData: reportData, hostData: hostData, measurement: measurement))
    }
}

extension IntelCPUVerifier {
    func verify(quote: Data, policy: TCBPolicy = TCBPolicy()) async throws -> HardwareClaims {
        try await callAsFunction(Hex.encode([UInt8](quote))).accepted(by: policy)
    }

    func verify(quoteHex: String, policy: TCBPolicy = TCBPolicy()) async throws -> HardwareClaims {
        try await callAsFunction(quoteHex).accepted(by: policy)
    }
}

final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    func note(_ what: String) { lock.withLock { seen.append(what) } }
    var all: [String] { lock.withLock { seen } }
}

@Suite struct VerifierCallbacksTests {
    struct Plain: Error, Equatable { let text: String }

    static var cases: [[String: Any]] {
        (try! JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/verifier-callbacks.json"))) as! [String: Any])["cases"] as! [[String: Any]]
    }

    static func named(_ id: String) -> [String: Any] { cases.first { $0["id"] as? String == id }! }

    static func environment(_ transport: any HTTPTransport = BlockingTransport()) -> SDKEnvironment {
        KDSWorld(at: Date(timeIntervalSince1970: 1_751_328_000)).environment(transport)
    }

    static func thrown(_ spec: [String: Any]) -> (any Error)? {
        guard let t = spec["throws"] as? [String: Any] else { return nil }
        if let code = t["code"] as? String { return NearAIError(ErrorCode(code), isRetryable: t["retryable"] as? Bool ?? false) }
        return Plain(text: t["text"] as! String)
    }

    static func outcome<T>(_ spec: [String: Any], _ make: () throws -> T) -> Result<T, any Error> {
        if let error = thrown(spec) { return .failure(error) }
        return Result { try make() }
    }

    static var emptyCollateral: IntelTDXCollateral {
        let empty = IntelPCSResponse(body: Data())
        return IntelTDXCollateral(pckCRL: empty, tcbInfo: empty, qeIdentity: empty, rootCACRL: Data())
    }

    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        #expect(Self.cases.count == 51)
        var results: [[String: Any]] = []
        for c in Self.cases {
            let id = c["id"] as! String
            let intelAsked = Asked(), amdAsked = Asked(), gpuAsked = Asked()
            var cpu = CPUVerifiers(), gpu = GPUVerifiers()
            if let answers = c["intel"] as? [String: [String: Any]] {
                let made = answers.mapValues { q in Self.outcome(q) { try MadeResults.intel(q) } }
                cpu.intel = IntelCPUVerifier { quote in
                    intelAsked.note(quote)
                    return try made[quote]!.get()
                }
            }
            if let a = c["amd"] as? [String: Any] {
                let made = Self.outcome(a) { MadeResults.amd(reportData: a["report_data"] as! String, hostData: a["host_data"] as! String, measurement: a["measurement"] as! String) }
                cpu.amd = AMDCPUVerifier { report in
                    amdAsked.note(([report.report] + report.certChain).map { hex($0) }.joined(separator: ","))
                    return try made.get()
                }
            }
            if let g = c["gpu"] as? [String: Any] {
                let made = Self.outcome(g) {}
                gpu.nvidia = NVIDIAGPUVerifier { payload in
                    gpuAsked.note(payload)
                    try made.get()
                }
            }
            let transport = BlockingTransport()
            let verifier = AttestationVerifier(environment: Self.environment(transport))
            let report = AttestationVerifierTests.attestation(c["attestation"] as! [String: Any])
            let binding = ClientBinding(nonce: (c["binding"] as! [String: Any])["nonce"] as! String)
            let policy = c["policy"] as? [String: Any] ?? [:]
            let accepted = (policy["accepted_tcb_statuses"] as? [String]).map { $0.map(TCBStatus.init(rawValue:)) } ?? AttestationVerifier.defaultAcceptedTCBStatuses
            let requireGPU = policy["require_gpu_evidence"] as? Bool ?? false
            var deployment: DeploymentVerifier?
            switch c["deployment_verifier"] as? String {
            case "accept": deployment = { _ in }
            case "reject": deployment = { _ in throw Plain(text: "denied") }
            default: break
            }
            let supplied = c["collateral"] != nil
            var result: [String: Any] = ["id": id]
            do {
                let v: VerifiedAttestation
                switch c["call"] as! String {
                case "verify_gateway_attestation":
                    v = try await verifier.verifyGatewayAttestation(
                        report, binding: binding, acceptedTCBStatuses: accepted, collateral: supplied ? Self.emptyCollateral : nil, cpu: cpu, deploymentVerifier: deployment)
                default:
                    v = try await verifier.verifyModelAttestation(
                        report, binding: binding, acceptedTCBStatuses: accepted, requireGPUEvidence: requireGPU,
                        collateral: supplied ? ModelCollateral(cpu: .intel(Self.emptyCollateral)) : nil, cpu: cpu, gpu: gpu, deploymentVerifier: deployment)
                }
                result["ok"] = true
                result["result"] = [
                    "tcb_status": v.tcbStatus.rawValue, "advisory_ids": v.advisoryIDs, "gpu_evidence": v.gpuEvidence?.rawValue ?? "",
                    "deployment_provenance": v.deploymentProvenance.rawValue,
                    "snp_launch_measurement": v.deployment.runtimeMeasurements.snpLaunchMeasurement ?? "",
                    "compose_manager": v.deployment.composeManager.map { $0.tcbStatus.rawValue as Any } ?? NSNull(),
                ] as [String: Any]
            } catch {
                let known = error as? NearAIError
                if known == nil { #expect(error is Plain, "\(id): \(error)") }
                result["ok"] = false
                result["code"] = known?.code.rawValue ?? ""
                result["retryable"] = known?.isRetryable ?? false
            }
            result["calls"] = ["intel": intelAsked.all.sorted(), "amd": amdAsked.all, "gpu": gpuAsked.all]
            #expect(transport.attempts.isEmpty, "\(id): \(transport.attempts.map(\.url))")
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let got = try canonicalJSON(result)
            #expect(try got == canonicalJSON(expected), "\(id): \(got)")
            results.append(result)
        }
        try writeCrossCheck("verifier-callbacks", results)
    }

    static func quote(_ id: String) throws -> QuoteVerificationResult { try MadeResults.intel((named(id)["intel"] as! [String: [String: Any]])["ff"]!) }

    static func model(_ id: String, cpu: CPUVerifiers = CPUVerifiers(), gpu: GPUVerifiers = GPUVerifiers()) async throws -> VerifiedAttestation {
        let c = named(id)
        return try await AttestationVerifier(environment: environment()).verifyModelAttestation(
            AttestationVerifierTests.attestation(c["attestation"] as! [String: Any]), binding: ClientBinding(nonce: (c["binding"] as! [String: Any])["nonce"] as! String),
            cpu: cpu, gpu: gpu)
    }

    @Test func defaultIntelCPUVerifierRejectsMalformedQuote() async {
        let intel = IntelCPUVerifier.default(environment: Self.environment())
        for quote in ["ff", "", "zz"] {
            let error = await nearAIError { try await intel(quote) }
            #expect(error?.code == .quoteVerificationFailed, "\(quote)")
        }
    }

    @Test func defaultVerifiersRejectBaseURLQueriesAndAllFragments() async throws {
        let e = Self.environment()
        for suffix in ["?route=one", "#section", "?", "#", "?route=one#section"] {
            let target = try #require(URL(string: "https://example.com/proxy/attest" + suffix))
            func check(_ field: String, _ call: () async throws -> Void) async {
                let error = await nearAIError { try await call() }
                #expect(error?.code == .inputInvalid && error?.isRetryable == false && error?.details == ["field": .string(field), "reason": "invalid_url"], "\(field) with \(suffix)")
            }
            await check("pccsURL") { _ = try await IntelCPUVerifier.default(pccsURL: target, environment: e)("") }
            await check("kdsURL") { _ = try await AMDCPUVerifier.default(kdsURL: target, environment: e)(SNPReport(report: Data())) }
            if suffix.contains("#") {
                await check("NRASURL") { try await NVIDIAGPUVerifier.default(nrasURL: target, environment: e).verify(payload: "") }
                await check("JWKSURL") { try await NVIDIAGPUVerifier.default(jwksURL: target, environment: e).verify(payload: "") }
            }
        }
    }

    @Test func cpuCallbackErrorsAreUpstreams() async {
        let original = NearAIError(.quoteCollateralUnavailable, details: ["reason": "busy"], isRetryable: true)
        let kept = await nearAIError { try await Self.model("intel-up-to-date", cpu: CPUVerifiers(intel: IntelCPUVerifier { _ in throw original })) }
        #expect(kept?.code == original.code && kept?.isRetryable == true && kept?.details == original.details)
        let failed = await nearAIError { try await Self.model("intel-up-to-date", cpu: CPUVerifiers(intel: IntelCPUVerifier { _ in throw Plain(text: "untrusted") })) }
        #expect(failed?.code == .quoteVerificationFailed && failed?.cause as? Plain == Plain(text: "untrusted") && failed?.couldNotCheck == false)
    }

    @Test func customAMDCPUVerifierReplacesTheBuiltIn() async {
        let without = await nearAIError { try await Self.model("amd-ok") }
        #expect(without?.code == .quoteVerificationFailed)
        let report = AttestationVerifierTests.attestation(Self.named("amd-ok")["attestation"] as! [String: Any])
        let params = await nearAIError { try await AttestationVerifier(environment: Self.environment()).modelCPUCollateralParams(report) }
        #expect(params?.code == .quoteVerificationFailed)
        let asked = Asked()
        let intelOnly = CPUVerifiers(intel: IntelCPUVerifier { quote in
            asked.note(quote)
            throw Plain(text: "an SEV-SNP report has no quote")
        })
        let other = await nearAIError { try await Self.model("amd-ok", cpu: intelOnly) }
        #expect(other?.code == .quoteVerificationFailed && asked.all.isEmpty)
    }

    @Test func gpuServiceURLs() async throws {
        let quote = try Self.quote("gpu-returns")
        for (given, asked) in [(nil, NVIDIAGPUVerifier.defaultNRASURL.absoluteString), ("https://attestation.example/attest", "https://attestation.example/attest")] as [(String?, String)] {
            let transport = FixtureTransport([
                .init("GET", NVIDIAGPUVerifier.defaultJWKSURL, [.response(status: 200, body: Data(#"{"keys":[]}"#.utf8)), .response(status: 200, body: Data(#"{"keys":[]}"#.utf8))]),
                .init("POST", URL(string: asked)!, [.response(status: 200, body: Data(#"[["JWT","invalid-test-token"]]"#.utf8))]),
            ])
            let gpu = GPUVerifiers(nvidia: .default(nrasURL: given.flatMap { URL(string: $0) }, environment: Self.environment(transport)))
            let error = await nearAIError { try await Self.model("gpu-returns", cpu: CPUVerifiers(intel: IntelCPUVerifier { _ in quote }), gpu: gpu) }
            #expect(error?.code == .gpuJWTVerificationFailed)
            #expect(transport.requests.map { "\($0.method) \($0.url.absoluteString)" }.sorted() == ["GET \(NVIDIAGPUVerifier.defaultJWKSURL.absoluteString)", "POST \(asked)"])
        }
    }

    @Test func aBareResultSaysWhatTheQuoteSaysAndAppliesNoPolicy() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let result = try await world.intel(IntelFixture.pccs())(hex(IntelFixture.quote))
        let claims = try await world.intel(BlockingTransport()).verify(quote: Data(IntelFixture.quote))
        #expect(result.tcbStatus == .upToDate && !result.debugEnabled && result.bootMeasurements == claims.bootMeasurements)
        #expect(hex(result.reportData) == claims.reportData && hex(result.mrConfigID) == claims.mrConfigID && hex(result.rtmr3) == claims.rtmr3)
        let zeros = String(repeating: "00", count: 48)
        let refused = try MadeResults.intel("Revoked", reportData: zeros + String(repeating: "00", count: 16), mrConfigID: zeros, rtmr3: zeros, advisoryIDs: ["INTEL-SA-00001"], debug: true)
        let bare = IntelCPUVerifier { _ in refused }
        let said = try await bare("ff")
        #expect(said.debugEnabled && said.tcbStatus == .revoked && said.advisoryIDs == ["INTEL-SA-00001"])
        let error = await nearAIError { try await bare.verify(quote: Data([1])) }
        #expect(error?.code == .policyDebugEnabled)
        #expect(throws: (any Error).self) { try MadeResults.intel("UpToDate", reportData: "", mrConfigID: "", rtmr3: "", type: "ENCLAVE") }
    }

    @Test func aBareAMDResultIsTheReportsOwnBytes() async throws {
        let transport = FixtureTransport([Turin.ok(Turin.crlURL, Turin.crl)])
        let result = try await KDSWorld().verifier(transport)(Turin.embeddedReport.report)
        let report = [UInt8](Turin.embeddedReport.report.report)
        #expect([UInt8](result.reportData) == Array(report[0x50..<0x90]) && [UInt8](result.measurement) == Array(report[0x90..<0xc0]))
        #expect([UInt8](result.hostData) == Array(report[0xc0..<0xe0]) && transport.requests.count == 1)
    }

    @Test func anAMDResultIsAcceptedOnlyByAPolicyThatAcceptsUpToDate() throws {
        let result = MadeResults.amd(reportData: String(repeating: "00", count: 64), hostData: String(repeating: "00", count: 32), measurement: String(repeating: "00", count: 48))
        #expect(try result.accepted(by: TCBPolicy()).kind == "sev-snp")
        let error = #expect(throws: NearAIError.self) { try result.accepted(by: TCBPolicy(acceptedStatuses: [.outOfDate])) }
        #expect(error?.code == .policyTCBStatusNotAllowed && error?.details["actual"] == "UpToDate")
    }

    @Test func aRecordingWrapperRunsTheDefaultOnce() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs()
        let own = world.intel(transport)
        let kept = Asked()
        let wrapper = IntelCPUVerifier { quote in
            let result = try await own(quote)
            kept.note(hex(result.reportData))
            return result
        }
        let attested = try await AttestationVerifier(environment: world.environment(BlockingTransport()))
            .attestedTDX(quoteHex: hex(IntelFixture.quote), policy: TCBPolicy(), verifier: wrapper)
        #expect(kept.all == [attested.reportData])
        #expect(Set(transport.requests.map(\.url)).count == transport.requests.count, "a document was asked for twice")
    }

    @Test func aCallbacksOwnCancellationIsAFailure() async throws {
        let cpu = await nearAIError { try await Self.model("intel-up-to-date", cpu: CPUVerifiers(intel: IntelCPUVerifier { _ in throw CancellationError() })) }
        #expect(cpu?.code == .quoteVerificationFailed && cpu?.cause is CancellationError)
        let quote = try Self.quote("gpu-returns")
        let gpu = await nearAIError {
            try await Self.model("gpu-returns", cpu: CPUVerifiers(intel: IntelCPUVerifier { _ in quote }), gpu: GPUVerifiers(nvidia: NVIDIAGPUVerifier { _ in throw CancellationError() }))
        }
        #expect(gpu?.code == .gpuNRASRequestFailed && gpu?.isRetryable == true && gpu?.cause is CancellationError)
    }

    @Test func aGPUCallbackIsAskedOnceAndAfterEveryOtherCheck() async throws {
        let quote = try Self.quote("gpu-returns"), asked = Asked(), c = Self.named("gpu-returns")
        let cpu = CPUVerifiers(intel: IntelCPUVerifier { _ in try await Task.sleep(for: .milliseconds(50)); return quote })
        let gpu = GPUVerifiers(nvidia: NVIDIAGPUVerifier { asked.note($0) })
        let error = await nearAIError {
            try await AttestationVerifier(environment: Self.environment()).verifyModelAttestation(
                AttestationVerifierTests.attestation(c["attestation"] as! [String: Any]), binding: ClientBinding(nonce: (c["binding"] as! [String: Any])["nonce"] as! String),
                cpu: cpu, gpu: gpu, deploymentVerifier: { _ in
                    try await Task.sleep(for: .milliseconds(50))
                    throw Plain(text: "denied")
                })
        }
        #expect(error?.code == .provenanceVerificationFailed && asked.all.isEmpty)
        #expect(try await Self.model("gpu-returns", cpu: cpu, gpu: gpu).gpuEvidence == .verified)
        #expect(asked.all.count == 1)
    }

    @Test func aGatewaysComposeManagerQuoteIsNotLookedAt() async throws {
        let c = Self.named("manager-by-the-same-callback"), asked = Asked()
        let quotes = try (c["intel"] as! [String: [String: Any]]).mapValues { try MadeResults.intel($0) }
        let cpu = CPUVerifiers(intel: IntelCPUVerifier { asked.note($0); return quotes[$0]! })
        let verified = try await AttestationVerifier(environment: Self.environment()).verifyGatewayAttestation(
            AttestationVerifierTests.attestation(c["attestation"] as! [String: Any]), binding: ClientBinding(nonce: (c["binding"] as! [String: Any])["nonce"] as! String), cpu: cpu)
        #expect(verified.deployment.composeManager == nil && asked.all == ["ff"])
    }

    @Test func aCancelledCallReturnsNothingWhateverTheCallbackDoes() async throws {
        let quote = try Self.quote("gpu-returns")
        let asked = Asked(), release = LockedBox(false)
        let gpu = GPUVerifiers(nvidia: NVIDIAGPUVerifier { payload in
            asked.note(payload)
            while !release.value { await Task.yield() }
        })
        let running = Task { try await Self.model("gpu-returns", cpu: CPUVerifiers(intel: IntelCPUVerifier { _ in quote }), gpu: gpu) }
        try await until { !asked.all.isEmpty }
        running.cancel()
        release.set(true)
        await #expect(throws: CancellationError.self) { _ = try await running.value }
    }

    static func clientEnvironment(_ cloud: TestCloud) -> SDKEnvironment {
        let clock = FixedClock(start: Date(timeIntervalSince1970: 1_800_000_000))
        return SDKEnvironment(transport: cloud, clock: clock, caches: VerifiedCaches(clock: clock))
    }

    static func recording(_ asked: Asked, debug: Bool = false) -> CPUVerifiers {
        CPUVerifiers(intel: IntelCPUVerifier { quote in
            asked.note(quote)
            return try MadeResults.intelOfCloud(quote, debug: debug)
        })
    }

    @Test func theInferenceClientUsesTheCallbacksForTheGatewayAndTheModels() async throws {
        var options = TestCloud.Options()
        options.tee = true
        let cloud = TestCloud(options)
        let gateway = Asked(), models = Asked()
        let client = try InferenceClient(
            apiKey: "test", baseURL: URL(string: TestCloud.base)!, cpu: Self.recording(models), gpu: GPUVerifiers(nvidia: NVIDIAGPUVerifier { _ in }),
            gatewayCPU: Self.recording(gateway), environment: Self.clientEnvironment(cloud))
        let verified = try await client.verify(model: TestCloud.model)
        #expect(gateway.all.count == 1 && models.all.count == verified.models.count && !models.all.isEmpty)
        #expect(verified.models.allSatisfy { $0.gpuEvidence == .notProvided })
        _ = try await client.verify(model: TestCloud.model)
        #expect(gateway.all.count == 1)
        await client.close()
        let refusing = TestCloud(options)
        let refused = try InferenceClient(
            apiKey: "test", baseURL: URL(string: TestCloud.base)!, gatewayCPU: Self.recording(Asked(), debug: true), environment: Self.clientEnvironment(refusing))
        await expectThrows(.policyDebugEnabled) { _ = try await refused.verify(model: TestCloud.model) }
        #expect(refusing.requests.allSatisfy { $0.headers["Authorization"] == nil }, "a request with the key left for a gateway that was refused")
        await refused.close()
    }
}
