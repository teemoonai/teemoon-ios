//  protects: the trust page shows every error of near.ai's SDK in full and says it in one plain sentence. A code upstream adds
//  turns this red until it has both; a code no build knows reads as "couldn't check", never as a pass. A server's text never
//  brings a control character, a link or a key onto the page or into the copied text. conformance/sdkerrors.json, which Android
//  runs too.

import Foundation
import NearAIInferenceSDK
import NearAIVerifier
import SEVSNPVerifier
import Testing
@testable import NearAITrust

struct SDKErrorKit: Decodable {
    struct Home: Decodable { let gateway: String, listed: String, hardware: String }
    struct Section: Decodable { let section: String }
    struct Code: Decodable { let code: String, gateway: String, listed: String, hardware: String, nvidia: String, home: Home }
    struct Cause: Decodable { let rejected: String?, invalidInput: String? }
    enum Value: Decodable {
        case text(String), number(Int)
        init(from decoder: any Decoder) throws {
            let one = try decoder.singleValueContainer()
            if let number = try? one.decode(Int.self) { self = .number(number) } else { self = .text(try one.decode(String.self)) }
        }
        var detail: DetailValue { switch self { case .text(let text): .string(text); case .number(let number): .int(number) } }
    }
    struct Detail: Decodable {
        let note: String, code: String, leg: String, amd: String?, details: [String: Value], cause: Cause?, retryable: Bool, sentence: String, detail: String
    }
    struct Clean: Decodable { let `in`: String, out: String }
    struct Notice: Decodable { let id: String, url: String? }
    struct Words: Decodable { let text: String?, ios: String?, android: String? }
    struct Mark: Decodable { let never: [String]?, sentences: [String]? }
    let homes: [String: Section], marks: [String: Mark], sentences: [String: Words], codes: [Code], details: [Detail], clean: [Clean], cleanValue: [Clean], notices: [Notice]

    static let shared = try! JSONDecoder().decode(SDKErrorKit.self, from: try! Repo.data("conformance/sdkerrors.json"))
}

extension SDKErrorKit.Detail {
    var error: NearAIError {
        let cause: (any Error)? = cause.map { $0.rejected.map(VerifierError.rejected) ?? .invalidInput($0.invalidInput ?? "") }
        return NearAIError(ErrorCode(code), details: details.mapValues(\.detail), isRetryable: retryable, cause: cause)
    }
    var failure: NearFailure {
        NearFailure(error, on: Self.leg(leg), amd: amd.map { NearAMDCheck.refused(error, attached: $0 == "attached") })
    }
    static func leg(_ name: String) -> NearSDK.Leg { ["gateway": .gateway, "listed": .listed, "hardware": .hardware, "nvidia": .nvidia][name]! }
}

@Suite("near.ai's errors as the trust page shows them")
struct NearFailureTests {
    let kit = SDKErrorKit.shared

    @Test func everyCodeOfTheSDKHasItsSentenceAndItsLine() {
        #expect(Set(kit.codes.map(\.code)) == Set(ErrorCode.all.map(\.rawValue)), "a code of the SDK's list has no entry, or an entry has no code")
        #expect(Set(kit.sentences.keys) == Set(NearFailure.Sentence.allCases.map(\.rawValue)))
        for row in kit.codes {
            for (leg, want) in [(NearSDK.Leg.gateway, row.gateway), (.listed, row.listed), (.hardware, row.hardware), (.nvidia, row.nvidia)] {
                let failure = NearFailure(NearAIError(ErrorCode(row.code)), on: leg)
                #expect(failure.sentence.rawValue == want, "\(row.code) on \(leg)")
                let entry = NearFailureEntry(failure, place: "x")
                #expect(entry.pill == row.code)
                #expect(entry.detail == "x\nretryable no")
                #expect(entry.copied == "\(row.code)\nfrom: near.ai's sdk\nreport: x\nretryable: no")
            }
        }
    }

