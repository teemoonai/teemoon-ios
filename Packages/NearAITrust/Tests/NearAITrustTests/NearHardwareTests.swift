//  protects: a quote or a report checked by itself (the direct node's, its compose manager's, the TLS probe's) and what is
//  kept for an outage: Intel out of reach passes with kept documents and asks without them, AMD's revocation list counts
//  to its own end date, and nothing kept, forged or stale ever passes (the maintainer's calls, 2026-12-22).

import Foundation
@testable import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
import SEVSNPVerifier
import Synchronization
import Testing
@testable import NearAITrust

@Suite("One Intel quote by itself, over Intel's recorded answers")
struct NearQuoteTests {
    typealias Intel = NearKit.Intel

    private static func offline(_: TransportRequest, _: Int) throws -> TransportResponse { throw URLError(.notConnectedToInternet) }

    @Test func theRecordedQuoteVerifiesWithItsOwnMeasurements() async throws {
        let intel = Scripted { request, _ in try Intel.answer(request) }
        let services = NearKit.services(intel, at: FixedClock(start: Intel.day))
        guard case .verified(let status, let mrConfigID, let reportData) = await services.quote(Intel.quote) else { Issue.record("not verified"); return }
        let q = try #require(try QuoteVectors.load().quotes.first)
        #expect(status == "OutOfDate" && mrConfigID == q.dcapMrConfigIdHex.lowercased() && reportData == q.dcapReportDataHex.lowercased())
        #expect(intel.requests.count == 4 && intel.requests.allSatisfy { $0.headers["Authorization"] == nil })
    }

    @Test func bothNegativesFail() async throws {
        for negative in try QuoteVectors.load().negatives {
            let day = FixedClock(start: Date(timeIntervalSince1970: Double(negative.nowSecs)))
            let services = NearKit.services(Scripted { request, _ in try Intel.answer(request) }, at: day)
            let verdict = await services.quote(unhex(negative.quoteHex))
            // Two years on it is Intel's documents that ran out, so that one is "couldn't be checked"; both block.
            switch verdict {
            case .failed where negative.nowSecs < 1_800_000_000: break
            case .revocationUnchecked where negative.nowSecs > 1_800_000_000, .notCheckedHere(_, modulesNotLoaded: false) where negative.nowSecs > 1_800_000_000: break
            default: Issue.record("\(negative.note): \(verdict)")
            }
        }
    }

    /// With documents an hour old and more: asked for again, and used when Intel doesn't answer.
    @Test func keptDocumentsStandInWhileIntelCantBeReached() async throws {
        let clock = FixedClock(start: Intel.day), down = Mutex(false), shelf = KeptInMemory()
        let intel = Scripted { request, _ in
            if down.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
            return try Intel.answer(request)
        }
        let first = NearKit.services(intel, at: clock, shelf: shelf)
        #expect(await first.quote(Intel.quote).isVerified)
        // The app was opened again, two hours later: nothing in memory.
        clock.advance(by: .seconds(7200))
        let second = NearKit.services(intel, at: clock, shelf: shelf)
        #expect(await second.quote(Intel.quote).isVerified)
        #expect(intel.requests.count == 8, "past the hour Intel is asked again")
        down.withLock { $0 = true }
        clock.advance(by: .seconds(7200))
        let third = NearKit.services(intel, at: clock, shelf: shelf)
        #expect(await third.quote(Intel.quote).isVerified)
        // Past the documents' own end date they prove nothing: never a pass, whatever is kept.
        clock.advance(by: .seconds(40 * 86400))
        let late = await NearKit.services(intel, at: clock, shelf: shelf).quote(Intel.quote)
        #expect(!late.isVerified)
    }

    @Test func withNothingKeptAnOutageAsksForThisLegAlone() async {
        let services = NearKit.services(Scripted(Self.offline), at: FixedClock(start: Intel.day))
        guard case .unreachable(_, let blocks) = await services.quote(Intel.quote) else { Issue.record("not an outage"); return }
        #expect(!blocks)
        #expect(NearQuoteVerdict.refused(NearKit.intelUnreachable, on: .listed) != NearQuoteVerdict.refused(NearKit.intelUnreachable, on: .hardware))
    }

