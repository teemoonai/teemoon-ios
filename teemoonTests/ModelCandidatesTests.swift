//
//  ModelCandidatesTests.swift
//  teemoonTests
//
//  SDK track C3a (docs/NEARAI_SDK_C.md §C3): every enclave near.ai lists for a model holds the key a sealed request
//  goes to, so each must pass the checks the one teemoon read always passed. Live capture 2026-11-19: three
//  glm-5.3-flash enclaves, one key, three compose hashes. teemoon checks every LISTED enclave; enclaves the key
//  service admits but near.ai doesn't list stay a residual (the key is derived from app_id).
//

import Foundation
import NearAIInferenceSDK
@testable import NearAITrust
import Testing
import os
@testable import teemoon

enum LiveCandidates {
    struct Capture {
        let body: Data
        let nonce: String
        let list: [[String: Any]]
        var key: Data { try! Data(hexString: list[0]["signing_public_key"] as! String) }
        /// The same enclaves, served for `model`.
        func list(named model: String) -> Data {
            try! JSONSerialization.data(withJSONObject: ["model_attestations": list.map { $0.merging(["model_name": model]) { $1 } }])
        }
    }

    static func load() throws -> Capture {
        let root = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_glm53flash_candidates_20261119.json")) as! [String: Any]
        let report = root["report"] as! [String: Any]
        return Capture(body: try JSONSerialization.data(withJSONObject: report), nonce: root["nonce"] as! String,
                       list: report["model_attestations"] as! [[String: Any]])
    }

    /// The entry whose boot wrote `payload` for its last `event`: a digest that is the event's own and a quote whose RTMR3 the
    /// log replays to, so only the quote's signature is off.
    static func rebooted(_ c: [String: Any], _ event: String, _ payload: String) -> [String: Any] {
        var c = editTcb(c) { tcb in
            var events = tcb["event_log"] as! [[String: Any]]
            let i = events.lastIndex { ($0["event"] as? String) == event }!
            events[i]["event_payload"] = payload
            events[i]["digest"] = BootLogReplay.digest(of: BootLogReplay.entries(from: [events[i]])![0]).hexString
            tcb["event_log"] = events
        }
        let tcb = (c["info"] as! [String: Any])["tcb_info"] as! [String: Any]
        var quote = try! Data(hexString: c["intel_quote"] as! String)
        quote.replaceSubrange(520..<568, with: BootLogReplay.replay(BootLogReplay.entries(from: tcb["event_log"])!))
        c["intel_quote"] = quote.hexString
        return c
    }

    static func editTcb(_ c: [String: Any], _ edit: (inout [String: Any]) -> Void) -> [String: Any] {
        var c = c
        var info = c["info"] as! [String: Any]
        var tcb = info["tcb_info"] as! [String: Any]
        let served = tcb["event_log"] as AnyObject?
        edit(&tcb)
        info["tcb_info"] = tcb; c["info"] = info
        // A planted log stands alone: beside the entry's own copy it would only be a second reading.
        if let planted = tcb["event_log"] as AnyObject?, !planted.isEqual(served) { c["event_log"] = nil }
        return c
    }
}

@Suite("Every listed enclave (C3a)")
struct ModelCandidatesTests {

    @Test func theLiveListIsThreeEnclavesWithOneKey() throws {
        let c = try LiveCandidates.load()
        let list = ModelCandidates.list(fromGatewayReport: c.body)
        #expect(list.count == 3)
        #expect(Set(list.map { $0["signing_public_key"] as? String }).count == 1)
    }

    @Test func everyLiveEnclavePasses() throws {
        let c = try LiveCandidates.load()
        for candidate in c.list {
            #expect(ModelCandidates.check(candidate, sealedKey: c.key, nonceHex: c.nonce) == .clean)
        }
    }

