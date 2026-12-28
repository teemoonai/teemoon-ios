import Foundation
import Testing

@testable import NearAIVerifier

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

@Suite struct WasmEngineTests {
    struct NoEngine: WasmEngine {
        let reason: EngineUnavailableReason
        func load(_ module: VerifierModule) throws -> any LoadedModule {
            throw VerifierError.engineUnavailable(reason: reason, detail: "no engine for \(module.fileName)")
        }
    }

    final class DeadModule: LoadedModule, @unchecked Sendable {
        nonisolated(unsafe) var calls = 0
        func callAllocRun(input: [UInt8], limits: VerifierLimits) throws -> [UInt8] {
            calls += 1
            throw VerifierError.engineUnavailable(reason: .selfTestFailed, detail: "drift")
        }
        func runCommand(stdin: [UInt8], limits: VerifierLimits) throws -> [UInt8] {
            calls += 1
            throw VerifierError.engineUnavailable(reason: .selfTestFailed, detail: "drift")
        }
        func close() {}
    }

    struct DeadEngine: WasmEngine {
        let module = DeadModule()
        func load(_ module: VerifierModule) throws -> any LoadedModule { self.module }
    }

    @Test func theReasonCodesAreTheDesignsFour() {
        #expect(EngineUnavailableReason.allCases.map(\.rawValue) == ["no_sandbox", "wasm_unsupported", "self_test_failed", "asset_hash_mismatch"])
    }

    @Test func anEngineThatCannotLoadIsItsOwnErrorAndNoVerifierExists() {
        for reason in EngineUnavailableReason.allCases {
            let engine = NoEngine(reason: reason)
            #expect(failure { try SNPTDXVerifier(engine: engine) } == .engineUnavailable(reason: reason, detail: "no engine for snp-tdx-verifier.wasm"))
            #expect(failure { try DCAPVerifier(engine: engine) } == .engineUnavailable(reason: reason, detail: "no engine for dcap.wasm"))
        }
    }

    @Test func anEngineThatCannotRunFailsEveryOperationWithItsOwnErrorAndNeverAResult() throws {
        let engine = DeadEngine()
        let snp = try SNPTDXVerifier(engine: engine)
        let dcap = try DCAPVerifier(engine: engine)
        let unavailable = VerifierError.engineUnavailable(reason: .selfTestFailed, detail: "drift")
        let attestation = Repo.hexFile(Fixture.turinDetached)
        #expect(failure { try snp.prepare(attestation: attestation) } == unavailable)
        #expect(failure { try snp.verifyAttestation(attestation: attestation, collateral: Fixture.detachedCollateral(), now: Fixture.turinNow) } == unavailable)
        #expect(failure { try dcap.parseQuote(Data(Repo.bytes(Fixture.tdxQuote))) } == unavailable)
        #expect(failure { try dcap.verify(quote: Data(Repo.bytes(Fixture.tdxQuote)), collateral: try Fixture.tdxCollateralValue(), now: Fixture.tdxNow) } == unavailable)
        #expect(engine.module.calls == 4)
        #expect(unavailable.rejectionCode == nil)
    }

    @Test func eachModuleIsLoadedInItsOwnShapeAndTheOtherCallRunsNothing() throws {
        let snp = try WasmKitEngine.shared.load(.snpTDXVerifier)
        let dcap = try WasmKitEngine.shared.load(.dcap)
        #expect(failure { try snp.runCommand(stdin: [], limits: .init()) } == .trap("the module is not called as a WASI command"))
        #expect(failure { try dcap.callAllocRun(input: [], limits: .init()) } == .trap("the module is not called as alloc and run"))
    }

    @Test func theEngineRefusesBytesOffThePinBeforeItParsesThem() {
        let junk = WasmKitEngine(moduleBytes: { _ in [0, 1, 2, 3] })
        for module in VerifierModule.allCases {
            guard case .moduleHashMismatch(let name, let expected, _) = failure({ try junk.load(module) }) else {
                Issue.record("\(module.fileName): bytes off the pin were not refused by the pin")
                continue
            }
            #expect(name == module.fileName)
            #expect(expected == module.pinnedSHA256)
        }
        let swapped = WasmKitEngine(moduleBytes: { module in Repo.bytes(module == .dcap ? Fixture.snpModule : Fixture.dcapModule) })
        for module in VerifierModule.allCases {
            guard case .moduleHashMismatch = failure({ try swapped.load(module) }) else {
                Issue.record("\(module.fileName): the other module was accepted")
                continue
            }
        }
    }

    @Test func theSharedEngineParsesEachShippedModuleOnce() throws {
        #expect(try WasmKitEngine.shared.load(.dcap) === WasmKitEngine.shared.load(.dcap))
        #expect(try WasmKitEngine.shared.load(.snpTDXVerifier) === WasmKitEngine.shared.load(.snpTDXVerifier))
    }

