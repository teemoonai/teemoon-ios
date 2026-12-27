//  protects: the near.ai API key goes only to a gateway this phone has verified (the maintainer's call, 2026-12-22), and
//  what each answer of near.ai's does to the check: how often it is asked again, and that no failure reads as a pass.

import Foundation
@testable import NearAIInferenceSDK
import NearAIVerifier
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Synchronization
import Testing
@testable import NearAITrust

@Suite("near.ai's reports: who sees the key, what is asked again, what blocks")
struct NearFetchTests {
    typealias Near = NearKit.Near

    private func refused(_ status: Int, _ headers: HTTPHeaders = [:]) -> TransportResponse { TransportResponse(status: status, headers: headers) }

    /// The gateway and the list at once, as the app's fetch asks for them.
    private func fetch(_ near: Near, _ reports: NearReports, key: String = "sk") async -> (NearReports.Gateway?, NearReports.Listed) {
        async let gateway = reports.gateway(NearKit.base, over: near)
        let answered = await gateway
        let list = await reports.list(NearKit.base, model: NearKit.model, apiKey: key, over: near) { answered?.pin }
        return (answered, list)
    }

    private func entries(_ listed: NearReports.Listed) -> Int? { if case .given(let list) = listed { list.reports.count } else { nil } }

    @Test func theRecordedFleetVerifiesAndTheKeyIsTheLists() async throws {
        let near = Near(), reports = NearKit.reports()
        let (gateway, listed) = await fetch(near, reports)
        #expect(gateway?.check.verified != nil && gateway?.check.outcome == nil)
        guard case .given(let list) = listed else { Issue.record("no list"); return }
        let checks = await reports.checks(list)
        #expect(checks.count == 3 && checks.allSatisfy { $0.verified != nil })
        let key = unhex(NearKit.list.entries[0]["signing_public_key"] as! String)
        #expect(checks.allSatisfy { NearModelKey($0, sealedKey: key)?.publicKeyHex == lowerHex(key) })
        #expect(list.nonce == NearKit.list.nonce && NearReports.sameEntries(list.body, list.reports))
        // Nothing in the SDK waits for NVIDIA or vouches for it: it was shown no evidence. The list's entries still have theirs.
        #expect(checks.allSatisfy { $0.verified?.gpuEvidence == .notProvided && $0.verified?.report.nvidiaPayload == nil })
        #expect(list.reports.allSatisfy { $0.nvidiaPayload != nil })
    }

