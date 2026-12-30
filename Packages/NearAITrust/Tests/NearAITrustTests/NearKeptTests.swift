//  protects: Intel's and AMD's documents kept by the app (the maintainer's call, 2026-12-22): an outage passes with a kept
//  copy inside its own dates, an answer of the service does not, a copy nobody verified is never written, and nobody can
//  empty the files by showing the app a bad report. Recorded answers only.

import Foundation
@testable import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Synchronization
import Testing
@testable import NearAITrust

// Serialized: each test runs near.ai's modules many times, and the suites beside it measure time.
/// Waits for another task's flag. At file level: a local function sent into an `async let` and used again is refused
/// by the Swift 6.3 compiler.
private func until(_ flag: @Sendable () -> Bool) async {
    while !flag() { try? await Task.sleep(for: .milliseconds(1)) }
}

/// A flag two tasks share. A class, not a local `Mutex`: the Swift 6.3 compiler refuses a local one that two
/// `async let`s capture.
private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

@Suite("Intel's and AMD's documents, kept under the SDK", .serialized)
struct NearKeptTests {
    typealias Intel = NearKit.Intel
    typealias Kept = KeptDocuments.Kept

    /// The app's files, which outlive a launch.
    private final class Files: KeptDocuments.Shelf {
        private let all = Mutex<[String: Kept]>([:])
        var kept: [String: Kept] { all.withLock { $0 } }
        var urls: Set<String> { Set(kept.keys) }
        func load(_ url: String) -> Kept? { all.withLock { $0[url] } }
        func save(_ url: String, _ kept: Kept) { all.withLock { $0[url] = kept } }
        func remove(_ url: String) { all.withLock { $0[url] = nil } }
    }

    /// One launch: a new SDK (its 30 seconds of memory empty), the same files, a network of its own.
    private struct Launch: Sendable {
        let network: Scripted, clock: FixedClock, kept: KeptDocuments, environment: SDKEnvironment
        init(_ at: Date, _ files: Files, _ answer: @escaping Scripted.Answer) {
            let clock = FixedClock(start: at)
            self.clock = clock
            network = Scripted(answer)
            kept = KeptDocuments(network, shelf: files, now: { clock.now() })
            environment = SDKEnvironment(transport: kept, clock: clock, caches: VerifiedCaches(clock: clock), verifierLimits: NearAIModules.limits)
        }
        func quote(_ quote: Data = Intel.quote) async throws { _ = try await IntelCPUVerifier.default(environment: environment)(lowerHex(quote)) }
        /// One check of the recorded quote; what stood in for it.
        @discardableResult func check() async throws -> Set<String> { try await kept.checked(NearKeptTests.intel) { try await quote() }.stoodIn }
        var asked: [String] { network.urls.sorted() }
    }

    private static let intel = KeptDocuments.ofIntel(fmspc: "b0c06f000000", ca: "platform")
    private static let tcb = intel.first { $0.contains("/tcb?") }!
    private static let answers: Scripted.Answer = { request, _ in try Intel.answer(request) }
    private static let offline: Scripted.Answer = { _, _ in throw URLError(.notConnectedToInternet) }
    /// The first of Intel's documents to end: the PCK list's nextUpdate, 2026-08-10T22:07:05Z.
    private static let listEnds = Date(timeIntervalSince1970: 1_786_399_625)

    private func error(_ work: () async throws -> Void) async -> NearAIError? {
        do { try await work(); return nil } catch { return error as? NearAIError }
    }

    @Test func theDocumentsOfAQuoteAreNamedByNearAisLookupParameters() async throws {
        let launch = Launch(Intel.day, Files(), Self.answers)
        let lookup = try await AttestationVerifier(environment: launch.environment).intelCollateralParams(quoteHex: lowerHex(Intel.quote))
        #expect(launch.asked.isEmpty)
        try await launch.quote()
        #expect(Set(launch.asked) == KeptDocuments.ofIntel(fmspc: lookup.fmspc, ca: lookup.ca) && launch.asked.count == 4)
    }