    @Test func wasmKitGivesTheSelfTestVectorsTheirPinnedReplies() throws {
        func sums(_ path: String) -> [String: String] {
            Dictionary(uniqueKeysWithValues: Repo.text(path).split(separator: "\n").filter { !$0.hasPrefix("#") }.map { line in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return (String(parts[1]), String(parts[0]))
            })
        }
        let requests = sums("engine-glue/SHA256SUMS").filter { $0.key.hasPrefix("self-test/") }
        let replies = sums("engine-glue/self-test/replies.sha256")
        #expect(requests.count == 6 && replies.count == 6)
        let snp = try WasmKitEngine.shared.load(.snpTDXVerifier)
        let dcap = try WasmKitEngine.shared.load(.dcap)
        var accepted: [String: Bool] = [:]
        for (file, pin) in requests {
            let name = String(file.dropFirst("self-test/".count).dropLast(".json".count))
            let request = Repo.bytes("engine-glue/\(file)")
            #expect(sha256Hex(request) == pin, "\(file) is not its pin")
            let reply = name.hasSuffix(".dcap")
                ? try dcap.runCommand(stdin: request, limits: .init()) : try snp.callAllocRun(input: request, limits: .init())
            #expect(sha256Hex(reply) == replies[name], "\(name): WasmKit's reply is not the pinned one")
            accepted[name] = (try JSONSerialization.jsonObject(with: Data(reply)) as? [String: Any])?["result"] != nil
        }
        #expect(accepted == [
            "verify-turin-embedded.snp": true, "verify-turin-tampered.snp": false, "deploy-v2.snp": true, "deploy-v2-tampered.snp": false,
            "verify.dcap": true, "verify-tampered.dcap": false,
        ])
    }
}

@Suite struct EngineReplyTests {
    final class Scripted: LoadedModule, WasmEngine, @unchecked Sendable {
        let reply: String
        nonisolated(unsafe) var requests: [String] = []
        init(_ reply: String) { self.reply = reply }
        func load(_ module: VerifierModule) throws -> any LoadedModule { self }
        func callAllocRun(input: [UInt8], limits: VerifierLimits) throws -> [UInt8] {
            requests.append(String(decoding: input, as: UTF8.self))
            return Array(reply.utf8)
        }
        func runCommand(stdin: [UInt8], limits: VerifierLimits) throws -> [UInt8] {
            requests.append(String(decoding: stdin, as: UTF8.self))
            return Array(reply.utf8)
        }
        func close() {}
    }

    func snp(_ reply: String) throws -> SNPTDXVerifier { try SNPTDXVerifier(engine: Scripted(reply)) }
    let report = SNPReport(report: Data([1]), certChain: ([[2]] as [[UInt8]]).map { Data($0) })
    let collateral = SNPCollateral(crl: Data([3]))

