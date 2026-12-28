//  protects: the promises each test below names (who gets the near.ai key, the hour, what a message is sealed to, what
//  lands in the app). Security review, 2026-12-23: every guard of this package was taken out once; these are the ones no
//  test noticed and a test could hold. Each was seen to fail with its guard out and to pass with it in.

import Foundation
@testable import NearAIInferenceSDK
import Synchronization
import Testing
@testable import NearAITrust

@Suite("Guards that no test held")
struct GuardsHeldTests {
    typealias Near = NearKit.Near
    private func entries(_ listed: NearReports.Listed) -> Int? { if case .given(let list) = listed { list.reports.count } else { nil } }

    // protects: a verified gateway's hour ends when the boot clock goes back (a reboot), as it does for the wall clock.
    @Test func aBootClockThatWentBackEndsTheHour() async {
        let near = Near(), clock = TestClock(), reports = NearKit.reports(clock: clock)
        _ = await reports.gateway(NearKit.base, over: near)
        #expect(reports.knownGateway(NearKit.base) != nil)
        clock.advance(wall: 10, boot: -50)
        #expect(reports.knownGateway(NearKit.base) == nil)
        let then = NearClock.Reading(wall: Date(timeIntervalSince1970: 1000), boot: .seconds(100))
        #expect(!NearClock.within(NearClock.hour, since: then, now: .init(wall: then.wall + 10, boot: .seconds(50))))
    }

    // protects: the API key goes only to the verified gateway's own address: `keyed` refuses another scheme, host or port
    // before any request, the gateway's report included.
    @Test func aKeyedGetGoesOnlyToTheVerifiedGatewaysOwnAddress() async {
        let near = Near(), reports = NearKit.reports()
        for other in ["https://evil.example/v1/models", "http://cloud-api.near.ai/v1/models", "https://cloud-api.near.ai:8443/v1/models"] {
            #expect(await reports.keyed(NearKit.base, get: URL(string: other)!, apiKey: "sk", over: near) == nil, "\(other)")
        }
        // A text that is no key (several, or one with a line break) never goes into the header.
        for text in ["", "sk-a sk-b", "sk-a\nsk-b", "sk-a\u{0}"] {
            #expect(await reports.keyed(NearKit.base, get: NearKit.base.appendingPathComponent("models"), apiKey: text, over: near) == nil)
        }
        #expect(near.asks.isEmpty, "\(near.asks)")
        let own = await reports.keyed(NearKit.base, get: NearKit.base.appendingPathComponent("models"), apiKey: "sk", over: near)
        #expect(own?.status == 200 && near.asks == ["gateway", "gateway+key+pin"])
    }

    /// Read, not compared byte for byte: a recorded report is written out again each time, its fields in any order.
    private static func sameReport(_ body: Data) -> Bool {
        func read(_ data: Data) -> NSDictionary? { (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary }
        return read(body) != nil && read(body) == read(NearKit.gateway.body)
    }

    // protects: the API key goes only to a gateway the app's own checks pass too, on a key save, on the list and within the hour
    // (security review, 2026-12-23): a key save had the SDK's yes alone. The app reads the report as served, and its connection's key.
    @Test func aGatewayTheAppRefusesGetsNoKey() async {
        let near = Near(), takes = Mutex(false), read = Mutex<[String]>([])
        let reports = NearKit.reports(appTakes: { report, peer in read.withLock { $0.append(peer) }; return takes.withLock { $0 } && Self.sameReport(report) })
        let models = NearKit.base.appendingPathComponent("models")
        #expect(await reports.keyed(NearKit.base, get: models, apiKey: "sk", over: near) == nil)
        #expect(near.asks == ["gateway"] && read.withLock { $0 } == [NearKit.gateway.peer!])
        let refused = await reports.gateway(NearKit.base, over: near)
        #expect(refused?.check.verified != nil && refused?.pin == nil && reports.knownGateway(NearKit.base) == nil, "the SDK's check stands as its own")
        takes.withLock { $0 = true }
        #expect(await reports.keyed(NearKit.base, get: models, apiKey: "sk", over: near)?.status == 200)
        #expect(near.asks.last == "gateway+key+pin" && reports.knownGateway(NearKit.base) != nil)
        // Refused on a later look: it isn't "verified under an hour ago" any more.
        takes.withLock { $0 = false }
        _ = await reports.gateway(NearKit.base, over: near)
        #expect(reports.knownGateway(NearKit.base) == nil)
        let before = near.asks.count
        #expect(await reports.keyed(NearKit.base, get: models, apiKey: "sk", over: near) == nil)
        #expect(!near.asks.dropFirst(before).contains { $0.contains("key") }, "\(near.asks)")
    }

    // protects: a setup with no API key never sends a credential header: not on the known gateway's fast path, and not
    // after a keyless 401.
    @Test func anEmptyKeyIsNeverSent() async {
        let near = Near(), reports = NearKit.reports()
        _ = await reports.gateway(NearKit.base, over: near)
        #expect(entries(await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: near) { nil }) == 3)
        #expect(near.asks == ["gateway", "list"])
        let refusing = Near { ask in ask.isList ? TransportResponse(status: 401) : NearKit.answer(ask) }
        let asked = Mutex(0)
        let none = await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "", over: refusing) { asked.withLock { $0 += 1 }; return unhex(NearKit.gateway.peer!) }
        if case .none = none {} else { Issue.record("\(none)") }
        #expect(refusing.asks == ["list"] && asked.withLock { $0 } == 0)
    }

