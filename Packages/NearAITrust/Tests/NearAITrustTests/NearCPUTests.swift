//  protects: what near.ai's modules say about a CPU's evidence reaches teemoon's own checks unchanged and for the right
//  quote, a quote checked by itself is held to teemoon's policy though the SDK's verifier applies none, and a refused
//  deployment never empties the kept documents.

import Foundation
@testable import NearAIInferenceSDK
@testable import NearAIVerifier
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing
@testable import NearAITrust

@Suite("The CPU's evidence, as the SDK's verifier returned it", .serialized)
struct NearCPUTests {
    typealias Intel = NearKit.Intel

    /// What the module says about a quote, with the test's own words in it.
    private static func said(status: String = "UpToDate", debug: Bool = false, reportData: Int = 64, mrConfigID: Int = 48, rtmr3: Int = 48) throws -> QuoteVerificationResult {
        var json = try JSONSerialization.jsonObject(with: Repo.data(Repo.sdk + "verifier-fixtures/go/internal/dcap/testdata/native_verified_report.json")) as! [String: Any]
        var report = json["report"] as! [String: Any]
        report["report_data"] = String(repeating: "0a", count: reportData)
        report["mr_config_id"] = String(repeating: "0b", count: mrConfigID)
        report["rt_mr3"] = String(repeating: "0c", count: rtmr3)
        report["td_attributes"] = (debug ? "01" : "00") + (report["td_attributes"] as! String).dropFirst(2)
        json["report"] = report
        json["status"] = status
        return try QuoteVerificationResult(verified: VerifiedReport(json: JSONSerialization.data(withJSONObject: json)))
    }

    private static func attestation(_ report: AttestationReport) -> VerifiedAttestation {
        VerifiedAttestation(bootMeasurements: nil, report: report, signer: SigningIdentity(signingAlgorithm: .ed25519, signingAddress: "00"), tcbStatus: .upToDate, advisoryIDs: [],
                            deployment: NearKit.nothingDeployed, deploymentProvenance: .notChecked, gpuEvidence: .notProvided, signingPublicKey: nil, spkiFingerprint: nil, modelName: "m", instanceID: "",
                            isGateway: false)
    }

    // MARK: A quote checked by itself

