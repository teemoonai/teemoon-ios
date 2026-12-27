//
//  SNPEvidenceTests.swift
//  teemoonTests
//
//  protects: near.ai's 1214 enclaves (AMD SEV-SNP, no Intel quote; a test phone, 2026-12-17) are judged by
//  AMD's root, and never read as checked without that verdict. Today each one is genuine hardware running the
//  recorded image and app, keyed by near.ai's key service, whose signed launch does not name that service: it
//  verifies with that limit stated (rule A, the maintainer's call, 2026-12-17). A list whose launches disagree about
//  the key service, name it on some entries only, or mix Intel and AMD entries verifies no AMD entry. AMD's key
//  server not answering is "unreachable", never evidence and never a pass.
//
//  Live captures 2026-12-17: the gateway's `?model=` lists for DeepSeek-V4.1-Flash-1214 and its abliterated twin, the
//  1017-abliterated list (three TDX guests) as the control, and AMD's own certificates and revocation list for the
//  four chips (`amd_turin_collateral_20261217.json`). A launch that names a key service needs a report only AMD can
//  sign: those rows are in Packages/SEVSNPVerifier's KeyServiceTests under a throwaway root.
//
//  What AMD is asked, how often, and what an outage does are the adapter's tests (Packages/NearAITrust NearHardwareTests).
//

import Foundation
import NearAITrust
import SEVSNPVerifier
import Testing
@testable import teemoon