    /// A platform Intel doesn't know is evidence, and the revocation list's server being down doesn't hide it.
    @Test func aPlatformIntelDoesNotKnowBlocksWhateverElseIsDown() async {
        let intel = Scripted { request, _ in
            if request.url.path.hasSuffix("/pckcrl") { throw URLError(.timedOut) }
            if request.url.path.hasSuffix("/tcb") { return TransportResponse(status: 404) }
            return try Intel.answer(request)
        }
        let verdict = await NearKit.services(intel, at: FixedClock(start: Intel.day)).quote(Intel.quote)
        if case .failed = verdict {} else { Issue.record("\(verdict)") }
        let onlyTheList = Scripted { request, _ in
            if request.url.path.hasSuffix("/pckcrl") { throw URLError(.timedOut) }
            return try Intel.answer(request)
        }
        let outage = await NearKit.services(onlyTheList, at: FixedClock(start: Intel.day)).quote(Intel.quote)
        if case .unreachable(_, blocks: false) = outage {} else { Issue.record("\(outage)") }
    }

    @Test func aQuoteWithoutItsOwnChainNeverReachesIntel() async throws {
        let intel = Scripted { request, _ in try Intel.answer(request) }
        let services = NearKit.services(intel, at: FixedClock(start: Intel.day))
        let ppid = try Data(contentsOf: Repo.root.appendingPathComponent(Repo.sdk + "test-fixtures/tdx-quote-encrypted-ppid"))
        #expect(!(await services.quote(ppid)).isVerified)
        #expect(!(await services.quote(Data())).isVerified)
        for junk in [Data("not a quote".utf8), Intel.quote.prefix(700)] {
            let verdict = await services.quote(junk)
            if case .failed = verdict {} else { Issue.record("\(junk.count) bytes: \(verdict)") }
        }
        #expect(intel.requests.isEmpty)
    }

    /// The folder keeps what an outage needs: storing a new document must not delete the others for being old.
    @Test func theFolderKeepsWhatAnOutageNeedsAndGoesWithTheLastSetup() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("near-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        #expect(NearSDK.retiredFiles.contains("nearai-sdk-collateral") && !NearSDK.retiredFiles.contains(NearSDK.storeFolder), "the SDK's own store of 1.2.2")
        for name in NearSDK.retiredFiles { try Data("old".utf8).write(to: parent.appendingPathComponent(name)) }
        try Data("mine".utf8).write(to: parent.appendingPathComponent("known-mismatches.json"))
        let shelf = try #require(NearSDK.shelf(in: parent))
        let old = KeptDocuments.Kept(headers: ["TCB-Info-Issuer-Chain": "c"], body: Data("doc".utf8), storedAt: Date(timeIntervalSinceNow: -400 * 86_400))
        let new = KeptDocuments.Kept(headers: [:], body: Data("new".utf8), storedAt: Date())
        shelf.save("https://a", old)
        shelf.save("https://b", new)
        #expect(shelf.load("https://a") == old && shelf.load("https://b") == new && shelf.load("https://c") == nil)
        NearSDK.dropRetired(in: parent)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: parent.path)) == [NearSDK.storeFolder, "known-mismatches.json"])
        NearSDK.clearKept(in: parent)
        // protects: kept documents stay out of backups. The folder carries that mark, and the shelf of the same launch
        // writes on after the last setup went and another was added (security review, 2026-12-23: it was removed, and
        // made again without the mark).
        let folder = parent.appendingPathComponent(NearSDK.storeFolder)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: parent.path)) == [NearSDK.storeFolder, "known-mismatches.json"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(shelf.load("https://a") == nil && shelf.load("https://b") == nil)
        shelf.save("https://a", new)
        #expect(shelf.load("https://a") == new)
        #if canImport(Darwin)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
    }
}

@Suite("One AMD report by itself, over AMD's recorded answers")
struct NearAMDTests {
    typealias AMD = NearKit.AMD