    func claims(kind: String = "sev-snp", reportData: Int = 64, hostData: Int? = 32, measurement: Int? = 48) -> String {
        var text = #"{"result":{"kind":"\#(kind)","report_data":"\#(String(repeating: "ab", count: reportData))""#
        if let hostData { text += #","host_data":"\#(String(repeating: "cd", count: hostData))""# }
        if let measurement { text += #","measurement":"\#(String(repeating: "ef", count: measurement))""# }
        return text + "}}"
    }

    @Test func wellFormedSNPClaimsAreAccepted() throws {
        let verified = try snp(claims()).verifySNPReport(report: report, collateral: collateral, now: 1)
        #expect(verified.kind == "sev-snp")
        #expect(verified.reportData == String(repeating: "ab", count: 64))
        #expect(verified.bootMeasurements == nil)
    }

    @Test func snpClaimsOfTheWrongLengthsAreAnInvalidResult() throws {
        let invalid = VerifierError.check(code: "quote.invalid_result")
        for reply in [claims(reportData: 63), claims(reportData: 0), claims(hostData: 31), claims(hostData: 48), claims(measurement: 47), claims(measurement: 32)] {
            #expect(failure { try snp(reply).verifySNPReport(report: report, collateral: collateral, now: 1) } == invalid, "\(reply.prefix(60))")
        }
        let notHex = claims().replacingOccurrences(of: String(repeating: "ab", count: 64), with: String(repeating: "zz", count: 64))
        #expect(failure { try snp(notHex).verifySNPReport(report: report, collateral: collateral, now: 1) } == invalid)
    }

    @Test func aReplyThatIsNotSNPClaimsIsNeverClaims() throws {
        for reply in [
            claims(kind: "tdx"), claims(hostData: nil), claims(measurement: nil), #"{"result":{}}"#, #"{"result":"verified"}"#, #"{"result":null}"#,
            "{}", "[]", "verified", "", #"{"result":{"kind":"sev-snp","report_data":7,"host_data":"00","measurement":"00"}}"#,
        ] {
            guard case .invalidOutput = failure({ try snp(reply).verifySNPReport(report: report, collateral: collateral, now: 1) }) else {
                Issue.record("accepted or misreported: \(reply.prefix(60))")
                continue
            }
        }
    }

    @Test func anErrorBesideAResultIsTheError() throws {
        let both = String(claims().dropLast()) + #","error":"invalid SNP report signature"}"#
        #expect(failure { try snp(both).verifySNPReport(report: report, collateral: collateral, now: 1) } == .rejected("invalid SNP report signature"))
        let check = String(claims().dropLast()) + #","check":{"code":"binding.report_data_mismatch","reason":"x"}}"#
        #expect(failure { try snp(check).verifySNPReport(report: report, collateral: collateral, now: 1) }
            == .check(code: "binding.report_data_mismatch", reason: "x", details: [:]))
    }

    @Test func preparedEvidenceIsBuiltOnlyFromAWellFormedReply() throws {
        let tdx = try snp(#"{"result":{"kind":"tdx","quote":"0a0b"}}"#).prepare(attestation: "00")
        #expect(tdx == PreparedEvidence(kind: "tdx", quote: "0a0b", snpReport: nil))
        let sev = try snp(#"{"result":{"kind":"sev-snp","report":"0102","cert_chain":["03",""]}}"#).prepare(attestation: "00")
        #expect(sev == PreparedEvidence(kind: "sev-snp", quote: nil, snpReport: SNPReport(report: Data([1, 2]), certChain: ([[3], []] as [[UInt8]]).map { Data($0) })))
        for reply in [
            #"{"result":{"kind":"tdx"}}"#,
            #"{"result":{"kind":"sev-snp","cert_chain":[]}}"#,
            #"{"result":{"kind":"sev-snp","report":"0102"}}"#,
            #"{"result":{"kind":"sev-snp","report":"xyz","cert_chain":[]}}"#,
            #"{"result":{"kind":"sev-snp","report":"0102","cert_chain":["0g"]}}"#,
            #"{"result":{"kind":"sev-snp","report":"0102","cert_chain":"03"}}"#,
            #"{"result":{"kind":"sgx","quote":"00"}}"#,
            #"{"result":{"quote":"00"}}"#,
        ] {
            guard case .invalidOutput = failure({ try snp(reply).prepare(attestation: "00") }) else {
                Issue.record("accepted or misreported: \(reply)")
                continue
            }
        }
    }

    @Test func collateralPathsNeedACRLPath() throws {
        #expect(try snp(#"{"result":{"crl_path":"/crl","vcek_path":null,"chain_path":null}}"#).snpCollateralPaths(report: report)
            == SNPCollateralPaths(crlPath: "/crl"))
        for reply in [#"{"result":{"vcek_path":"/v","chain_path":"/c"}}"#, #"{"result":{"crl_path":null}}"#, #"{"result":{"crl_path":5}}"#] {
            guard case .invalidOutput = failure({ try snp(reply).snpCollateralPaths(report: report) }) else {
                Issue.record("accepted or misreported: \(reply)")
                continue
            }
        }
    }

    @Test func theSNPRequestsAreUpstreams() throws {
        func fields(_ request: String) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(with: Data(request.utf8)) as? NSDictionary)
        }
        let engine = Scripted(claims())
        let verifier = try SNPTDXVerifier(engine: engine)
        _ = try verifier.verifySNPReport(report: report, collateral: collateral, now: 1_797_292_800)
        _ = try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data([3]), vcek: Data([4]), chain: Data([5])), now: 7)
        #expect(try fields(engine.requests[0]) == ["op": "verify_snp_report", "report": "01", "cert_chain": ["02"], "now": 1_797_292_800, "crl": "03"])
        #expect(try fields(engine.requests[1])
            == ["op": "verify_snp_report", "report": "01", "cert_chain": ["02"], "now": 7, "crl": "03", "vcek": "04", "chain": "05"])
        _ = try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data([3]), vcek: Data([4])), now: 7)
        _ = try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data([3]), chain: Data([5])), now: 7)
        _ = try verifier.verifySNPReport(report: report, collateral: SNPCollateral(crl: Data([3]), vcek: Data(), chain: Data()), now: 7)
        #expect(try fields(engine.requests[2])
            == ["op": "verify_snp_report", "report": "01", "cert_chain": ["02"], "now": 7, "crl": "03", "vcek": "04", "chain": ""])
        #expect(try fields(engine.requests[3])
            == ["op": "verify_snp_report", "report": "01", "cert_chain": ["02"], "now": 7, "crl": "03", "vcek": "", "chain": "05"])
        #expect(try fields(engine.requests[4]) == ["op": "verify_snp_report", "report": "01", "cert_chain": ["02"], "now": 7, "crl": "03"])
        let paths = Scripted(#"{"result":{"crl_path":"/crl"}}"#)
        _ = try SNPTDXVerifier(engine: paths).snpCollateralPaths(report: SNPReport(report: Data([1])))
        #expect(try fields(paths.requests[0]) == ["op": "snp_collateral_paths", "report": "01", "cert_chain": [String]()])
        #expect(engine.requests.count == 5 && paths.requests.count == 1)
    }

    @Test func aPolicyThatRefusesUpToDateAsksTheEngineNothing() throws {
        let engine = Scripted(claims())
        let error = failure {
            try SNPTDXVerifier(engine: engine).verifySNPReport(
                report: report, collateral: collateral, now: 1, policy: TCBPolicy(acceptedStatuses: ["OutOfDate"]))
        }
        #expect(error == .check(code: "policy.tcb_status_not_allowed", reason: nil, details: ["actual": "UpToDate"]))
        #expect(engine.requests.isEmpty)
    }
}

