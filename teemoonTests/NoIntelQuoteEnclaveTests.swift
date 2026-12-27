//
//  NoIntelQuoteEnclaveTests.swift
//  teemoonTests
//
//  protects: an enclave near.ai lists with no Intel TDX quote passes only on AMD's root's full verdict, and what
//  holds the send says why in the header and in the key step alike (a test phone, 2026-12-17, showed "an
//  enclave failed verification" over "the key wasn't available"; neither was true).
//
//  Live captures 2026-12-17 of the gateway's `?model=` list. near.ai serves DeepSeek-V4.1-Flash-1214 and
//  -1214-abliterated from four AMD SEV-SNP guests each (dstack 0.6.8): `intel_quote` is "", the hardware evidence
//  is an SNP report inside `dstack_attestation`, there is no RTMR boot log, and the app compose names its images
//  directly with no compose manager. Until 1.2.2 teemoon verified Intel TDX only and every such entry failed its
//  first quote check. Now AMD's root judges them (SNPEvidenceTests, Packages/SEVSNPVerifier): genuine hardware whose
//  signed launch names no key service, which verifies as near.ai's own SDK verifies it. The everyday view reads
//  verified; the expert view adds a key-service row with the approved limit line (rule A, the maintainer's call,
//  2026-12-17). A list whose launches name two key services blocks with the list's line; one that names it on some
//  entries only, or sits beside Intel entries, blocks with its own line (approved wording, the maintainer, 2026-12-17).
//  The 1017-abliterated capture (three TDX guests, compose manager) is the control: it still passes, untouched.
//

import Foundation
import NearAITrust
import SEVSNPVerifier
import Testing
@testable import teemoon

enum DSV41Captures {
    static let sevSNP = ["nearai_live_dsv41_1214_abliterated_candidates_20261217.json",
                         "nearai_live_dsv41_1214_candidates_20261217.json"]
    static let tdxControl = "nearai_live_dsv41_1017_abliterated_candidates_20261217.json"

    static func load(_ name: String) throws -> LiveCandidates.Capture {
        let root = try JSONSerialization.jsonObject(with: TestFixture.data(name)) as! [String: Any]
        let report = root["report"] as! [String: Any]
        return LiveCandidates.Capture(body: try JSONSerialization.data(withJSONObject: report), nonce: root["nonce"] as! String,
                                      list: report["model_attestations"] as! [[String: Any]])
    }
}

@MainActor
@Suite("Listed enclaves with no Intel quote (near.ai SEV-SNP hosts)")
struct NoIntelQuoteEnclaveTests {
    static let noQuoteLine = "near.ai sent no Intel TDX quote for this model's enclaves, only evidence teemoon can't check yet."
    static let dcapNoQuote = DCAPVerification.failed("listed enclave carries no quote")

    static let launch = SNPVerification.Launch(instanceID: "i", osImageHash: "c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b")

    /// The capture's list with AMD's verdict on each entry as the fetch attaches it, and the slots DCAPService fills
    /// from them. `verdicts` nil: nobody judged the entries.
    static func session(_ capture: LiveCandidates.Capture, verdicts: [SNPVerification]? = nil) -> ConfidentialSession {
        var listed = ModelCandidates.enclaves(body: capture.body, nonce: capture.nonce, sealedKey: capture.key)
        if let verdicts, let unjudged = listed { listed = ModelCandidates.adopting(verdicts, in: unjudged) }
        let s = ModelCandidatesGateTests.session(listed)
        s.dcapVerification?.listed = (listed?.enclaves ?? []).map(listedSlot)
        return s
    }

    /// The slot `DCAPService.verify(record:)` fills for one listed enclave: an Intel quote gets Intel's answer (here,
    /// verified and up to date); an AMD entry gets AMD's verdict, or "not judged" when nobody judged it.
    static func listedSlot(_ enclave: ModelCandidates.Enclave) -> DCAPVerification {
        if let quote = enclave.quoteHex, !quote.isEmpty { return SendGateRuleTests.upToDate }
        return DCAPService.amdSlot(enclave.snpLeg, enclave.snp) ?? dcapNoQuote
    }