    @Test func anEnclaveWithAnotherKeyIsEvidence() throws {
        let c = try LiveCandidates.load()
        #expect(ModelCandidates.check(c.list[1], sealedKey: Data(repeating: 0xAB, count: 32), nonceHex: c.nonce)
                == .mismatch(.keyDiffers))
    }

    @Test func anEnclaveThatDidNotAnswerOurNonceIsEvidence() throws {
        let c = try LiveCandidates.load()
        #expect(ModelCandidates.check(c.list[2], sealedKey: c.key, nonceHex: String(repeating: "00", count: 32))
                == .mismatch(.nonce))
    }

    @Test func aQuoteThatDoesNotVerifyIsEvidence() throws {
        let c = try LiveCandidates.load()
        var bad = c.list[0]
        var quote = Array((bad["intel_quote"] as! String))
        quote[700] = quote[700] == "0" ? "1" : "0"   // inside the TD report body: the signature no longer covers it
        bad["intel_quote"] = String(quote)
        let result = ModelCandidates.check(bad, sealedKey: c.key, nonceHex: c.nonce)
        #expect(result != .clean)
    }

    @Test func aComposeTheQuoteDoesNotCommitToIsEvidence() throws {
        let c = try LiveCandidates.load()
        let bad = LiveCandidates.editTcb(c.list[1]) { $0["app_compose"] = ($0["app_compose"] as! String) + " " }
        let result = ModelCandidates.check(bad, sealedKey: c.key, nonceHex: c.nonce)
        #expect(result == .mismatch(.mrConfig))
    }

    @Test func aBootLogThatDoesNotReplayIsEvidence() throws {
        let c = try LiveCandidates.load()
        let bad = LiveCandidates.editTcb(c.list[2]) { tcb in
            var events = tcb["event_log"] as! [[String: Any]]
            events.remove(at: events.firstIndex { ($0["event"] as? String) == "instance-id" }!)
            tcb["event_log"] = events
        }
        #expect(ModelCandidates.check(bad, sealedKey: c.key, nonceHex: c.nonce) == .mismatch(.bootLog))
    }

    /// Audit 1.1.1 A15: the entry names the sealed key, its genuine quote binds another: the key isn't the hardware's.
    @Test func aKeyItsQuoteDoesNotBindIsEvidence() throws {
        let c = try LiveCandidates.load()
        let other = Data(repeating: 0xAB, count: 32)
        var bad = c.list[0]
        bad["signing_public_key"] = other.hexString
        #expect(ModelCandidates.check(bad, sealedKey: other, nonceHex: c.nonce) == .mismatch(.keyNotInQuote))
    }

    /// Audit 1.1.1 A15: teemoon's own quote checks run on every listed quote. The debug-TD arm can't be reached on a
    /// genuine signed quote (the bit is under Intel's signature), so the advertised-report_data arm pins the step.
    @Test func teemoonsQuoteChecksRunOnAListedQuote() throws {
        let c = try LiveCandidates.load()
        var bad = c.list[1]
        bad["report_data"] = String(repeating: "ab", count: 64)
        #expect(ModelCandidates.check(bad, sealedKey: c.key, nonceHex: c.nonce) == .mismatch(.quotePolicy))
    }

    /// The fetch keeps the list and each enclave's result; the expert view (C4) reads instance, compose and key service.
    @Test func aFetchKeepsEveryEnclave() async throws {
        let c = try LiveCandidates.load()
        let record = ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key)
        #expect(record?.enclaves.count == 3)
        #expect(record?.enclaves.allSatisfy { $0.result == .clean } == true)
        #expect(Set(record?.enclaves.map(\.composeHash) ?? []).count == 3)
        #expect(record?.enclaves.allSatisfy { $0.mrKMS?.isEmpty == false } == true)
    }

    /// An entry near.ai's SDK refuses is never clean, though teemoon's own reading of it is; one it only could not check stays
    /// unrefused here (its DCAP verdict holds the send); an entry both refuse keeps teemoon's reason.
    @Test func anEntryIsCleanOnlyWhenTheSDKSaysSoToo() throws {
        let c = try LiveCandidates.load()
        func check(_ why: NearReportCheck.Why, _ outcome: NearSDK.Outcome = .hard) -> NearReportCheck { NearReportCheck(outcome: outcome, quote: .failed("planted"), why: why) }
        func results(_ checks: [NearReportCheck]?, body: Data? = nil) -> [ModelCandidates.Result]? {
            ModelCandidates.enclaves(body: body ?? c.body, nonce: c.nonce, sealedKey: c.key, checks: checks)?.enclaves.map(\.result)
        }
        #expect(results([check(.bootLog), check(.compose), check(.unchecked, .cant)]) == [.mismatch(.bootLog), .mismatch(.mrConfig), .clean])
        #expect(results([check(.quote), check(.key), check(.nonce)]) == [.mismatch(.quoteInvalid), .mismatch(.keyNotInQuote), .mismatch(.nonce)])
        #expect(results([check(.quote)]) == nil, "one check per listed entry")
        var bad = c.list
        bad[0]["report_data"] = String(repeating: "ab", count: 64)
        let body = try JSONSerialization.data(withJSONObject: ["model_attestations": bad])
        #expect(results([check(.bootLog), check(.bootLog), check(.bootLog)], body: body)?.first == .mismatch(.quotePolicy))
    }

    /// protects: for an enclave near.ai's SDK verified, what the SDK measured counts: its instance, its key service, its guest
    /// image against the one the report claims unsigned, and a boot that named no compose file.
    @Test func aVerifiedEntryIsReadAsTheSDKMeasuredIt() async throws {
        let c = try LiveCandidates.load()
        let boots = c.list.map { BootLogReplay.read(report: $0, nodeQuoteHex: $0["intel_quote"] as? String).measured }
        func listed(_ name: String? = nil, _ value: String? = nil, list: [[String: Any]]? = nil) throws -> ModelCandidates.Listed {
            let checks = boots.enumerated().map { i, boot in
                var named = ["instance_id": boot?.instanceID, "mr_kms": boot?.mrKMS, "os_image_hash": boot?.osImageHash, "compose_hash": boot?.composeHash].compactMapValues { $0.map { "0x" + $0.uppercased() } }
                if i == 0, let name { named[name] = value }
                return NearReportCheck.signing(c.key.hexString, .ed25519, measured: named)
            }
            let body = try list.map { try JSONSerialization.data(withJSONObject: ["model_attestations": $0]) } ?? c.body
            return try #require(ModelCandidates.enclaves(body: body, nonce: c.nonce, sealedKey: c.key, checks: checks))
        }
        let good = try listed(), other = String(repeating: "ab", count: 32)
        #expect(good.enclaves.allSatisfy { $0.result == .clean } && good.enclaves.map(\.instanceID) == boots.map { $0?.instanceID })
        #expect(good.enclaves.map(\.mrKMS) == boots.map { $0?.mrKMS })
        // The app's own list is there and says something else: refused, whatever it is about.
        for name in ["instance_id", "os_image_hash", "mr_kms", "compose_hash"] {
            #expect(try listed(name, other).enclaves.map(\.result) == [.mismatch(.bootLog), .clean, .clean], "\(name)")
        }
        // With one copy gone the other is read, for the key provider too.
        let without = c.list.map { LiveCandidates.editTcb($0) { $0["event_log"] = nil } }
        let bare = try listed(list: without)
        #expect(bare.enclaves.map(\.result) == [.clean, .clean, .clean] && bare.enclaves.map(\.keyProviderID) == good.enclaves.map(\.keyProviderID))
        #expect(bare.enclaves[0].keyProviderID != nil && bare.enclaves.map(\.instanceID) == good.enclaves.map(\.instanceID))
        // With neither copy there is only the SDK's reading.
        let none = without.map { entry in entry.filter { $0.key != "event_log" } }
        #expect(try listed("mr_kms", other, list: none).enclaves.map(\.result) == [.clean, .mismatch(.keyProviderDiffers), .mismatch(.keyProviderDiffers)])
        #expect(try listed("os_image_hash", other, list: none).enclaves.map(\.result) == [.mismatch(.bootLog), .clean, .clean])
        // The SDK doesn't look at key-provider: a boot that names two, which it passes, is refused here.
        var twice = c.list
        twice[0] = LiveCandidates.editTcb(twice[0]) { tcb in
            var events = tcb["event_log"] as! [[String: Any]]
            let i = events.firstIndex { ($0["event"] as? String) == "key-provider" }!
            events.insert(events[i], at: i)
            tcb["event_log"] = events
        }
        #expect(try listed(list: twice).enclaves.map(\.result) == [.mismatch(.bootLog), .clean, .clean])
        let scopes = await ModelCandidates.trustScopes(try listed("compose_hash", list: none)) { _, _ in nil }
        #expect(scopes.map(\.boot) == [.absent, .matches, .matches], "a boot that names no compose file blocks, as before")
    }

    /// protects: NVIDIA is asked about the evidence near.ai's SDK held to this request's nonce. The SDK reads the member's name in any
    /// capitals and takes the last; two of them are refused, and neither is sent (conformance/gpupayload.json).
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func gpuEvidenceUnderTwoNamesIsRefused() throws {
        let c = try LiveCandidates.load(), payload = try #require(c.list[0]["nvidia_payload"] as? String)
        func first(_ members: [String]) throws -> ModelCandidates.Enclave {
            var list = c.list
            list[0]["nvidia_payload"] = nil
            for name in members { list[0][name] = payload }
            let body = try JSONSerialization.data(withJSONObject: ["model_attestations": list])
            return try #require(ModelCandidates.enclaves(body: body, nonce: c.nonce, sealedKey: c.key)?.enclaves.first)
        }
        let data = try TestFixture.conformance("gpupayload.json")
        for row in try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["entries"] as? [[String: Any]]) {
            let takes = try #require(row["takes"] as? Bool), enclave = try first(try #require(row["members"] as? [String]))
            #expect(enclave.result == (takes ? .clean : .mismatch(.nonce)) && enclave.nvidiaPayload == (takes ? payload : nil), "\(row["name"] ?? "")")
        }
    }

    /// The record carries the read enclave's own entry when it passed, else the first that passed, else the first.
    @Test func theCarriedEntryIsTheReadOneWhenItPassed() throws {
        let c = try LiveCandidates.load()
        var listed = try #require(ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key)).enclaves
        let second = try JSONSerialization.data(withJSONObject: c.list[1])
        #expect(ModelCandidates.carried(.init(enclaves: listed), readInstance: second) == 1)
        listed[1].result = .mismatch(.bootLog)
        #expect(ModelCandidates.carried(.init(enclaves: listed), readInstance: second) == 0)
        listed[0].result = .mismatch(.nonce)
        #expect(ModelCandidates.carried(.init(enclaves: listed), readInstance: nil) == 2)
        listed[2].result = .mismatch(.nonce)
        #expect(ModelCandidates.carried(.init(enclaves: listed), readInstance: second) == 0)
    }

    // MARK: one key, one key service (audit 1.1.1 A13)

    static func enclave(_ provider: String?, _ kms: String?, _ result: ModelCandidates.Result = .clean) -> ModelCandidates.Enclave {
        ModelCandidates.Enclave(instanceID: "i", composeHash: "c", appID: "a", keyProviderID: provider, mrKMS: kms, result: result)
    }

    static func results(_ enclaves: [ModelCandidates.Enclave]) -> [ModelCandidates.Result] {
        ModelCandidates.sameKeyService(enclaves).map(\.result)
    }

    /// Live 2026-11-19: the three glm-5.3-flash enclaves name one key provider (near.ai's KMS, a P-256 key) and one mr-kms.
    @Test func everyLiveEnclaveNamesOneKeyService() throws {
        let c = try LiveCandidates.load()
        let listed = try #require(ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key))
        #expect(Set(listed.enclaves.map(\.keyProviderID)).count == 1)
        #expect(Set(listed.enclaves.map(\.mrKMS)).count == 1)
        #expect(listed.enclaves[0].keyProviderID?.hasPrefix("3059301306072a8648ce3d0201") == true)
        #expect(listed.enclaves[0].mrKMS == "22a6652c0ce74e50b549c0f9c21d53c5861598ec4d58cf3286d158104923bc56")
        #expect(listed.enclaves.allSatisfy { $0.result == .clean })
    }

    @Test func anEnclaveWithAnotherKeyServiceIsEvidence() {
        func e(_ p: String?, _ k: String?, _ r: ModelCandidates.Result = .clean) -> ModelCandidates.Enclave { Self.enclave(p, k, r) }
        #expect(Self.results([e("kms", "aa"), e("kms", "aa"), e("other", "aa")]) == [.clean, .clean, .mismatch(.keyProviderDiffers)])
        #expect(Self.results([e("kms", "aa"), e("kms", "bb")]) == [.clean, .mismatch(.keyProviderDiffers)])
    }

    @Test func aSplitListMarksEveryEnclaveUnlikeTheFirst() {
        func e(_ p: String?, _ k: String?, _ r: ModelCandidates.Result = .clean) -> ModelCandidates.Enclave { Self.enclave(p, k, r) }
        #expect(Self.results([e("a", "k"), e("b", "k"), e("b", "k")])
                == [.clean, .mismatch(.keyProviderDiffers), .mismatch(.keyProviderDiffers)])
        #expect(Self.results([e("a", "k"), e("a", "k"), e("b", "k"), e("b", "k")])
                == [.clean, .clean, .mismatch(.keyProviderDiffers), .mismatch(.keyProviderDiffers)])
    }

    @Test func anEnclaveMissingTheKeyServiceTheOthersNameIsEvidence() {
        func e(_ p: String?, _ k: String?, _ r: ModelCandidates.Result = .clean) -> ModelCandidates.Enclave { Self.enclave(p, k, r) }
        #expect(Self.results([e("kms", "aa"), e(nil, "aa")]) == [.clean, .mismatch(.keyProviderDiffers)])
        #expect(Self.results([e("kms", "aa"), e("kms", nil)]) == [.clean, .mismatch(.keyProviderDiffers)])
        #expect(Self.results([e(nil, nil), e("kms", "aa"), e("kms", "aa")])
                == [.clean, .mismatch(.keyProviderDiffers), .mismatch(.keyProviderDiffers)])
    }

    @Test func noKeyServiceOnAnyEnclaveIsNothingToCompare() {
        func e(_ p: String?, _ k: String?, _ r: ModelCandidates.Result = .clean) -> ModelCandidates.Enclave { Self.enclave(p, k, r) }
        #expect(Self.results([e(nil, nil), e(nil, nil), e(nil, nil)]) == [.clean, .clean, .clean])
    }

    @Test func anEnclaveAlreadyBrokenKeepsItsReason() {
        func e(_ p: String?, _ k: String?, _ r: ModelCandidates.Result = .clean) -> ModelCandidates.Enclave { Self.enclave(p, k, r) }
        #expect(Self.results([e("a", "k"), e("b", "k", .mismatch(.mrConfig))]) == [.clean, .mismatch(.mrConfig)])
    }

    private static func listed(_ change: (inout [[String: Any]]) -> Void) throws -> [ModelCandidates.Enclave] {
        let c = try LiveCandidates.load()
        var list = c.list
        change(&list)
        let body = try JSONSerialization.data(withJSONObject: ["model_attestations": list])
        return try #require(ModelCandidates.enclaves(body: body, nonce: c.nonce, sealedKey: c.key)).enclaves
    }

    /// Through the list as served: the first enclave booted with another key service, and the other two don't agree with it.
    @Test func aLiveListWhoseFirstEnclaveNamesAnotherKMSMarksTheRest() throws {
        let other = String(repeating: "00", count: 32)
        let listed = try Self.listed { $0[0] = LiveCandidates.rebooted($0[0], "mr-kms", other) }
        #expect(listed[0].mrKMS == other)
        #expect(listed[0].result != .clean, "its quote was changed with it")
        #expect(listed[1].result == .mismatch(.keyProviderDiffers))
        #expect(listed[2].result == .mismatch(.keyProviderDiffers))
    }

    /// protects: an enclave whose boot log is refused is itself evidence, wherever it stands in the list: it names no key
    /// service and no instance, blames nobody else, and the send is blocked.
    @Test func anEnclaveWhoseBootLogIsRefusedIsAHardMismatchItself() throws {
        for at in 0..<3 {
            let listed = try Self.listed { list in
                list[at] = LiveCandidates.editTcb(list[at]) { tcb in
                    var events = tcb["event_log"] as! [[String: Any]]
                    events[events.lastIndex { ($0["event"] as? String) == "mr-kms" }!]["event_payload"] = String(repeating: "00", count: 32)
                    tcb["event_log"] = events
                }
            }
            #expect(listed.indices.map { listed[$0].result } == listed.indices.map { $0 == at ? .mismatch(.bootLog) : .clean }, "entry \(at)")
            #expect(listed[at].mrKMS == nil && listed[at].keyProviderID == nil && listed[at].instanceID == "")
            var record = AttestationRecord.preview
            record.modelCandidates = .init(enclaves: listed)
            #expect(record.candidatesBroken, "entry \(at)")
        }
    }
}

