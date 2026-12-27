import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK
@testable import NearAIVerifier

@Suite struct AttestationVerifierTests {
    static func file(_ reference: String) -> [UInt8] { Repo.bytes(String(reference.dropFirst())) }
    static func fileHex(_ value: String) -> String { value.hasPrefix("@") ? hex(file(value)) : value }
    static func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) }
    static func log(_ fields: [String: Any]) -> EventLog? { fields["event_log"].map { EventLog(json: json($0)) } }

    static func attestation(_ f: [String: Any]) -> AttestationReport {
        func text(_ name: String) -> String { f[name] as? String ?? "" }
        var a = AttestationReport(
            nonce: text("nonce"), dstackAttestation: text("dstack_hex"), intelQuote: fileHex(text("intel_quote")), eventLog: log(f),
            appCompose: text("app_compose"), reportedQuoteData: text("report_data"), signingPublicKey: text("signing_public_key"),
            nvidiaPayload: f["nvidia_payload"] as? String, spkiFingerprint: text("tls_cert_fingerprint"), modelName: text("model_name"),
            keyMode: text("key_mode"), instanceID: text("instance_id"))
        if let algorithm = SigningAlgorithm(rawValue: text("signing_algo")) { a.signer = SigningIdentity(signingAlgorithm: algorithm, signingAddress: text("signing_address")) }
        if let dstack = f["dstack"] as? String { a.dstackAttestation = fileHex(dstack) }
        if let m = f["compose_manager"] as? [String: Any] {
            let actions = (m["actions"] as? [[String: Any]] ?? []).map { fields in
                ComposeManagerAction(fields: fields.mapValues { ($0 as? String).map { .string($0) } ?? .strings(($0 as? [Any] ?? []).map { $0 as? String ?? "" }) })
            }
            a.composeManagerAttestation = ComposeManagerAttestation(
                actions: actions, actionsHash: m["actions_hash"] as? String ?? "", nonce: m["nonce"] as? String ?? "", intelQuote: m["quote"] as? String ?? "",
                eventLog: log(m), reportedQuoteData: m["report_data"] as? String ?? "")
        }
        return a
    }

    static func quote(_ q: [String: Any]) -> FixedIntelQuote {
        var fixed = FixedIntelQuote(
            tcbStatus: q["tcb_status"] as! String, advisoryIDs: q["advisory_ids"] as? [String] ?? [], debugEnabled: q["debug_enabled"] as? Bool ?? false,
            reportData: Hex.decode(q["report_data"] as! String) ?? [], mrConfigID: Hex.decode(q["mr_config_id"] as! String) ?? [],
            rtmr3: Hex.decode(q["rtmr3"] as! String) ?? [])
        if let boot = q["boot"] as? [String: String] { fixed.bootMeasurements = MadeResults.boot(boot) }
        return fixed
    }

    static func replies(_ scripted: [[String: Any]]) -> [FixtureTransport.Reply] {
        scripted.map { reply in
            let headers = (reply["headers"] as? [String: String] ?? [:]).map { name, value in
                (name, value.hasPrefix("@") ? String(decoding: file(value), as: UTF8.self) : value)
            }
            return .response(status: reply["status"] as! Int, headers: HTTPHeaders(headers), body: (reply["body"] as? String).map { Data(file($0)) } ?? Data())
        }
    }

    static func intelCollateral(_ spec: [String: Any]) -> IntelTDXCollateral {
        guard let intel = spec["intel"] as? [String: Any] else {
            return IntelTDXCollateral(pckCRL: IntelPCSResponse(body: Data()), tcbInfo: IntelPCSResponse(body: Data()), qeIdentity: IntelPCSResponse(body: Data()), rootCACRL: Data())
        }
        func response(_ name: String) -> IntelPCSResponse {
            let r = intel[name] as! [String: Any]
            let headers = (r["headers"] as? [String: String] ?? [:]).map { ($0.key, String(decoding: file($0.value), as: UTF8.self)) }
            return IntelPCSResponse(body: Data(file(r["body"] as! String)), headers: HTTPHeaders(headers))
        }
        return IntelTDXCollateral(
            pckCRL: response("pck_crl"), tcbInfo: response("tcb_info"), qeIdentity: response("qe_identity"),
            rootCACRL: Data(file(intel["root_ca_crl"] as! String)))
    }

    static func cpuCollateral(_ spec: [String: Any]) -> CPUCollateral {
        guard let amd = spec["amd"] as? [String: String] else { return .intel(intelCollateral(spec)) }
        func bytes(_ name: String) -> Data? { amd[name].map { Data(file($0)) } }
        return .amd(SNPCollateral(crl: bytes("crl") ?? Data(), vcek: bytes("vcek"), chain: bytes("chain")))
    }

    struct Denied: Error {}

    struct Outcome {
        var verified: VerifiedAttestation?
        var error: (any Error)?
        var requests: [String]
        var unexpected: [TransportRequest]
    }

    static func run(_ c: [String: Any], withoutEvidence: Bool = false) async -> Outcome {
        let world = KDSWorld(at: Date(timeIntervalSince1970: TimeInterval(c["now"] as? Int ?? 1_751_328_000)))
        var exchanges: [FixtureTransport.Exchange] = []
        for (url, scripted) in c["pccs"] as? [String: [[String: Any]]] ?? [:] { exchanges.append(.init("GET", URL(string: url)!, replies(scripted))) }
        let kds = c["kds"] as? [String: [[String: Any]]] ?? [:]
        let paths = Turin.detachedReport.paths
        for (kind, path) in [("crl", paths.crlPath), ("vcek", paths.vcekPath!), ("chain", paths.chainPath!)] {
            if let scripted = kds[kind] { exchanges.append(.init("GET", URL(string: Turin.kds + path)!, replies(scripted))) }
        }
        let nvidia = c["nvidia"] as? [String: Any]
        for (target, scripted) in nvidia?["http"] as? [String: [[String: Any]]] ?? [:] {
            let parts = target.split(separator: " ", maxSplits: 1)
            exchanges.append(.init(String(parts[0]), URL(string: String(parts[1]))!, replies(scripted)))
        }
        let transport = FixtureTransport(exchanges)
        var fixedIntel: (@Sendable (String) async throws -> FixedIntelQuote)?
        if let quotes = c["quotes"] as? [String: [String: Any]] {
            let fixed = quotes.mapValues(quote)
            fixedIntel = { text in
                struct UnknownQuote: Error {}
                guard let answer = fixed[text] else { throw UnknownQuote() }
                return answer
            }
        }
        let verifier = AttestationVerifier(
            environment: world.environment(transport), pccsURL: (c["pccs_url"] as? String).flatMap { URL(string: $0) }, kdsURL: nil,
            nrasURL: (nvidia?["nras_url"] as? String).flatMap { URL(string: $0) }, jwksURL: (nvidia?["jwks_url"] as? String).flatMap { URL(string: $0) },
            fixedIntel: fixedIntel, fixedEnvelope: nil)
        let b = c["binding"] as? [String: String] ?? [:]
        let binding = ClientBinding(
            nonce: b["nonce"] ?? "", spkiFingerprint: b["spki_fingerprint"], modelName: b["model_name"], keyMode: b["key_mode"].flatMap(E2EEKeyMode.init(rawValue:)),
            signingAlgorithm: b["signing_algo"].flatMap(SigningAlgorithm.init(rawValue:)))
        let policy = c["policy"] as? [String: Any] ?? [:]
        let accepted = (policy["accepted_tcb_statuses"] as? [String]).map { $0.map(TCBStatus.init(rawValue:)) } ?? AttestationVerifier.defaultAcceptedTCBStatuses
        var deploymentVerifier: DeploymentVerifier?
        switch c["deployment_verifier"] as? String {
        case "accept": deploymentVerifier = { _ in }
        case "reject": deploymentVerifier = { _ in throw Denied() }
        case "reject-unchecked-manager": deploymentVerifier = { deployment in if deployment.composeManagerEvidence == .notChecked { throw Denied() } }
        default: break
        }
        var a = attestation(c["attestation"] as! [String: Any])
        if withoutEvidence { a.nvidiaPayload = nil }
        let supplied = c["collateral"] as? [String: Any]
        var outcome = Outcome(requests: [], unexpected: [])
        do {
            if c["call"] as! String == "verify_gateway_attestation" {
                outcome.verified = try await verifier.verifyGatewayAttestation(
                    a, binding: binding, acceptedTCBStatuses: accepted, collateral: (supplied?["cpu"] as? [String: Any]).map(intelCollateral),
                    deploymentVerifier: deploymentVerifier)
            } else {
                var collateral: ModelCollateral?
                if let supplied {
                    var gpu: GPUCollateral?
                    if !withoutEvidence, let g = supplied["gpu"] as? [String: String] {
                        let reply = try! JSONSerialization.jsonObject(with: Data(file(g["jwt_in"]!))) as! [Any]
                        gpu = GPUCollateral(requestPayload: g["request_payload"]!, attestationJWT: (reply[0] as! [String])[1], trustedJWKS: Data(file(g["jwks"]!)))
                    }
                    collateral = ModelCollateral(
                        cpu: cpuCollateral(supplied["cpu"] as! [String: Any]), gpu: gpu,
                        composeManager: (supplied["compose_manager"] as? [String: Any]).map(intelCollateral))
                }
                let requireGPU = !withoutEvidence && policy["require_gpu_evidence"] as? Bool ?? false
                outcome.verified = try await verifier.verifyModelAttestation(
                    a, binding: binding, acceptedTCBStatuses: accepted, requireGPUEvidence: requireGPU, collateral: collateral,
                    deploymentVerifier: deploymentVerifier)
            }
        } catch {
            outcome.error = error
        }
        outcome.requests = transport.requests.map { request -> String in
            let url = request.url.absoluteString
            guard url.hasPrefix(Turin.kds) else { return request.method + " " + url }
            return "KDS " + (request.url.path.hasSuffix("/crl") ? "crl" : request.url.path.hasSuffix("/cert_chain") ? "chain" : "vcek")
        }.sorted()
        outcome.unexpected = transport.unexpected
        return outcome
    }

    static func measurements(_ m: RuntimeMeasurements) -> [String: Any] {
        [
            "app_id": m.appID ?? "", "mr_kms": m.mrKMS ?? "", "instance_id": m.instanceID ?? "", "snp_launch_measurement": m.snpLaunchMeasurement ?? "",
            "os_image_hash": m.osImageHash ?? "", "compose_hash": m.composeHash ?? "",
        ]
    }

    static func actions(_ list: [ComposeManagerAction]) -> [[String: Any]] {
        list.map { action in
            action.fields.mapValues { value -> Any in
                switch value {
                case .string(let text): text
                case .strings(let list): list
                }
            }
        }
    }

    static func record(_ v: VerifiedAttestation) -> [String: Any] {
        var manager: Any = NSNull()
        if let m = v.deployment.composeManager {
            manager = [
                "actions": actions(m.actions), "tcb_status": m.tcbStatus.rawValue, "advisory_ids": m.advisoryIDs,
                "runtime_measurements": measurements(m.runtimeMeasurements),
            ]
        }
        let boot = v.bootMeasurements
        return [
            "signer": ["signing_algo": v.signer.signingAlgorithm.rawValue, "signing_address": v.signer.signingAddress], "tcb_status": v.tcbStatus.rawValue,
            "advisory_ids": v.advisoryIDs,
            "deployment": [
                "app_compose": v.deployment.appCompose, "runtime_measurements": measurements(v.deployment.runtimeMeasurements), "compose_manager": manager,
            ], "deployment_provenance": v.deploymentProvenance.rawValue, "gpu_evidence": v.gpuEvidence?.rawValue ?? "",
            "signing_public_key": v.signingPublicKey ?? "", "spki_fingerprint": v.spkiFingerprint ?? "", "model_name": v.modelName, "instance_id": v.instanceID,
            "boot_measurements": ["mr_td": boot?.mrTD ?? "", "rtmr0": boot?.rtmr0 ?? "", "rtmr1": boot?.rtmr1 ?? "", "rtmr2": boot?.rtmr2 ?? ""],
        ]
    }

    static var cases: [[String: Any]] {
        let doc = try! JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/attestation-verify.json"))) as! [String: Any]
        return doc["cases"] as! [[String: Any]]
    }

    static func named(_ id: String) -> [String: Any] { cases.first { $0["id"] as? String == id }! }

    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let couldNotCheck: Set<String> = ["tdx-quote-when-the-pccs-is-down", "snp-envelope-when-kds-is-down", "gpu-service-busy"]
        var results: [[String: Any]] = []
        let quick = ProcessInfo.processInfo.environment["NEARAI_FIXED_QUOTE_CASES_ONLY"] != nil
        for c in Self.cases {
            let id = c["id"] as! String
            if quick && c["quotes"] == nil { continue }
            let outcome = await Self.run(c)
            var result: [String: Any] = ["id": id]
            if let verified = outcome.verified {
                result["ok"] = true
                result["result"] = Self.record(verified)
                #expect(verified.report == Self.attestation(c["attestation"] as! [String: Any]), "\(id)")
                #expect(verified.isGateway == (c["call"] as! String == "verify_gateway_attestation"), "\(id)")
            } else if let error = outcome.error as? NearAIError {
                result["ok"] = false
                result["code"] = error.code.rawValue
                result["retryable"] = error.isRetryable
                if error.code == .measurementRTMR3Mismatch, case .string(let reason)? = error.details["reason"] { result["reason"] = reason }
                #expect(error.couldNotCheck == couldNotCheck.contains(id), "\(id): could-not-check must be told apart from refused")
            } else {
                Issue.record("\(id): \(String(describing: outcome.error))")
            }
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let theirs = expected["requests"] as? [String] ?? []
            let ours = withoutDeclaredExtras(id, ours: outcome.requests, expected: theirs, mayAlsoAsk: mayAlsoAsk(c))
            if c["count_requests"] as? Bool ?? true { result["requests"] = ours }
            let strangers = undeclared(id, unscripted: outcome.unexpected, mayAlsoAsk: mayAlsoAsk(c))
            #expect(strangers.isEmpty, "\(id): \(strangers)")
            if c["offline"] as? Bool ?? false { #expect(outcome.requests.isEmpty, "\(id): caller-supplied collateral must fetch nothing") }
            let got = try canonicalJSON(result)
            #expect(try got == canonicalJSON(expected), "\(id): \(got)")
            results.append(result)
        }
        if !quick { try writeCrossCheck("attestation-verify", results) }
    }

    static func expectedOK(_ c: [String: Any]) -> Bool { (c["expect"] as! [String: Any])["ok"] as? Bool == true }
    static func expectedCode(_ c: [String: Any]) -> String? { (c["expect"] as! [String: Any])["code"] as? String }
    static func hasGPUPayload(_ c: [String: Any]) -> Bool { (c["attestation"] as! [String: Any])["nvidia_payload"] != nil }

    @Test func aReportWithoutItsGPUEvidenceAnswersAsBeforeButForNvidia() async throws {
        let cases = Self.cases.filter { $0["call"] as? String == "verify_model_attestation" && $0["quotes"] != nil }
        var withEvidence = 0, became = 0
        for c in cases {
            let id = c["id"] as! String
            let expect = c["expect"] as! [String: Any]
            let outcome = await Self.run(c, withoutEvidence: true)
            let nvidia = c["nvidia"] as? [String: Any]
            let nvidiaURLs = [nvidia?["nras_url"] as? String, nvidia?["jwks_url"] as? String, NVIDIAGPUVerifier.defaultNRASURL.absoluteString, NVIDIAGPUVerifier.defaultJWKSURL.absoluteString].compactMap { $0 }
            #expect(!outcome.requests.contains { request in nvidiaURLs.contains { request.contains($0) } }, "\(id): NVIDIA was asked: \(outcome.requests)")
            let error = outcome.error as? NearAIError
            #expect(outcome.error == nil || error != nil, "\(id): \(String(describing: outcome.error))")
            #expect(error?.code.rawValue.hasPrefix("gpu.") != true, "\(id): a gpu code without asking NVIDIA")
            if let verified = outcome.verified { #expect(verified.gpuEvidence == .notProvided, "\(id)") }
            let whole = expect["code"] as? String, had = Self.hasGPUPayload(c)
            let aboutTheEvidence = whole?.hasPrefix("gpu.") == true || whole == "policy.gpu_evidence_required"
                || (had && (whole == "binding.nonce_mismatch" || (c["collateral"] != nil && whole == "input.invalid")))
            if had { withEvidence += 1 }
            if expect["ok"] as? Bool == true {
                let verified = try #require(outcome.verified, "\(id): \(String(describing: error))")
                var expected = expect["result"] as! [String: Any]
                expected["gpu_evidence"] = "not_provided"
                #expect(NSDictionary(dictionary: expected) == NSDictionary(dictionary: Self.record(verified)), "\(id)")
            } else if let error {
                if error.code.rawValue != whole { #expect(aboutTheEvidence && error.code == .bindingModelPublicKeyMismatch, "\(id): \(whole ?? "") became \(error.code)") }
            } else {
                #expect(aboutTheEvidence, "\(id): \(whole ?? "") became a result")
                became += 1
            }
        }
        #expect(cases.count == 149 && withEvidence == 14 && became >= 8, "\(cases.count) \(withEvidence) \(became)")
    }

    static func envelopeVerifier(reportData: String, measurements: RuntimeMeasurements = RuntimeMeasurements(appID: "a1", snpLaunchMeasurement: "b2", osImageHash: nil, composeHash: "c3"))
        -> AttestationVerifier
    {
        AttestationVerifier(
            environment: KDSWorld().environment(BlockingTransport()), pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil, fixedIntel: nil,
            fixedEnvelope: { _, _ in
                (AuthenticatedQuote(tcbStatus: "UpToDate", advisoryIDs: [], reportData: Hex.decode(reportData)!, mrConfigID: [], rtmr3: [], bootMeasurements: nil), measurements)
            })
    }

    static let nonce = String(repeating: "ab", count: 32)
    static let signer = String(repeating: "aa", count: 32)

    static func envelopeReport() -> AttestationReport {
        AttestationReport(
            nonce: nonce, signer: SigningIdentity(signingAlgorithm: .ed25519, signingAddress: signer), dstackAttestation: "0102", appCompose: "compose",
            signingPublicKey: signer, modelName: "m", instanceID: "i")
    }

    @Test func anEnvelopeReportVerifiesWithItsModuleMeasurements() async throws {
        let v = try await Self.envelopeVerifier(reportData: Self.signer + Self.nonce).verifyModelAttestation(Self.envelopeReport(), binding: ClientBinding(nonce: Self.nonce))
        #expect(v.tcbStatus == .upToDate && v.advisoryIDs.isEmpty && v.bootMeasurements == nil)
        #expect(v.deployment.appCompose == "compose" && v.deployment.runtimeMeasurements.snpLaunchMeasurement == "b2" && v.deployment.runtimeMeasurements.appID == "a1")
        #expect(v.deployment.composeManager == nil && v.deploymentProvenance == .notChecked && v.gpuEvidence == .notProvided)
        #expect(v.signingPublicKey == Self.signer && v.signer.signingAddress == Self.signer && v.modelName == "m" && v.instanceID == "i" && !v.isGateway)
    }

    @Test func anEnvelopeReportIsBoundToTheNonceAndTheSigner() async throws {
        let other = String(repeating: "cd", count: 32)
        await expectThrows(.bindingNonceMismatch) {
            _ = try await Self.envelopeVerifier(reportData: Self.signer + other).verifyModelAttestation(Self.envelopeReport(), binding: ClientBinding(nonce: Self.nonce))
        }
        await expectThrows(.bindingReportDataMismatch) {
            _ = try await Self.envelopeVerifier(reportData: other + Self.nonce).verifyModelAttestation(Self.envelopeReport(), binding: ClientBinding(nonce: Self.nonce))
        }
        var claim = Self.envelopeReport()
        claim.reportedQuoteData = other + Self.nonce
        await expectThrows(.bindingReportDataMismatch) {
            _ = try await Self.envelopeVerifier(reportData: Self.signer + Self.nonce).verifyModelAttestation(claim, binding: ClientBinding(nonce: Self.nonce))
        }
        await expectThrows(.provenanceVerificationFailed) {
            _ = try await Self.envelopeVerifier(reportData: Self.signer + Self.nonce).verifyModelAttestation(
                Self.envelopeReport(), binding: ClientBinding(nonce: Self.nonce),
                deploymentVerifier: { deployment in
                    #expect(deployment.runtimeMeasurements.composeHash == "c3")
                    throw Denied()
                })
        }
    }

    @Test func aCancelledVerificationReturnsNothing() async throws {
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            let outcome = await Self.run(Self.named("model-ok"))
            return outcome.verified == nil && outcome.error is CancellationError
        }
        #expect(await task.value)
    }

    @Test func theDeploymentVerifierSeesTheVerifiedDeployment() async throws {
        let c = Self.named("manager-ok")
        let quotes = (c["quotes"] as! [String: [String: Any]]).mapValues(Self.quote)
        let verifier = AttestationVerifier(
            environment: KDSWorld().environment(BlockingTransport()), pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil,
            fixedIntel: { quotes[$0]! }, fixedEnvelope: nil)
        let seen = LockedBox<MeasuredDeployment?>(nil)
        let b = c["binding"] as! [String: String]
        let v = try await verifier.verifyModelAttestation(
            Self.attestation(c["attestation"] as! [String: Any]), binding: ClientBinding(nonce: b["nonce"]!), deploymentVerifier: { seen.set($0) })
        #expect(seen.value == v.deployment && v.deployment.composeManager?.actions.count == 2 && v.deploymentProvenance == .verified)
        #expect(v.deployment.composeManager?.actions.first?.services == ["model"])
    }

    @Test func aVerifiedAttestationGivesTheNextLayersTheirInputs() async throws {
        let model = try #require(await Self.run(Self.named("ecdsa-model-with-the-04-prefix")).verified)
        let key = try model.e2eeModelKey()
        #expect(key.signingAlgorithm == .ecdsa && key.publicKey == model.signingPublicKey && key.publicKey.utf8.count == 128)
        let gateway = try #require(await Self.run(Self.named("gateway-ok")).verified)
        #expect(gateway.signingPublicKey == nil)
        expectCode(.e2eeModelPublicKeyRequired) { _ = try gateway.e2eeModelKey() }
        let withoutKey = try #require(await Self.run(Self.named("ecdsa-model-without-a-public-key")).verified)
        expectCode(.e2eeModelPublicKeyRequired) { _ = try withoutKey.e2eeModelKey() }
        for (algorithm, length, otherAlgorithm) in [(SigningAlgorithm.ed25519, 32, SigningAlgorithm.ecdsa), (.ecdsa, 20, .ed25519)] {
            func identity(_ byte: String, _ algo: SigningAlgorithm = algorithm) -> SigningIdentity {
                SigningIdentity(signingAlgorithm: algo, signingAddress: String(repeating: byte, count: length))
            }
            let signer = identity("ab")
            let items = [
                VerifiedAttestation.forTest(signer: identity("cd")), .forTest(signer: signer),
                .forTest(signer: SigningIdentity(signingAlgorithm: algorithm, signingAddress: "0X" + String(repeating: "AB", count: length))),
            ]
            func receipt(_ kind: String, _ who: SigningIdentity) -> CompletionSignature { CompletionSignature(kind: .init(rawValue: kind), signedText: "", signature: "", signer: who) }
            let matches = try receipt("provider_tee", signer).modelAttestations(in: items + [items[2]])
            #expect(matches.map(\.signer.signingAddress) == [items[1], items[2], items[2]].map(\.signer.signingAddress))
            #expect(try receipt("provider_tee", signer).modelAttestations(in: [items[1]]).count == 1)
            expectCode(.apiModelAttestationNotFound) { _ = try receipt("provider_tee", signer).modelAttestations(in: []) }
            expectCode(.apiInvalidInput) { _ = try receipt("gateway", signer).modelAttestations(in: items) }
            expectCode(.apiModelAttestationNotFound) { _ = try receipt("provider_tee", identity("ef")).modelAttestations(in: items) }
            expectCode(.apiModelAttestationNotFound) {
                _ = try receipt("provider_tee", SigningIdentity(signingAlgorithm: otherAlgorithm, signingAddress: signer.signingAddress)).modelAttestations(in: items)
            }
        }
    }

    @Test func anEventLogIsReplayedAsUpstreamReplaysIt() throws {
        let compose = Bytes.sha256(Array("{}".utf8))
        func runtime(_ event: String, _ payload: String = "", _ stated: String? = "") -> EventLog.Entry {
            EventLog.Entry(imr: 3, eventType: 0x0800_0001, event: event, eventPayload: payload, digest: stated)
        }
        func digest(_ e: EventLog.Entry) -> [UInt8] {
            Bytes.sha384([UInt8(e.eventType & 255), 0, 0, UInt8(e.eventType >> 24)] + Array((":" + e.event + ":").utf8) + (Hex.decode(e.eventPayload) ?? []))
        }
        func rtmr3(_ entries: [EventLog.Entry]) -> [UInt8] {
            entries.filter { $0.imr == 3 }.reduce([UInt8](repeating: 0, count: 48)) { Bytes.sha384($0 + digest($1)) }
        }
        func replay(_ entries: [EventLog.Entry]) throws -> RuntimeMeasurements { try EventLog.replay(EventLog(entries: entries), expected: rtmr3(entries), composeHash: compose) }
        func refusal(_ entries: [EventLog.Entry]?, _ expected: [UInt8]? = nil) -> NearAIError? {
            do {
                _ = try EventLog.replay(entries.map { EventLog(entries: $0) }, expected: expected ?? rtmr3(entries ?? []), composeHash: compose)
                return nil
            } catch { return error as? NearAIError }
        }
        func mismatch(_ reason: String, _ entries: [EventLog.Entry], _ expected: [UInt8]? = nil) {
            let error = refusal(entries, expected)
            #expect(error?.code == .measurementRTMR3Mismatch && error?.details == ["reason": .string(reason)] && error?.isRetryable == false, "\(reason)")
        }
        func hex(_ byte: String, _ count: Int) -> String { String(repeating: byte, count: count) }
        let ready = runtime("system-ready")
        let boot = [
            EventLog.Entry(imr: 0, eventType: 1, digest: hex("11", 48)), runtime("boot-mode", "ab"),
            runtime("app-id", hex("a1", 20)), runtime("compose-hash", Hex.encode(compose)), runtime("instance-id", "0x" + hex("1D", 20)),
            runtime("mr-kms", hex("aa", 32)), runtime("os-image-hash", hex("05", 32)), ready,
            runtime("app-id", hex("ff", 20)), runtime("compose-hash", hex("ee", 32)),
        ]
        let stated = boot.map { $0.eventType == 0x0800_0001 ? runtime($0.event, $0.eventPayload, "0X" + Hex.encode(digest($0)).uppercased()) : $0 }
        for log in [boot, stated] {
            #expect(
                try replay(log)
                    == RuntimeMeasurements(
                        appID: hex("a1", 20), mrKMS: hex("aa", 32), instanceID: hex("1d", 20), snpLaunchMeasurement: nil, osImageHash: hex("05", 32),
                        composeHash: Hex.encode(compose)))
        }
        let zeros = [UInt8](repeating: 0, count: 48)
        mismatch("replay_mismatch", boot, zeros)
        mismatch("no_events", [EventLog.Entry(imr: 0, eventType: 1, digest: hex("11", 48))], zeros)
        mismatch("no_events", [])
        mismatch("missing_system_ready", Array(boot[..<7]))
        #expect(refusal([runtime("compose-hash", hex("c0", 32)), ready])?.code == .measurementAppComposeMRConfigIDMismatch)
        #expect(refusal(nil)?.code == .measurementEventLogInvalid)
        let bad = [
            EventLog.Entry(eventType: 1, digest: hex("ab", 48)), EventLog.Entry(imr: 0, eventType: 1), EventLog.Entry(imr: 3, eventType: 1, digest: hex("ab", 48)),
            EventLog.Entry(imr: 3, eventType: 1, event: "system-ready", digest: ""), runtime("app-id", "zz"), runtime("app-id", hex("a1", 20), hex("00", 48)),
            runtime("app-id", hex("a1", 20), nil), runtime("app:id"), runtime(":"), runtime("app-id", "0x0x11"),
        ]
        for entry in bad {
            for log in [[entry, ready], [ready, entry]] { #expect(refusal(log)?.code == .measurementEventLogInvalid, "\(entry)") }
        }
        for twice in ["app-id", "mr-kms", "os-image-hash", "compose-hash", "instance-id"] {
            for second in ["", "01"] { #expect(refusal([runtime(twice), runtime(twice, second), ready])?.code == .measurementEventLogInvalid, "\(twice)") }
        }
        #expect(try replay([runtime("instance-id", hex("1d", 19)), ready]).instanceID == nil)
        let empty = try replay([runtime("mr-kms"), runtime("app-id", "0x"), runtime("os-image-hash"), ready])
        #expect(empty.mrKMS == "" && empty.appID == "0x" && empty.osImageHash == "")
        #expect(try replay([ready]) == RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))
    }

    @Test func anAbsentMeasurementIsNilNeverEmpty() async throws {
        let none = RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil)
        let module = RuntimeMeasurements(appID: "", mrKMS: "", instanceID: "", snpLaunchMeasurement: "", osImageHash: "", composeHash: "")
        #expect(module.absentAsNil == none)
        let v = try await Self.envelopeVerifier(reportData: Self.signer + Self.nonce, measurements: module)
            .verifyModelAttestation(Self.envelopeReport(), binding: ClientBinding(nonce: Self.nonce))
        #expect(v.deployment.runtimeMeasurements == none)
    }

    @Test func theDefaultsAreUpstreams() {
        #expect(AttestationVerifier.defaultAcceptedTCBStatuses == [.upToDate, .outOfDate, .tdRelaunchAdvised])
        #expect(DeploymentProvenance.notChecked.rawValue == "not_checked" && DeploymentProvenance.verified.rawValue == "verified")
        #expect(GPUEvidence.notProvided.rawValue == "not_provided" && GPUEvidence.verified.rawValue == "verified")
    }
}