    @Test func keptForAnHourAskedAgainAfterItAndStandingInWhileIntelCantBeReached() async throws {
        let files = Files(), all = Self.intel.sorted()
        // The first check after an install: four requests, and the documents are written once the quote verified with them.
        let first = Launch(Intel.day, files, Self.answers)
        #expect(try await first.check() == [] && first.asked == all && files.urls == Self.intel)
        // Ten minutes later, a new launch: no request at all.
        let warm = Launch(Intel.day + 600, files, Self.offline)
        #expect(try await warm.check() == [] && warm.asked.isEmpty)
        // Past the hour each is asked for once, and the fresh copies replace the kept ones.
        let later = Intel.day + 3660, again = Launch(later, files, Self.answers)
        #expect(try await again.check() == [] && again.asked == all)
        #expect(files.kept.values.allSatisfy { $0.storedAt == later })
        // Three hours on, Intel out of reach: asked first, then the kept copies stand in, and the app knows that they did.
        let outage = Launch(later + 3 * 3600, files, Self.offline)
        #expect(try await outage.check() == Self.intel && outage.asked == all)
        #expect(files.kept.values.allSatisfy { $0.storedAt == later }, "a copy that stood in is not written back as a fresh one")
        // A minute before the first document's own end, weeks later: still good, because the module says so.
        #expect(try await Launch(Self.listEnds - 60, files, Self.offline).check() == Self.intel)
        // A minute after it the module refuses. The copies go, Intel is asked once more: "couldn't be had", no pass and no
        // refusal of the enclave.
        let lapsed = Launch(Self.listEnds + 60, files, Self.offline)
        #expect(await error { try await lapsed.check() }?.code == .quoteCollateralUnavailable)
        #expect(files.kept.isEmpty)
        // The SDK may cancel a sibling request once one has failed.
        #expect(Set(lapsed.asked) == Self.intel && (5...8).contains(lapsed.asked.count), "\(lapsed.asked)")
    }

    @Test func nothingIsWrittenUntilACheckPassedWithIt() async {
        let files = Files()
        let launch = Launch(Intel.day, files) { request, _ in
            var answer = try Intel.answer(request)
            if request.url.absoluteString == Self.tcb { answer.body[answer.body.count / 2] ^= 1 }
            return answer
        }
        #expect(await error { try await launch.check() }?.code == .quoteVerificationFailed)
        #expect(files.kept.isEmpty)
    }