@MainActor
@Suite("Every listed enclave in the gate (C3a)")
struct ModelCandidatesGateTests {

    static func session(_ candidates: ModelCandidates.Listed?, listFailed: Bool = false) -> ConfidentialSession {
        let s = ConfidentialSession(providers: ConfidentialSessionTests.storeMatchingPreviewRecord())
        s.attestationTask?.cancel()
        var record = AttestationRecord.preview
        record.modelCandidates = candidates
        record.modelCandidatesListFailed = listFailed
        // The read enclave is one near.ai lists: the SDK's rule (readInstanceUnlisted).
        record.gpuNodeReportJSON = candidates?.enclaves.first.map { SendGateRuleTests.readReport($0.instanceID) }
        s.attestation = record
        s.lastRequestUsedE2EE = true
        s.imageProvenance = .allVerified(verified: [], thirdParty: [])
        s.provenanceSettled = true
        var dcap = RecordDCAPVerification()
        dcap.gateway = SendGateRuleTests.upToDate; dcap.model = SendGateRuleTests.upToDate
        s.dcapVerification = dcap
        s.gpuAttestation = .verified
        s.tlsAttestation = .verified
        s.trustScope = TrustScope(binding: .bound, boot: .matches)
        return s
    }

    static func listed(_ results: [ModelCandidates.Result]) -> ModelCandidates.Listed {
        ModelCandidates.Listed(enclaves: results.enumerated().map {
            ModelCandidates.Enclave(instanceID: SendGateRuleTests.iid("i\($0.offset)"), composeHash: "c\($0.offset)", appID: "a",
                                    keyProviderID: nil, mrKMS: nil, result: $0.element)
        })
    }