@Suite struct TDXResultChecksTests {
    static var baseline: [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/go/internal/dcap/testdata/native_verified_report.json"))) as! [String: Any]
    }

    static func core(_ baseline: [String: Any], _ status: String, debug: Bool, lengths: (Int, Int, Int), policy: TCBPolicy) throws -> String {
        var json = baseline
        var report = json["report"] as! [String: Any]
        func sized(_ name: String, _ bytes: Int) { report[name] = String(((report[name] as! String) + String(repeating: "0", count: 128)).prefix(bytes * 2)) }
        sized("report_data", lengths.0)
        sized("mr_config_id", lengths.1)
        sized("rt_mr3", lengths.2)
        report["td_attributes"] = (debug ? "01" : "00") + (report["td_attributes"] as! String).dropFirst(2)
        json["report"] = report
        json["status"] = status
        let verified = try VerifiedReport(json: JSONSerialization.data(withJSONObject: json))
        do {
            _ = try HardwareClaims(verifiedTDX: verified, policy: policy)
            return "ok"
        } catch VerifierError.check(let code, _, let details) {
            return code + (details["actual"].map { " \($0)" } ?? "")
        }
    }

    static func seam(_ status: String, debug: Bool, lengths: (Int, Int, Int), policy: TCBPolicy) -> String {
        let fixed = FixedIntelQuote(
            tcbStatus: status, advisoryIDs: [], debugEnabled: debug, reportData: [UInt8](repeating: 0, count: lengths.0),
            mrConfigID: [UInt8](repeating: 0, count: lengths.1), rtmr3: [UInt8](repeating: 0, count: lengths.2))
        do {
            _ = try fixed.accepted(by: policy)
            return "ok"
        } catch let error as NearAIError {
            if case .string(let actual)? = error.details["actual"] { return error.code.rawValue + " " + actual }
            return error.code.rawValue
        } catch {
            return "\(error)"
        }
    }

