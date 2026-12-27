import Foundation
import Testing

@testable import NearAIVerifier

#if os(macOS) || os(Linux)
@Suite(.serialized) struct PublicSurfaceTests {
    @Test func appCodeCompiles() throws {
        try expectCompiles("""
            import Foundation
            import NearAIInferenceSDK
            import NearAIVerifier
            func use(_ snp: SNPTDXVerifier, _ dcap: DCAPVerifier, _ claims: HardwareClaims, _ report: VerifiedReport,
                     _ collateral: QuoteCollateralV3) throws {
                _ = try snp.verifyDeployment(attestation: "", appCompose: "", claims: claims)
                _ = try HardwareClaims(verifiedTDX: report, policy: TCBPolicy())
                let prepared = try snp.prepare(attestation: "")
                let snpReport = prepared.snpReport ?? SNPReport(report: Data(), certChain: [Data()])
                let paths: SNPCollateralPaths = try snp.snpCollateralPaths(report: snpReport)
                _ = paths.vcekPath
                _ = try snp.verifySNPReport(report: snpReport, collateral: SNPCollateral(crl: Data()), now: 0, policy: TCBPolicy())
                let boot: TDXBootMeasurements? = claims.bootMeasurements
                _ = boot?.mrTD
                _ = try snp.verifyDeployment(attestation: "", appCompose: "", claims: claims).appID
                _ = try dcap.verify(quote: Data(), collateral: collateral, now: 0)
                _ = claims.reportData
                _ = report.status
            }
            _ = try? SNPTDXVerifier()
            // the typed engine failure is public, so an app can tell it from a rejection
            func why(_ e: VerifierError) -> EngineUnavailableReason? {
                if case .engineUnavailable(let reason, _) = e { return reason }
                return nil
            }
            """)
        try expectCompiles("""
            import Foundation
            import NearAIInferenceSDK
            import NearAIVerifier
            func use(_ r: TransportRequest, _ a: VerifiedAttestation, _ s: CompletionSignature, _ o: OHTTPAttestation, _ t: any HTTPTransport) throws {
                let k: E2EEModelKey = try a.e2eeModelKey()
                let p = try PreparedE2EEChatRequest(request: r, key: k, version: .v4, keyMode: nil)
                _ = try PreparedE2EEChatRequest(v4Request: r, key: k, endpointPath: "", keyMode: nil)
                _ = try p.decryptJSON(Data())
                try a.verifyModelResponse(request: Data(), response: Data(), signature: s)
                try a.verifyGatewayResponse(request: Data(), response: Data(), signature: s)
                let config: VerifiedOHTTPKeyConfig = try a.verifyOHTTPKeyConfig(o)
                _ = config.bytes
                _ = try OHTTPTransport(keyConfig: config, baseURL: r.url, base: t, forwardedHeaders: [])
                _ = try s.modelAttestations(in: [a]).first?.signer
            }
            """)
        try expectCompiles("""
            import Foundation
            import NearAIInferenceSDK
            import NearAIVerifier
            func use(_ e: SDKEnvironment, _ extra: ModelCollateral, _ intel: IntelTDXCollateral) async throws {
                let client = try AttestationClient(apiKey: "key", environment: e)
                let verifier = AttestationVerifier(environment: e)
                let gateway = try await client.fetchGatewayAttestation()
                let g: VerifiedAttestation = try await verifier.verifyGatewayAttestation(gateway.attestation, binding: gateway.clientBinding)
                let models = try await client.fetchModelAttestations(model: "m")
                for report in models.attestations {
                    _ = try await verifier.verifyModelAttestation(report, binding: models.clientBinding, requireGPUEvidence: true)
                }
                _ = try await AttestationVerifier().verifyModelAttestation(
                    models.attestations[0], binding: ClientBinding(nonce: ""), acceptedTCBStatuses: [.upToDate], collateral: extra,
                    deploymentVerifier: { deployment in _ = deployment.composeManager?.actions.first?.image })
                _ = try await verifier.verifyGatewayAttestation(gateway.attestation, binding: gateway.clientBinding, collateral: intel)
                switch g.tcbStatus {
                case .upToDate: break
                default: break
                }
                _ = g.deployment.runtimeMeasurements.composeHash
                _ = g.gpuEvidence == .verified
                _ = g.deploymentProvenance == .notChecked
                _ = g.report.eventLog?.entries?.first?.imr
                _ = try await client.fetchModelMetadata(model: "m").supportsNearModelAttestation
                _ = try await client.fetchCompletionSignature(id: "i", signingAlgorithm: .ed25519)
                _ = try await AttestationClient(baseURL: AttestationClient.defaultBaseURL).fetchModelAttestations(model: "m", keyMode: .ephemeral)
            }
            _ = EventLog(entries: [EventLog.Entry(imr: 3, digest: "")])
            _ = ComposeManagerAction(fields: ["action": .string("a"), "services": .strings(["s"])]).services
            _ = ModelCollateral(cpu: .amd(SNPCollateral(crl: Data())), gpu: GPUCollateral(requestPayload: "", attestationJWT: "", trustedJWKS: Data()))
            """)
        try expectCompiles("""
            import Foundation
            import NearAIInferenceSDK
            import NearAIVerifier
            func use(_ e: SDKEnvironment, _ quote: Data, _ report: SNPReport, _ a: AttestationReport) async throws {
                let quoteHex = quote.map { String(format: "%02x", $0) }.joined()
                let claims: QuoteVerificationResult = try await IntelCPUVerifier.default()(quoteHex)
                _ = try await IntelCPUVerifier.default(pccsURL: URL(string: "https://pccs.example"), environment: e)(quoteHex)
                let _: HardwareClaims = try await AMDCPUVerifier.default(environment: e).verify(report: report)
                try await NVIDIAGPUVerifier.default().verify(payload: a.nvidiaPayload ?? "")
                try await NVIDIAGPUVerifier.default(nrasURL: NVIDIAGPUVerifier.defaultNRASURL, jwksURL: NVIDIAGPUVerifier.defaultJWKSURL, environment: e).verify(payload: "")
                let params: ModelCollateralParams = try await AttestationVerifier().modelCollateralParams(a)
                if case .intel(let intel) = params.cpu { _ = intel.fmspc + intel.ca }
                if case .amd(let amd) = try await AttestationVerifier(environment: e).modelCPUCollateralParams(a) { _ = amd.crlPath; _ = amd.vcekPath }
                _ = try await AttestationVerifier().intelCollateralParams(quoteHex: a.intelQuote).fmspc
                _ = try await AttestationVerifier().modelIntelQuote(a)
                _ = claims.reportData
            }
            _ = AttestationReport(composeManagerAttestation: ComposeManagerAttestation(intelQuote: ""), dstackAttestation: "")
            """)
        try expectCompiles("""
            import Foundation
            import NearAIInferenceSDK
            import NearAIVerifier
            func use(_ e: SDKEnvironment, _ a: AttestationReport, _ b: ClientBinding) async throws {
                let intel = IntelCPUVerifier.default(environment: e), amd = AMDCPUVerifier.default(environment: e)
                var cpu = CPUVerifiers(intel: IntelCPUVerifier { quoteHex in
                    let result = try await intel(quoteHex)
                    _ = (result.tcbStatus == .upToDate, result.debugEnabled, result.advisoryIDs, result.bootMeasurements.mrTD, result.reportData, result.mrConfigID, result.rtmr3)
                    return result
                })
                cpu.amd = AMDCPUVerifier { report in
                    let result = try await amd(report)
                    _ = result.reportData + result.hostData + result.measurement
                    return result
                }
                let gpu = GPUVerifiers(nvidia: NVIDIAGPUVerifier { payload in try await NVIDIAGPUVerifier.default(environment: e).verify(payload: payload) })
                let verifier = AttestationVerifier(environment: e)
                _ = try await verifier.verifyGatewayAttestation(a, binding: b, cpu: cpu)
                _ = try await verifier.verifyModelAttestation(a, binding: b, cpu: cpu, gpu: gpu)
                _ = try await verifier.verifyModelAttestation(a, binding: b, gpu: gpu) { _ in }
                _ = try await verifier.verifyModelAttestation(a, binding: b)
                _ = try await verifier.verifyModelAttestation(a, binding: b, requireGPUEvidence: true, collateral: nil)
                _ = try InferenceClient(apiKey: "key", cpu: cpu, gpu: gpu, gatewayCPU: cpu, environment: e)
            }
            func outcome(_ f: NVIDIAVerdictFailure) -> Bool {
                switch f {
                case .notYetValid, .expired: true
                case .signature, .claims, .nonceMismatch, .keyNotFound, .unsupportedAlgorithm: false
                }
            }
            _ = outcome(.issuedInFuture) || outcome(.shape)
            """)
        try expectCompiles("""
            import NearAIVerifier
            _ = try? DCAPVerifier(limits: .mobile)
            """)
        try expectCompiles("""
            import Foundation
            @_spi(EngineSelfTest) import NearAIVerifier
            func f(_ m: VerifierModule) throws { _ = try m.engineReproduces(request: Data(), requestSHA256: "", replySHA256: "") }
            """)
    }
    @Test(arguments: [
        ("build claims", #"_ = HardwareClaims(kind: "tdx", reportData: "")"#),
        ("decode claims", #"_ = try? JSONDecoder().decode(HardwareClaims.self, from: Data())"#),
        ("edit claims", #"func edit(_ c: inout HardwareClaims) { c.reportData = "" }"#),
        ("decode a report", #"_ = try? JSONDecoder().decode(VerifiedReport.self, from: Data())"#),
        ("edit a report", #"func edit(_ r: inout VerifiedReport) { r.status = "UpToDate" }"#),
        ("raw SNP call", #"func call(_ v: SNPTDXVerifier) throws { _ = try v.call(Data()) }"#),
        ("raw DCAP call", #"func call(_ v: DCAPVerifier) throws { _ = try v.call(Data()) }"#),
        ("replace the Intel root",
         #"func call(_ v: DCAPVerifier, _ c: QuoteCollateralV3) throws { _ = try v.verify(quote: Data(), collateral: c, now: 0, rootCA: Data([1])) }"#),
        ("pass module bytes", #"_ = try? SNPTDXVerifier(moduleBytes: [])"#),
        ("build boot measurements", #"_ = TDXBootMeasurements(mrTD: "", rtmr0: "", rtmr1: "", rtmr2: "")"#),
        ("build claims with boot measurements", #"_ = HardwareClaims(kind: "tdx", reportData: "", bootMeasurements: nil)"#),
        ("build prepared evidence", #"_ = PreparedEvidence(kind: "tdx", quote: "", snpReport: nil)"#),
        ("decode prepared evidence", #"_ = try? JSONDecoder().decode(PreparedEvidence.self, from: Data())"#),
        ("build a verified attestation", #"_ = VerifiedAttestation(signer: SigningIdentity(signingAlgorithm: .ed25519, signingAddress: ""))"#),
        ("edit a verified attestation", #"func edit(_ a: inout VerifiedAttestation, _ s: SigningIdentity) { a.signer = s }"#),
        ("build a verified attestation field by field",
         #"func f(_ r: AttestationReport, _ s: SigningIdentity, _ d: MeasuredDeployment) { _ = VerifiedAttestation(bootMeasurements: nil, report: r, signer: s, tcbStatus: .upToDate, advisoryIDs: [], deployment: d, deploymentProvenance: .verified, gpuEvidence: .verified, signingPublicKey: "", spkiFingerprint: nil, modelName: "", instanceID: "", isGateway: false) }"#),
        ("decode a verified attestation", #"_ = try? JSONDecoder().decode(VerifiedAttestation.self, from: Data())"#),
        ("swap a verified attestation's key", #"func edit(_ a: inout VerifiedAttestation) { a.signingPublicKey = "00" }"#),
        ("build an E2EE model key", #"_ = E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "")"#),
        ("swap an E2EE model key", #"func edit(_ k: inout E2EEModelKey) { k.publicKey = "" }"#),
        ("build a verified OHTTP key configuration", #"_ = VerifiedOHTTPKeyConfig(bytes: Data())"#),
        ("hand the OHTTP transport raw bytes", #"func f(_ r: TransportRequest, _ t: any HTTPTransport) { _ = try? OHTTPTransport(keyConfig: Data(), baseURL: r.url, base: t) }"#),
        ("verify an OHTTP configuration against a signer of one's own",
         #"func f(_ o: OHTTPAttestation, _ s: SigningIdentity) { _ = try? OHTTPKeyConfig.verify(o, signer: s) }"#),
        ("check a receipt against a signer of one's own",
         #"func f(_ c: CompletionSignature, _ s: SigningIdentity) { try? ResponseSignature.verify(c, kind: "gateway", text: "", signer: s) }"#),
        ("build a measured deployment",
         #"_ = MeasuredDeployment(composeManager: nil, composeManagerEvidence: .notProvided, appCompose: "", runtimeMeasurements: RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))"#),
        ("build verified manager evidence",
         #"_ = VerifiedComposeManagerAttestation(actions: [], tcbStatus: .upToDate, advisoryIDs: [], runtimeMeasurements: RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))"#),
        ("replace the hardware verifiers of an attestation verifier",
         #"_ = AttestationVerifier(environment: .default, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil, fixedIntel: nil, fixedEnvelope: nil)"#),
        ("make a quote's verification result", #"func f(_ r: VerifiedReport) throws { _ = try QuoteVerificationResult(verified: r) }"#),
        ("make a quote's verification result field by field",
         #"func f(_ b: TDXBootMeasurements) { _ = QuoteVerificationResult(bootMeasurements: b, tcbStatus: .upToDate, advisoryIDs: [], debugEnabled: false, reportData: Data(), mrConfigID: Data(), rtmr3: Data()) }"#),
        ("decode a quote's verification result", #"_ = try? JSONDecoder().decode(QuoteVerificationResult.self, from: Data())"#),
        ("change a quote's verification result", #"func edit(_ r: inout QuoteVerificationResult) { r.tcbStatus = .upToDate }"#),
        ("make a report's verification result", #"func f(_ c: HardwareClaims) { _ = SNPReportVerificationResult(claims: c) }"#),
        ("make a report's verification result field by field", #"_ = SNPReportVerificationResult(reportData: Data(), hostData: Data(), measurement: Data())"#),
        ("decode a report's verification result", #"_ = try? JSONDecoder().decode(SNPReportVerificationResult.self, from: Data())"#),
        ("change a report's verification result", #"func edit(_ r: inout SNPReportVerificationResult) { r.measurement = Data() }"#),
        ("take the boot registers of a report", #"func f(_ r: VerifiedReport) { _ = r.bootMeasurements }"#),
        ("reach the SDK's own verifier", #"func f(_ v: IntelCPUVerifier) { _ = v.own }"#),
        ("name an authenticated quote", #"func f(_ q: AuthenticatedQuote) {}"#),
        ("run the checks with sources of one's own", #"func f(_ s: AttestationVerifier.Sources) {}"#),
        ("verify with collateral outside the verifier", #"_ = LocalCollateral.self"#),
        ("replay an event log by hand", #"_ = try? EventLog.replay(nil, expected: [], composeHash: [])"#),
        ("fix the nonce of a fetch", #"struct E {}; _ = try? AttestationClient(apiKey: nil, baseURL: "", headers: [:], environment: .default, entropy: E())"#),
        ("build fetched reports", #"func f(_ a: AttestationReport) { _ = FetchedGatewayAttestation(attestation: a, clientBinding: ClientBinding(nonce: ""), ohttpAttestation: nil) }"#),
        ("call a namespace of static functions", #"_ = NearAI.self"#),
        ("name the entropy seam", #"func f(_ e: any Entropy) {}"#),
        ("name the SDK's clock, or supply one", #"struct C {}; func f(_ c: any SDKClock) { _ = SystemClock(); _ = SDKEnvironment(clock: SystemClock()) }"#),
        ("fix the E2EE randomness",
         #"struct E {}; func f(_ r: TransportRequest, _ k: E2EEModelKey) { _ = try? PreparedE2EEChatRequest(request: r, key: k, version: .v4, keyMode: nil, clock: SystemClock(), entropy: E()) }"#),
        ("fix the OHTTP randomness",
         #"struct E {}; func f(_ r: TransportRequest, _ t: any HTTPTransport) { _ = try? OHTTPTransport(keyConfig: Data(), baseURL: r.url, base: t, forwardedHeaders: [], entropy: E()) }"#),
        ("reach the E2EE cipher", #"_ = E2EECipher.self"#),
        ("reach the JSON reader", #"_ = GoJSON.parse([])"#),
        ("name the engine protocol", #"func f(_ e: any WasmEngine) {}"#),
        ("name a loaded module", #"func f(_ m: any LoadedModule) {}"#),
        ("name the WasmKit engine", #"_ = WasmKitEngine.shared"#),
        ("supply an engine to the SNP verifier", #"struct E {}; _ = try? SNPTDXVerifier(engine: E())"#),
        ("supply an engine to the DCAP verifier", #"struct E {}; _ = try? DCAPVerifier(engine: E())"#),
        ("reach a verifier's module", #"func f(_ v: SNPTDXVerifier) { _ = v.module }"#),
        ("make a raw module call", #"func f(_ v: DCAPVerifier) throws { _ = try v.module.runCommand(stdin: [], limits: .init()) }"#),
        ("map a verifier error", #"func f(_ e: VerifierError) { _ = NearAIError.verifier(e) }"#),
        ("name the shared downloads", #"func f(_ d: ServiceDownloads) {}"#),
        ("name the holds", #"func f(_ h: DownloadHolds) {}"#),
        ("name the Intel client", #"func f(_ c: IntelPCSClient) {}"#),
        ("ask the Intel eviction rule", #"_ = IntelRefusal.saysExpired(CancellationError())"#),
        ("read a key set", #"_ = NVIDIAJWKS.parse([])"#),
        ("verify a verdict with keys of its own", #"func f() async throws { try await NVIDIAGPUVerifier.verifyVerdict(token: "", nonce: "", now: Date()) { _ in [] } }"#),
        ("verify model hardware", #"_ = ModelHardware.self"#),
        ("make lookup inputs", #"_ = IntelCollateralParams(fmspc: "", ca: "")"#),
        ("ask the engine about a request without the SPI",
         #"func f(_ m: VerifierModule) throws { _ = try m.engineReproduces(request: Data(), requestSHA256: "", replySHA256: "") }"#),
        ("name the Sigstore package's error", #"func f(_ r: BundleRefusal) {}"#),
        ("name the Sigstore package's result", #"func f(_ v: VerifiedBundle) {}"#),
        ("name the Sigstore package's verifier", #"func f(_ v: Verifier) {}"#),
        ("name the Sigstore package's root", #"func f(_ r: TrustedRoot) {}"#),
        ("name the Sigstore package's policy", #"func f(_ p: VerificationPolicy) {}"#),
        ("read a Sigstore bundle", #"func f() throws { _ = try SigstoreBundle(json: Data()) }"#),
    ])
    func appCodeCannot(_ what: String, _ line: String) throws {
        try expectDoesNotCompile("import Foundation\nimport NearAIInferenceSDK\nimport NearAIVerifier\n\(line)\n", what)
    }
    @Test func theSDKDoesNotReExportTheVerifierCore() throws {
        for line in ["_ = VerifierError.cancelled", "func f(_ v: SNPTDXVerifier) {}", "func f(_ v: DCAPVerifier) {}"] {
            try expectDoesNotCompile("import Foundation\nimport NearAIInferenceSDK\n\(line)\n", line)
            try expectCompiles("import Foundation\nimport NearAIInferenceSDK\nimport NearAIVerifier\n\(line)\n")
        }
    }
    @Test func theReadmeClientExamplesCompile() throws {
        let sections = try docSections("swift/README.md")
        let section = try #require(sections.first { $0.heading == "Send and verify a Chat completion" })
        try #require(section.blocks.count == 1)
        let first = section.blocks[0]
        #expect(first.contains("InferenceClient(apiKey: apiKey, e2ee: true)"))
        let verify = try #require(first.range(of: "verifyResponse(completion)")), answer = try #require(first.range(of: "completion.choices"))
        #expect(verify.lowerBound < answer.lowerBound, "the example uses the answer before its receipt was checked")
        let lines = first.split(separator: "\n").filter { !$0.hasPrefix("import ") }
        #expect(lines.count <= 10, "the first example is about ten lines; it has \(lines.count)")
        try expectCompiles(docSource([first]))
    }
    @Test func theGuideShowsStreamingAndTheManualFlow() throws {
        let sections = try docSections("swift/docs/verification-guide.md")
        let streaming = try #require(sections.first { $0.heading == "Streaming" }).blocks.joined()
        #expect(streaming.contains("for try await chunk in stream") && streaming.contains("verifyResponse(stream)"))
        let manual = try #require(sections.first { $0.heading == "Manual verification" }).blocks.joined()
        for call in ["fetchGatewayAttestation", "verifyGatewayAttestation", "PinnedTransport(", "fetchModelAttestations", "verifyModelAttestation", "e2eeModelKey()", "verifyModelResponse", "verifyGatewayResponse"] {
            #expect(manual.contains(call), "the manual flow does not show \(call)")
        }
    }
    @Test(arguments: ["swift/README.md", "swift/docs/verification-guide.md", "swift/docs/api-reference.md"])
    func everySwiftBlockOfTheDocsCompiles(_ path: String) throws {
        let sections = try docSections(path)
        #expect(sections.contains { !$0.blocks.isEmpty }, "\(path) has no Swift block")
        for section in sections where !section.blocks.isEmpty {
            let (status, output) = try typecheck(docSource(section.blocks), arguments: ["-swift-version", "6"])
            #expect(status == 0, "\(path), \"\(section.heading)\", does not compile:\n\(output)")
        }
    }
    @Test func theReadmesInstallLinesAreAManifest() throws {
        let text = try String(contentsOf: Repo.root.appendingPathComponent("swift/README.md"), encoding: .utf8)
        let install = try #require(text.components(separatedBy: "\n## Install\n").dropFirst().first?.components(separatedBy: "\n## ").first)
        let block = try #require(install.components(separatedBy: "```swift\n").dropFirst().first?.components(separatedBy: "```").first)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = "// swift-tools-version:6.3\nimport PackageDescription\nlet package = Package(\nname: \"App\", platforms: [.iOS(.v18), .macOS(.v15)],\n\(block))\n"
        try manifest.write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let (status, output) = try run(["swift", "package", "--package-path", dir.path, "dump-package"])
        #expect(status == 0, "not a manifest:\n\(output)")
        let own = try String(contentsOf: Repo.root.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(own.contains(".library(name: \"NearAIInferenceSDK\"") && own.contains("name: \"NearAIInferenceSDK\",\n    platforms: [.iOS(.v18), .macOS(.v15)]"))
        #expect(block.contains(".product(name: \"NearAIInferenceSDK\", package: \"NearAIInferenceSDK\")"))
    }
    private func docSections(_ path: String) throws -> [(heading: String, blocks: [String])] {
        let text = try String(contentsOf: Repo.root.appendingPathComponent(path), encoding: .utf8)
        var sections: [(heading: String, blocks: [String])] = [("", [])]
        var language: String?
        var block = ""
        for line in text.components(separatedBy: "\n") {
            if let open = language {
                if line == "```" {
                    if open == "swift" && sections[sections.count - 1].heading != "Install" { sections[sections.count - 1].blocks.append(block) }
                    language = nil
                } else {
                    block += line + "\n"
                }
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                language = String(line.dropFirst(3))
                block = ""
                #expect(line == "```swift" || line == "```sh", "\(path): a code block nothing checks: \(line)")
            } else if line.hasPrefix("## ") {
                sections.append((String(line.dropFirst(3)), []))
            }
        }
        #expect(language == nil, "\(path): a code block is not closed")
        return sections
    }
    private func docSource(_ blocks: [String]) -> String {
        let body = blocks.map { $0.replacingOccurrences(of: "import NearAIInferenceSDK\n", with: "").replacingOccurrences(of: "import NearAIVerifier\n", with: "") }.joined(separator: "\ndo {\n")
        return """
            import Foundation
            import NearAIInferenceSDK
            import NearAIVerifier
            func example(client: InferenceClient, apiKey: String, model: String, userToken: String, endpoint: URL) async throws {
            \(body)
            \(String(repeating: "}\n", count: blocks.count - 1))}

            """
    }
    @Test(arguments: [
        #"func f(_ r: AttestationReport, _ s: SigningIdentity, _ d: MeasuredDeployment) { _ = VerifiedAttestation(bootMeasurements: nil, report: r, signer: s, tcbStatus: .upToDate, advisoryIDs: [], deployment: d, deploymentProvenance: .verified, gpuEvidence: .verified, signingPublicKey: "", spkiFingerprint: nil, modelName: "", instanceID: "", isGateway: false) }"#,
        #"_ = E2EEModelKey(signingAlgorithm: .ed25519, publicKey: "")"#,
        #"_ = VerifiedOHTTPKeyConfig(bytes: Data())"#,
        #"func f(_ o: OHTTPAttestation, _ s: SigningIdentity) { _ = try? OHTTPKeyConfig.verify(o, signer: s) }"#,
        #"_ = MeasuredDeployment(composeManager: nil, composeManagerEvidence: .notProvided, appCompose: "", runtimeMeasurements: RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))"#,
        #"_ = VerifiedComposeManagerAttestation(actions: [], tcbStatus: .upToDate, advisoryIDs: [], runtimeMeasurements: RuntimeMeasurements(snpLaunchMeasurement: nil, osImageHash: nil, composeHash: nil))"#,
        #"_ = AttestationVerifier(environment: .default, pccsURL: nil, kdsURL: nil, nrasURL: nil, jwksURL: nil, fixedIntel: nil, fixedEnvelope: nil)"#,
        #"func f(_ r: VerifiedReport) throws { _ = try QuoteVerificationResult(verified: r) }"#,
        #"func f(_ c: HardwareClaims) { _ = SNPReportVerificationResult(claims: c) }"#,
        #"func f(_ q: AuthenticatedQuote) {}"#,
        #"func f(_ s: AttestationVerifier.Sources) {}"#,
        #"_ = try? EventLog.replay(nil, expected: [], composeHash: [])"#,
        #"func f(_ a: AttestationReport) { _ = FetchedGatewayAttestation(attestation: a, clientBinding: ClientBinding(nonce: ""), ohttpAttestation: nil) }"#,
        #"func f(_ g: VerifiedAttestation) { _ = AttestationVerificationResult(gateway: g, models: [], verifiedAt: Date()) }"#,
        #"func f(_ s: CompletionSignature, _ a: VerifiedAttestation) { _ = VerifiedCompletionResult(id: "", signatureKind: .gateway, signature: s, attestation: a, attestations: []) }"#,
        #"_ = ChatCompletion(json: .null, data: Data())"#,
        #"_ = ModelResponse(json: .null, data: Data())"#,
        #"_ = AssistantMessage(json: .null, data: Data())"#,
        #"_ = SystemOneDecision(model: "", answers: [:], inputTokens: nil, outputTokens: nil, decisionID: "", json: .null, data: Data())"#,
        #"func f(_ e: InferenceEngine) { _ = InferenceClient(engine: e) }"#,
        #"_ = FetchedModelAttestations(attestations: [], clientBinding: ClientBinding(nonce: ""))"#,
        #"_ = VerifiedImageProvenance(digest: "", repository: "", workflow: "", ref: "", commit: "", certificateIdentity: "", issuer: "", predicateType: "")"#,
        #"func f(_ o: ProvenanceOptions) { _ = o.token }"#,
        #"func f(_ r: SigstoreTrustedRoot) { _ = r.data }"#,
    ])
    func theForgingAttemptsAreRefusedByAccessAlone(_ line: String) throws {
        try expectDoesNotCompile("import Foundation\nimport NearAIInferenceSDK\nimport NearAIVerifier\n\(line)\n", "do what only the library may")
        try expectCompiles("import Foundation\n@testable import NearAIInferenceSDK\nimport NearAIVerifier\n\(line)\n")
    }
    @Test func onlyTheSigstorePackageMakesAVerifiedBundle() throws {
        let use = """
            func f(_ b: Data, _ d: Data) throws(BundleRefusal) -> String {
                let verifier = Verifier(trustedRoot: try TrustedRoot(json: b))
                let bundle = try SigstoreBundle(json: b), main = Bundle.main.bundlePath
                if case .artifactSignature = try verifier.verify(bundle, artifact: d, policy: VerificationPolicy(identity: "i", issuer: "i")).content { return "" }
                _ = try verifier.verify(bundle, sha256Digest: d, policy: .gitHubWorkflow(repository: "a/b", workflow: "w")).source?.ref
                return try verifier.verify(bundle, sha256Digest: d, policy: VerificationPolicy(identity: main, issuer: "i")).certificateIdentity
            }
            """
        try expectCompiles("import Foundation\nimport SigstoreBundleVerification\n\(use)\n")
        let forge = #"_ = VerifiedBundle(certificateIdentity: "", issuer: "", source: nil, content: .artifactSignature)"#
        try expectDoesNotCompile("import Foundation\nimport SigstoreBundleVerification\n\(forge)\n", "make a verified bundle")
        try expectCompiles("import Foundation\n@testable import SigstoreBundleVerification\n\(forge)\n")
        let readme = try String(contentsOf: Repo.root.appendingPathComponent("swift/Packages/SigstoreBundleVerification/README.md"), encoding: .utf8)
        let block = try #require(readme.components(separatedBy: "```swift\nimport SigstoreBundleVerification\n").dropFirst().first?.components(separatedBy: "```").first)
        try expectCompiles("import Foundation\nimport SigstoreBundleVerification\nfunc example(trustedRootJSON: Data, attestationJSON: Data, signatureJSON: Data, digest: Data, file: Data) throws {\n\(block)}\n")
        for (what, line) in [
            ("a policy for anyone", "_ = VerificationPolicy()"), ("a policy without an issuer", #"_ = VerificationPolicy(identity: "a")"#), ("a policy without a signer", #"_ = VerificationPolicy(issuer: "a")"#),
            ("a policy with a missing signer", #"_ = VerificationPolicy(identity: nil, issuer: "a")"#), ("a policy with a pattern", #"_ = VerificationPolicy(identity: /.*/, issuer: "a")"#),
            ("a GitHub policy without a repository", #"_ = VerificationPolicy.gitHubWorkflow(workflow: "w")"#), ("the rule of a policy", "func f(_ p: VerificationPolicy) { _ = p.rule }"),
            ("what an unverified bundle says", "func f(_ b: SigstoreBundle) { _ = b.parsed }"),
            ("a source", #"_ = VerifiedBundle.Source(repository: "", ref: "", commit: "")"#),
        ] {
            try expectDoesNotCompile("import Foundation\nimport SigstoreBundleVerification\n\(line)\n", what)
        }
        try expectDoesNotCompile("import Foundation\nimport SigstoreBundleVerification\nfunc f(_ r: TrustedRoot) { _ = r.data }\n", "reach into a trusted root")
    }
    private func expectCompiles(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let (status, output) = try typecheck(source)
        #expect(status == 0, "control snippet failed to compile:\n\(output)", sourceLocation: sourceLocation)
    }
    private func expectDoesNotCompile(_ source: String, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let (status, output) = try typecheck(source)
        #expect(status != 0, "app code can \(what)", sourceLocation: sourceLocation)
        #expect(
            !output.contains("no such module") && !output.contains("missing required module"), "harness could not load the module:\n\(output)",
            sourceLocation: sourceLocation)
    }
}
private func typecheck(_ source: String, arguments extra: [String] = []) throws -> (Int32, String) {
    let products = try productsDirectory()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("surface-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("client.swift")
    try source.write(to: file, atomically: true, encoding: .utf8)
    var arguments = ["swiftc", "-typecheck", file.path, "-I", products.path, "-F", products.path] + extra
    let checkouts = scratchDirectory(of: products).appendingPathComponent("checkouts")
    if let walker = FileManager.default.enumerator(atPath: checkouts.path) {
        for case let path as String in walker where path.hasSuffix("include/module.modulemap") && path.contains("Sources/") {
            arguments += ["-Xcc", "-fmodule-map-file=\(checkouts.appendingPathComponent(path).path)"]
        }
    }
    if let packages = try? FileManager.default.contentsOfDirectory(atPath: checkouts.path) {
        var generated = ""
        for package in packages.sorted() {
            let sources = checkouts.appendingPathComponent(package).appendingPathComponent("Sources")
            for target in ((try? FileManager.default.contentsOfDirectory(atPath: sources.path)) ?? []).sorted() {
                let include = sources.appendingPathComponent(target).appendingPathComponent("include")
                guard FileManager.default.fileExists(atPath: include.path),
                    !FileManager.default.fileExists(atPath: include.appendingPathComponent("module.modulemap").path),
                    target.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
                else { continue }
                generated += "module \(target) {\n    umbrella \"\(include.path)\"\n    export *\n}\n"
            }
        }
        if !generated.isEmpty {
            let map = dir.appendingPathComponent("generated.modulemap")
            try generated.write(to: map, atomically: true, encoding: .utf8)
            arguments += ["-Xcc", "-fmodule-map-file=\(map.path)"]
        }
    }
    #if os(macOS)
        #if arch(arm64)
            arguments += ["-target", "arm64-apple-macos15"]
        #else
            arguments += ["-target", "x86_64-apple-macos15"]
        #endif
        arguments += ["-sdk", try run(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).1.trimmingCharacters(in: .whitespacesAndNewlines)]
    #endif
    return try run(arguments)
}
private func run(_ arguments: [String]) throws -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}
private func holdsTheModules(_ dir: URL) -> Bool {
    ["NearAIInferenceSDK", "NearAIVerifier", "WasmKit"].allSatisfy {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("\($0).swiftmodule").path)
    }
}
private func scratchDirectory(of products: URL) -> URL {
    var dir = products
    for _ in 0..<8 {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("checkouts").path) { return dir }
        dir = dir.deletingLastPathComponent()
    }
    return Repo.root.appendingPathComponent(".build")
}
private func productsDirectory() throws -> URL {
    var starts = [URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath(), Bundle.main.bundleURL]
    if let executable = Bundle.main.executableURL { starts.append(executable) }
    starts += Bundle.allBundles.map(\.bundleURL)
    for start in starts {
        var dir = start
        for _ in 0..<6 {
            dir = dir.deletingLastPathComponent()
            for candidate in [dir.appendingPathComponent("Modules"), dir] where holdsTheModules(candidate) { return candidate }
        }
    }
    return try newestProductsDirectoryUnderDotBuild()
}
private func newestProductsDirectoryUnderDotBuild() throws -> URL {
    #if DEBUG
        let configuration = "debug"
    #else
        let configuration = "release"
    #endif
    let build = Repo.root.appendingPathComponent(".build")
    var best: (URL, Date)?
    if let walker = FileManager.default.enumerator(at: build, includingPropertiesForKeys: [.contentModificationDateKey]) {
        for case let url as URL in walker where url.lastPathComponent == "NearAIInferenceSDK.swiftmodule" {
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("NearAIVerifier.swiftmodule").path) else { continue }
            let dir = url.deletingLastPathComponent()
            guard dir.path.lowercased().contains(configuration),
                FileManager.default.fileExists(atPath: dir.appendingPathComponent("WasmKit.swiftmodule").path),
                !dir.path.contains("Intermediates")
            else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if best == nil || date > best!.1 { best = (dir, date) }
        }
    }
    return try #require(best?.0, "no built NearAIInferenceSDK module under .build")
}
#endif