    fileprivate struct Case {
        let data: Data, key: Data, nonce: Data, compose: String
        static let all: [Case] = NearKit.amdList.entries.map { entry in
            let info = entry["info"] as! [String: Any], tcb = info["tcb_info"] as! [String: Any]
            return Case(data: unhex(entry["dstack_attestation"] as! String), key: unhex(entry["signing_public_key"] as! String), nonce: unhex(NearKit.amdList.nonce),
                        compose: tcb["app_compose"] as! String)
        }
        func verdict(_ services: NearServices, key: Data? = nil, nonce: Data? = nil, compose: String? = nil, data: Data? = nil) async -> SNPVerdict {
            await services.amdReport(attestation: data ?? self.data, key: key ?? self.key, nonce: nonce ?? self.nonce, appCompose: compose ?? self.compose)
        }
    }

    fileprivate func services(_ transport: Scripted, _ clock: FixedClock = FixedClock(start: NearKit.amdDay), shelf: any KeptDocuments.Shelf = KeptInMemory()) -> NearServices {
        NearKit.services(transport, at: clock, shelf: shelf)
    }

    @Test func theDaysFleetVerifiesAndAMDIsToldTheChipAlone() async {
        let amd = Scripted { request, _ in AMD.answer(request) }
        let services = services(amd)
        for one in Case.all { #expect(await one.verdict(services).isVerified) }
        #expect(amd.requests.allSatisfy { $0.headers["Authorization"] == nil && $0.headers["Cookie"] == nil && $0.url.host == "kdsintf.amd.com" })
        #expect(amd.count("/crl") == 1 && amd.count("/cert_chain") == 1, "one list and one chain for every chip")
    }

    @Test func whatTheReportCarriesIsEvidence() async throws {
        let one = Case.all[0], services = services(Scripted { request, _ in AMD.answer(request) })
        #expect(await one.verdict(services, key: Data(count: 32)) == .evidence(.keyOrNonceNotBound))
        #expect(await one.verdict(services, nonce: Data(count: 32)) == .evidence(.keyOrNonceNotBound))
        #expect(await one.verdict(services, compose: one.compose + " ") == .evidence(.composeNotBound))
        var forged = one.data
        forged[forged.startIndex + 4 + 0x90] ^= 1   // the measurement, under AMD's signature
        #expect(!(await one.verdict(services, data: forged)).isVerified)
        if case .evidence(.malformed) = await one.verdict(services, data: Data("junk".utf8)) {} else { Issue.record("junk") }
    }

    /// AMD busy, silent or answering junk: each its own words, none of them evidence, none a pass.
    @Test func amdNotAnsweringBlocksAndIsNeverTheEnclavesFault() async {
        let one = Case.all[0]
        func verdict(_ answer: @escaping @Sendable (TransportRequest) throws -> TransportResponse) async -> SNPVerdict {
            await one.verdict(services(Scripted { request, _ in try answer(request) }))
        }
        if case .keyServerBusy = await verdict({ _ in TransportResponse(status: 429, headers: ["Retry-After": "600"]) }) {} else { Issue.record("busy") }
        for answer in [{ @Sendable (_: TransportRequest) in throw URLError(.timedOut) }, { _ in TransportResponse(status: 503) },
                       { _ in TransportResponse(status: 200, body: Data("junk".utf8)) }] as [@Sendable (TransportRequest) throws -> TransportResponse] {
            let got = await verdict(answer)
            if case .couldntCheck = got {} else { Issue.record("\(got)") }
        }
    }

    /// A report that breaks teemoon's own rule reads as evidence even while AMD's list alone is missing.
    @Test func aMissingListNeverHidesEvidence() async {
        let one = Case.all[0]
        let amd = Scripted { request, _ in
            if request.url.lastPathComponent == "crl" { throw URLError(.timedOut) }
            return AMD.answer(request)
        }
        #expect(await one.verdict(services(amd), compose: "{}") == .evidence(.composeNotBound))
        #expect(await one.verdict(services(amd)).isUnchecked)
    }

    @Test func amdsListIsAskedForHourlyAndCountsToItsEndDateInAnOutage() async {
        let one = Case.all[0], clock = FixedClock(start: NearKit.amdDay), shelf = KeptInMemory(), down = Mutex(false)
        let amd = Scripted { request, _ in
            if down.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
            return AMD.answer(request)
        }
        #expect(await one.verdict(services(amd, clock, shelf: shelf)).isVerified)
        clock.advance(by: .seconds(3700))
        #expect(await one.verdict(services(amd, clock, shelf: shelf)).isVerified)
        #expect(amd.count("/crl") == 2 && amd.count("/cert_chain") == 1, "the list hourly, certificates kept")
        down.withLock { $0 = true }
        clock.advance(by: .seconds(3700))
        #expect(await one.verdict(services(amd, clock, shelf: shelf)).isVerified, "an outage does not block a chip already checked")
        clock.advance(by: .seconds(400 * 86400))
        #expect(!(await one.verdict(services(amd, clock, shelf: shelf))).isVerified, "never past the list's own end date")
    }

    @Test func aSpoiledKeptDocumentIsFetchedAgainNeverPassed() async {
        final class Spoiled: KeptDocuments.Shelf {
            let inner = KeptInMemory(), spoil = Mutex(false)
            func load(_ url: String) -> KeptDocuments.Kept? {
                guard let kept = inner.load(url), spoil.withLock({ $0 }) else { return inner.load(url) }
                return .init(headers: kept.headers, body: Data(kept.body.map { $0 ^ 0xFF }), storedAt: kept.storedAt)
            }
            func save(_ url: String, _ kept: KeptDocuments.Kept) { inner.save(url, kept) }
            func remove(_ url: String) { inner.remove(url) }
        }
        let one = Case.all[0], shelf = Spoiled(), down = Mutex(false)
        let amd = Scripted { request, _ in
            if down.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
            return AMD.answer(request)
        }
        #expect(await one.verdict(services(amd, shelf: shelf)).isVerified)
        shelf.spoil.withLock { $0 = true }
        #expect(await one.verdict(services(amd, shelf: shelf)).isVerified, "fetched again")
        down.withLock { $0 = true }
        #expect(!(await one.verdict(services(amd, shelf: shelf))).isVerified)
    }

    /// The listed path: the SDK's whole verification of an SEV-SNP entry, teemoon's policy on the same bytes.
    @Test func theListedEntriesVerifyThroughTheSDKAndHoldToTeemoonsRules() async {
        let services = NearKit.services(Scripted { request, _ in AMD.answer(request) }, at: FixedClock(start: NearKit.amdDay))
        func checks(_ edit: @escaping @Sendable (inout [String: Any]) -> Void = { _ in }) async -> [NearReportCheck] {
            let reports = NearReports(services: services, clock: .system, sleep: { _ in }, verifier: SDKReportVerifier(services: services), appTakes: { _, _ in true }) { _, key, base, environment in
                try AttestationClient(apiKey: key, baseURL: base.absoluteString, headers: [:], environment: environment, entropy: FixedEntropy(hex: NearKit.amdList.nonce))
            }
            var entries = NearKit.amdList.entries
            edit(&entries[0])
            let body = try! JSONSerialization.data(withJSONObject: ["model_attestations": entries])
            guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.amdModel, apiKey: "", over: Scripted { _, _ in TransportResponse(status: 200, body: body) }, verifiedGateway: { nil }) else { return [] }
            return await reports.checks(list)
        }
        let good = await checks()
        #expect(!good.isEmpty && good.allSatisfy { $0.verified != nil && $0.amd?.isVerified == true && $0.quote == nil }, "\(good.map(\.amd))")
        let changed = await checks { entry in
            var info = entry["info"] as! [String: Any], tcb = info["tcb_info"] as! [String: Any]
            tcb["app_compose"] = (tcb["app_compose"] as! String) + " "
            info["tcb_info"] = tcb
            entry["info"] = info
        }
        #expect(changed.first?.verified == nil && changed.first?.outcome == .hard && changed.dropFirst().allSatisfy { $0.verified != nil }, "\(String(describing: changed.first?.amd))")
        #expect(changed.first?.amd == .evidence(.composeNotBound))
    }
}