struct SNPCapture {
    let nonce: String
    let list: [[String: Any]]
    var key: Data { get throws { try Data(hexString: try #require(list.first?["signing_public_key"] as? String)) } }

    static let sevSNP = ["nearai_live_dsv41_1214_abliterated_candidates_20261217.json", "nearai_live_dsv41_1214_candidates_20261217.json"]
    static let tdxControl = "nearai_live_dsv41_1017_abliterated_candidates_20261217.json"
    /// Inside AMD's revocation list of that day and the certificates' validity.
    static let now = Date(timeIntervalSince1970: 1_797_465_600)

    init(_ name: String) throws {
        let root = try #require(try JSONSerialization.jsonObject(with: TestFixture.data(name)) as? [String: Any])
        nonce = try #require(root["nonce"] as? String)
        list = try #require((root["report"] as? [String: Any])?["model_attestations"] as? [[String: Any]])
    }

    func legs() throws -> [SNPLeg] {
        let key = try key
        return try list.map { try #require(SNPLeg(report: $0, prefix: key, nonceHex: nonce)) }
    }

    func verdicts(_ amd: CapturedAMD, besideIntelEntries: Bool = false) async throws -> SNPRecordCheck.Verdicts {
        let services = NearServices.asking(amd)
        return await SNPRecordCheck.verdicts(model: nil, node: nil, listed: try legs() + (besideIntelEntries ? [nil] : []),
                                             besideIntelEntries: besideIntelEntries) { await SNPRecordCheck.verdict($0, services: services) }
    }
}

@Suite("AMD SEV-SNP evidence: near.ai's 1214 lists")
struct SNPEvidenceTests {
    @Test(arguments: SNPCapture.sevSNP)
    func everyListedEntryIsAnAMDLegWhoseOwnDocumentsAgree(_ name: String) throws {
        let c = try SNPCapture(name)
        let legs = try c.legs()
        #expect(legs.count == 4)
        for (entry, leg) in zip(c.list, legs) {
            #expect(leg.local == .clean)
            #expect(leg.scope == TrustScope(binding: .notBound, boot: .matches))
            #expect(leg.described.instanceID == (entry["info"] as? [String: Any])?["instance_id"] as? String)
            #expect(leg.described.keyProviderID == nil, "near.ai's launch documents name no key service")
            #expect(SNPLeg.instanceID(inReport: entry) == leg.described.instanceID)
        }
        #expect(Set(legs.map(\.described.instanceID)).count == 4)
    }

    /// The local checks are the ones a TDX entry gets before Intel is asked: key, nonce, and the compose the launch commits to.
    @Test func aLegThatDoesNotBindItsKeyNonceOrComposeFailsBeforeAMDIsAsked() throws {
        let c = try SNPCapture(SNPCapture.sevSNP[0])
        let entry = try #require(c.list.first)
        let key = try c.key
        #expect(SNPLeg(report: entry, prefix: Data(repeating: 7, count: 32), nonceHex: c.nonce)?.local == .mismatch(.keyNotInQuote))
        #expect(SNPLeg(report: entry, prefix: nil, nonceHex: c.nonce)?.local == .mismatch(.keyNotInQuote))
        #expect(SNPLeg(report: entry, prefix: key, nonceHex: String(repeating: "00", count: 32))?.local == .mismatch(.nonce))
        #expect(SNPLeg(report: entry, prefix: key, nonceHex: nil)?.local == .mismatch(.nonce))
        var other = entry
        var info = try #require(other["info"] as? [String: Any]), tcb = try #require(info["tcb_info"] as? [String: Any])
        tcb["app_compose"] = (tcb["app_compose"] as? String ?? "") + " "
        info["tcb_info"] = tcb; other["info"] = info
        let altered = try #require(SNPLeg(report: other, prefix: key, nonceHex: c.nonce))
        #expect(altered.local == .mismatch(.mrConfig))
        #expect(altered.scope.boot == .mismatch(.composeHash))
    }

    /// An Intel quote, when present, is the root: a TDX entry never becomes an AMD leg, whatever else it carries.
    @Test func anEntryWithAnIntelQuoteIsNeverAnAMDLeg() throws {
        let tdx = try SNPCapture(SNPCapture.tdxControl)
        #expect(tdx.list.count == 3)
        let amd = try #require(try SNPCapture(SNPCapture.sevSNP[0]).list.first?["dstack_attestation"] as? String)
        for var entry in tdx.list {
            #expect(SNPLeg(report: entry, prefix: try tdx.key, nonceHex: tdx.nonce) == nil)
            entry["dstack_attestation"] = amd
            #expect(SNPLeg(report: entry, prefix: try tdx.key, nonceHex: tdx.nonce) == nil, "AMD evidence beside a quote changes nothing")
            #expect(SNPLeg.instanceID(inReport: entry) == nil)
        }
        var unreadable = try #require(try SNPCapture(SNPCapture.sevSNP[0]).list.first)
        unreadable["dstack_attestation"] = "00"
        #expect(SNPLeg(report: unreadable, prefix: nil, nonceHex: nil) == nil)
    }

    /// Under AMD's root with AMD's own certificates: genuine hardware, the recorded image, the listed app, and no key
    /// service named in the signed launch. Verified, with that limit on the launch; AMD's pass is never an Intel TCB.
    @Test(arguments: SNPCapture.sevSNP)
    func todaysCapturedFleetVerifiesUnderAMDsRootWithNoKeyServiceNamed(_ name: String) async throws {
        let c = try SNPCapture(name), amd = try CapturedAMD()
        let verdicts = try await c.verdicts(amd)
        #expect(verdicts.model == nil && verdicts.node == nil && verdicts.listed.count == 4)
        for (leg, verdict) in zip(try c.legs(), verdicts.listed) {
            guard case .verified(let launch)? = verdict else { Issue.record("\(String(describing: verdict))"); continue }
            #expect(launch.instanceID == leg.described.instanceID)
            #expect(launch.osImageHash == "c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b")
            #expect(launch.keyService == nil, "the limit rides on the verdict")
            #expect(verdict?.isVerified == true && verdict?.isUnchecked == false)
            #expect(verdict?.reasonLine == nil)
            #expect(verdict?.measuredOSImageHash == launch.osImageHash)
            #expect(verdict?.asDCAP == .verifiedByAMD, "AMD's pass never carries an Intel TCB status")
        }
    }

    /// The same four genuine guests on a list that also carries an Intel entry: nothing shows the two roots' key
    /// service names are the same thing, so no AMD entry is verified and the line is the list's.
    @Test func amdEntriesOnAListWithIntelEntriesVerifyNone() async throws {
        let c = try SNPCapture(SNPCapture.sevSNP[0])
        let verdicts = try await c.verdicts(try CapturedAMD(), besideIntelEntries: true)
        #expect(verdicts.listed == Array(repeating: .evidence(.keyServiceNotComparable), count: 4) + [nil])
        #expect(verdicts.listed[0]?.reasonLine == SNPReason.keyServicesDisagree)
        #expect(verdicts.listed[0]?.measuredOSImageHash == nil)
    }

    /// The list rule's two other failures, over what `evaluate` answered: a name on some entries only, and two names.
    /// Every AMD entry loses its pass and a leg beside them is no listed guest. Two names read the list's line; a name on
    /// some entries only, or AMD beside Intel, read the disagreement line.
    @Test func aPartlyNamedOrSplitListVerifiesNoAMDEntryOrLeg() async throws {
        let c = try SNPCapture(SNPCapture.sevSNP[0])
        let services = NearServices.asking(try CapturedAMD())
        var raw: [SNPEnclavePolicy.Verdict] = []
        for leg in try c.legs() { raw.append(await SNPRecordCheck.verdict(leg, services: services)) }
        #expect(raw.count == 4 && raw.allSatisfy { $0.isVerified })
        let whole = SNPRecordCheck.judge(model: raw[1], node: nil, listed: raw)
        #expect(whole.listed.allSatisfy { $0?.isVerified == true } && whole.model?.isVerified == true)
        #expect(SNPVerification.evidence(.keyServiceDiffers).reasonLine == ListedEnclaveReason.otherKeyService)
        #expect(SNPVerification.evidence(.keyServicePartlyNamed).reasonLine == SNPReason.keyServicesDisagree)
        #expect(SNPVerification.evidence(.keyServiceNotComparable).reasonLine == SNPReason.keyServicesDisagree)
        for evidence in [SNPEnclavePolicy.Evidence.keyServicePartlyNamed, .keyServiceDiffers, .keyServiceNotComparable] {
            guard case .failed = SNPVerification.evidence(evidence).asDCAP else { Issue.record("\(evidence) must fill the slot as a failure"); continue }
        }
        let beside = SNPRecordCheck.judge(model: raw[1], node: nil, listed: raw + [nil], besideIntelEntries: true)
        #expect(beside.model == .evidence(.notAListedGuest), "a leg is worth no more than its listed guest")
    }

    /// Down is "couldn't reach"; 429 is "busy". Both hold the send.
    @Test func amdUnreachableOrThrottledWithNothingCachedIsUnreachedNeverEvidenceNeverAPass() async throws {
        let c = try SNPCapture(SNPCapture.sevSNP[0])
        for (mode, line) in [(CapturedAMD.Mode.down, SNPReason.amdUnreachable), (.throttled, SNPDraftCopy.amdBusy)] {
            let verdicts = try await c.verdicts(try CapturedAMD(mode))
            for verdict in verdicts.listed {
                switch (mode, verdict) {
                case (.down, .amdUnreachable?), (.throttled, .amdBusy?): break
                default: Issue.record("\(mode): \(String(describing: verdict))"); continue
                }
                #expect(verdict?.isUnchecked == true && verdict?.isVerified == false)
                #expect(verdict?.reasonLine == line)
                #expect(verdict?.measuredOSImageHash == nil)
                guard case .unchecked? = verdict?.asDCAP else { Issue.record("an outage must never fill the slot as a failure"); continue }
            }
        }
    }

    /// Positions hold: a TDX entry between AMD ones keeps no AMD verdict, and each AMD entry keeps its own.
    @Test func aMixedListKeepsEachVerdictInItsPlace() {
        let verdicts = SNPRecordCheck.judge(model: .couldntCheck("x"), node: nil,
                                            listed: [.evidence(.reportSignature), nil, .tcbNotJudged(cpuid: "00b00f21"), .couldntCheck("y")])
        #expect(verdicts.listed == [.evidence(.reportSignature), nil, .tcbNotJudged, .amdUnreachable("y")])
        #expect(verdicts.model == .amdUnreachable("x") && verdicts.node == nil)
        #expect(SNPVerification.evidence(.notAListedGuest).reasonLine == ReadEnclaveReason.notListed)
        #expect(SNPVerification.evidence(.keyNotFromKeyService).reasonLine == SNPReason.failed)
        #expect(SNPVerification.evidence(.tcbBelowFloor).reasonLine == SNPReason.failed)
        #expect(SNPVerification.tcbNotJudged.reasonLine == SNPReason.tcbNotJudged)
    }
}