    @Test func everyCleanEnclaveAllows() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            #expect(Self.session(Self.listed([.clean, .clean, .clean])).sendPolicy == .allow)
        }
    }

    /// Audit trust1c: the SDK seals only to a listed entry that passed (inference-sdk 9cc67f72 inference.rs:1025-1038),
    /// so a read enclave near.ai doesn't list blocks, every listed entry clean. A read report naming no instance fails
    /// closed the same way; no report at all is an outage (aReadNodeThatNeverAnsweredIsARetryNotUnlisted). The live
    /// glm-5.3-flash report names it (trust1c live check 2026-11-24).
    @Test func aReadEnclaveNearAIDoesntListBlocks() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            for read in [SendGateRuleTests.readReport(SendGateRuleTests.iid("i9")), SendGateRuleTests.readReport(nil)] as [Data?] {
                let s = Self.session(Self.listed([.clean, .clean, .clean]))
                var record = s.attestation!
                record.gpuNodeReportJSON = read
                s.attestation = record
                #expect(record.readInstanceUnlisted)
                #expect(s.attestationState == .degraded && s.degradeIsHardFailure && s.sendPolicy == .block)
                #expect(s.e2eeDegradedReason == "this enclave isn't on near.ai's list for this model, so teemoon won't send to it.")
                #expect(!s.e2eeBindingIntact)
            }
            let listed = Self.session(Self.listed([.clean, .clean, .clean]))
            var record = listed.attestation!
            record.gpuNodeReportJSON = SendGateRuleTests.readReport(SendGateRuleTests.iid("i2"))
            listed.attestation = record
            #expect(listed.sendPolicy == .allow, "any listed instance, not only the first")
            #expect(AttestationRecord.preview.readInstanceUnlisted == false, "no list: nothing to be listed in (listFailed gates that)")
        }
    }

    /// docs/VERIFY_FAILURES.md rows 11 and 24, gap 6: the direct GPU-node leg gave no report at all (3 tries of transport
    /// errors, 5xx, an undecodable body or a misrouted node: `fetchGPULeg` fails) while near.ai's list loaded. That
    /// is an outage, not a node near.ai doesn't list: before the fix it read `readInstanceUnlisted` and showed the hard
    /// "this enclave isn't on near.ai's list …" with the tamper ask. It must still send nothing (fail closed: nothing
    /// names the read enclave), but as a retryable failure: re-verify or don't send, never "send anyway", never red.
    @Test func aReadNodeThatNeverAnsweredIsARetryNotUnlisted() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .clean, .clean]))
            var record = s.attestation!
            record.gpuNodeReportJSON = nil
            record.gpuIntelQuote = nil
            s.attestation = record
            s.trustScope = nil   // verifyTrustScope starts no read-node task without a report
            #expect(s.attestationState == .degraded)
            #expect(s.sendPolicy == .block, "nothing names the read enclave: nothing is sent")
            #expect(!s.degradeIsHardFailure, "an outage is never the tamper block")
            #expect(s.e2eeDegradedReason == "couldn't reach the attestation server.")
            #expect(s.e2eeDegradedReason != ReadEnclaveReason.notListed)
            let ask = ChatViewModel().e2eeAsk(session: s)
            #expect(ask.choices == [.retryVerification, .dontSend], "\(ask.choices.map(\.label))")
            #expect(ask.title == "couldn't lock this message", "\(ask.title)")
            #expect(ask.message == E2EESendChoice.unavailableMessage)
            #expect(!s.e2eeBindingIntact)
            #expect(!s.sealedButHardwareUnconfirmed)
            var listedDCAP = s.dcapVerification!
            listedDCAP.listed = Array(repeating: SendGateRuleTests.upToDate, count: 3)
            #expect(KeyCustodyCopy.listed(record: record, dcap: listedDCAP, gpu: .verified,
                                          scopes: Array(repeating: TrustScope(binding: .bound, boot: .matches), count: 3)) == .unfinished,
                    "the read enclave isn't matched to a listed one: never \"checked\", never \"failed\"")
            // The node answers on re-verify: the same listed record with its report allows.
            record.gpuNodeReportJSON = SendGateRuleTests.readReport(SendGateRuleTests.iid("i0"))
            s.attestation = record
            s.trustScope = TrustScope(binding: .bound, boot: .matches)
            #expect(s.sendPolicy == .allow)
        }
    }

    /// Audit trust1d: every path to a ListedEnclaveReason line, taken on the read enclave's own listed entry (i1, not the
    /// first), reads the read enclave's line: never "another enclave", in the reason line or the GPU verdict's.
    @Test func noLineAboutTheReadEnclavesListedCopySaysAnotherEnclave() {
        func onRead(_ results: [ModelCandidates.Result] = [.clean, .clean]) -> ConfidentialSession {
            let s = Self.session(Self.listed(results))
            s.attestation = SendGateRuleTests.readListedSecond(results)
            return s
        }
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            var cases: [(String, ConfidentialSession)] = ModelCandidates.Mismatch.allCases.map { ("entry \($0)", onRead([.clean, .mismatch($0)])) }
            let badDCAP: [DCAPVerification] = [.failed("signature invalid"), .verified(tcbStatus: .revoked, mrConfigIdHex: "", reportDataHex: ""),
                                               .verified(tcbStatus: DCAPTcbStatus(rawStatus: "TDRelaunchAdvised"), mrConfigIdHex: "", reportDataHex: "")]
            for bad in badDCAP {
                let s = onRead()
                s.dcapVerification?.listed = [SendGateRuleTests.upToDate, bad]
                cases.append(("dcap \(bad)", s))
            }
            let svc = ActionLogReading.RunningService(service: "proxy", source: .init(commit: "c", file: "f", fileSHA256: "s"), tag: nil, since: nil)
            for kind in ["bindingMismatch", "bootMismatch", "bootAbsent", "runningMismatch"] {
                let s = onRead()
                s.listedTrustScopes = [TrustScope(binding: .bound, boot: .matches), SendGateRuleTests.listedScope(kind, svc)!]
                cases.append(("scope \(kind)", s))
            }
            for nvidia in [NRASVerification.failed("NVIDIA rejected the evidence"), .inconclusive("NRAS unreachable"),
                           .inconclusive(NRASVerification.evidenceAbsent)] {
                let s = onRead()
                s.gpuAttestation = NRASVerification.listed(nvidia, readInstance: true)
                #expect(s.gpuAttestation?.reason?.contains("another enclave") != true, "gpu verdict \(nvidia)")
                cases.append(("gpu \(nvidia)", s))
            }
            for (name, s) in cases {
                #expect(s.sendPolicy != .allow, "\(name)")
                let reason = s.e2eeDegradedReason
                #expect(reason != nil, "\(name)")
                #expect(reason?.contains("another enclave") == false, "\(name): \(reason ?? "nil")")
            }
        }
    }

    /// trust1e (audit): both sides' instance ids come from the replayed boot log, never the unsigned info.instance_id.
    /// Today's fleet (keyless capture 2026-11-24T17:44Z): every entry's id is its boot log's and equals its info field, the
    /// read enclave 19aea169… replays to its own and is listed (entry 2 of 4), so nothing blocks on ids.
    /// The send-glide trace (2026-12-07): attestationState reached the read report's names 30–60 times per ChatView body,
    /// each a JSON parse and a boot-log replay. They are worked out once per report; a copy of the record shares them, and a
    /// new report is read afresh.
    @Test func theReadReportIsReplayedOncePerReport() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let root = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_glm53flash_readlist_20261124.json")) as! [String: Any]
            let calls = OSAllocatedUnfairLock(initialState: 0)
            var record = AttestationRecord.preview
            record.readInstanceMemo = ReadInstanceMemo(read: { json in
                calls.withLock { $0 += 1 }
                return ReadInstanceMemo.names(inReport: json)
            })
            record.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: root["read"]!)
            for _ in 0..<10 {
                #expect(record.readInstanceID == "19aea1693533dc2d529db03e3f725f20bde8d66d")
                #expect(!record.readInstanceIDContradicted)
                #expect(record.isReadInstance("19aea1693533dc2d529db03e3f725f20bde8d66d"))
            }
            let copy = record
            #expect(copy.readInstanceID == "19aea1693533dc2d529db03e3f725f20bde8d66d")
            #expect(calls.withLock { $0 } == 1, "the read report was replayed \(calls.withLock { $0 }) times")
            record.gpuNodeReportJSON = SendGateRuleTests.readReport(SendGateRuleTests.iid("i1"))
            let fresh = record.readInstanceID
            #expect(fresh != "19aea1693533dc2d529db03e3f725f20bde8d66d", "a new report kept the old names")
            #expect(calls.withLock { $0 } == 2)
        }
    }

    @Test func todaysFleetStillReadsListedFromItsBootLogs() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let root = try JSONSerialization.jsonObject(with: TestFixture.data("nearai_live_glm53flash_readlist_20261124.json")) as! [String: Any]
            let body = try JSONSerialization.data(withJSONObject: root["list"]!)
            let list = ModelCandidates.list(fromGatewayReport: body)
            let key = try Data(hexString: list[0]["signing_public_key"] as! String)
            let listed = try #require(ModelCandidates.enclaves(body: body, nonce: root["listNonce"] as! String, sealedKey: key))
            let claimed = list.map { ($0["info"] as! [String: Any])["instance_id"] as! String }
            #expect(listed.enclaves.map(\.instanceID) == claimed)
            #expect(listed.enclaves.allSatisfy { $0.result == .clean }, "\(listed.enclaves.map(\.result))")
            var record = AttestationRecord.preview
            record.modelCandidates = listed
            record.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: root["read"]!)
            #expect(record.readInstanceID == "19aea1693533dc2d529db03e3f725f20bde8d66d")
            #expect(!record.readInstanceIDContradicted && !record.readInstanceUnlisted && !record.candidatesBroken)
            let s = Self.session(listed)
            s.attestation = record
            #expect(s.sendPolicy == .allow)
        }
    }

    /// trust1e: an entry's unsigned info.instance_id that its boot log doesn't carry fails it (boot-log evidence) and it is
    /// named by its boot log; one with no replayable instance-id event is named "" and never anyone's.
    @Test func aListedEntryIsNamedByItsBootLog() throws {
        let c = try LiveCandidates.load()
        func parse(_ list: [[String: Any]]) throws -> ModelCandidates.Listed {
            var report = try JSONSerialization.jsonObject(with: c.body) as! [String: Any]
            report["model_attestations"] = list
            return try #require(ModelCandidates.enclaves(body: try JSONSerialization.data(withJSONObject: report), nonce: c.nonce, sealedKey: c.key))
        }
        let real = (c.list[1]["info"] as! [String: Any])["instance_id"] as! String
        var list = c.list
        list[1] = SendGateRuleTests.claiming(list[1], (c.list[0]["info"] as! [String: Any])["instance_id"] as! String)
        let claimsAnother = try parse(list)
        #expect(claimsAnother.enclaves[1].instanceID == real, "named by its boot log, not the field")
        #expect(claimsAnother.enclaves[1].result == .mismatch(.bootLog))
        var unnamed = c.list
        unnamed[1] = LiveCandidates.editTcb(unnamed[1]) { tcb in
            tcb["event_log"] = (tcb["event_log"] as! [[String: Any]]).filter { $0["event"] as? String != "instance-id" }
        }
        let noEvent = try parse(unnamed)
        #expect(noEvent.enclaves[1].instanceID == "")
        #expect(noEvent.enclaves[1].result != .clean, "removing an RTMR3 event breaks the replay too")
    }

    /// Audit read of an earlier commit: an entry with no instance_id parses to "", so a read report naming "" or blanks must never
    /// count as listed through it, nor have that entry's lines read as its own.
    @Test func aBlankReadInstanceNeverMatchesABlankListedEntry() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            for blank in ["", " ", "\t", "\n"] {
                var record = AttestationRecord.preview
                record.modelCandidates = ModelCandidates.Listed(enclaves: [blank, SendGateRuleTests.iid("i1")].map {
                    ModelCandidates.Enclave(instanceID: $0, composeHash: "c", appID: "a", keyProviderID: nil, mrKMS: nil, result: .clean)
                })
                record.gpuNodeReportJSON = SendGateRuleTests.readReport(blank)
                #expect(record.readInstanceID == nil, "\(blank.debugDescription)")
                #expect(!record.isReadInstance(blank), "\(blank.debugDescription)")
                #expect(record.readInstanceUnlisted, "\(blank.debugDescription)")
                let s = Self.session(record.modelCandidates)
                s.attestation = record
                #expect(s.sendPolicy == .block, "\(blank.debugDescription)")
            }
            var record = AttestationRecord.preview
            record.gpuNodeReportJSON = SendGateRuleTests.readReport(SendGateRuleTests.iid("i1"))
            #expect(!record.isReadInstance(""), "a listed entry with no instance_id is never the read enclave")
            #expect(record.isReadInstance(SendGateRuleTests.iid("i1")))
        }
    }

    @Test func oneBrokenEnclaveBlocks() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .mismatch(.mrConfig), .clean]))
            #expect(s.degradeIsHardFailure)
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "an enclave near.ai lists for this model failed verification.")
        }
    }

    /// Audit 1.1.1 A12 (card trust-copy-sweep-111 v4): an enclave near.ai lists with another key keeps blocking, and says so.
    @Test func anEnclaveWithAnotherKeyBlocksAndSaysSo() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .mismatch(.keyDiffers)]))
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "near.ai lists an enclave for this model that holds a different key.")
        }
    }

    /// Audit 1.1.1 A10: each check a listed enclave fails on its own names the listed enclave, never the read one.
    @Test(arguments: [ModelCandidates.Mismatch.quoteInvalid, .keyNotInQuote, .nonce, .quotePolicy, .mrConfig])
    func aListedEnclavesOwnCheckNamesTheListedEnclave(_ bad: ModelCandidates.Mismatch) {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .mismatch(bad)]))
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "an enclave near.ai lists for this model failed verification.", "\(bad)")
        }
    }

    /// Audit 1.1.1 A10: a listed enclave whose boot log doesn't replay to its quote has its own line.
    @Test func aListedEnclavesBootLogMismatchHasItsOwnLine() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .mismatch(.bootLog)]))
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "another enclave near.ai lists for this model runs code its boot log doesn't match.")
        }
    }

    /// Audit 1.1.1 A10: a listed enclave's DCAP rejection names the listed enclave; the read enclave's keeps its line.
    @Test func aListedEnclavesDCAPFailureNamesTheListedEnclave() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .clean]))
            s.dcapVerification?.listed = [SendGateRuleTests.upToDate, .failed("signature invalid")]
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "an enclave near.ai lists for this model failed verification.")
            s.dcapVerification?.model = .failed("signature invalid")
            #expect(s.e2eeDegradedReason == "the hardware quote failed Intel DCAP verification.")
        }
    }

    /// Audit 1.1.1 A13: listed enclaves that hold one key but name different key services block like any other mismatch.
    @Test func anEnclaveWithAnotherKeyServiceBlocks() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(Self.listed([.clean, .mismatch(.keyProviderDiffers), .clean]))
            #expect(s.degradeIsHardFailure)
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "near.ai's enclaves for this model name different key services for the same key.")
        }
    }

    /// 1.1.2: near.ai controls the list, so a list that never came is no sealed send (the SDK's rule); not red tamper
    /// either. Audit 1.1.1 A10: the reason names the list, not the model's hardware.
    @Test func aListThatNeverCameSendsNothing() {
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(nil, listFailed: true)
            #expect(!s.degradeIsHardFailure)
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == "teemoon couldn't load near.ai's list of enclaves for this model.")
        }
    }
}