extension NearAMDTests {
    private func list(_ entries: [[String: Any]], _ reports: NearReports) async -> NearReports.List? {
        let body = try! JSONSerialization.data(withJSONObject: ["model_attestations": entries])
        guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.amdModel, apiKey: "", over: Scripted { _, _ in TransportResponse(status: 200, body: body) }, verifiedGateway: { nil }) else { return nil }
        return list
    }
    private func reports(_ services: NearServices) -> NearReports {
        NearReports(services: services, clock: .system, sleep: { _ in }, verifier: SDKReportVerifier(services: services), appTakes: { _, _ in true }) { _, key, base, environment in
            try AttestationClient(apiKey: key, baseURL: base.absoluteString, headers: [:], environment: environment, entropy: FixedEntropy(hex: NearKit.amdList.nonce))
        }
    }

    /// protects: a check that gave up on AMD's 429 never ends as busy while the phone holds the certificate another part of
    /// the same check got after it (2026-12-24). A refusal of evidence stays one, and a missing document asks nobody.
    @Test func aCheckThatEndedBusyIsMadeAgainWithWhatIsHeldByNow() async throws {
        let one = Case.all[0], clock = FixedClock(start: NearKit.amdDay), refusals = Mutex(2)
        guard case .reading(let reading) = NearAMDCheck.read(one.data) else { Issue.record("unread"); return }
        let vcek = try #require(reading.documents.first { !$0.hasSuffix("/crl") && !$0.hasSuffix("/cert_chain") })
        let amd = Scripted { request, _ in
            if request.url.absoluteString == vcek, refusals.withLock({ $0 -= 1; return $0 >= 0 }) { return TransportResponse(status: 429) }
            return AMD.answer(request)
        }
        let services = services(amd, clock), reports = reports(services)
        var forged = NearKit.amdList.entries[0]
        var bytes = one.data
        bytes[bytes.startIndex + 4 + 0x90] ^= 1   // the measurement, under AMD's signature: the same chip's documents
        forged["dstack_attestation"] = lowerHex(bytes)
        let list = try #require(await list([NearKit.amdList.entries[0], forged], reports))
        let first = await reports.checks(list)
        #expect(first[0].outcome == .cant && first[0].busyFor != nil && first[0].verified == nil, "\(first[0])")
        let asked = amd.requests.count
        #expect(await reports.again(list, first) == first && amd.requests.count == asked, "not held: nobody is asked")
        // AMD's wait is over, and the node's own check of the same chip gets the certificate.
        clock.advance(by: .seconds(30))
        #expect(await one.verdict(services).isVerified)
        let after = amd.requests.count
        let refused = await reports.checks(list)[1]
        #expect(refused.outcome == .hard, "precondition: the forged entry is evidence once its documents are held")
        let again = await reports.again(list, [first[0], refused])
        #expect(again[0].verified != nil && again[0].amd?.isVerified == true && again[0].outcome == nil, "\(again[0])")
        #expect(again[1] == refused && again[1].outcome == .hard)
        #expect(amd.requests.count == after, "AMD was asked for what is held")
    }

    /// protects: parts of one check that need one chip's certificate at once share the request: AMD limits them per chip.
    @Test func twoChecksOfOneChipAskAMDOnce() async throws {
        let one = Case.all[0]
        let amd = Scripted { request, _ in try await Task.sleep(for: .milliseconds(100)); return AMD.answer(request) }
        let services = services(amd), reports = reports(services)
        let list = try #require(await list([NearKit.amdList.entries[0]], reports))
        async let listed = reports.checks(list)
        async let node = one.verdict(services)
        #expect(await listed[0].verified != nil)
        #expect(await node.isVerified)
        #expect(amd.requests.count == 3, "\(amd.urls)")
    }
}