@Suite struct BindingRulesTests {
    @Test func pinnedHashesMatchSHA256SUMS() throws {
        var listed: [String: String] = [:]
        for line in Repo.text("wasm/SHA256SUMS").split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            listed[String(parts[1])] = String(parts[0])
        }
        #expect(listed.count == VerifierModule.allCases.count)
        for module in VerifierModule.allCases {
            #expect(listed[module.fileName] == module.pinnedSHA256)
        }
    }

    @Test func refusesModuleBytesThatDoNotMatchThePin() throws {
        var snp = Repo.bytes(Fixture.snpModule)
        snp[snp.count / 2] ^= 1
        guard case .moduleHashMismatch = failure({ try SNPTDXVerifier(moduleBytes: snp) }) else {
            Issue.record("tampered snp-tdx-verifier.wasm loaded")
            return
        }
        var dcap = Repo.bytes(Fixture.dcapModule)
        dcap[dcap.count / 2] ^= 1
        guard case .moduleHashMismatch = failure({ try DCAPVerifier(moduleBytes: dcap) }) else {
            Issue.record("tampered dcap.wasm loaded")
            return
        }
        guard case .moduleHashMismatch = failure({ try SNPTDXVerifier(moduleBytes: Repo.bytes(Fixture.dcapModule)) })
        else {
            Issue.record("dcap.wasm loaded as snp-tdx-verifier.wasm")
            return
        }
    }

    @Test func everyCallGetsAFreshInstance() throws {
        let program = try WasmProgram(bytes: Repo.bytes("test-modules/counter.wasm"), shape: .allocRun)
        #expect(try program.callAllocRun(input: [], limits: .init()) == Array("1".utf8))
        #expect(try program.callAllocRun(input: [], limits: .init()) == Array("1".utf8))
    }

    @Test func repeatedCallsOnTheRealModuleAgree() throws {
        let verifier = try Fixture.snpVerifier()
        let attestation = Repo.hexFile(Fixture.turinDetached)
        let first = try verifier.verifyAttestation(
            attestation: attestation, collateral: Fixture.detachedCollateral(), now: Fixture.turinNow)
        _ = failure {
            try verifier.verifyAttestation(attestation: attestation, collateral: SNPCollateral(crl: Data([0])), now: Fixture.turinNow)
        }
        let again = try verifier.verifyAttestation(
            attestation: attestation, collateral: Fixture.detachedCollateral(), now: Fixture.turinNow)
        #expect(first == again)
    }

    @Test func refusesOversizedInputBeforeRunning() throws {
        let limits = VerifierLimits(maxInputBytes: 1024)
        let snp = try Fixture.snpVerifier(limits: limits)
        guard case .inputTooLarge = failure({ try snp.prepare(attestation: String(repeating: "00", count: 1024)) }) else {
            Issue.record("oversized snp input accepted")
            return
        }
        let dcap = try Fixture.dcapVerifier(limits: limits)
        guard case .inputTooLarge = failure({ try dcap.parseQuote(Data([UInt8](repeating: 0, count: 1024))) }) else {
            Issue.record("oversized dcap input accepted")
            return
        }
    }

    @Test func defaultInputAndOutputLimitsAre4MiB() {
        #expect(VerifierLimits().maxInputBytes == 4 << 20)
        #expect(VerifierLimits().maxOutputBytes == 4 << 20)
    }

    @Test func refusesInputOneByteOverTheDefault() throws {
        let attestation = String(repeating: "0", count: 4 << 20)
        guard case .inputTooLarge = failure({ try Fixture.snpVerifier().prepare(attestation: attestation) }) else {
            Issue.record("oversized input accepted")
            return
        }
        guard case .inputTooLarge = failure({ try Fixture.dcapVerifier().parseQuote(Data([UInt8](repeating: 0, count: 2 << 20))) })
        else {
            Issue.record("oversized input accepted")
            return
        }
    }

    @Test func inputJustUnderTheDefaultFitsTheDefaultMemory() throws {
        let attestation = String(repeating: "00", count: (4 << 20) / 2 - 64)
        let limits = VerifierLimits(deadline: .seconds(1800))
        #expect(limits.maxInputBytes == VerifierLimits().maxInputBytes)
        #expect(limits.maxMemoryPages == VerifierLimits().maxMemoryPages)
        let error = failure { try Fixture.snpVerifier(limits: limits).prepare(attestation: attestation) }
        #expect(rejectionMessage(error) != nil, "\(String(describing: error))")
    }

    @Test func extremeLimitsAreClamped() throws {
        let huge = VerifierLimits(
            maxInputBytes: .max, maxOutputBytes: .max, maxMemoryPages: .max, deadline: .seconds(Int64.max))
        #expect(huge.maxInputBytes == VerifierLimits.ceiling.maxInputBytes)
        #expect(huge.maxOutputBytes == VerifierLimits.ceiling.maxOutputBytes)
        #expect(huge.maxMemoryPages == 65536)
        #expect(huge.deadline == .seconds(3600))
        let tiny = VerifierLimits(maxInputBytes: -1, maxOutputBytes: -1, maxMemoryPages: -1, deadline: .seconds(-5))
        #expect(tiny.maxInputBytes == 0 && tiny.maxOutputBytes == 0)
        #expect(tiny.maxMemoryPages == 1)
        #expect(tiny.deadline == .milliseconds(1))
        _ = try Fixture.snpVerifier(limits: huge).prepare(attestation: Repo.hexFile(Fixture.tdxEnvelope))
    }

    @Test func memoryLimitStopsGrowth() throws {
        let program = try WasmProgram(bytes: Repo.bytes("test-modules/grow.wasm"), shape: .allocRun)
        func pages(_ n: UInt32) -> [UInt8] { withUnsafeBytes(of: n.littleEndian) { Array($0) } }
        #expect(try program.callAllocRun(input: pages(100), limits: .init()) == Array(#"{"result":{}}"#.utf8))
        #expect(failure { try program.callAllocRun(input: pages(512), limits: .init()) } == .memoryLimitExceeded)
        #expect(failure { try program.callAllocRun(input: pages(100), limits: .init(maxMemoryPages: 64)) } == .memoryLimitExceeded)
    }

    @Test func memoryLimitStopsACommandsGrowth() throws {
        let program = try WasmProgram(bytes: Repo.bytes("test-modules/wasi-grow.wasm"), shape: .wasiCommand)
        func pages(_ n: UInt32) -> [UInt8] { withUnsafeBytes(of: n.littleEndian) { Array($0) } }
        #expect(try program.runCommand(stdin: pages(100), limits: .init()) == Array(#"{"result":{}}"#.utf8))
        #expect(failure { try program.runCommand(stdin: pages(512), limits: .init()) } == .memoryLimitExceeded)
        #expect(failure { try program.runCommand(stdin: pages(100), limits: .init(maxMemoryPages: 64)) } == .memoryLimitExceeded)
    }

    @Test func defaultMemoryLimitIs32MiB() {
        #expect(VerifierLimits().maxMemoryPages == 512)
    }

    @Test func deadlineStopsALoopingModule() throws {
        let limits = VerifierLimits(deadline: .milliseconds(200))
        let start = ContinuousClock.now
        let looping = try WasmProgram(bytes: Repo.bytes("test-modules/loop.wasm"), shape: .allocRun)
        #expect(failure { try looping.callAllocRun(input: [], limits: limits) } == .deadlineExceeded)
        let command = try WasmProgram(bytes: Repo.bytes("test-modules/wasi-loop.wasm"), shape: .wasiCommand)
        #expect(failure { try command.runCommand(stdin: [], limits: limits) } == .deadlineExceeded)
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func deadlineInterruptsARealVerification() throws {
        let quote = Repo.bytes(Fixture.tdxQuote)
        let collateral = try Fixture.tdxCollateralValue()
        let hurried = try Fixture.dcapVerifier(limits: VerifierLimits(deadline: .milliseconds(1)))
        #expect(failure { try hurried.verify(quote: Data(quote), collateral: collateral, now: Fixture.tdxNow) } == .deadlineExceeded)
        let report = try Fixture.dcapVerifier().verify(quote: Data(quote), collateral: collateral, now: Fixture.tdxNow)
        #expect(report.status == "UpToDate")
    }

    @Test func defaultDeadlineIsUpstreamsTwoMinutes() {
        #expect(VerifierLimits().deadline == .seconds(120))
    }

    @Test func dcapImportsExactlyTheSixWASIFunctions() throws {
        let program = try WasmProgram(bytes: Repo.bytes(Fixture.dcapModule), shape: .wasiCommand)
        #expect(Set(program.imports) == [
            "wasi_snapshot_preview1.random_get",
            "wasi_snapshot_preview1.environ_get",
            "wasi_snapshot_preview1.environ_sizes_get",
            "wasi_snapshot_preview1.fd_read",
            "wasi_snapshot_preview1.fd_write",
            "wasi_snapshot_preview1.proc_exit",
        ])
        #expect(program.imports.count == 6)
    }

    @Test func snpModuleImportsNothing() throws {
        let program = try WasmProgram(bytes: Repo.bytes(Fixture.snpModule), shape: .allocRun)
        #expect(program.imports.isEmpty)
    }

    @Test func refusesAnyOtherImport() throws {
        let error = failure {
            try WasmProgram(bytes: Repo.bytes("test-modules/wasi-extra-import.wasm"), shape: .wasiCommand)
        }
        #expect(error == .unexpectedImports(["wasi_snapshot_preview1.path_open"]))
        let shaped = failure { try WasmProgram(bytes: Repo.bytes("test-modules/wasi-loop.wasm"), shape: .allocRun) }
        #expect(shaped == .unexpectedImports(["wasi_snapshot_preview1.proc_exit"]))
    }

    @Test func wasiAnswersHostileArgumentsWithErrors() throws {
        let program = try WasmProgram(bytes: Repo.bytes("test-modules/wasi-bounds.wasm"), shape: .wasiCommand)
        let out = try program.runCommand(stdin: Array("input".utf8), limits: .init())
        let words = (0..<(out.count / 4)).map { i in out[(4 * i)..<(4 * i + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        #expect(words == [28, 21, 21, 21, 21, 21, 21, 21])
    }

    @Test func standardErrorIsCountedAndDropped() throws {
        let program = try WasmProgram(bytes: Repo.bytes("test-modules/wasi-stderr.wasm"), shape: .wasiCommand)
        #expect(try program.runCommand(stdin: [], limits: .init()) == Array(#"{"result":{}}"#.utf8) + [33])
    }

    @Test func wasiGivesNoEnvironmentAndNoOtherFiles() throws {
        let program = try WasmProgram(bytes: Repo.bytes("test-modules/wasi-probe.wasm"), shape: .wasiCommand)
        let input = Array("standard input".utf8)
        let out = try program.runCommand(stdin: input, limits: .init())
        func word(_ i: Int) -> UInt32 { out[(4 * i)..<(4 * i + 4)].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
        #expect(out.count == 16 + input.count)
        #expect(word(0) == 0)
        #expect(word(1) == 0)
        #expect(word(2) == 8)
        #expect(word(3) == 8)
        #expect(Array(out[16...]) == input)
    }
}

@Suite struct HashPinTests {
    @Test func usesThePlatformsOwnCryptoLibrary() {
        #if canImport(CryptoKit)
        #expect(sha256Library == "CryptoKit")
        #else
        #expect(sha256Library == "swift-crypto")
        #endif
    }

    @Test(arguments: [
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
    ])
    func knownAnswers(message: String, digest: String) {
        #expect(sha256Hex(Array(message.utf8)) == digest)
        #expect(ReferenceSHA256.hex(Array(message.utf8)) == digest)
    }

    @Test(arguments: VerifierModule.allCases)
    func shippedModulesHashToTheirPins(module: VerifierModule) throws {
        let bytes = try module.bundledBytes()
        var listed: String?
        for line in Repo.text("wasm/SHA256SUMS").split(separator: "\n") {
            let fields: [Substring] = line.split(separator: " ")
            if fields.count == 2, String(fields[1]) == module.fileName { listed = String(fields[0]) }
        }
        #expect(listed != nil)
        #expect(sha256Hex(bytes) == listed)
        #expect(ReferenceSHA256.hex(bytes) == listed)
        #expect(sha256Hex(bytes) == module.pinnedSHA256)
        try module.checkPin(bytes)
    }
}

enum ReferenceSHA256 {
    static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hex(_ message: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var padded = message + [0x80]
        while padded.count % 64 != 56 { padded.append(0) }
        let bits = UInt64(message.count) * 8
        for shift in stride(from: 56, through: 0, by: -8) { padded.append(UInt8((bits >> UInt64(shift)) & 0xff)) }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for block in stride(from: 0, to: padded.count, by: 64) {
            for t in 0..<16 {
                let i = block + 4 * t
                let high: UInt32 = UInt32(padded[i]) << 24 | UInt32(padded[i + 1]) << 16
                let low: UInt32 = UInt32(padded[i + 2]) << 8 | UInt32(padded[i + 3])
                w[t] = high | low
            }
            for t in 16..<64 {
                let s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)
                let s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)
                w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for t in 0..<64 {
                let sigma1: UInt32 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let choice: UInt32 = (e & f) ^ (~e & g)
                let t1: UInt32 = hh &+ sigma1 &+ choice &+ k[t] &+ w[t]
                let sigma0: UInt32 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let majority: UInt32 = (a & b) ^ (a & c) ^ (b & c)
                let t2: UInt32 = sigma0 &+ majority
                (hh, g, f, e, d, c, b, a) = (g, f, e, d &+ t1, c, b, a, t1 &+ t2)
            }
            for (i, v) in [a, b, c, d, e, f, g, hh].enumerated() { h[i] = h[i] &+ v }
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}

@Suite struct RejectionCodeTests {
    let detached = Repo.bytes(Fixture.turinDetached)

    func rejected(
        _ report: [UInt8]? = nil, collateral: SNPCollateral = Fixture.detachedCollateral(), now: UInt64 = Fixture.turinNow
    ) throws -> VerifierError? {
        let verifier = try Fixture.snpVerifier()
        return failure { try verifier.verifyAttestation(attestation: hex(report ?? detached), collateral: collateral, now: now) }
    }

    func flipped(_ offset: Int) -> [UInt8] {
        var report = detached
        report[4 + offset] ^= 1
        return report
    }

    @Test func refusalsFromTheModuleCarryTheirCode() throws {
        let expired = try rejected(now: Fixture.turinCRLNextUpdate)
        #expect(rejectionMessage(expired) == "AMD CRL outside validity period")
        #expect(expired?.rejectionCode == .crlOutsideValidity)
        var badCRL = Repo.bytes(Fixture.turinCRL)
        badCRL[badCRL.count - 1] ^= 1
        let forged = try rejected(collateral: SNPCollateral(crl: Data(badCRL), vcek: Data(Repo.bytes(Fixture.turinVCEK)), chain: Data(Repo.bytes(Fixture.turinASK))))
        #expect(rejectionMessage(forged) == "invalid AMD signature: signature error: verification error")
        #expect(forged?.rejectionCode == .certificateSignatureInvalid)
        #expect(try rejected(flipped(0x2a0))?.rejectionCode == .reportSignatureInvalid)
        var vlek = detached
        vlek[4 + 0x48] = 2
        #expect(try rejected(vlek)?.rejectionCode == .vlekOrMaskedReport)
        #expect(try rejected(flipped(0x1a0))?.rejectionCode == .vcekChipMismatch)
    }

    @Test(arguments: [
        ("AMD CRL outside validity period", RejectionCode.crlOutsideValidity),
        ("ARK-Turin outside validity period", .certificateOutsideValidity),
        ("SEV-Turin outside validity period", .certificateOutsideValidity),
        ("SEV-VCEK outside validity period", .certificateOutsideValidity),
        ("VCEK chip ID mismatch", .vcekChipMismatch),
        ("VCEK TCB mismatch", .vcekTCBMismatch),
        ("revoked AMD signing certificate", .revoked),
        ("expected an unmasked SNP VCEK report", .vlekOrMaskedReport),
        ("invalid SNP report signature: signature error", .reportSignatureInvalid),
        ("invalid AMD signature: signature error: verification error", .certificateSignatureInvalid),
        ("invalid RSA signature", .certificateSignatureInvalid),
    ])
    func mapsTheModulesMessagesExactly(message: String, code: RejectionCode) {
        #expect(VerifierError.rejected(message).rejectionCode == code)
    }

    @Test(arguments: ["AMD CRL outside validity periods", "missing AMD signing chain", "x: AMD CRL outside validity period", ""])
    func otherMessagesHaveNoCode(message: String) {
        #expect(VerifierError.rejected(message).rejectionCode == nil)
        #expect(VerifierError.deadlineExceeded.rejectionCode == nil)
    }

    @Test func codesAreStable() {
        #expect(RejectionCode.allCases.map(\.rawValue) == [
            "amd.crl_outside_validity", "amd.certificate_outside_validity", "amd.vcek_chip_mismatch",
            "amd.vcek_tcb_mismatch", "amd.revoked", "amd.vlek_or_masked_report", "amd.report_signature_invalid",
            "amd.certificate_signature_invalid",
        ])
    }
}

@Suite struct CancellationTests {
    @Test func aCancelledTaskDoesNotStartTheModule() async throws {
        let verifier = try Fixture.snpVerifier()
        let envelope = Repo.hexFile(Fixture.tdxEnvelope)
        let task = Task { () -> VerifierError? in
            withUnsafeCurrentTask { $0?.cancel() }
            return failure { try verifier.prepare(attestation: envelope) }
        }
        #expect(await task.value == .cancelled)
    }

    @Test func mobilePresetHasAShortDeadline() {
        let defaults = VerifierLimits()
        #expect(VerifierLimits.mobile.deadline == .seconds(15))
        #expect(VerifierLimits.mobile == VerifierLimits(
            maxInputBytes: defaults.maxInputBytes, maxOutputBytes: defaults.maxOutputBytes,
            maxMemoryPages: defaults.maxMemoryPages, deadline: .seconds(15)))
        #expect(defaults.deadline == .seconds(120))
    }
}