    /// protects: a certificate belongs to the request it was seen on (2026-12-24). Two checks at once (a model switched during a check), whichever
    /// asks or is answered first: the one that met another certificate is refused, the other passes with its own, and neither lends its key.
    @Test func twoChecksAtOnceKeepTheirOwnCertificates() async throws {
        final class Two: NearAIInferenceSDK.HTTPTransport {
            let wrong: Int, answeredFirst: Int
            private let began = Mutex(0), ended = Mutex(0)
            init(wrong: Int, answeredFirst: Int) { self.wrong = wrong; self.answeredFirst = answeredFirst }
            func send(_ request: TransportRequest) async throws -> TransportResponse {
                let mine = began.withLock { $0 += 1; return $0 - 1 }
                // Both are out before either is answered.
                while began.withLock({ $0 }) < 2 || mine != answeredFirst && ended.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(1)) }
                defer { ended.withLock { $0 += 1 } }
                var answer = TransportResponse(status: 200, body: NearKit.gateway.body)
                answer.peerSPKISHA256 = mine == wrong ? Data(repeating: 7, count: 32) : unhex(NearKit.gateway.peer!)
                return answer
            }
            func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw URLError(.unsupportedURL) }
        }
        for (wrong, first) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
            let two = Two(wrong: wrong, answeredFirst: first), reports = NearKit.reports()
            async let a = reports.gateway(NearKit.base, over: two), b = reports.gateway(NearKit.base, over: two)
            let both = await [a, b].compactMap { $0 }
            let passed = both.filter { $0.check.verified != nil }, refused = both.filter { $0.check.outcome == .hard }
            #expect(passed.count == 1 && refused.count == 1, "wrong \(wrong), first \(first): \(both.map { "\(String(describing: $0.check.outcome))" })")
            #expect(passed.first?.peerSPKI == NearKit.gateway.peer && passed.first?.pin == unhex(NearKit.gateway.peer!))
            #expect(refused.first?.pin == nil)
            #expect(reports.knownGateway(NearKit.base).map { $0 == unhex(NearKit.gateway.peer!) } ?? true, "the other certificate is no gateway's")
        }
    }

    /// protects: GPU evidence of another request is refused before anything is asked, though the SDK no longer sees it.
    @Test func gpuEvidenceThatDoesNotNameThisNonceIsRefused() async throws {
        let asked = Mutex(0), nonce = NearKit.list.nonce, other = String(repeating: "22", count: 32)
        let payloads = [#"{"nonce":"\#(other)","evidence_list":[]}"#, #"{"evidence_list":[{"nonce":"\#(nonce)"}]}"#, #"{"nonce":""}"#, #"{"nonce":7}"#, #"{"nonce":null}"#, "[]", "", "junk",
                        #"{"nonce":"\#(nonce)","NONCE":"\#(other)"}"#, #"{"nonce":"\#(other)","nonce":"\#(nonce)"}"#, #"{"nonce":"\#(nonce)","\u006eonce":"\#(other)"}"#]
        for payload in payloads {
            let near = Near { ask in TransportResponse(status: 200, body: ask.isList ? NearKit.listBody { $0[1]["nvidia_payload"] = payload } : NearKit.gateway.body) }
            let reports = NearKit.reports(intel: { quote in asked.withLock { $0 += 1 }; return try NearKit.intel(quote) })
            guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: near, verifiedGateway: { nil }) else { Issue.record("no list: \(payload)"); continue }
            let before = asked.withLock { $0 }
            let check = await reports.check(list.reports[1], list.binding, on: .listed)
            #expect(check.verified == nil && check.outcome == .hard && check.code == .bindingNonceMismatch && check.why == .nonce, "\(payload)")
            #expect(asked.withLock { $0 } == before, "Intel was asked: \(payload)")
        }
        for same in [nonce, "0x" + nonce, "0X" + nonce.uppercased()] { #expect(NearGPUEvidence.nonce(of: #"{ "arch" : "a\"b" , "nonce" : "\#(same)" }"#).map { NearGPUEvidence.sameHex($0, nonce) } == true) }
        #expect(!NearGPUEvidence.sameHex("", "") && !NearGPUEvidence.sameHex("zz", "zz"))
    }

    /// protects: the nonce teemoon checks is the one NVIDIA's token is held to. Two readers of one payload may each take another
    /// member, so evidence that names two is refused: the shared cases, and near.ai's SDK takes the same nonce from every one taken.
    @Test func everySharedPayloadIsHeldToOneNonce() throws {
        let root = try #require(JSONSerialization.jsonObject(with: Repo.data("conformance/gpupayload.json")) as? [String: Any])
        let asked = try #require(root["asked"] as? String), rows = try #require(root["payloads"] as? [[String: Any]])
        #expect(rows.count >= 16)
        for row in rows {
            let name = try #require(row["name"] as? String), payload = try #require(row["payload"] as? String), takes = try #require(row["takes"] as? Bool)
            #expect(NearGPUEvidence.nonce(of: payload).map { NearGPUEvidence.sameHex($0, asked) } ?? false == takes, "\(name)")
            if takes { #expect(NVIDIAGPUVerifier.nonce(payload: Array(payload.utf8)).map { NearGPUEvidence.sameHex($0, asked) } == true, "\(name): the SDK takes another") }
        }
    }

    /// protects: no result of the SDK's says "verified", or anything else, about a GPU it was not shown.
    @Test func aResultThatVouchesForTheGPUIsRefused() async throws {
        let near = Near(), reports = NearKit.reports()
        guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: near, verifiedGateway: { nil }) else { Issue.record("no list"); return }
        let verified = try #require(await reports.checks(list)[0].verified)
        #expect(throws: Never.self) { try NearGPUEvidence.unvouched(verified) }
        for claim in [.verified, nil] as [GPUEvidence?] {
            let vouching = VerifiedAttestation(
                bootMeasurements: nil, report: verified.report, signer: verified.signer, tcbStatus: .upToDate, advisoryIDs: [], deployment: verified.deployment, deploymentProvenance: .notChecked,
                gpuEvidence: claim, signingPublicKey: nil, spkiFingerprint: nil, modelName: "m", instanceID: "", isGateway: false)
            #expect(throws: NearAIError.self) { try NearGPUEvidence.unvouched(vouching) }
        }
        #expect(NearSDK.outcome(NearAIError(.gpuAttestationRejected), on: .listed) == .cant, "it blocks")
    }

    @Test func aListAnsweredWithoutTheKeyNeverSeesIt() async {
        let near = Near()
        let listed = await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { nil }
        #expect(entries(listed) == 3)
        #expect(near.asks == ["list"])
    }

    @Test func aRefusedKeylessListIsAskedAgainWithTheKeyPinnedToTheVerifiedGateway() async {
        let near = Near { ask in ask.isList && !ask.keyed ? TransportResponse(status: 401) : NearKit.answer(ask) }
        let reports = NearKit.reports()
        // A first fetch knows no gateway: the keyless list goes first, whatever the gateway's check did meanwhile.
        let listed = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { await reports.gateway(NearKit.base, over: near)?.pin }
        #expect(entries(listed) == 3)
        #expect(near.asks == ["list", "gateway", "list+key+pin"])
    }

    @Test func aGatewayThatDoesNotVerifyGetsNoKey() async {
        for intel in [{ @Sendable (_: String) in throw NearAIError(.quoteVerificationFailed) }, { @Sendable (_: String) in throw NearKit.intelUnreachable }] as [@Sendable (String) async throws -> FixedIntelQuote] {
            let near = Near { ask in ask.isList && !ask.keyed ? TransportResponse(status: 403) : NearKit.answer(ask) }
            let reports = NearKit.reports(intel: intel)
            let listed = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { await reports.gateway(NearKit.base, over: near)?.pin }
            if case .none = listed {} else { Issue.record("\(listed)") }
            #expect(!near.asks.contains { $0.contains("key") }, "\(near.asks)")
            await #expect(throws: Never.self) {
                let sent = try await reports.toVerifiedGateway(NearKit.base, over: near) { _ in "sent" }
                #expect(sent == nil)
            }
        }
    }

    @Test func onlyTheKeyedRequestsRefusalIsTheKeysFault() async {
        let near = Near { ask in ask.isList ? TransportResponse(status: 401) : NearKit.answer(ask) }
        let reports = NearKit.reports()
        let keyless = await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: near) { nil }
        if case .none = keyless {} else { Issue.record("\(keyless)") }
        let keyed = await fetch(near, reports).1
        if case .keyRejected(let status) = keyed { #expect(status == 401) } else { Issue.record("\(keyed)") }
    }

    @Test func withinTheHourTheKeyGoesPinnedToTheGatewayVerifiedLast() async {
        let near = Near(), clock = TestClock(), reports = NearKit.reports(clock: clock)
        _ = await reports.gateway(NearKit.base, over: near)
        clock.advance(wall: 3600, boot: 3600)
        #expect(entries(await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { nil }) == 3)
        #expect(near.asks == ["gateway", "list+key+pin"])
        // near.ai renewed its certificate: the pinned request wrote nothing, and the list is asked for without the key.
        near.peer.withLock { $0 = String(repeating: "ab", count: 32) }
        #expect(entries(await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { nil }) == 3)
        #expect(near.asks == ["gateway", "list+key+pin", "list"])
    }

    /// protects: the near.ai API key goes only to a gateway this phone has verified. Security review, 2026-12-23: the app
    /// checks more of the gateway's evidence than the SDK does (its boot log, its TLS key against its quote), and one it
    /// refused stayed "verified under an hour ago" for the key.
    @Test func aGatewayTheAppRefusesNoLongerGetsTheKeyAtOnce() async {
        let refused = Mutex(false)
        let near = Near(), reports = NearKit.reports(appTakes: { _, _ in !refused.withLock { $0 } })
        _ = await reports.gateway(NearKit.base, over: near)
        #expect(reports.knownGateway(NearKit.base) != nil)
        refused.withLock { $0 = true }
        _ = await reports.gateway(NearKit.base, over: near)
        #expect(reports.knownGateway(NearKit.base) == nil)
        _ = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { nil }
        #expect(near.asks == ["gateway", "gateway", "list"])
    }

    /// Each clock alone ends the hour, and a wall clock set back ends it too.
    @Test(arguments: [(3601.0, 10.0), (10, 3601), (-60, 10)])
    func theVerifiedGatewaysHourIsReadOnBothClocks(_ moved: (Double, Double)) async {
        let near = Near(), clock = TestClock(), reports = NearKit.reports(clock: clock)
        _ = await reports.gateway(NearKit.base, over: near)
        #expect(reports.knownGateway(NearKit.base) != nil)
        clock.advance(wall: moved.0, boot: moved.1)
        #expect(reports.knownGateway(NearKit.base) == nil)
        _ = await reports.list(NearKit.base, model: NearKit.model, apiKey: "sk", over: near) { nil }
        #expect(near.asks == ["gateway", "list"])
    }

    @Test func aGatewayThatLaterFailsAsEvidenceNoLongerGetsTheKeyAtOnce() async {
        let bad = Mutex(false)
        let near = Near(), reports = NearKit.reports(intel: { quote in
            if bad.withLock({ $0 }) { throw NearAIError(.quoteVerificationFailed) }
            return try NearKit.intel(quote)
        })
        _ = await reports.gateway(NearKit.base, over: near)
        bad.withLock { $0 = true }
        #expect(await reports.gateway(NearKit.base, over: near)?.check.outcome == .hard)
        #expect(reports.knownGateway(NearKit.base) == nil)
    }

    @Test func aKeyIsSavedOnlyThroughAVerifiedGateway() async throws {
        let near = Near(), reports = NearKit.reports()
        let pin = try await reports.toVerifiedGateway(NearKit.base, over: near) { transport in
            try await transport.send(TransportRequest(method: "GET", url: NearKit.base.appendingPathComponent("models"), headers: ["Authorization": "Bearer sk"], purpose: .attestation)).status
        }
        #expect(pin == 200 && near.asks == ["gateway", "gateway+key+pin"])
        // Refused within the hour: verified again, and refused again, it is thrown with no byte written.
        near.peer.withLock { $0 = String(repeating: "ab", count: 32) }
        let sent = try await reports.toVerifiedGateway(NearKit.base, over: near) { transport in
            try await transport.send(TransportRequest(method: "GET", url: NearKit.base, headers: ["Authorization": "Bearer sk"], purpose: .attestation)).status
        }
        #expect(sent == nil, "the recorded report doesn't cover the new certificate")
        #expect(near.asks == ["gateway", "gateway+key+pin", "gateway"])
    }

    @Test func whatIsAskedAgainAndWhen() async {
        func waits(_ answers: [TransportResponse?]) async -> (waits: [Duration], asks: Int, gave: Bool) {
            let heard = Mutex<[Duration]>([])
            let near = Near { ask in
                guard let answer = answers[min(ask.before, answers.count - 1)] else { throw URLError(.timedOut) }
                return answer
            }
            let gateway = await NearKit.reports(waits: { d in heard.withLock { $0.append(d) } }).gateway(NearKit.base, over: near)
            return (heard.withLock { $0 }, near.asks.count, gateway != nil)
        }
        let good = TransportResponse(status: 200, body: NearKit.gateway.body)
        #expect(await waits([nil, refused(500), good]) == ([.seconds(1), .seconds(2)], 3, true))
        #expect(await waits([nil]) == ([.seconds(1), .seconds(2)], 3, false))
        #expect(await waits([refused(404)]) == ([], 1, false))
        // 408, 425 and 429 once, after near.ai's own wait when it fits.
        #expect(await waits([refused(429, ["Retry-After-Ms": "1500", "Retry-After": "9"]), good]) == ([.milliseconds(1500)], 2, true))
        #expect(await waits([refused(425), good]) == ([.seconds(1)], 2, true))
        #expect(await waits([refused(429), refused(429), good]) == ([.seconds(1)], 2, false))
        #expect(await waits([refused(429, ["Retry-After": "11"]), good]) == ([], 1, false))
        #expect(await waits([refused(429, ["Retry-After": "99999999999999999999"]), good]) == ([], 1, false))
        #expect(await waits([refused(408, ["x-should-retry": "false"]), good]) == ([], 1, false))
    }

    /// protects: a check ends. Security review, 2026-12-23: the gateway's report had only the limit between bytes, so a
    /// server that kept the answer coming slowly held the fetch, and with it "checking", until the model was switched.
    @Test func anAnswerThatNeverComesWholeEndsTheAttemptAndIsAskedForAgain() async {
        let near = Near { _ in
            try await Task.sleep(for: .seconds(3))
            return TransportResponse(status: 200, body: NearKit.gateway.body)
        }
        let began = ContinuousClock.now
        let gateway = await NearKit.reports(attemptLimit: .milliseconds(100)).gateway(NearKit.base, over: near)
        #expect(gateway == nil && near.asks.count == NearReports.attempts)
        #expect(ContinuousClock.now - began < .seconds(2))
    }

    /// Whatever is changed in a listed entry, it is never verified.
    @Test func anEntryThatFailsAnyCheckIsNeverVerified() async {
        let other = String(repeating: "11", count: 32)
        let edits: [(String, @Sendable (inout [String: Any]) -> Void)] = [
            ("key", { $0["signing_public_key"] = other }),
            ("compose", { entry in var info = entry["info"] as! [String: Any]; var tcb = info["tcb_info"] as! [String: Any]
                tcb["app_compose"] = (tcb["app_compose"] as! String) + " "; info["tcb_info"] = tcb; entry["info"] = info }),
            ("boot log", { entry in var info = entry["info"] as! [String: Any]; var tcb = info["tcb_info"] as! [String: Any]
                tcb["event_log"] = Array((tcb["event_log"] as! [Any]).dropLast()); info["tcb_info"] = tcb; entry["info"] = info
                entry["event_log"] = tcb["event_log"] }),
        ]
        for (name, edit) in edits {
            let near = Near { ask in TransportResponse(status: 200, body: ask.isList ? NearKit.listBody { edit(&$0[1]) } : NearKit.gateway.body) }
            let reports = NearKit.reports()
            guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: near, verifiedGateway: { nil }) else { continue }
            let checks = await reports.checks(list)
            #expect(checks[1].verified == nil && checks[1].outcome == .hard, "\(name): \(String(describing: checks[1].codeName))")
            #expect(checks[0].verified != nil && checks[2].verified != nil, "\(name)")
        }
    }

    /// protects: a Compose Manager that quotes another boot than its model's is refused by near.ai's SDK itself, as evidence.
    /// Its action log would say what another machine started.
    @Test func aComposeManagerOfAnotherBootIsRefused() async throws {
        let manager = try #require((NearKit.list.entries[1]["compose_manager_attestation"] as? [String: Any])?["quote"] as? String)
        for register in 0..<4 {
            let reports = NearKit.reports(intel: { quote in
                var fixed = try NearKit.intel(quote)
                if quote == manager { fixed.bootMeasurements = NearKit.boot(quote, edited: register) }
                return fixed
            })
            guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: Near(), verifiedGateway: { nil }) else { Issue.record("no list"); return }
            let checks = await reports.checks(list)
            #expect(checks[1].code == .bindingComposeManagerBootMismatch && checks[1].codeName == "binding.compose_manager_boot_mismatch", "\(register)")
            #expect(checks[1].outcome == .hard && checks[1].verified == nil && checks[1].why == .compose, "\(register)")
            #expect(checks[0].verified != nil && checks[2].verified != nil, "\(register)")
        }
    }

    /// protects: where the app takes the SDK's reading of a boot log it takes the one the app's own reader gives for a report the
    /// SDK never sees: both answer the shared cases alike. Two the SDK leaves to the app: a second key-provider, and the guest
    /// image a report claims unsigned. A log that isn't there is refused.
    @Test func theSDKReadsABootLogByTheSharedRule() throws {
        let cases = try #require((JSONSerialization.jsonObject(with: Repo.data("conformance/bootlog.json")) as? [String: Any])?["cases"] as? [[String: Any]])
        #expect(cases.count >= 30)
        var left: Set<String> = []
        for c in cases {
            let name = try #require(c["name"] as? String), check = try #require(c["check"] as? String)
            let log = try (c["events"] as? [Any]).map { EventLog(json: try JSONSerialization.data(withJSONObject: $0)) }
            let compose = SHA256.hash(data: Data((c["appCompose"] as? String ?? "").utf8))
            let read = Result { try EventLog.replay(log, expected: [UInt8](unhex(c["rtmr3"] as! String)), composeHash: Array(compose)).absentAsNil }
            guard case .success(let got) = read else {
                #expect(check.hasPrefix("mismatch:") || c["measured"] as? [String: String] == nil, "\(name): the SDK refuses it, the app doesn't")
                continue
            }
            guard let want = c["measured"] as? [String: String] else { left.insert(name); continue }
            #expect(got.instanceID == want["instanceID"] && got.mrKMS == want["mrKMS"] && got.osImageHash == want["osImageHash"] && got.composeHash == want["composeHash"], "\(name)")
            #expect(!check.hasPrefix("mismatch:") || check == "mismatch:osImageHash", "\(name): \(check)")
        }
        #expect(left == ["a second key-provider before system-ready"])
    }

    @Test func aListOverTheCapOrForAnotherNonceIsNoList() async {
        let landed = Mutex<Int>(0)
        let near = Near { _ in TransportResponse(status: 200, body: NearKit.listBody { $0 = Array(repeating: $0[0], count: 9) }) }
        let over = await NearKit.reports().list(NearKit.base, model: NearKit.model, apiKey: "", over: near, landed: { _, _ in landed.withLock { $0 += 1 } }) { nil }
        #expect(entries(over) == nil && landed.withLock { $0 } == 1)
        let replayed = await NearKit.reports(listNonce: String(repeating: "22", count: 32)).list(NearKit.base, model: NearKit.model, apiKey: "", over: Near()) { nil }
        #expect(entries(replayed) == nil)
    }

    /// Intel can't be reached and nothing is kept: the gateway and the enclaves block with "try again", never "send anyway".
    @Test func intelOutOfReachBlocks() async {
        let near = Near(), reports = NearKit.reports(intel: { _ in throw NearKit.intelUnreachable })
        let (gateway, listed) = await fetch(near, reports)
        guard case .given(let list) = listed else { Issue.record("no list"); return }
        for check in await reports.checks(list) + [gateway!.check] {
            #expect(check.outcome == .cant && check.verified == nil && check.unanswered)
            if case .unreachable(_, blocks: true)? = check.quote {} else { Issue.record("\(String(describing: check.quote))") }
        }
    }

    @Test func aGatewayAnswerThatIsNoReportBlocks() async {
        for body in ["{}", #"{"gateway_attestation":{}}"#] {
            let gateway = await NearKit.reports().gateway(NearKit.base, over: Near { _ in TransportResponse(status: 200, body: Data(body.utf8)) })
            #expect(gateway?.check.outcome == .cant && gateway?.body == nil && gateway?.pin == nil, "\(body)")
        }
        let stranger = Near()
        stranger.peer.withLock { $0 = String(repeating: "ab", count: 32) }
        let gateway = await NearKit.reports().gateway(NearKit.base, over: stranger)
        #expect(gateway?.check.outcome == .hard && gateway?.pin == nil, "the certificate isn't the attested one")
    }

    @Test func anUnknownCodeNeverPasses() async {
        let reports = NearKit.reports(intel: { _ in throw NearAIError("policy.something_new") })
        let gateway = await reports.gateway(NearKit.base, over: Near())
        #expect(gateway?.check.outcome == .cant && gateway?.pin == nil)
        #expect(NearReportCheck().outcome == .cant, "a check that says nothing is no pass")
    }

    /// The key guard under every transport the app makes: no attestation request carries a key without a pin.
    @Test func aKeyWithoutAPinNeverLeaves() async throws {
        let seen = Scripted { _, _ in TransportResponse(status: 200) }
        let guarded = NearKeyGuard(seen)
        for header in ["Authorization", "authorization", "x-api-key", "Api-Key", "Cookie"] {
            await #expect(throws: NearAIError.self) { try await guarded.send(TransportRequest(method: "GET", url: NearKit.base, headers: HTTPHeaders([(header, "sk")]), purpose: .attestation)) }
        }
        #expect(seen.requests.isEmpty)
        _ = try await guarded.send(TransportRequest(method: "GET", url: NearKit.base, headers: ["Authorization": "sk"], pinnedSPKISHA256: Data(count: 32), purpose: .attestation))
        _ = try await guarded.send(TransportRequest(method: "GET", url: NearKit.base, purpose: .attestation))
        #expect(seen.requests.count == 2)
    }

    /// protects: a reply signed by an enclave NVIDIA was never asked about must not read as verified (the SDK's security review,
    /// 2026-12-23). The ECDSA list is a second one: only the machines the record's own list names count, the rest are kept apart.
    @Test func aMachineOnlyTheSecondListNamesIsNoSigner() async throws {
        let body = NearKit.listBody { list in
            for i in list.indices {
                list[i]["signing_address"] = "0x" + String(repeating: "0\(i + 1)", count: 20)
                list[i]["signing_algo"] = "ecdsa"
            }
        }
        let near = Near { _ in TransportResponse(status: 200, body: body) }
        let reports = NearReports(services: NearServices(environment: SDKEnvironment(transport: near, caches: VerifiedCaches())), clock: .system, sleep: { _ in }, verifier: AllVerify(), appTakes: { _, _ in true }) { _, key, base, environment in
            try AttestationClient(apiKey: key, baseURL: base.absoluteString, headers: [:], environment: environment, entropy: FixedEntropy(hex: NearKit.list.nonce))
        }
        let first = NearKit.list.entries[0]["intel_quote"] as! String
        let signers = await reports.ecdsaSigners(NearKit.base, model: NearKit.model, apiKey: "sk", pin: unhex(NearKit.gateway.peer!), over: near) { entry in
            (try! JSONSerialization.jsonObject(with: entry) as! [String: Any])["intel_quote"] as? String == first
        }
        #expect(near.asks == ["list+key+pin"])
        #expect(signers.reports.map(\.signer.signingAddress) == ["0x" + String(repeating: "01", count: 20)])
        #expect(Set(signers.gpuUnasked.reports.map(\.signer.signingAddress)) == ["0x" + String(repeating: "02", count: 20), "0x" + String(repeating: "03", count: 20)])
        let moved = Near { _ in TransportResponse(status: 200, body: body) }
        moved.peer.withLock { $0 = String(repeating: "ab", count: 32) }
        #expect(await reports.ecdsaSigners(NearKit.base, model: NearKit.model, apiKey: "sk", pin: unhex(NearKit.gateway.peer!), over: moved) { _ in true }.isEmpty)
        #expect(moved.asks.isEmpty, "another certificate than the record's gateway attested: no byte, and so no key")
    }
}