    @Test func aKeptCopyTheModuleRefusesIsRemovedAndAskedForOnce() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        func spoil(_ at: Int) {
            let good = files.load(Self.tcb)!
            var body = good.body
            body[at] ^= 1
            files.save(Self.tcb, Kept(headers: good.headers, body: body, storedAt: good.storedAt))
        }
        // Somebody edits the app's file: read, refused, removed; Intel is asked once, and the check passes.
        spoil(files.load(Self.tcb)!.body.count / 2)
        let repaired = Launch(Intel.day + 600, files, Self.answers)
        #expect(try await repaired.check() == [])
        #expect(!repaired.asked.isEmpty && Set(repaired.asked).count == repaired.asked.count && repaired.asked.contains(Self.tcb))
        // With Intel out of reach the same edit is "couldn't be had": a file can fail a check and can never pass one.
        spoil(files.load(Self.tcb)!.body.count / 2)
        #expect(await error { try await Launch(Intel.day + 1200, files, Self.offline).check() }?.code == .quoteCollateralUnavailable)
    }

    @Test func busyStandsInAndAServiceThatAnsweredDoesNot() async throws {
        let files = Files(), late = Intel.day + 2 * 3600
        try await Launch(Intel.day, files, Self.answers).check()
        // 429: the kept copy stands in, and the service is not asked again before its time is over.
        let busy = Launch(late, files) { _, _ in TransportResponse(status: 429, headers: ["Retry-After": "120"]) }
        #expect(try await busy.check() == Self.intel)
        // At once again the SDK still has them in memory and asks nobody: what stood in a moment ago still stands in.
        #expect(try await busy.check() == Self.intel)
        // A minute on the SDK asks again, and the service's "wait two minutes" is still held.
        busy.clock.advance(by: .seconds(60))
        #expect(try await busy.check() == Self.intel && busy.asked == Self.intel.sorted(), "asked once, not once a check, while it says wait")
        busy.clock.advance(by: .seconds(61))
        #expect(try await busy.check() == Self.intel && busy.asked.count == 8, "its time is over")
        // 403, 404 and 5xx are answers. The kept copy, inside its own dates, is not used.
        for status in [403, 404, 500, 503] {
            let refusal = await error { try await Launch(late, files) { _, _ in TransportResponse(status: status) }.check() }
            #expect(refusal?.code == .quoteCollateralUnavailable && refusal?.text("reason") == "http_status" && refusal?.status == status)
        }
    }

    /// With no wait named a busy service is asked less and less often, and with no copy the SDK hears "busy", not "unreachable".
    @Test func aBusyServiceIsAskedLessOftenAndWithNoCopyItIsStillBusy() async throws {
        let files = Files(), clock = FixedClock(start: Intel.day), url = URL(string: Self.tcb)!
        let network = Scripted { _, _ in TransportResponse(status: 429) }
        let kept = KeptDocuments(network, shelf: files, now: { clock.now() })
        let request = try TransportRequest(method: "GET", url: url, timeout: .seconds(15), purpose: .intelPCS)
        #expect(try await kept.send(request).status == 429)
        let held = try await kept.send(request)
        #expect(held.status == 429 && held.headers["Retry-After"] == "10" && network.requests.count == 1)
        for wait in [10, 20, 40, 80, 120, 120] {
            clock.advance(by: .seconds(wait - 1))
            _ = try await kept.send(request)
            let before = network.requests.count
            clock.advance(by: .seconds(1))
            _ = try await kept.send(request)
            #expect(network.requests.count == before + 1, "after \(wait) s")
        }
    }

    @Test func aCopyStoredInTheFutureIsNeverUsed() async throws {
        let files = Files()
        try await Launch(Intel.day + 86_400, files, Self.answers).check()
        // The clock is a day behind what it was when the files were written.
        let behind = Launch(Intel.day, files, Self.answers)
        try await behind.check()
        #expect(behind.asked == Self.intel.sorted())
        #expect(await error { try await Launch(Intel.day - 60, files, Self.offline).check() }?.code == .quoteCollateralUnavailable)
    }

    /// AMD's list, the same rule: to its own end date and not a minute longer. Its certificates are kept thirty days.
    @Test func amdsListStandsInToItsOwnEndDateAndNotAMinuteLonger() async throws {
        let files = Files(), entry = NearKit.amdList.entries[0], data = unhex(entry["dstack_attestation"] as! String)
        let ends = Date(timeIntervalSince1970: 1_799_456_400)   // 2027-01-09T01:00:00Z
        let prepared = try DeploymentChain.prepare(DstackAttestationInput(bytes: data), modules: try NearAIModules.shared.get())
        let urls = KeptDocuments.ofAMD(try #require(prepared.snpPaths)), list = urls.first { $0.hasSuffix("/crl") }!
        guard case .reading(let reading) = NearAMDCheck.read(data) else { Issue.record("unread"); return }
        #expect(reading.documents == urls && urls.count == 3, "teemoon names the documents the module names")
        func check(_ at: Date, _ answer: @escaping Scripted.Answer) async throws -> (stoodIn: Set<String>, asked: Set<String>) {
            let launch = Launch(at, files, answer)
            let report = prepared.evidence.snpReport!
            let stoodIn = try await launch.kept.checked(urls) { _ = try await AMDCPUVerifier.default(environment: launch.environment).verify(report: report, policy: NearSDK.tcbPolicy) }.stoodIn
            return (stoodIn, Set(launch.asked))
        }
        let answers: Scripted.Answer = { request, _ in NearKit.AMD.answer(request) }
        #expect(try await check(NearKit.amdDay, answers) == ([], urls) && files.urls == urls)
        #expect(try await check(NearKit.amdDay + 1800, Self.offline) == ([], []))
        #expect(try await check(NearKit.amdDay + 3700, answers) == ([], [list]), "the list hourly, the certificates kept")
        #expect(try await check(ends - 60, Self.offline) == ([list], [list]))
        #expect(await error { _ = try await check(ends + 60, Self.offline) }?.code == .quoteCollateralUnavailable)
        #expect(files.load(list) == nil, "a list the module refused was kept")
    }

    /// A service that takes the request and says nothing is an outage: the copy is there before the SDK gives the download up.
    @Test func aSilentServiceIsAnOutage() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        let silent = Scripted { _, _ in try await Task.sleep(for: .seconds(60)); throw URLError(.timedOut) }
        let kept = KeptDocuments(silent, shelf: files, now: { Intel.day + 7200 })
        // The SDK's own download, whose limit runs on the real clock as on a phone. It is well past the copy's `patience`, so a
        // slow machine has seconds to spare; the first round waits for that, the others for nothing.
        let clock = SystemClock()
        let downloads = ServiceDownloads(service: "intel_pcs", holds: DownloadHolds(clock: clock), budget: .seconds(15), maxBodyBytes: 1 << 20, retry: .never, purpose: .intelPCS,
                                         accepts: { $0 == 200 }, transport: kept, clock: clock)
        for round in 0..<5 { #expect(try await downloads.download(URL(string: Self.tcb)!, key: "\(round)", piece: "tcb_info").status == 200) }
    }

    /// protects: Intel taking every request and saying nothing holds a check for seconds, not once per round of its requests: the
    /// root list is asked for only after the others, and a send waits 15 s for its key.
    @Test func aSilentServiceHoldsAWholeCheckOnce() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        let silent = Launch(Intel.day + 7200, files) { _, _ in try await Task.sleep(for: .seconds(60)); throw URLError(.timedOut) }
        func seconds() async throws -> Duration {
            let start = ContinuousClock.now
            #expect(try await silent.check() == Self.intel)
            return ContinuousClock.now - start
        }
        let first = try await seconds()
        #expect(first < .seconds(9), "\(first)")
        silent.clock.advance(by: .seconds(60))   // past near.ai's own memory
        let second = try await seconds()
        #expect(second < .seconds(3), "the next check, the same outage: \(second)")
    }

    /// protects: a phone back online asks again at once: a failure that came at once is no silence.
    @Test func aFailureThatCameAtOnceSilencesNobody() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        let down = Mutex(true)
        let phone = Launch(Intel.day + 7200, files) { request, _ in
            if down.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
            return try Intel.answer(request)
        }
        #expect(try await phone.check() == Self.intel)
        down.withLock { $0 = false }
        phone.clock.advance(by: .seconds(60))
        #expect(try await phone.check().isEmpty && phone.asked.count == 8)
    }

    /// protects: one document left unanswered while the others come: the copy for that one, and one wait.
    @Test func oneSilentDocumentHoldsACheckOnce() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        let half = Launch(Intel.day + 7200, files) { request, _ in
            if request.url.absoluteString == Self.tcb { try await Task.sleep(for: .seconds(60)) }
            if request.url.path.hasSuffix(".der") { try await Task.sleep(for: .seconds(60)) }
            return try Intel.answer(request)
        }
        let start = ContinuousClock.now
        let stoodIn = try await half.check()
        #expect(stoodIn == Self.intel.filter { $0 == Self.tcb || $0.hasSuffix(".der") })
        #expect(ContinuousClock.now - start < .seconds(9))
    }

    /// The times both apps hold (conformance/keptdocuments.json).
    @Test func theTimesAreTheSharedOnes() throws {
        let shared = try #require(try JSONSerialization.jsonObject(with: Repo.data("conformance/keptdocuments.json")) as? [String: Any])
        #expect(KeptDocuments.patience == .seconds(shared["patienceSeconds"] as! Int) && KeptDocuments.quiet == .seconds(shared["quietSeconds"] as! Int))
    }

    @Test func withNoCopyTheSDKsOwnLimitHolds() async throws {
        let slow = Scripted { request, _ in try await Task.sleep(for: .milliseconds(600)); return try Intel.answer(request) }
        let kept = KeptDocuments(slow, shelf: Files(), patience: .milliseconds(50), now: { Intel.day })
        let request = try TransportRequest(method: "GET", url: URL(string: Self.tcb)!, timeout: .seconds(15), purpose: .intelPCS)
        #expect(try await kept.send(request).status == 200)
    }

    /// protects: AMD refuses one part of a check the certificate another part got and stored meanwhile: the first is handed that
    /// copy, which is new and counts as no outage copy. Refused with nothing stored, it hears the 429.
    @Test func aRefusedPartIsHandedWhatAnotherPartStoredMeanwhile() async throws {
        let entry = NearKit.amdList.entries[0]
        guard case .reading(let reading) = NearAMDCheck.read(unhex(entry["dstack_attestation"] as! String)) else { Issue.record("unread"); return }
        let vcek = try #require(reading.documents.first { !$0.hasSuffix("/crl") && !$0.hasSuffix("/cert_chain") })
        let request = try TransportRequest(method: "GET", url: URL(string: vcek)!, timeout: .seconds(15), purpose: .amdKDS)
        for stores in [true, false] {
            let files = Files(), asks = Mutex(0), stored = Mutex(false)
            let kept = KeptDocuments(Scripted { request, _ in
                guard asks.withLock({ $0 += 1; return $0 }) == 1 else { return NearKit.AMD.answer(request) }
                await until { stored.withLock { $0 } }
                return TransportResponse(status: 429)
            }, shelf: files, now: { NearKit.amdDay })
            async let first = kept.checked([vcek]) { try await kept.send(request) }
            await until { asks.withLock { $0 } == 1 }
            if stores { _ = try await kept.checked([vcek]) { try await kept.send(request).status } }
            stored.withLock { $0 = true }
            let answer = try await first
            #expect(answer.value.status == (stores ? 200 : 429) && answer.stoodIn.isEmpty)
            #expect(!stores || answer.value.body == files.load(vcek)?.body)
            #expect(asks.withLock { $0 } == (stores ? 2 : 1))
        }
    }

    /// protects: the words that say "the quote's own fault" are the shipped module's. One it no longer says would make a bad
    /// quote empty the files, and nobody would notice.
    @Test func everyListedRefusalIsTextOfTheShippedModule() throws {
        let module = try Repo.data(Repo.sdk + "swift/Sources/NearAIVerifier/Resources/dcap.wasm")
        #expect(KeptDocuments.ofTheQuoteAlone.count == 19)
        for words in KeptDocuments.ofTheQuoteAlone { #expect(module.range(of: Data(words.utf8)) != nil, "dcap.wasm no longer says \"\(words)\"") }
        // In the module's source and not in the module: that parse can't fail.
        #expect(module.range(of: Data("Failed to parse TD attributes".utf8)) == nil)
    }

    /// protects: a check never ends as busy with everything it needs in the files; any other failure is not tried again.
    @Test func aBusyCheckLooksAtWhatIsHeldNow() async throws {
        let full = Files()
        try await Launch(Intel.day, full, Self.answers).check()
        func run(_ reason: String, stored: Set<String>) async -> (runs: Int, error: NearAIError?) {
            let files = Files(), runs = Mutex(0)
            let kept = KeptDocuments(Scripted(Self.offline), shelf: files, now: { Intel.day })
            let failure = await error {
                _ = try await kept.checked(Self.intel) {
                    guard runs.withLock({ $0 += 1; return $0 }) == 1 else { return }
                    for url in stored { files.save(url, full.load(url)!) }
                    throw NearAIError(.quoteCollateralUnavailable, details: ["reason": .string(reason), "service": "intel_pcs"])
                }
            }
            return (runs.withLock { $0 }, failure)
        }
        let held = await run("busy", stored: Self.intel)
        #expect(held.runs == 2 && held.error == nil)
        let missing = await run("busy", stored: Self.intel.subtracting([Self.tcb]))
        #expect(missing.runs == 1 && missing.error?.code == .quoteCollateralUnavailable)
        #expect(await run("http_status", stored: Self.intel).runs == 1)
    }

    /// Somebody who gave up gets no old copy: a cancelled check is no check.
    @Test func aCallerThatGaveUpGetsNoOldCopy() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        for failure in [{ @Sendable () async throws in try await Task.sleep(for: .seconds(60)) }, { try? await Task.sleep(for: .seconds(60)); throw URLError(.cancelled) }] as [@Sendable () async throws -> Void] {
            let began = Mutex(false)
            let kept = KeptDocuments(Scripted { _, _ in began.withLock { $0 = true }; try await failure(); throw URLError(.timedOut) }, shelf: files, now: { Intel.day + 7200 })
            let request = try TransportRequest(method: "GET", url: URL(string: Self.tcb)!, timeout: .seconds(15), purpose: .intelPCS)
            let task = Task { try await kept.send(request).status }
            while !began.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(1)) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    /// A quote the module refuses whatever the documents: the files stay and nobody is asked.
    @Test func aBadQuoteEmptiesNothing() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        let warm = Launch(Intel.day + 600, files, Self.offline)
        var bad = Intel.quote
        bad[600] ^= 1   // in the report data: the quote's own signature fails
        let forged = bad
        #expect(await error { _ = try await warm.kept.checked(Self.intel) { try await warm.quote(forged) } }?.code == .quoteVerificationFailed)
        #expect(files.urls == Self.intel && warm.asked.isEmpty)
        // And by the app's own call, for the direct node's quote.
        let clock = FixedClock(start: Intel.day + 1200), nobody = Scripted(Self.offline)
        if case .failed = await NearKit.services(nobody, at: clock, shelf: files).quote(forged) {} else { Issue.record("a forged quote") }
        #expect(files.urls == Self.intel && nobody.requests.isEmpty)
    }

    /// protects: a spoiled file fails one check, never every check for an hour. The SDK can't read it, so the module never sees it.
    @Test func aKeptCopyTheSDKCantReadIsAskedForAgain() async throws {
        for body in [Data("no document".utf8), Data(), Data(count: 9 << 20)] {
            let files = Files()
            try await Launch(Intel.day, files, Self.answers).check()
            let good = files.load(Self.tcb)!
            files.save(Self.tcb, Kept(headers: good.headers, body: body, storedAt: good.storedAt))
            let repaired = Launch(Intel.day + 600, files, Self.answers)
            #expect(try await repaired.check() == [], "\(body.count) bytes")
            #expect(repaired.asked.contains(Self.tcb) && files.load(Self.tcb)?.body == good.body, "\(body.count) bytes")
        }
    }

    @Test func onlyADocumentsOwnFaultEmptiesTheShelf() {
        func fault(_ reason: String, _ piece: String?) -> Bool {
            var details: [String: DetailValue] = ["service": .string("intel_pcs"), "reason": .string(reason)]
            if let piece { details["collateral"] = .string(piece) }
            return KeptDocuments.mayBeTheDocuments(NearAIError(.quoteCollateralUnavailable, details: details))
        }
        #expect(fault("invalid", "tcb_info") && fault("body_too_large", "pck_crl") && fault("body_too_large", nil))
        #expect(!fault("invalid", nil), "the quote's own fields")
        for reason in ["unreachable", "busy", "http_status"] { #expect(!fault(reason, "tcb_info"), "\(reason)") }
    }

    /// protects: nothing is written that a check was refused with, though another check that ran beside it passed.
    @Test func aDocumentOneCheckWasRefusedWithIsNotKeptByAnother() async throws {
        let refusal = NearAIError(.quoteVerificationFailed, cause: VerifierError.rejected("words nobody knows"))
        for refused in [false, true] {
            let files = Files(), day = Launch(Intel.day, files, Self.answers), url = URL(string: Self.tcb)!, came = Mutex(false), ended = Mutex(false)
            async let passes = day.kept.checked([Self.tcb]) {
                _ = try await day.kept.send(TransportRequest(method: "GET", url: url, purpose: .attestation))
                came.withLock { $0 = true }
                await until { ended.withLock { $0 } }
            }
            await until { came.withLock { $0 } }
            _ = try? await day.kept.checked([Self.tcb]) {
                _ = try await day.kept.send(TransportRequest(method: "GET", url: url, purpose: .attestation))
                if refused { throw refusal }
            }
            if !refused { files.remove(Self.tcb) }
            ended.withLock { $0 = true }
            _ = try await passes
            #expect(files.urls == (refused ? [] : [Self.tcb]), "refused: \(refused)")
        }
    }

    /// Checks share documents: one that begins while another runs takes nothing from the other's record.
    @Test func checksAtOnceEachKnowWhatStoodIn() async throws {
        let files = Files()
        try await Launch(Intel.day, files, Self.answers).check()
        let outage = Launch(Intel.day + 7200, files, Self.offline), verified = Flag(), go = Flag()
        async let a = outage.kept.checked(Self.intel) {
            try await outage.quote()
            verified.set()
            await until { go.isSet }
        }
        await until { verified.isSet }
        async let b = outage.kept.checked(Self.intel) { go.set(); try await outage.quote() }
        #expect(try await a.stoodIn == Self.intel)
        #expect(try await b.stoodIn == Self.intel)
    }

    /// Only what the module needs is kept beside a document: its issuer chain.
    @Test func noOtherHeaderIsKept() async throws {
        let files = Files()
        try await Launch(Intel.day, files) { request, _ in
            var answer = try Intel.answer(request)
            answer.headers = answer.headers.adding("Set-Cookie", "a=b").adding("Request-ID", "1")
            return answer
        }.check()
        let names = files.kept.values.flatMap { $0.headers.map(\.name) }
        #expect(names.count == 3 && names.allSatisfy { $0.lowercased().hasSuffix("-issuer-chain") }, "\(names)")
    }

    /// The maintainer's call, 2026-12-24: within near.ai's 30 seconds of memory after a check in which a copy stood in, the
    /// next check may ask nobody. Before, a copy that stood in was never remembered, and the very next check asked.
    @Test func withinNearAisMemoryTheNextCheckAsksNobodyAndPastItAsks() async throws {
        let files = Files(), all = Self.intel.count
        try await Launch(Intel.day, files, Self.answers).check()
        let outage = Launch(Intel.day + 7200, files, Self.offline)
        try await outage.check()
        #expect(try await outage.check() == Self.intel && outage.asked.count == all)
        outage.clock.advance(by: .seconds(31))
        #expect(try await outage.check() == Self.intel && outage.asked.count == 2 * all)
    }

    // MARK: The app's folder

    /// A file that doesn't read, is another address's, or is over 16 MiB is no copy.
    @Test func aFileThatIsNoneIsNoCopy() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("near-shelf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let shelf = try #require(NearSDK.shelf(in: parent)), folder = parent.appendingPathComponent(NearSDK.storeFolder)
        let one = Kept(headers: ["TCB-Info-Issuer-Chain": "c"], body: Data("doc".utf8), storedAt: Date())
        shelf.save("https://a", one)
        let file = folder.appendingPathComponent(try #require(FileManager.default.contentsOfDirectory(atPath: folder.path).first))
        #expect(file.lastPathComponent == lowerHex(sha256(Data("https://a".utf8))), "the address is nowhere in a file name")
        try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(lowerHex(sha256(Data("https://b".utf8)))))
        #expect(shelf.load("https://a") == one && shelf.load("https://b") == nil)
        try Data("junk".utf8).write(to: file)
        #expect(shelf.load("https://a") == nil)
        shelf.save("https://a", Kept(headers: [:], body: Data(count: KeptInFolder.maxBytes), storedAt: Date()))
        #expect(shelf.load("https://a") == nil, "over the limit is not written")
        try Data(count: KeptInFolder.maxBytes + 1).write(to: file)
        #expect(shelf.load("https://a") == nil)
        shelf.remove("https://a")
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// Only Intel's and AMD's own documents are kept: no report of near.ai's, no verdict of NVIDIA's.
    @Test func nothingElseIsADocument() throws {
        for url in ["https://cloud-api.near.ai/v1/attestation/report", "https://nras.attestation.nvidia.com/v3/attest/gpu", "http://kdsintf.amd.com/vcek/v1/Turin/crl"] {
            #expect(KeptDocuments.kind(of: URL(string: url)!) == nil, "\(url)")
        }
        #expect(KeptDocuments.kind(of: URL(string: "https://kdsintf.amd.com/vcek/v1/Turin/crl")!) == .revocable)
        #expect(KeptDocuments.kind(of: URL(string: "https://kdsintf.amd.com/vcek/v1/Turin/cert_chain")!) == .certificate)
        for url in Self.intel { #expect(KeptDocuments.kind(of: URL(string: url)!) == .revocable) }
    }
}