    // protects: only near.ai's 401 or 403 to the keyless list sends the key; any other refusal is final and the key stays.
    @Test(arguments: [400, 404, 409, 418]) func onlyA401Or403BringsTheKeyOut(_ status: Int) async {
        let near = Near { ask in ask.isList && !ask.keyed ? TransportResponse(status: status) : NearKit.answer(ask) }
        let reports = NearKit.reports()
        let listed = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { await reports.gateway(NearKit.base, over: near)?.pin }
        if case .none = listed {} else { Issue.record("\(listed)") }
        #expect(near.asks == ["list"], "\(near.asks)")
    }

    // protects: a gateway whose pin was refused is forgotten at once: the next request with the key waits for a new
    // verification instead of trying the old pin again.
    @Test func aRefusedPinForgetsTheGateway() async throws {
        let near = Near(), reports = NearKit.reports()
        _ = await reports.gateway(NearKit.base, over: near)
        near.peer.withLock { $0 = String(repeating: "ab", count: 32) }
        _ = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { nil }
        #expect(reports.knownGateway(NearKit.base) == nil, "after the list's refused pin")
        // And through `toVerifiedGateway`, when the re-verification gets no answer at all.
        let down = Mutex(false)
        let flaky = Near { ask in
            if down.withLock({ $0 }) { throw URLError(.timedOut) }
            return NearKit.answer(ask)
        }
        let again = NearKit.reports()
        _ = await again.gateway(NearKit.base, over: flaky)
        flaky.peer.withLock { $0 = String(repeating: "ab", count: 32) }
        down.withLock { $0 = true }
        let sent = try await again.toVerifiedGateway(NearKit.base, over: flaky) { transport in
            try await transport.send(TransportRequest(method: "GET", url: NearKit.base, headers: ["Authorization": "Bearer sk"], purpose: .attestation)).status
        }
        #expect(sent == nil && again.knownGateway(NearKit.base) == nil)
        // One attempt: a keyed request never waits through the gateway's retries.
        #expect(flaky.asks == ["gateway", "gateway"], "\(flaky.asks)")
    }

    // protects: near.ai's 403 to a request that carried the key is the key's fault, as its 401 is.
    @Test func a403ToTheKeyedListIsTheKeysFaultToo() async {
        let near = Near { ask in ask.isList ? TransportResponse(status: 403) : NearKit.answer(ask) }
        let reports = NearKit.reports()
        let listed = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { await reports.gateway(NearKit.base, over: near)?.pin }
        if case .keyRejected(let status) = listed { #expect(status == 403) } else { Issue.record("\(listed)") }
        #expect(NearReports.rejectsKey(status: 403, keyed: true) && !NearReports.rejectsKey(status: 403, keyed: false))
    }

    // protects: teemoon's own reading of the list's bytes is the SDK's reports, entry for entry and field for field: its
    // checks never speak of another report than the one verified.
    @Test func teemoonsReadingOfTheListIsTheSDKsEntryForEntry() async {
        guard case .given(let list) = await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "", over: Near(), verifiedGateway: { nil }) else { Issue.record("no list"); return }
        #expect(NearReports.sameEntries(list.body, list.reports))
        for field in ["intel_quote", "dstack_attestation", "signing_public_key"] {
            #expect(!NearReports.sameEntries(NearKit.listBody { $0[1][field] = "00" }, list.reports), "\(field)")
        }
        #expect(!NearReports.sameEntries(NearKit.listBody { $0.append($0[0]) }, list.reports), "one more entry")
        #expect(!NearReports.sameEntries(NearKit.listBody { $0.removeLast() }, list.reports), "one entry fewer")
        #expect(!NearReports.sameEntries(Data("{}".utf8), []))
    }