/// Every report verified, to its own claimed signer.
private struct AllVerify: ReportVerifier {
    func carriesItsChain(_ quoteHex: String) async throws -> Set<String> { [] }
    func unlikeTeemoons(_ reading: NearAMDCheck.Reading, _ data: Data) async -> SNPVerdict? { nil }
    func verify(_ report: AttestationReport, _ binding: ClientBinding, on leg: NearSDK.Leg, documents: [String: Set<String>]) async throws -> NearVerified {
        func nothing<T: Decodable>() -> T { try! JSONDecoder().decode(T.self, from: Data("{}".utf8)) }
        let quote = try NearKit.intel(report.intelQuote)
        return NearVerified(report: VerifiedAttestation(
            bootMeasurements: nil, report: report, signer: report.signer!, tcbStatus: .upToDate, advisoryIDs: [],
            deployment: MeasuredDeployment(composeManager: nil, composeManagerEvidence: .notProvided, appCompose: "", runtimeMeasurements: nothing()), deploymentProvenance: .notChecked,
            gpuEvidence: nil, signingPublicKey: nil, spkiFingerprint: nil, modelName: report.modelName, instanceID: "", isGateway: false), hardware: .tdx(reportData: Data(quote.reportData), mrConfigID: Data(quote.mrConfigID)))
    }
}