    @Test func eachOfTheFourIsHeld() throws {
        func code(_ result: QuoteVerificationResult) -> ErrorCode? {
            do { try NearSDK.accept(status: result.tcbStatus, debug: result.debugEnabled, reportData: result.reportData, mrConfigID: result.mrConfigID, rtmr3: result.rtmr3); return nil }
            catch { return (error as? NearAIError)?.code }
        }
        for status in ["UpToDate", "OutOfDate"] { #expect(code(try Self.said(status: status)) == nil) }
        for short in [try Self.said(reportData: 63), try Self.said(reportData: 0), try Self.said(mrConfigID: 47), try Self.said(rtmr3: 49), try Self.said(status: "SomethingNew")] { #expect(code(short) == .quoteInvalidResult) }
        #expect(code(try Self.said(debug: true)) == .policyDebugEnabled)
        for status in ["TDRelaunchAdvised", "Revoked", "ConfigurationNeeded", "SWHardeningNeeded", "OutOfDateConfigurationNeeded", "Unknown"] { #expect(code(try Self.said(status: status)) == .policyTCBStatusNotAllowed, "\(status)") }
        // The first that fails names it, in the SDK's order.
        #expect(code(try Self.said(status: "Revoked", debug: true)) == .policyDebugEnabled)
        #expect(code(try Self.said(debug: true, rtmr3: 0)) == .quoteInvalidResult)
    }

    @Test func aQuoteByItselfIsHeldToThem() async throws {
        let services = NearKit.services(Scripted { _, _ in throw URLError(.notConnectedToInternet) }, at: FixedClock(start: Intel.day))
        func verdict(_ result: QuoteVerificationResult) async -> NearQuoteVerdict { await services.quote(Intel.quote, by: IntelCPUVerifier { _ in result }) }
        #expect(await verdict(try Self.said()) == .verified(tcbStatus: "UpToDate", mrConfigIDHex: String(repeating: "0b", count: 48), reportDataHex: String(repeating: "0a", count: 64)))
        #expect(await verdict(try Self.said(debug: true)) == .failed(NearQuoteVerdict.debugTD))
        #expect(await verdict(try Self.said(status: "TDRelaunchAdvised")) == .statusNotAccepted("TDRelaunchAdvised"))
        if case .failed = await verdict(try Self.said(mrConfigID: 0)) {} else { Issue.record("no mrConfigID") }
    }

    // MARK: A report's evidence, seen through the callback

    /// The default verifier's own answer comes back, for two quotes at once too, the fields are the report's own quote's, and
    /// each verifier is called once: a quote on the same documents asks for nothing more.
    @Test func theCallbackChangesNothingAndAsksNothingMore() async throws {
        let quote = lowerHex(Intel.quote), intel = Scripted { request, _ in try Intel.answer(request) }
        let services = NearKit.services(intel, at: FixedClock(start: Intel.day))
        let documents = [quote: try await SDKReportVerifier(services: services).carriesItsChain(quote)]
        let plain = try await IntelCPUVerifier.default(environment: NearKit.services(Scripted { request, _ in try Intel.answer(request) }, at: FixedClock(start: Intel.day)).environment)(quote)
        var report = AttestationReport()
        report.intelQuote = quote
        let own = report
        let done = try await services.watched(own, documents: documents) { cpu in
            let first = try await cpu.intel!(quote)
            #expect(intel.requests.count == 4, "\(intel.urls)")
            async let a = cpu.intel!(quote), b = cpu.intel!(quote)
            for result in try await [first, a, b] {
                #expect(result.tcbStatus == plain.tcbStatus && result.reportData == plain.reportData && result.mrConfigID == plain.mrConfigID && result.rtmr3 == plain.rtmr3
                    && result.debugEnabled == plain.debugEnabled && result.advisoryIDs == plain.advisoryIDs && result.bootMeasurements == plain.bootMeasurements)
            }
            return Self.attestation(own)
        }
        #expect(done.hardware == .tdx(reportData: plain.reportData, mrConfigID: plain.mrConfigID))
        #expect(intel.requests.count == 4, "\(intel.urls)")
    }

    /// The Compose Manager's quote goes through the same callback: its fields are never the report's.
    @Test func theComposeManagersQuoteIsNeverTheReportsOwn() async throws {
        let manager = lowerHex(Intel.quote), services = NearKit.services(Scripted { request, _ in try Intel.answer(request) }, at: FixedClock(start: Intel.day))
        var report = AttestationReport()
        report.intelQuote = NearKit.list.entries[0]["intel_quote"] as! String
        let own = report
        let done = try await services.watched(own, documents: [:]) { cpu in _ = try await cpu.intel!(manager); return Self.attestation(own) }
        #expect(done.hardware == nil)
    }

    /// protects: a check the person switched away from ends its own requests, and the next one never waits behind them (2026-12-24): Intel silent,
    /// the check given up, Intel back, and the same quote asked about again.
    @Test func aCheckGivenUpEndsItsRequestsAndHoldsNobody() async throws {
        let silent = Mutex(true), out = Mutex(0), quote = Intel.quote
        let intel = Scripted { request, _ in
            guard silent.withLock({ $0 }) else { return try Intel.answer(request) }
            out.withLock { $0 += 1 }
            defer { out.withLock { $0 -= 1 } }
            try await Task.sleep(for: .seconds(600))
            throw URLError(.timedOut)
        }
        let services = NearKit.services(intel, at: FixedClock(start: Intel.day))
        let old = Task { await services.quote(quote) }
        while out.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(1)) }
        silent.withLock { $0 = false }
        // The new check begins while the old one's request is still out, as a switch does.
        old.cancel()
        let began = ContinuousClock.now
        guard case .verified = await services.quote(quote) else { Issue.record("the new check didn't pass"); return }
        #expect(ContinuousClock.now - began < .seconds(20))
        while out.withLock({ $0 }) > 0, ContinuousClock.now - began < .seconds(20) { try await Task.sleep(for: .milliseconds(1)) }
        #expect(out.withLock { $0 } == 0, "a request of the old check is still out")
        if case .verified = await old.value { Issue.record("a check given up is no pass") }
    }