@Suite struct SharedProgramTests {
    @Test func verifiersShareTheParsedModule() throws {
        #expect(try SNPTDXVerifier().module === SNPTDXVerifier(limits: .mobile).module)
        #expect(try DCAPVerifier().module === DCAPVerifier().module)
        let own = try SNPTDXVerifier(moduleBytes: Repo.bytes(Fixture.snpModule))
        #expect(try own.module !== SNPTDXVerifier().module)
    }
}

@Suite struct ShippedModulesTests {
    @Test(arguments: VerifierModule.allCases)
    func shippedModuleIsThePinnedModule(module: VerifierModule) throws {
        let shipped = try module.bundledBytes()
        let digest = SHA256.hash(data: shipped).map { String(format: "%02x", $0) }.joined()
        #expect(digest == module.pinnedSHA256)
        #expect(shipped == Repo.bytes("wasm/\(module.fileName)"))
    }

    @Test func defaultInitialisersLoadTheShippedModules() throws {
        _ = try SNPTDXVerifier()
        _ = try DCAPVerifier()
    }
}

@Suite struct CollateralJSONTests {
    let quote = Repo.bytes(Fixture.tdxQuote)
    let collateral = Data(Repo.bytes(Fixture.tdxCollateral))

    @Test func verifiesWithCollateralJSON() throws {
        let report = try Fixture.dcapVerifier().verify(quote: Data(quote), collateralJSON: collateral, now: Fixture.tdxNow)
        #expect(report.status == "UpToDate")
    }