@Suite("NVIDIA's verdict, over its recorded answer")
struct NearGPUTests {
    nonisolated(unsafe) static let recorded = try! JSONSerialization.jsonObject(with: Repo.data("teemoonTests/Fixtures/nras_gpu_attestation.json")) as! [String: Any]
    static let payload = recorded["nvidia_payload"] as! String
    static let day = Date(timeIntervalSince1970: recorded["verified_at"] as! Double)
    static func json(_ name: String) -> Data { try! JSONSerialization.data(withJSONObject: recorded[name]!) }

    private func services(at day: Date = day, _ answer: @escaping @Sendable (_ keys: Bool) throws -> TransportResponse = { TransportResponse(status: 200, body: json($0 ? "jwks" : "nras_response")) })
        -> (NearServices, Scripted) {
        let nvidia = Scripted { request, _ in try answer(request.url.path.hasSuffix("jwks.json")) }
        return (NearKit.services(nvidia, at: FixedClock(start: day)), nvidia)
    }

    @Test func theRecordedVerdictPassesAndItsKeysAreAskedForOnce() async throws {
        let (services, nvidia) = services()
        for _ in 0..<3 { #expect(try await services.gpuEvidence(Self.payload) == .verified) }
        #expect(nvidia.count("jwks.json") == 1)
        #expect(nvidia.requests.first { $0.method == "POST" }?.body == Data(Self.payload.utf8))
    }

    /// Two minutes of leeway, then the clock is named, never NVIDIA saying no.
    @Test func aClockThatIsOffIsACheckThatCouldNotBeDone() async throws {
        #expect(try await services(at: Self.day.addingTimeInterval(-60)).0.gpuEvidence(Self.payload) == .verified)
        #expect(try await services(at: Self.day.addingTimeInterval(-86_400)).0.gpuEvidence(Self.payload) == .clock)
        #expect(try await services(at: Self.day.addingTimeInterval(30 * 86_400)).0.gpuEvidence(Self.payload) == .clock)
    }

    @Test func anOutageIsSoftAndANoIsHard() async throws {
        for down in [{ @Sendable (_: Bool) in throw URLError(.notConnectedToInternet) }, { _ in TransportResponse(status: 503) },
                     { keys in keys ? TransportResponse(status: 503) : TransportResponse(status: 200, body: Self.json("nras_response")) },
                     { keys in TransportResponse(status: 200, body: keys ? Data(#"{"keys":[]}"#.utf8) : Self.json("nras_response")) }] as [@Sendable (Bool) throws -> TransportResponse] {
            let got = try await services(down).0.gpuEvidence(Self.payload)
            if case .unreachable = got {} else { Issue.record("\(got)") }
        }
        let other = Self.payload.replacingOccurrences(of: Self.recorded["request_nonce"] as! String, with: String(repeating: "33", count: 32))
        #expect(other != Self.payload)
        if case .rejected = try await services().0.gpuEvidence(other) {} else { Issue.record("a verdict for another nonce") }
        if case .rejected = try await services({ $0 ? TransportResponse(status: 200, body: Self.json("jwks")) : TransportResponse(status: 200, body: Data("[]".utf8)) }).0.gpuEvidence(Self.payload) {} else { Issue.record("junk") }
    }

    /// protects: only a key NVIDIA's set doesn't hold is an outage. A token that names no key at all comes with the same reason
    /// from the SDK, and is an answer nobody can read: evidence, as before.
    @Test func aTokenThatNamesNoKeyIsNoOutage() async throws {
        func part(_ json: String) -> String {
            Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        func verdict(_ header: String) async throws -> NearGPUVerdict {
            let reply = try JSONSerialization.data(withJSONObject: [["JWT", [part(header), part("{}"), "AAAA"].joined(separator: ".")]])
            return try await services { $0 ? TransportResponse(status: 200, body: Self.json("jwks")) : TransportResponse(status: 200, body: reply) }.0.gpuEvidence(Self.payload)
        }
        for nameless in [#"{"alg":"ES384"}"#, #"{"alg":"ES384","kid":""}"#] { #expect(try await verdict(nameless) == .rejected(.token), "\(nameless)") }
        if case .unreachable = try await verdict(#"{"alg":"ES384","kid":"a-new-key"}"#) {} else { Issue.record("a key NVIDIA is adding") }
    }

    @Test func aCheckThatWasGivenUpIsNoAnswer() async {
        let (services, _) = services { _ in Thread.sleep(forTimeInterval: 0.05); return TransportResponse(status: 503) }
        let task = Task { try await services.gpuEvidence(Self.payload) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