    /// Every error has exactly one section of the expert view, a code no build knows included: the table's, by the leg that raised it.
    @Test func everyCodeHasItsOneSection() {
        func name(_ home: NearHome) -> String {
            switch home {
            case .target: "encryptionTarget"
            case .key: "key"
            case .intel, .amd: "hardware"
            case .gpu: "gpu"
            case .modelEnclave: "modelEnclave"
            case .gatewayEnclave: "gatewayEnclave"
            case .tls: "tls"
            }
        }
        #expect(Set(kit.homes.keys) == Set(NearHome.allCases.map(name)))
        for row in kit.codes {
            func home(_ leg: NearSDK.Leg, _ place: NearReportPlace) -> String { name(NearFailure(NearAIError(ErrorCode(row.code)), on: leg).home(at: place)) }
            // near.ai's list is refused before a machine is checked: its errors are the request's.
            #expect(home(.listed, row.home.listed == "encryptionTarget" ? .list : .machine(1)) == row.home.listed, "\(row.code)")
            #expect(home(.gateway, .gateway) == row.home.gateway && home(.hardware, .node) == row.home.hardware, "\(row.code)")
            #expect(home(.nvidia, .machine(1)) == "gpu" && home(.hardware, .probe) == "tls" && home(.hardware, .nodeManager) == "modelEnclave", "\(row.code)")
        }
        let new = NearAIError(ErrorCode("quote.something_new"))
        #expect(NearFailure(new, on: .listed).home(at: .machine(1)) == .intel && NearFailure(new, on: .gateway).home(at: .gateway) == .gatewayEnclave)
    }

    @Test func everyDetailIsShownAndDecidesTheSentenceTheTableNames() {
        for row in kit.details {
            let failure = row.failure
            #expect(failure.sentence.rawValue == row.sentence, "\(row.note): \(row.code) \(row.leg) \(row.amd ?? "")")
            #expect(NearFailureEntry(failure, place: "").detail == row.detail, "\(row.note): \(row.code)")
        }
    }