    @Test func theCoreAndTheFixedAnswersAgreeOnEveryResult() throws {
        let baseline = Self.baseline
        let statuses = TCBPolicy.knownStatuses.map(\.rawValue).sorted() + ["Bogus", "", "uptodate"]
        let shapes = [(64, 48, 48), (63, 48, 48), (64, 47, 48), (64, 48, 47), (0, 48, 48)]
        var seen: [String: Int] = [:]
        var combinations = 0
        for status in statuses {
            for debug in [false, true] {
                for shape in shapes {
                    for policy in [TCBPolicy(), TCBPolicy(acceptedStatuses: [TCBStatus(rawValue: status)]), TCBPolicy(acceptedStatuses: ["UpToDate"]), TCBPolicy(acceptedStatuses: []), TCBPolicy(acceptedStatuses: statuses.map { TCBStatus(rawValue: $0) })] {
                        let answer = try Self.core(baseline, status, debug: debug, lengths: shape, policy: policy)
                        #expect(answer == Self.seam(status, debug: debug, lengths: shape, policy: policy), "\(status) debug=\(debug) \(shape) \(policy.acceptedStatuses.map { $0.rawValue })")
                        seen[String(answer.split(separator: " ").first ?? ""), default: 0] += 1
                        combinations += 1
                    }
                }
            }
        }
        #expect(combinations == 13 * 2 * 5 * 5)
        #expect(Set(seen.keys) == ["ok", "quote.invalid_result", "policy.debug_enabled", "policy.tcb_status_not_allowed"])
        #expect(seen.values.allSatisfy { $0 >= 10 }, "\(seen)")
        #expect(Self.seam("Bogus", debug: true, lengths: (63, 48, 48), policy: TCBPolicy(acceptedStatuses: [])) == "quote.invalid_result")
        #expect(Self.seam("Bogus", debug: true, lengths: (64, 48, 48), policy: TCBPolicy(acceptedStatuses: [])) == "quote.invalid_result")
        #expect(Self.seam("Revoked", debug: true, lengths: (64, 48, 48), policy: TCBPolicy(acceptedStatuses: [])) == "policy.debug_enabled")
        #expect(Self.seam("Revoked", debug: false, lengths: (64, 48, 48), policy: TCBPolicy()) == "policy.tcb_status_not_allowed Revoked")
    }
}