    @Test(arguments: [
        "[]",
        "null",
        #""collateral""#,
        "{}",
        "{} {}",
        "{\"pck_crl\": \"00\"}",
        "",
        "[{}]",
        "{} []",
    ])
    func refusesCollateralThatIsNotOneCollateralObject(json: String) throws {
        let error = failure {
            try Fixture.dcapVerifier().verify(quote: Data(quote), collateralJSON: Data(json.utf8), now: Fixture.tdxNow)
        }
        guard case .invalidInput = error else {
            Issue.record("expected invalidInput, got \(String(describing: error))")
            return
        }
    }

    @Test func refusesTheRealCollateralWithTrailingText() throws {
        let error = failure {
            try Fixture.dcapVerifier().verify(
                quote: Data(quote), collateralJSON: collateral + Data(#", "root": "00"}"#.utf8), now: Fixture.tdxNow)
        }
        guard case .invalidInput = error else {
            Issue.record("expected invalidInput, got \(String(describing: error))")
            return
        }
    }

    @Test func aRootFieldInsideTheCollateralDoesNotReachTheRequest() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: collateral) as? [String: Any])
        object["root"] = hex(Array("untrusted root".utf8))
        let report = try Fixture.dcapVerifier().verify(
            quote: Data(quote), collateralJSON: try JSONSerialization.data(withJSONObject: object), now: Fixture.tdxNow)
        #expect(report.status == "UpToDate")
    }

    @Test func refusesOversizedCollateralBeforeDecoding() throws {
        let error = failure {
            try Fixture.dcapVerifier(limits: VerifierLimits(maxInputBytes: 1024))
                .verify(quote: Data(quote), collateralJSON: collateral, now: Fixture.tdxNow)
        }
        guard case .inputTooLarge = error else {
            Issue.record("expected inputTooLarge, got \(String(describing: error))")
            return
        }
    }

    @Test func theCoreUsesNoNetworkingAPI() throws {
        let forbidden = ["URLSession", "import Network", "FoundationNetworking", "NWConnection", "CFNetwork", "URLRequest", "socket(", "import NearAIInferenceSDK"]
        let directory = Repo.root.appendingPathComponent("swift/Sources/NearAIVerifier")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".swift") }
        #expect(files.count >= 5)
        for file in files {
            let text = Repo.text("swift/Sources/NearAIVerifier/\(file)")
            for word in forbidden {
                #expect(!text.contains(word), "\(file) names \(word)")
            }
        }
        let transport = Repo.text("swift/Sources/NearAIInferenceSDK/Environment/URLSessionTransport.swift")
        #expect(forbidden.contains { transport.contains($0) })
    }
}