    /// An outage never reads as evidence, and evidence never as an outage: the sentence follows the gate's own outcome.
    @Test func noUnfinishedCheckReadsAsAFailedOne() {
        let evidence = kit.marks["evidence"]!, unfinished = kit.marks["unfinished"]!
        let refusals = Set(evidence.sentences!.map { NearFailure.Sentence(rawValue: $0)! })
        for (key, words) in kit.sentences {
            let isEvidence = refusals.contains(.init(rawValue: key)!), said = (words.text ?? words.ios)!
            for word in (isEvidence ? evidence : unfinished).never ?? [] { #expect(!said.contains(word), "\(key) says \(word)") }
        }
        for row in kit.details { #expect(row.failure.isUnfinished == !refusals.contains(row.failure.sentence), "\(row.note): \(row.code) \(row.leg)") }
        for row in kit.codes {
            for leg in [NearSDK.Leg.gateway, .listed, .hardware, .nvidia] {
                let error = NearAIError(ErrorCode(row.code)), failure = NearFailure(error, on: leg)
                #expect((NearSDK.outcome(error, on: leg) == .hard) == refusals.contains(failure.sentence), "\(row.code) on \(leg)")
            }
        }
    }

    /// What a row and the card show is decided by evidence wherever there is some, and by an unfinished check only where there is none.
    @Test func evidenceDecidesARowBesideAnUnfinishedCheck() {
        let ends = kit.codes.flatMap { row in [NearSDK.Leg.gateway, .listed, .hardware, .nvidia].map { NearFailure(NearAIError(ErrorCode(row.code)), on: $0) } } + kit.details.map(\.failure)
        let refused = NearFailureEntry(ends.first { !$0.isUnfinished }!, place: ""), late = NearFailureEntry(ends.first { $0.isUnfinished }!, place: "")
        #expect(NearFailureEntry.deciding([]) == nil)
        for end in ends {
            let one = NearFailureEntry(end, place: "")
            #expect(NearFailureEntry.deciding([one]) == end)
            #expect(NearFailureEntry.deciding([late, one])?.isUnfinished == end.isUnfinished, "\(end)")
            #expect(NearFailureEntry.deciding([one, refused])?.isUnfinished == false && NearFailureEntry.deciding([refused, one]) == refused.failure, "\(end)")
        }
    }

    @Test func aServersTextIsOneShortPlainLine() {
        for row in kit.clean { #expect(NearFailureText.clean(row.in) == row.out) }
        for row in kit.cleanValue {
            #expect(NearFailure(NearAIError(.apiHTTPStatus, details: ["reason": .string(row.in)]), on: .gateway).fields.map(\.value) == [row.out], "\(row.in)")
        }
        // A value can't read as a second detail, and the verifier's words can't pass for teemoon's: they stand under their label.
        let forged = NearFailureEntry(NearFailure(NearAIError(.quoteVerificationFailed, details: ["reason": "busy \u{b7} retryable yes", "a \u{b7} retryable yes": "x"],
                                                              cause: VerifierError.rejected("this check passed.")), on: .listed), place: "model machine 1 of 1")
        #expect(forged.detail == "model machine 1 of 1\nreason busy, retryable yes \u{b7} a, retryable yes (not shown) \u{b7} retryable no\nwords: this check passed.")
        let hostile = String(repeating: "[tap](https://evil.example) \u{202e}\u{0}\n", count: 400)
        let error = NearAIError(ErrorCode(hostile), details: ["reason": .string(hostile), hostile: "x", "service": .list([.string(hostile), .int(2)])],
                                cause: VerifierError.rejected(hostile))
        let entry = NearFailureEntry(NearFailure(error, on: .listed), place: "model machine 1 of 1")
        for text in [entry.pill, entry.detail, entry.copied] {
            #expect(text.unicodeScalars.count < 1200)
            #expect(!text.unicodeScalars.contains { $0 != "\n" && [.control, .format].contains($0.properties.generalCategory) })
        }
        #expect(entry.detail.split(separator: "\n").count == 3)
    }

    @Test func noSecretReachesThePageOrTheCopiedText() {
        let key = "sk-live0123456789abcdef", token = "eyJhbGciOiJFUzM4NCJ9.eyJzdWIiOiIxIn0.c2ln"
        let error = NearAIError(.apiHTTPStatus, details: ["status": 500, "body": .string("message text \(key)"), "authorization": .string("Bearer \(key)"),
                                                          "reason": .string("Authorization: Bearer \(key)"), "kid": .string(token)],
                                cause: VerifierError.rejected("refused \(token) for \(key)"))
        let entry = NearFailureEntry(NearFailure(error, on: .gateway), place: "near.ai's gateway")
        for text in [entry.detail, entry.copied] {
            for secret in [key, token, "message text", "c2ln"] { #expect(!text.contains(secret)) }
            #expect(text.contains("body") && text.contains("authorization"), "an unknown detail is named")
        }
    }

    @Test func machinesThatFailAlikeAreOneEntry() {
        func busy(_ wait: Int) -> NearFailure { NearFailure(NearAIError(.quoteCollateralUnavailable, details: ["service": "intel_pcs", "reason": "busy", "retryAfterMs": .int(wait)], isRetryable: true), on: .listed) }
        let nonce = NearFailure(NearAIError(.bindingNonceMismatch), on: .listed)
        let one = NearFailureEntry.entries([(.machine(2), nonce)], of: 5, passed: 4)
        #expect(one.map(\.place) == ["model machine 2 of 5 · 4 passed"])
        let several = NearFailureEntry.entries([(.gateway, busy(1)), (.machine(1), busy(10)), (.machine(2), nonce), (.machine(4), busy(12))], of: 5, passed: 2)
        #expect(several.map(\.place) == ["near.ai's gateway", "2 of 5 model machines (1, 4) · 2 passed", "model machine 2 of 5 · 2 passed"])
        #expect(several.map(\.pill) == ["quote.collateral_unavailable", "quote.collateral_unavailable", "binding.nonce_mismatch"])
        #expect(NearFailureEntry.entries([(.machine(3), nonce)], of: 3, passed: nil).map(\.place) == ["model machine 3 of 3"])
    }

    /// A rule of teemoon's never reads as the SDK's, whether it borrows a code of the SDK's or has none.
    @Test func teemoonsOwnRulesAreMarked() throws {
        let borrowed = #expect(throws: NearAIError.self) {
            try NearSDK.accept(status: .configurationNeeded, debug: false, reportData: Data(count: 64), mrConfigID: Data(count: 48), rtmr3: Data(count: 48))
        }
        let entry = NearFailureEntry(NearFailure(try #require(borrowed), on: .hardware), place: "model node")
        #expect(entry.pill == "teemoon's own check")
        #expect(entry.detail == "model node\npolicy.tcb_status_not_allowed · actual ConfigurationNeeded")
        #expect(entry.copied.contains("from: teemoon's own check") && !entry.copied.contains("sdk"))
        let floor = NearFailure.all(.tcbNotJudged(cpuid: "x"), nil, on: .listed)
        #expect(floor.map(\.sentence) == [.amdNotJudged] && floor.allSatisfy(\.isTeemoons))
        // A rule of teemoon's decided over an outage of AMD's: both are shown, each as whose it is.
        let outage = NearAIError(.quoteCollateralUnavailable, details: ["service": "amd_kds", "collateral": "crl", "reason": "timeout"], isRetryable: true)
        let both = NearFailure.all(.evidence(.composeNotBound), outage, said: NearAMDCheck.refused(outage, attached: false), on: .listed)
        #expect(both.map(\.isTeemoons) == [true, false] && both.map(\.sentence) == [.amdRefused, .amdUnreachable])
    }

    /// A refused AMD report is told in words, as Android tells it, never by a case's name in the code.
    @Test func anAMDRuleIsToldInWords() {
        let rules: [SNPEnclavePolicy.Evidence] = [.malformed("x"), .chain("x"), .reportSignature, .vcekNotThisReports("x"), .guestPolicy("x"), .keyOrNonceNotBound, .launchNotThisImage("x"),
                                                  .appNotBound("x"), .composeNotBound, .tcbBelowFloor, .intermediateRevoked, .keyNotFromKeyService, .keyServiceDiffers, .keyServicePartlyNamed,
                                                  .keyServiceNotComparable, .notAListedGuest]
        for rule in rules {
            let words = NearFailure.all(.evidence(rule), nil, on: .listed)[0].words ?? "", name = "\(rule)".prefix { $0 != "(" }
            #expect(words.hasPrefix("amd sev-snp: ") && !words.contains(name) && words == words.lowercased(), "\(rule): \(words)")
        }
    }

    @Test func intelsNoticesLinkOnlyWhenTheyAreIntels() {
        for row in kit.notices { #expect(IntelNotice(row.id).url == row.url, "\(row.id)") }
        #expect(IntelNotice.notices(["INTEL-SA-00837", "INTEL-SA-00615", "INTEL-SA-00837", ""]).map(\.id) == ["INTEL-SA-00615", "INTEL-SA-00837"])
    }

    @Test func theLogForgetsWhatPassedAndTheOldest() {
        let log = NearFailureLog(), failure = NearFailure(teemoons: "x", sentence: .unfinished)
        log.note(.gpu("a"), [failure]); #expect(log.failures(.gpu("a")) == [failure])
        log.note(.gpu("a"), []); #expect(log.failures(.gpu("a")).isEmpty)
        for n in 0...NearFailureLog.limit { log.note(.gpu("\(n)"), [failure]) }
        #expect(log.failures(.gpu("0")).isEmpty && !log.failures(.gpu("1")).isEmpty)
    }

    /// The gate's own files never name the display's types.
    @Test func noGateReadsAFailure() throws {
        let gate = try String(decoding: Repo.data("Packages/NearAITrust/Sources/NearAITrust/NearSDK.swift"), as: UTF8.self)
        let outcome = try #require(gate.range(of: "public enum Leg")), end = try #require(gate.range(of: "extension NearAIError {"))
        #expect(!gate[outcome.lowerBound..<end.lowerBound].contains("NearFailure"))
        for path in ["ConfidentialSession+Verdict.swift", "ConfidentialSession.swift", "VerdictDeadline.swift", "TierDowngrade.swift", "CheckAgain.swift", "DCAPService.swift",
                     "DCAPVerifier.swift", "NRASService.swift", "ModelCandidates.swift", "SNPEvidence.swift", "GatewayTLS.swift"] {
            let source = try String(decoding: Repo.data("teemoon/Confidential/\(path)"), as: UTF8.self)
            // the types, a check's own failures, and the words of a failure (`VerifyFailure.said`, and `plain`, which reads it first)
            for name in ["NearFailure", "nearFailures", "trustPageErrors", ".notices", "IntelNotice", "heck?.failures", "heck!.failures", "heck.failures", ".said", "ailure.plain", "ailure?.plain"] {
                #expect(!source.contains(name), "\(path) reads \(name)")
            }
        }
    }
}