    // protects: a list with no entry is no list.
    @Test func anEmptyListIsNoList() async {
        let near = Near { _ in TransportResponse(status: 200, body: NearKit.listBody { $0 = [] }) }
        #expect(entries(await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "", over: near) { nil }) == nil)
    }

    // protects: a refusal's body is never handed to the app as a landed report; what the SDK is given is asked for
    // unencoded and capped.
    @Test func onlyAReportLandsAndItIsAskedForPlainAndCapped() async {
        let landed = Mutex(0)
        let near = Scripted { _, _ in TransportResponse(status: 404, body: NearKit.list.body) }
        _ = await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "", over: near, landed: { _, _ in landed.withLock { $0 += 1 } }) { nil }
        #expect(landed.withLock { $0 } == 0)
        #expect(!near.requests.isEmpty && near.requests.allSatisfy { $0.headers["Accept-Encoding"] == "identity" && $0.maxResponseBytes <= NearReports.maxBytes })
    }

    // protects: a 408 is asked once more, as 425 and 429 are.
    @Test func a408IsAskedOnceMore() async {
        let near = Near { ask in ask.before == 0 ? TransportResponse(status: 408) : NearKit.answer(ask) }
        #expect(await NearKit.reports().gateway(NearKit.base, over: near) != nil && near.asks.count == 2)
        var retry = NearRetry()
        #expect(retry.takes(status: 408, header: { _ in nil }) && !retry.takes(status: 408, header: { _ in nil }))
    }

    // protects: a message is sealed only to an Ed25519 key: a verified report that signs with ECDSA (the gateway's) gives
    // no key to seal to, even when the record names that very key.
    @Test func aVerifiedECDSAKeyIsNoKeyToSealTo() throws {
        let suites = (try JSONSerialization.jsonObject(with: Repo.data("conformance/e2ee-v4.sdk.json")) as! [String: Any])["suites"] as! [String: Any]
        let hex = (suites["ecdsa"] as! [String: Any])["model_public_key_hex"] as! String
        #expect(NearModelKey(E2EEModelKey(signingAlgorithm: .ecdsa, publicKey: hex)) != nil, "the SDK itself can seal to it")
        let verified = VerifiedAttestation(
            bootMeasurements: nil, report: AttestationReport(), signer: SigningIdentity(signingAlgorithm: .ecdsa, signingAddress: "0x" + String(repeating: "01", count: 20)), tcbStatus: .upToDate,
            advisoryIDs: [], deployment: NearKit.nothingDeployed, deploymentProvenance: .notChecked, gpuEvidence: nil, signingPublicKey: hex, spkiFingerprint: nil, modelName: "m", instanceID: "",
            isGateway: false)
        #expect(NearModelKey(NearReportCheck(verified: verified), sealedKey: unhex(hex)) == nil)
    }

    // protects: a streamed reply from anyone but the pinned gateway is never read (post, as get).
    @Test func aPostAnsweredByAnyoneElseIsNotRead() async {
        let pin = String(repeating: "ab", count: 32), url = URL(string: "https://cloud-api.near.ai/v1/chat/completions")!
        for peer in [nil, Data(count: 32)] {
            let other = Scripted { _, _ in TransportResponse(status: 200, peerSPKISHA256: peer) }
            await #expect(throws: NearWire.PinRefused()) { try await NearWire(other).post(url, headers: [:], body: Data(), pin: pin, wait: .seconds(1)) }
        }
    }

    // protects: when the folder can't be made (or kept out of backups) nothing is kept between launches.
    @Test func aFolderThatCannotBeMadeKeepsNothing() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("near-nofolder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("a file, not a folder".utf8).write(to: file)
        #expect(NearSDK.shelf(in: file) == nil)
    }
}