    /// protects: a request that something other than this check cancelled is "couldn't check", never evidence (2026-12-24). This check's own
    /// cancel stays a cancel, and what the SDK says stays what it said.
    @Test func aStrayCancellationIsCouldntCheck() async throws {
        let quote = lowerHex(Intel.quote), services = NearKit.services(Scripted { _, _ in throw CancellationError() }, at: FixedClock(start: Intel.day))
        var report = AttestationReport()
        report.intelQuote = quote
        let own = report
        func isUnchecked(_ error: any Error) -> Bool { (error as? NearAIError).map { NearSDK.outcome($0, on: .listed) == .cant && NearSDK.outcome($0, on: .hardware) == .cant } == true }
        await #expect { try await services.watched(own, documents: [:]) { cpu in _ = try await cpu.intel!(quote); return Self.attestation(own) } } throws: { isUnchecked($0) }
        await #expect { try await orCouldntCheck { throw CancellationError() } } throws: { isUnchecked($0) }
        await #expect { try await orCouldntCheck { throw URLError(.cancelled) } } throws: { isUnchecked($0) }
        await #expect { try await orCouldntCheck { throw NearAIError(.policyDebugEnabled) } } throws: { ($0 as? NearAIError)?.code == .policyDebugEnabled }
        let task = Task { try await orCouldntCheck { while !Task.isCancelled { await Task.yield() }; throw CancellationError() } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Nothing seen, another kind, or fields that are not whole: hard, whatever the SDK's result says.
    @Test func aReportWhoseHardwareNobodySawIsRefused() async throws {
        struct Blind: ReportVerifier {
            let inner: NearKit.Verifier, hardware: NearHardware?
            func carriesItsChain(_ quoteHex: String) async throws -> Set<String> { try await inner.carriesItsChain(quoteHex) }
            func unlikeTeemoons(_ reading: NearAMDCheck.Reading, _ data: Data) async -> SNPVerdict? { nil }
            func verify(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg, documents: [String: Set<String>]) async throws -> NearVerified {
                NearVerified(report: try await inner.verify(report, binding, on: leg, documents: documents).report, hardware: hardware)
            }
        }
        guard case .given(let list) = await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "", over: NearKit.Near(), verifiedGateway: { nil }) else { Issue.record("no list"); return }
        let services = NearServices(environment: SDKEnvironment(transport: Scripted { _, _ in throw URLError(.notConnectedToInternet) }, caches: VerifiedCaches()))
        func check(_ hardware: NearHardware?) async -> NearReportCheck {
            await NearReports(services: services, clock: .system, sleep: { _ in }, verifier: Blind(inner: NearKit.Verifier(services) { try NearKit.intel($0) }, hardware: hardware), appTakes: { _, _ in true })
                .check(list.reports[0], list.binding, on: .listed)
        }
        #expect(await check(.tdx(reportData: Data(count: 64), mrConfigID: Data(count: 48))).verified != nil)
        for hardware in [nil, .snp(reportData: Data(count: 64), hostData: Data(count: 32), measurement: Data(count: 48)), .tdx(reportData: Data(count: 64), mrConfigID: Data(count: 47))] as [NearHardware?] {
            let got = await check(hardware)
            #expect(got.verified == nil && got.outcome == .hard, "\(String(describing: hardware))")
        }
        // The same for an SEV-SNP report: teemoon's reading is compared with what the module verified, byte for byte.
        let data = NearAITrustTests.unhex(NearKit.amdList.entries[0]["dstack_attestation"] as! String)
        guard case .reading(let reading) = NearAMDCheck.read(data) else { Issue.record("unread"); return }
        let read = reading.report
        #expect(NearAMDCheck.sameReport(reading, in: data, .snp(reportData: read.reportData, hostData: read.hostData, measurement: read.measurement)))
        for other in [nil, .tdx(reportData: read.reportData, mrConfigID: Data(count: 48)), .snp(reportData: Data(count: 64), hostData: read.hostData, measurement: read.measurement),
                      .snp(reportData: read.reportData, hostData: Data(count: 32), measurement: read.measurement), .snp(reportData: read.reportData, hostData: read.hostData, measurement: Data(count: 48))] as [NearHardware?] {
            #expect(!NearAMDCheck.sameReport(reading, in: data, other))
        }
    }

    // MARK: The documents beside a report's check

    /// The module refuses a changed deployment with the words of a refused quote. The documents were good: they are written, they
    /// stay, and nobody is asked for them again.
    @Test func aRefusedDeploymentEmptiesNothing() async throws {
        let shelf = KeptInMemory(), clock = FixedClock(start: NearKit.amdDay)
        func first(_ transport: Scripted, changed: Bool) async -> NearReportCheck? {
            let services = NearKit.services(transport, at: clock, shelf: shelf)
            let reports = NearReports(services: services, clock: .system, sleep: { _ in }, verifier: SDKReportVerifier(services: services), appTakes: { _, _ in true }) { _, key, base, environment in
                try AttestationClient(apiKey: key, baseURL: base.absoluteString, headers: [:], environment: environment, entropy: FixedEntropy(hex: NearKit.amdList.nonce))
            }
            var entry = NearKit.amdList.entries[0]
            if changed {
                var info = entry["info"] as! [String: Any], tcb = info["tcb_info"] as! [String: Any]
                tcb["app_compose"] = (tcb["app_compose"] as! String) + " "
                info["tcb_info"] = tcb
                entry["info"] = info
            }
            let body = try! JSONSerialization.data(withJSONObject: ["model_attestations": [entry]])
            guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.amdModel, apiKey: "", over: Scripted { _, _ in TransportResponse(status: 200, body: body) }, verifiedGateway: { nil }) else { return nil }
            return await reports.checks(list).first
        }
        let up = Scripted { request, _ in NearKit.AMD.answer(request) }
        #expect(await first(up, changed: true)?.amd == .evidence(.composeNotBound) && up.requests.count == 3)
        clock.advance(by: .seconds(600))
        let nobody = Scripted { _, _ in throw URLError(.notConnectedToInternet) }
        #expect(await first(nobody, changed: true)?.amd == .evidence(.composeNotBound))
        #expect(await first(nobody, changed: false)?.verified != nil, "the good documents were not kept")
        #expect(nobody.requests.isEmpty, "\(nobody.urls)")
    }
}