    @Test(arguments: DSV41Captures.sevSNP)
    func theCaptureIsFourEnclavesWithOneKeyAndNoIntelQuote(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        #expect(c.list.count == 4)
        #expect(Set(c.list.map { $0["signing_public_key"] as? String }).count == 1)
        #expect(Set(c.list.map { ($0["info"] as? [String: Any])?["instance_id"] as? String }).count == 4, "four guests, not one listed four times")
        for entry in c.list {
            #expect(entry["intel_quote"] as? String == "")
            #expect((entry["dstack_attestation"] as? String)?.isEmpty == false)
        }
    }

    /// No check gets weaker: an AMD entry nobody judged never passes, and the send is a hard block.
    @Test(arguments: DSV41Captures.sevSNP)
    func anAMDEntryWithNoVerdictBlocks(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        for entry in c.list {
            // Its own documents agree (key, nonce, compose): the hardware verdict is AMD's, and it is missing here.
            #expect(ModelCandidates.check(entry, sealedKey: c.key, nonceHex: c.nonce) == .clean)
        }
        let listed = try #require(ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key))
        #expect(listed.enclaves.allSatisfy { $0.snpLeg != nil && $0.snp == nil && !$0.noIntelQuote })
        #expect(Set(listed.enclaves.map(\.instanceID)).count == 4 && !listed.enclaves.contains { $0.instanceID.isEmpty })
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c)
            #expect(s.attestation?.snpUnproven == true && s.attestation?.snpHardBlock == true)
            #expect(s.attestationState == .degraded)
            #expect(s.degradeIsHardFailure)
            #expect(s.sendPolicy == .block)
        }
    }

    /// What 1214 is today: genuine AMD hardware whose signed launch names no key service. The send goes out sealed, the
    /// everyday view has no extra line, and the expert view states the limit in the approved words.
    @Test(arguments: DSV41Captures.sevSNP)
    func aVerifiedFleetThatNamesNoKeyServiceAllowsAndStatesTheLimit(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c, verdicts: Array(repeating: .verified(Self.launch), count: 4))
            #expect(Self.launch.keyService == nil)
            #expect(s.attestation?.snpUnproven == false && s.attestation?.snpKeyServiceUnnamed == true)
            #expect(!s.degradeIsHardFailure && !s.hardwareUncheckedAsks)
            #expect(s.e2eeDegradedReason == nil)
            #expect(s.sendPolicy == .allow)
            #expect(s.dcapVerification?.listed == Array(repeating: .verifiedByAMD, count: 4))
            let summary = Self.summary(try #require(s.attestation), dcap: s.dcapVerification)
            #expect(summary.amdKeyServiceLimit == "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this enclave its key.")
            #expect(summary.amdState == .done && summary.amdKeyLine == nil)
        }
    }

    /// A launch that names its key service has no limit to state; an unproven record never shows the limit row.
    @Test(arguments: DSV41Captures.sevSNP)
    func theLimitRowIsOnlyForAVerifiedFleetThatNamesNone(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            var named = Self.launch
            named.keyService = String(repeating: "a1", count: 32)
            let all = Self.session(c, verdicts: Array(repeating: .verified(named), count: 4))
            #expect(all.sendPolicy == .allow && all.attestation?.snpKeyServiceUnnamed == false)
            let allNamed = try #require(all.attestation)
            #expect(Self.summary(allNamed, dcap: all.dcapVerification).amdKeyServiceLimit == nil)
            let down = Self.session(c, verdicts: [.verified(Self.launch), .amdUnreachable("x"), .verified(Self.launch), .verified(Self.launch)])
            #expect(down.sendPolicy == .block && down.attestation?.snpKeyServiceUnnamed == false)
        }
    }

    /// The list rule's failures: a key service named on some entries only, two names, or Intel entries beside AMD ones.
    /// A hard block with the list's line, never the limit row.
    @Test(arguments: DSV41Captures.sevSNP)
    func aListWhoseKeyServicesDisagreeOrArePartlyNamedBlocks(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            // Two names keep the list's line; a name on some entries only, or Intel entries beside, read the approved one.
            let differ = "near.ai's enclaves for this model name different key services for the same key."
            let disagree = "near.ai's hardware reports don't agree on which key service gave this enclave its key."
            let lines: [(SNPEnclavePolicy.Evidence, String)] = [(.keyServicePartlyNamed, disagree), (.keyServiceDiffers, differ),
                                                                (.keyServiceNotComparable, disagree)]
            for (evidence, line) in lines {
                let s = Self.session(c, verdicts: Array(repeating: .evidence(evidence), count: 4))
                #expect(s.degradeIsHardFailure && s.sendPolicy == .block, "\(evidence)")
                #expect(s.e2eeDegradedReason == line, "\(evidence)")
                #expect(s.attestation?.snpKeyServiceUnnamed == false)
            }
        }
    }

    /// No row labelled Intel, TDX or DCAP reads an AMD guest's verdict: the Intel row is the gateway's alone, AMD has
    /// its own row, and AMD's pass never counts as an Intel TCB status.
    @Test func anAMDVerdictNeverFillsAnIntelRow() throws {
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c, verdicts: Array(repeating: .verified(Self.launch), count: 4))
            let record = try #require(s.attestation), dcap = try #require(s.dcapVerification)
            #expect(dcap.intelOnly(for: record).listed.isEmpty)
            #expect(dcap.intelOnly(for: record).gateway == dcap.gateway)
            var onlyAMD = RecordDCAPVerification()
            onlyAMD.listed = dcap.listed
            #expect(onlyAMD.worstTcbStatus == nil && onlyAMD.allPresentVerified && !onlyAMD.hasHardFailure)
            #expect(TrustScope.hardware(.verifiedByAMD) == .verified)

            let failed = Self.session(c, verdicts: Array(repeating: .evidence(.tcbBelowFloor), count: 4))
            let summary = Self.summary(try #require(failed.attestation), dcap: failed.dcapVerification)
            #expect(summary.amdState == .stuck && summary.amdDetail == SNPReason.failed)
            for text in [summary.dcapDetail, summary.dcapEvidence ?? ""] { #expect(!text.lowercased().contains("amd"), "\(text)") }
        }
    }

    /// A model on Intel hardware costs AMD nothing: no request leaves for kdsintf.amd.com and the record is untouched.
    @Test func aTDXRecordMakesNoRequestToAMD() async throws {
        let c = try DSV41Captures.load(DSV41Captures.tdxControl)
        var record = AttestationRecord.preview
        record.modelCandidates = try #require(ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key))
        let before = record.modelCandidates
        let amd = try CapturedAMD()
        await AttestationService.judgeAMDLegs(of: &record, check: { await SNPRecordCheck.verdict($0, services: .asking(amd)) })
        #expect(amd.urls.isEmpty)
        #expect(record.modelCandidates == before && record.snp == RecordSNPVerification() && record.snpVerdicts.isEmpty)
        #expect(record.listCarriesIntelQuote)
    }

    /// Which lists count as mixed: any entry with an Intel quote beside AMD entries. The fetch hands that to the list
    /// rule, which then verifies no AMD entry (SNPEvidenceTests.amdEntriesOnAListWithIntelEntriesVerifyNone).
    @Test func aListWithAnIntelEntryIsSeenAsMixed() throws {
        let amd = try DSV41Captures.load(DSV41Captures.sevSNP[0]), tdx = try DSV41Captures.load(DSV41Captures.tdxControl)
        var record = AttestationRecord.preview
        record.modelCandidates = try #require(ModelCandidates.enclaves(body: amd.body, nonce: amd.nonce, sealedKey: amd.key))
        #expect(!record.listCarriesIntelQuote)
        var root = try #require(try JSONSerialization.jsonObject(with: amd.body) as? [String: Any])
        root["model_attestations"] = amd.list + [tdx.list[0]]
        let mixed = try #require(ModelCandidates.enclaves(body: try JSONSerialization.data(withJSONObject: root), nonce: amd.nonce, sealedKey: amd.key))
        record.modelCandidates = mixed
        #expect(record.listCarriesIntelQuote)
        #expect(mixed.enclaves.map { $0.snpLeg != nil } == [true, true, true, true, false])
    }

    static func summary(_ record: AttestationRecord, dcap: RecordDCAPVerification?) -> AttestationSummary {
        var summary = AttestationSummary(attestation: record, state: .ok, timedOut: false, provider: nil,
                                         lastRequestUsedE2EE: nil, lastE2EEFailReason: nil, verifiedResponseCount: 0,
                                         mismatchedResponseCount: 0, attestationFetchFailed: false, nrasVerification: nil)
        summary.dcapVerification = dcap
        return summary
    }

    /// AMD's key server gave nothing and nothing was cached: no send and no "send anyway", and never the red evidence tier.
    @Test(arguments: DSV41Captures.sevSNP)
    func amdUnreachableIsNoSendButNeverEvidence(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c, verdicts: Array(repeating: .amdUnreachable("amd's certificates for this chip are not available"), count: 4))
            #expect(s.attestationState == .degraded)
            #expect(!s.degradeIsHardFailure, "an outage is never evidence")
            #expect(s.hardwareUncheckedAsks)
            #expect(s.sendPolicy == .block)
            #expect(s.sendPolicyAfterConfirmations == .block)
            #expect(s.e2eeDegradedReason == SNPReason.amdUnreachable)
            let ask = E2EEAsk.make(hardFailure: false, pendingAsk: nil, softButSealed: s.softButSealed, cause: s.e2eeDegradedReason,
                                   hardwareUnchecked: s.hardwareUncheckedAsks)
            #expect(ask.choices == E2EESendChoice.retryOrDontSend)
            #expect(ask.message == "\(SNPReason.amdUnreachable) nothing is sent until the check finishes. retry to check again.")
            // Evidence beside an outage is still evidence, and keeps its line.
            let mixed = Self.session(c, verdicts: [.amdUnreachable("x"), .evidence(.tcbBelowFloor), .amdUnreachable("x"), .amdUnreachable("x")])
            #expect(mixed.degradeIsHardFailure && mixed.e2eeDegradedReason == SNPReason.failed)
        }
    }

    /// The sheet over that state says what the gate does: held until the check finishes, nothing to confirm.
    @Test(arguments: DSV41Captures.sevSNP)
    func amdUnreachableSheetPromisesNoConfirmation(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c, verdicts: Array(repeating: .amdUnreachable("x"), count: 4))
            let record = try #require(s.attestation)
            let verdict = s.trustVerdict(summary: Self.summary(record, dcap: s.dcapVerification), audit: (.reviewed, nil),
                                         providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
            #expect(s.sendPolicy == .block && verdict.heroTitle == "sending blocked")
            #expect(verdict.heroSubtitle == "nothing is sent yet. \(SNPReason.amdUnreachable)")
        }
    }

    /// Every entry verified under AMD's root: the send goes out sealed.
    @Test(arguments: DSV41Captures.sevSNP)
    func everyEntryVerifiedUnderAMDsRootAllows(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c, verdicts: Array(repeating: .verified(Self.launch), count: 4))
            #expect(s.attestation?.snpUnproven == false && s.attestation?.candidatesBroken == false)
            #expect(s.e2eeDegradedReason == nil)
            #expect(s.sendPolicy == .allow)
        }
    }

    /// The model key's own leg under AMD's root: bound only when verified, unproven (never "bound") otherwise.
    @Test func theModelKeyIsBoundOnlyByAVerifiedAMDReport() throws {
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        var record = AttestationRecord.preview
        record.modelQuoteVerification = nil
        record.snpModelLeg = try #require(SNPLeg(report: c.list[0], prefix: c.key, nonceHex: c.nonce))
        #expect(record.modelLegVerified == false && record.e2eeKeyBoundToModelTEE == nil && record.snpHardBlock, "no verdict is not verified")
        record.snp.model = .amdUnreachable("x")
        #expect(record.modelLegVerified == false && record.e2eeKeyBoundToModelTEE == nil && !record.snpHardBlock && record.amdUnreached)
        record.snp.model = .evidence(.keyServicePartlyNamed)
        #expect(record.modelLegVerified == false && record.e2eeKeyBoundToModelTEE == nil && record.snpHardBlock)
        record.snp.model = .verified(Self.launch)
        #expect(record.modelLegVerified == true && record.e2eeKeyBoundToModelTEE == true && !record.snpUnproven)
        // A TDX record never reads these.
        #expect(AttestationRecord.preview.snpVerdicts.isEmpty && !AttestationRecord.preview.snpUnproven)
    }

    /// Header and step agree: the key step repeats the header's AMD line instead of "the key wasn't available".
    @Test func theKeyStepRepeatsTheHeadersLine() throws {
        for line in [SNPReason.tcbNotJudged, SNPReason.amdUnreachable, SNPReason.failed] {
            let step = try #require(TrustVerdict.make(.init(attestationState: .degraded, modelName: "DeepSeek-V4.1-Flash-1214",
                                                            amdKeyLine: line)).everydayClaims.first { $0.id == "sealed" })
            #expect(step.detail == "\(line) nothing was sealed to it.")
            #expect(step.title == "couldn't lock this chat")
        }
    }

    /// Evidence about another leg keeps its own line, and a list with any Intel quote keeps the old line.
    @Test func otherEvidenceKeepsItsOwnLine() throws {
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let gateway = Self.session(c, verdicts: Array(repeating: .tcbNotJudged, count: 4))
            gateway.dcapVerification?.gateway = .failed("signature invalid")
            #expect(gateway.e2eeDegradedReason == "the hardware quote failed Intel DCAP verification.")

            let mixed = ModelCandidatesGateTests.session(ModelCandidatesGateTests.listed([.clean, .mismatch(.quoteInvalid)]))
            #expect(mixed.e2eeDegradedReason == "an enclave near.ai lists for this model failed verification.")
        }
    }

    /// An entry with no Intel quote and an attestation teemoon can't read keeps the 2026-12-17 line: nothing was checked.
    @Test func anUnreadableAttestationKeepsTheNoQuoteLine() throws {
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        var root = try #require(try JSONSerialization.jsonObject(with: c.body) as? [String: Any])
        root["model_attestations"] = c.list.map { entry -> [String: Any] in
            var entry = entry
            entry["dstack_attestation"] = "00ff"
            return entry
        }
        let listed = try #require(ModelCandidates.enclaves(body: try JSONSerialization.data(withJSONObject: root), nonce: c.nonce, sealedKey: c.key))
        #expect(listed.enclaves.allSatisfy { $0.noIntelQuote && $0.snpLeg == nil && $0.result == .mismatch(.quoteInvalid) })
        NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = ModelCandidatesGateTests.session(listed)
            s.dcapVerification?.listed = Array(repeating: Self.dcapNoQuote, count: 4)
            #expect(s.sendPolicy == .block)
            #expect(s.e2eeDegradedReason == Self.noQuoteLine)
        }
    }

    /// The expert row sat on "checking the model quote…" for good: a key with no quote is settled, not pending.
    @Test func aKeyWithNoQuoteIsSettledNotPending() {
        func summary(_ record: AttestationRecord) -> AttestationSummary {
            AttestationSummary(attestation: record, state: .degraded, timedOut: false, provider: nil,
                               lastRequestUsedE2EE: nil, lastE2EEFailReason: nil, verifiedResponseCount: 0,
                               mismatchedResponseCount: 0, attestationFetchFailed: false, nrasVerification: nil)
        }
        var record = AttestationRecord.preview
        #expect(!summary(record).modelKeyHasNoQuote)
        record.modelQuoteVerification = nil
        #expect(summary(record).e2eeKeyBound == nil)
        #expect(summary(record).modelKeyHasNoQuote)
    }

    /// The phone's everyday step said the key "wasn't available" under a header that said an enclave failed: the key
    /// came, its quote didn't. With no key at all the old line stays.
    @Test func theEverydayStepDoesNotSayTheKeyWasUnavailable() throws {
        func sealed(noQuote: Bool) throws -> TrustClaim {
            try #require(TrustVerdict.make(.init(attestationState: .degraded, modelName: "DeepSeek-V4.1-Flash-1214-abliterated",
                                                 modelKeyHasNoQuote: noQuote)).everydayClaims.first { $0.id == "sealed" })
        }
        #expect(try sealed(noQuote: true).detail == "near.ai sent no Intel TDX quote for DeepSeek-V4.1-Flash-1214-abliterated's key, so teemoon couldn't check the hardware holding it. nothing was sealed to it.")
        #expect(try sealed(noQuote: true).title == "couldn't lock this chat")
        #expect(try sealed(noQuote: false).detail == "DeepSeek-V4.1-Flash-1214-abliterated's key wasn't available, so nothing was sealed to it.")
    }

    @Test func theTDXControlStillPasses() throws {
        let c = try DSV41Captures.load(DSV41Captures.tdxControl)
        #expect(c.list.count == 3)
        for entry in c.list {
            #expect(ModelCandidates.check(entry, sealedKey: c.key, nonceHex: c.nonce) == .clean)
        }
        let listed = try #require(ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key))
        #expect(listed.enclaves.allSatisfy { $0.result == .clean && !$0.noIntelQuote && $0.snpLeg == nil })
        #expect(Set(listed.enclaves.map(\.instanceID)).count == 3)
    }

    // Approved wording (the maintainer, 2026-12-17), byte for byte. The same lines are in
    // conformance/sendgate.json (`snp.reasons`) for Android.
    static let differentKeyServices = "near.ai's enclaves for this model name different key services for the same key."
    static let keyServicesDisagree = "near.ai's hardware reports don't agree on which key service gave this enclave its key."

    /// What a list whose AMD entries all carry `evidence` shows: the header's reason and the expert row's detail.
    static func lines(for evidence: SNPEnclavePolicy.Evidence) throws -> (header: String?, expert: String) {
        let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
        return try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let s = Self.session(c, verdicts: Array(repeating: .evidence(evidence), count: 4))
            #expect(s.degradeIsHardFailure && s.sendPolicy == .block, "\(evidence)")
            let summary = Self.summary(try #require(s.attestation), dcap: s.dcapVerification)
            #expect(summary.amdState == .stuck)
            return (s.e2eeDegradedReason, summary.amdDetail)
        }
    }

    /// Two key-service ids on one list keep 0.9.7's "different key services" line.
    @Test func twoKeyServiceNamesShowTheDifferentKeyServicesLine() throws {
        let shown = try Self.lines(for: .keyServiceDiffers)
        #expect(shown.header == Self.differentKeyServices && shown.expert == Self.differentKeyServices)
    }

    /// near.ai's AMD reports name the key service on some entries only: the disagreement line, not "different key services".
    @Test func aKeyServiceNamedOnSomeReportsOnlyShowsTheDisagreementLine() throws {
        let shown = try Self.lines(for: .keyServicePartlyNamed)
        #expect(shown.header == Self.keyServicesDisagree && shown.expert == Self.keyServicesDisagree)
    }

    /// AMD reports beside Intel entries: nothing shows the two name the same key service, so the disagreement line.
    @Test func amdReportsBesideIntelEntriesShowTheDisagreementLine() throws {
        let shown = try Self.lines(for: .keyServiceNotComparable)
        #expect(shown.header == Self.keyServicesDisagree && shown.expert == Self.keyServicesDisagree)
    }

    /// The rest of the AMD lines, approved (2026-12-26), byte for byte.
    @Test func theApprovedAMDLinesAreVerbatim() {
        #expect(SNPReason.reportTitle == "amd hardware report")
        #expect(SNPReason.verifiedDetail == "AMD's root key verified this report: a genuine AMD chip, with firmware at or above teemoon's minimum.")
        #expect(SNPReason.checking == "checking the AMD hardware report…")
        #expect(KeyCustodyCopy.keyInQuoteTitle(amd: true) == "key in AMD's hardware report")
        #expect(SNPReason.keyBoundChecking == "checking the model's AMD hardware report…")
        #expect(SNPReason.tlsReportFailed == "AMD hardware report failed verification")
        #expect(SNPReason.amdUnreachable == "teemoon couldn't reach AMD to check the hardware.")
        #expect(SNPReason.failed == "AMD's hardware report failed teemoon's check.")
        #expect(SNPReason.tcbNotJudged == "this model runs on an AMD processor teemoon has no minimum firmware level for.")
        #expect(SNPApprovedCopy.keyServiceLimit == "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this enclave its key.")
    }

    /// The probe's AMD failure is shown on the TLS row and run step: the approved name, never "amd sev-snp".
    @Test func theProbesAMDFailureUsesTheApprovedName() {
        let shown = TLSAttestationVerifier.withSNPCheck(.evidence(.tcbBelowFloor)).reason ?? ""
        #expect(shown == "\(SNPReason.tlsReportFailed) (\(SNPReason.failed))")
        #expect(!shown.lowercased().contains("sev-snp"))
    }

    /// Whose hardware the trust lines name follows the evidence (the maintainer, 2026-12-17): a model whose evidence
    /// is Intel's only reads as it did before AMD was added.
    @Test func anIntelOnlyModelNamesNoAMD() throws {
        let c = try DSV41Captures.load(DSV41Captures.tdxControl)
        let s = Self.session(c)
        let summary = Self.summary(try #require(s.attestation), dcap: s.dcapVerification)
        #expect(summary.amdState == nil && !summary.modelLegIsAMD)
        #expect(summary.hardwareRootOwners == "Intel's and NVIDIA's")
        #expect(summary.hardwareVouchers == "Intel and NVIDIA")
        #expect(summary.keyBoundTitle == "key in the TDX quote")
        #expect(summary.keyBoundPendingDetail == "checking the model quote…")
        let line = try #require(summary.pillars.first { $0.id == "hardware" }).summaryLine
        #expect(line.contains("Intel") && !line.contains("AMD"), "\(line)")
    }

    /// A model whose evidence includes an AMD report names AMD in every such line.
    @Test(arguments: DSV41Captures.sevSNP)
    func anAMDModelNamesAMD(_ name: String) throws {
        let c = try DSV41Captures.load(name)
        for verdict in [SNPVerification.verified(Self.launch), .amdUnreachable("x"), .evidence(.tcbBelowFloor)] {
            let s = Self.session(c, verdicts: Array(repeating: verdict, count: 4))
            let summary = Self.summary(try #require(s.attestation), dcap: s.dcapVerification)
            #expect(summary.amdState != nil)
            #expect(summary.hardwareRootOwners == "Intel's, AMD's and NVIDIA's")
            #expect(summary.hardwareVouchers == "Intel, AMD and NVIDIA")
            let line = try #require(summary.pillars.first { $0.id == "hardware" }).summaryLine
            #expect(line.contains("AMD") || line == "The hardware evidence could not be fully verified.", "\(line)")
        }
        // The model key's own leg under AMD's root: the hero names the amd hardware report, pending and bound alike.
        var record = AttestationRecord.preview
        record.modelQuoteVerification = nil
        record.snpModelLeg = try #require(SNPLeg(report: c.list[0], prefix: c.key, nonceHex: c.nonce))
        let summary = Self.summary(record, dcap: nil)
        #expect(summary.modelLegIsAMD && summary.amdState != nil)
        #expect(summary.keyBoundTitle == KeyCustodyCopy.keyInQuoteTitle(amd: true))
        #expect(summary.keyBoundPendingDetail == SNPReason.keyBoundChecking)
    }
}
