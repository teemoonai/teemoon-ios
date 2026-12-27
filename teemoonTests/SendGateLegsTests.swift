//
//  SendGateLegsTests.swift
//  teemoonTests
//
//  protects: both apps answer a check that could not be made alike. conformance/sendgate-legs.json has each leg times each way it can
//  end, on a first check and a later one; every row's SDK error goes through the app's own mapping, and the gate is asked. Android runs
//  the same rows.
//

import Foundation
@testable import NearAIInferenceSDK
@testable import NearAITrust
import Testing
@testable import teemoon

@MainActor
@Suite("Send gate: every leg, every way it can end", .enabled(if: TestFixture.sourceTreeAvailable()))
struct SendGateLegsTests {
    struct Row: Decodable {
        struct Failure: Decodable { let code: String, details: [String: Detail] }
        struct Detail: Decodable {
            let value: DetailValue
            init(from decoder: any Decoder) throws {
                let one = try decoder.singleValueContainer()
                if let number = try? one.decode(Int.self) { value = .int(number) } else { value = .string(try one.decode(String.self)) }
            }
        }
        let leg: String, outcome: String, check: String, error: Failure?, kept: Bool, gate: String, offersSend: Bool, evidence: Bool
        /// nil: the check itself passed, with a kept copy or without.
        var failure: NearAIError? { kept ? nil : error.map { NearAIError(ErrorCode($0.code), details: $0.details.mapValues(\.value)) } }
    }

    /// The table's rows, each with the session it stands for. "amd" first: it brings a record of its own.
    private func session(_ rows: Row...) async throws -> ConfidentialSession {
        let s: ConfidentialSession
        if let amd = rows.first(where: { $0.leg == "amd" }) {
            let c = try DSV41Captures.load(DSV41Captures.sevSNP[0]), passed = SNPVerification.verified(NoIntelQuoteEnclaveTests.launch)
            let verdict = amd.failure.map { SNPVerification(NearAMDCheck.refused($0, attached: false)) } ?? passed
            s = NoIntelQuoteEnclaveTests.session(c, verdicts: [verdict] + Array(repeating: passed, count: c.list.count - 1))
        } else { s = SendGateRuleTests().session([:]) }
        for row in rows where row.leg != "amd" { try await put(row, in: s) }
        return s
    }

    private func put(_ row: Row, in s: ConfidentialSession) async throws { try await put(row.leg, row.failure, in: s) }

    private func put(_ leg: String, _ failure: NearAIError?, in s: ConfidentialSession) async throws {
        let good = SendGateRuleTests.upToDate
        func quote(_ leg: NearSDK.Leg) -> DCAPVerification { failure.map { DCAPVerification(NearReports.failed($0, on: leg), quoteHex: "") } ?? good }
        // A quote checked by itself, as `NearServices.quote` answers.
        let alone = failure.map { DCAPVerification(.refused($0, on: .hardware), quoteHex: "") } ?? good
        func manager() async throws -> TrustScope {
            let c = try LiveCandidates.load(), entry = c.list[0]
            return try #require(await TrustScope.checkBound(reportJSON: try JSONSerialization.data(withJSONObject: entry), nodeQuoteHex: entry["intel_quote"] as? String,
                                                            nonceHex: c.nonce, dcap: { _ in alone }, nodeDCAP: good))
        }
        switch leg {
        case "gateway quote": s.dcapVerification?.gateway = quote(.gateway)
        case "listed quote": s.dcapVerification?.listed = [good, quote(.listed)]
        case "model host's quote": s.dcapVerification?.gpu = alone
        case "compose manager's quote": s.trustScope = try await manager()
        case "tls probe": s.tlsAttestation = TLSAttestationVerifier.withQuoteCheck(.verified, dcap: alone)
        case "nvidia": s.gpuAttestation = NRASVerification(failure.map(NearGPUVerdict.refused) ?? .verified)
        case "every intel quote":
            s.dcapVerification = RecordDCAPVerification(gateway: quote(.gateway), model: quote(.listed), gpu: alone, listed: [quote(.listed), quote(.listed)])
            s.trustScope = try await manager()
            s.tlsAttestation = TLSAttestationVerifier.withQuoteCheck(.verified, dcap: alone)
        default: Issue.record("unknown leg \(leg)")
        }
    }

    struct File: Decodable {
        struct Pair: Decodable { let refused: String, other: String, outcome: String }
        let rows: [Row], together: [Pair]
    }
    private static func table() throws -> File { try JSONDecoder().decode(File.self, from: TestFixture.conformance("sendgate-legs.json")) }

    /// protects: one check refused while another couldn't finish (2026-12-24: the model host's certificate failed and AMD was busy). The block, the
    /// title, the question and the trust page all name the refusal, never the busy service.
    @Test func aRefusalBesideAnUnfinishedCheckIsNamed() async throws {
        let table = try Self.table()
        #expect(table.together.count == 108)
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for pair in table.together {
                let name = "\(pair.refused) refused, \(pair.other) \(pair.outcome)"
                let refused = try #require(table.rows.first { $0.leg == pair.refused && $0.outcome == "refused" && $0.check == "first" })
                let other = try #require(table.rows.first { $0.leg == pair.other && $0.outcome == pair.outcome && $0.check == "first" })
                let alone = try await session(refused), s = try await session(refused, other)
                #expect(s.sendPolicy == .block && s.degradeIsHardFailure && s.blockFraming == .failed, "\(name)")
                let cause = try #require(s.verifyFailure, "\(name)")
                #expect(cause.kind != .checkUnfinished && cause == alone.verifyFailure, "\(name): \(cause)")
                let ask = ChatViewModel().e2eeAsk(session: s)
                #expect(!ask.offersSend && ask.title.contains("check failed") && ask.message.hasPrefix(cause.line), "\(name): \(ask)")
                #expect(TrustVerdict.chipCaption(mode: .hardBlock, state: s.attestationState, blockFraming: s.blockFraming) == ask.title, "\(name)")
                let hero = s.trustVerdict(summary: TrustHero.summary(s, provider: nil, timedOut: false), audit: (nil, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
                #expect(hero.heroSubtitle == "sending is blocked. \(s.shownFailure?.plain ?? "?")", "\(name): \(hero.heroSubtitle)")
            }
        }
    }

    @Test func everyRowGivesItsGate() async throws {
        let rows = try Self.table().rows
        #expect(rows.count == 80)
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for row in rows {
                let s = try await session(row), name = "\(row.leg), \(row.outcome), \(row.check)"
                let gate = switch s.sendPolicy { case .allow: "allow"; case .confirm: "confirm"; case .block: "block" }
                #expect(gate == row.gate, "\(name): \(gate)")
                #expect(s.degradeIsHardFailure == row.evidence, "\(name): evidence \(s.degradeIsHardFailure)")
                // What a held message is told when its own wait ends here: "verification failed" only with evidence (2026-12-24).
                let refusal = ChatViewModel.postPrepareRefusal(policy: s.sendPolicy, acceptedDegrade: false, verdictsPending: false, framing: s.blockFraming)
                #expect((refusal?.contains("verification failed") ?? false) == row.evidence, "\(name): \(refusal ?? "sent")")
                #expect((refusal == nil) == (gate == "allow"), "\(name)")
                guard gate != "allow" else { continue }
                #expect(ChatViewModel().e2eeAsk(session: s).offersSend == row.offersSend, "\(name): \(ChatViewModel().e2eeAsk(session: s).choices.map(\.label))")
            }
        }
    }

    /// protects: the page says "sending blocked" wherever the gate offers no way to send, and "sending paused" only where it does: every row of the
    /// shared table.
    @Test func theTitleSaysWhatTheGateDoes() async throws {
        let lead = try JSONDecoder().decode(Kit.self, from: TestFixture.conformance("sdkerrors.json")).everyday.lead
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for row in try Self.table().rows where row.gate != "allow" {
                let s = try await session(row), name = "\(row.leg), \(row.outcome), \(row.check)"
                let verdict = s.trustVerdict(summary: TrustHero.summary(s, provider: nil, timedOut: false), audit: (nil, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
                #expect(verdict.heroTitle == (row.offersSend ? "sending paused" : "sending blocked"), "\(name): \(verdict.heroTitle)")
                #expect(verdict.heroSubtitle.hasPrefix(row.evidence ? lead.blocked : row.offersSend ? lead.confirm : lead.unfinished), "\(name): \(verdict.heroSubtitle)")
            }
        }
    }

    private struct Kit: Decodable {
        struct Mark: Decodable { let never: [String]?, report: [String], sentences: [String]?, reportSays: String? }
        struct Everyday: Decodable {
            struct Lead: Decodable { let blocked: String, unfinished: String, confirm: String }
            let stepTitle: String, refused: String, quoteTitle: String, keyTitle: String, notFoundTitle: String, whoTitle: String, lead: Lead
        }
        struct Depends: Decodable { let waits: String, failed: String, unfinished: String }
        /// The proven key's line while another check holds the send. `probe` alone has other fields.
        struct Holds: Decodable { let failed: String?, unfinished: String?, asks: String?, quote: String?, other: String? }
        struct Home: Decodable { let gateway: String, listed: String, hardware: String }
        struct Code: Decodable { let code: String, gateway: String, listed: String, hardware: String, nvidia: String, home: Home }
        struct Quotes: Decodable {
            struct Unproven: Decodable { let never: [String], report: [String], reportSays: String }
            let unproven: Unproven, held: String, bootLog: String
        }
        let marks: [String: Mark], everyday: Everyday, codes: [Code], quotes: Quotes, depends: [String: Depends], holds: [String: Holds], keyStands: [String]
    }

    /// A session whose every check passed but one, whose error is where a fetch leaves it: on the record, or in the log the page reads. So the
    /// page is built by `TrustPageErrors.init`, never by hand.
    private func ended(_ leg: String, _ error: NearAIError, _ n: Int) async throws -> ConfidentialSession {
        let s = NoVerifiedClaimTests.healthy(), log = NearAI.services.failures, own = Data("evidence \(n)".utf8)
        var record = try #require(s.attestation)
        func second(_ change: (inout ModelCandidates.Enclave) -> Void) throws {
            let listed = try #require(record.modelCandidates)
            var enclaves = listed.enclaves
            change(&enclaves[1])
            record.modelCandidates = ModelCandidates.Listed(enclaves: enclaves, nonce: listed.nonce)
        }
        let alone = [NearFailure(error, on: .hardware)]
        switch leg {
        case "gateway quote": record.gatewayCheck = NearReports.failed(error, on: .gateway)
        case "listed quote": try second {
            let check = NearReports.failed(error, on: .listed)
            $0.check = check
            // As `ModelCandidates.enclaves` leaves the entry whose key, files or boot log was refused.
            let refused: [NearReportCheck.Why: ModelCandidates.Mismatch] = [.key: .keyNotInQuote, .compose: .mrConfig, .bootLog: .bootLog]
            if let mismatch = check.why.flatMap({ refused[$0] }) { $0.result = .mismatch(mismatch) }
        }
        case "model host's quote":
            record.gpuIntelQuote = own.hexString
            log.note(.evidence(own), alone)
        case "compose manager's quote":
            let reportJSON = try #require(record.gpuNodeReportJSON)
            var report = try #require(JSONSerialization.jsonObject(with: reportJSON) as? [String: Any])
            report["compose_manager_attestation"] = ["quote": own.hexString]
            record.gpuNodeReportJSON = try JSONSerialization.data(withJSONObject: report)
            log.note(.evidence(own), alone)
        case "tls probe":
            record.gpuNodeHost = "node-\(n).example"
            log.note(.probe("node-\(n).example"), alone)
        case "nvidia":
            try second { $0.nvidiaPayload = "{\"n\":\(n)}" }
            log.note(.gpu("{\"n\":\(n)}"), [NearFailure(error, on: .nvidia)])
        default: Issue.record("unknown leg \(leg)")
        }
        s.attestation = record
        try await put(leg, error, in: s)
        return s
    }

    /// protects: every error of near.ai's SDK shows exactly once in the expert view, in the section whose check raised it, and never in
    /// none; and a check that couldn't finish never looks or reads like one that failed, nor one that failed like one that wasn't made:
    /// for every code, on the shield, the steps, the sections, every enclave's card, the everyday view and the copied report.
    /// conformance/sdkerrors.json (`homes`, `marks`) has the rule; Android runs the same rows, its details too. The page alone: the gate's
    /// answers are the rows above.
    @Test func everyCodeIsInItsOneSectionAndLooksLikeWhatItIs() async throws {
        let kit = try JSONDecoder().decode(Kit.self, from: TestFixture.conformance("sdkerrors.json"))
        let evidence = try #require(kit.marks["evidence"]), unfinished = try #require(kit.marks["unfinished"]), dependent = try #require(kit.marks["dependent"])
        let refusals = Set(try #require(evidence.sentences)), notConfirmed = try #require(dependent.reportSays)
        let homes: [String: NearHome] = ["encryptionTarget": .target, "key": .key, "hardware": .intel, "modelEnclave": .modelEnclave, "gatewayEnclave": .gatewayEnclave]
        var n = 0
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            for row in kit.codes {
                let legs: [(leg: String, sentence: String, on: NearSDK.Leg, home: NearHome?)] = [
                    ("gateway quote", row.gateway, .gateway, homes[row.home.gateway]), ("listed quote", row.listed, .listed, homes[row.home.listed]),
                    ("model host's quote", row.hardware, .hardware, homes[row.home.hardware]), ("compose manager's quote", row.hardware, .hardware, .modelEnclave),
                    ("tls probe", row.hardware, .hardware, .tls), ("nvidia", row.nvidia, .nvidia, .gpu)]
                for (leg, sentence, on, home) in legs {
                    let error = NearAIError(ErrorCode(row.code)), name = "\(row.code) on \(leg)"
                    // near.ai gave no report or no list: `noRecordIsNoFailedKey` has that page.
                    if [.fetch, .key].contains(NearSDK.outcome(error, on: on)) || leg == "listed quote" && home == .target { continue }
                    n += 1
                    let s = try await ended(leg, error, n), isEvidence = refusals.contains(sentence), want = isEvidence ? evidence : unfinished
                    s.verifiedResponseCount = 2
                    let summary = TrustHero.summary(s, provider: nil, timedOut: false), page = s.expertErrors(summary, groupDrawn: true)
                    let verdict = s.trustVerdict(summary: summary, audit: (nil, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
                    #expect(summary.headerSeverity == (isEvidence ? .failed : .advisory), "\(name): the shield is \(summary.headerSeverity)")
                    #expect(page.sections.filter { $0.value.entries.contains { $0.failure.code == row.code } }.map(\.key) == [home].compactMap { $0 }, "\(name): \(page.sections.keys)")
                    let state: StepState = isEvidence ? .stuck : .unchecked
                    for (at, section) in page.sections {
                        #expect(section.state == state, "\(name): \(at) is \(section.state)")
                        for word in want.never ?? [] { #expect(!section.sentence.contains(word), "\(name) says \(word): \(section.sentence)") }
                    }
                    // Red only where the row's own check has evidence; every other mark only depends on this check, and says which.
                    for (at, shown) in page.rows where shown.state == .stuck || shown.state == .unchecked {
                        let isOwn = !shown.errors.isEmpty
                        #expect(shown.state == (isOwn ? state : .unchecked) && isOwn == (shown.jump == nil), "\(name): the row \(at) is \(shown)")
                        for word in want.never ?? [] where isOwn { #expect(!shown.detail.contains(word), "\(name) says \(word): \(shown.detail)") }
                        // "Failed" is said only of the check that has evidence, and "didn't finish" only of one that has none.
                        if !isOwn { #expect(kit.depends.values.contains { shown.detail == $0.waits || shown.detail == (isEvidence ? $0.failed : $0.unfinished) }, "\(name): \(shown.detail)") }
                    }
                    cards(page, leg: leg, home: home, isEvidence, name)
                    try steps(s, summary, verdict, page, kit, code: row.code, leg: leg, home: home, isEvidence, name)
                    // The copied report: no line says failed of a check nobody could finish, and a row that depends on another isn't confirmed.
                    let lines = summary.shareText(verdictOk: false, e2eeMessageCount: 0, verifiedResponseCount: 0, mismatchedResponseCount: 0, rows: page.rows,
                                                  gateway: page.proof(primary: false), model: page.proof(primary: true))
                        .components(separatedBy: "\n").dropFirst().prefix { !$0.hasPrefix("Checks passed") }
                    for line in lines where !isEvidence { for word in unfinished.report { #expect(!line.lowercased().contains(word), "\(name): the copied report says \(line)") } }
                    quotes(s, page, kit.quotes, Array(lines), leg: leg, name)
                    // Nor is a reply's signature or the images counted as passed over such a quote.
                    let stands = !["model host's quote", "gateway quote"].contains(leg), all = passed(s, page)
                    s.verifiedResponseCount = 0
                    #expect(all - passed(s, page) == (stands ? 1 : 0), "\(name): a reply's signature in Checks passed")
                    (s.verifiedResponseCount, s.imageProvenance) = (2, nil)
                    #expect(all - passed(s, page) == (stands ? 1 : 0), "\(name): the images in Checks passed")
                    let intel = try #require(lines.first { $0.hasPrefix("Intel DCAP") }), shown = page.rows[.intel]
                    if shown?.jump != nil {
                        #expect(intel.contains(notConfirmed), "\(name): \(intel)")
                        for word in dependent.report { #expect(!intel.lowercased().contains(word), "\(name): \(intel)") }
                    } else if shown?.state == .stuck {
                        for word in evidence.report + [notConfirmed] { #expect(!intel.lowercased().contains(word), "\(name): \(intel)") }
                    }
                    #expect(!intel.contains("(TCB: UpToDate)") || shown?.state == .done, "\(name): another quote's level: \(intel)")
                }
            }
        }
        #expect(n > 200)
    }

    private func passed(_ s: ConfidentialSession, _ page: ExpertErrors) -> Int {
        let text = TrustHero.summary(s, provider: nil, timedOut: false)
            .shareText(verdictOk: false, e2eeMessageCount: 0, verifiedResponseCount: s.verifiedResponseCount, mismatchedResponseCount: 0, rows: page.rows,
                       gateway: page.proof(primary: false), model: page.proof(primary: true))
        return text.components(separatedBy: "Checks passed: ").last.flatMap { Int($0.prefix { $0.isNumber }) } ?? -1
    }

    /// Each enclave's card takes the worst of what was said about its own report, and the caption that calls the code the published one stands only
    /// over a card nothing is said against.
    private func cards(_ page: ExpertErrors, leg: String, home: NearHome?, _ isEvidence: Bool, _ name: String) {
        for primary in [true, false] {
            let isAbout = (primary ? ["model host's quote", "compose manager's quote"] : ["gateway quote"]).contains(leg) || home == ExpertErrors.enclave(primary: primary)
            let want: CardMark = !isAbout ? .passed : !isEvidence ? .unchecked : home == .intel ? .quoteFailed : .failed
            // As `EnclaveGrouping.seal` has it: false for any refusal in the quote's slot, a certificate's too.
            let slot = primary ? page.input.dcap?.model : page.input.dcap?.gateway
            let mark = page.card(primary: primary, quote: slot?.isHardFailure != true)
            #expect(mark == want, "\(name): the \(primary ? "model" : "gateway")'s card is \(mark)")
            guard primary else { continue }
            let caption = page.knownCodeCaption(mark, model: "GLM-5.1", startScript: false, provenance: .done, auditState: nil)
            #expect((caption != nil) == (want == .passed && page.sections[.modelEnclave] == nil), "\(name): the caption is \(caption ?? "hidden")")
        }
    }

    /// Nothing that rests on a quote that was refused or couldn't be checked is green, or ticked, or a pass in the copied report; what rests on another
    /// quote is as it was.
    private func quotes(_ s: ConfidentialSession, _ page: ExpertErrors, _ kit: Kit.Quotes, _ report: [String], leg: String, _ name: String) {
        let node = leg == "model host's quote", manager = leg == "compose manager's quote", gateway = leg == "gateway quote"
        let proof = page.proof(primary: true)
        #expect(proof.quote == !node && page.proof(primary: false).quote == !gateway, "\(name): \(proof)")
        let verified = TrustScope.RunningRow(service: .init(service: "proxy", source: .init(commit: "c", file: "f", fileSHA256: "s"), tag: nil, since: nil),
                                             outcome: .verified, undecidable: false, logConfirmed: true)
        let own = TrustScopeText.bootLogLine(.matches, proof: proof)
        let isNamed = node || (page.sections[.modelEnclave]?.entries ?? []).contains { ["measurement.event_log_invalid", "measurement.rtmr3_mismatch"].contains($0.failure.code) }
        #expect((own?.text == kit.bootLog) == isNamed && (own?.tone == .quiet) == isNamed, "\(name): the boot log's line is \(own?.text ?? "")")
        let lines: [(TrustScopeLine?, Bool)] = [(TrustScopeText.actionLogLine(.bound, proof: proof), node || manager),
                                                (TrustScopeText.runningRow(verified, proof: proof).state, node || manager)]
        for (line, isGrey) in lines {
            #expect(line?.tone == (isGrey ? .quiet : .proven), "\(name): \(line?.text ?? "")")
            for word in kit.unproven.never { #expect(line?.text.contains(word) == !isGrey, "\(name): \(line?.text ?? "")") }
        }
        let broken = TrustScopeText.actionLogLine(.mismatch(.actionsHash), proof: CardProof(quote: false, actionLog: false))
        #expect(broken?.tone == .broken, "a log that doesn't match stays red")
        for (start, isGrey) in [("Gateway TDX", gateway), ("Gateway Cert", gateway), ("GPU Node TDX", node), ("GPU Node Cert", node),
                                ("Code identity", node || gateway), ("Attestation freshness", node || gateway),
                                ("Image provenance", node || gateway), ("Response signatures", node || gateway)] {
            guard let line = report.first(where: { $0.hasPrefix(start) }) else { continue }
            let said = line.components(separatedBy: ": ").last?.lowercased() ?? ""
            for word in kit.unproven.report where isGrey { #expect(said != word, "\(name): the copied report says \(line)") }
            #expect(isGrey || !line.contains(kit.unproven.reportSays), "\(name): the copied report says \(line)")
        }
    }

    /// The key's step of both views (`marksRule`): never grey while sending is held, red only where a quote that proves the key was refused; and
    /// nothing green.
    private func steps(_ s: ConfidentialSession, _ summary: AttestationSummary, _ verdict: TrustVerdict, _ page: ExpertErrors, _ kit: Kit, code: String, leg: String, home: NearHome?,
                       _ isEvidence: Bool, _ name: String) throws {
        #expect(s.sendPolicy != .allow, "\(name)")
        let everyday = ExpertChain.everyday(verdict), expert = s.expertChain(summary, verdict: verdict, errors: page), offers = !s.heldAskOffersNoSend
        #expect(verdict.heroTitle == (offers ? "sending paused" : "sending blocked"), "\(name): \(verdict.heroTitle)")
        let sealed = try #require(everyday.first { $0.id == "sealed" }), bound = try #require(expert.first { $0.id == "bound" })
        for step in [sealed, bound] { #expect([.fail, .alert].contains(step.status) && !step.dimmed, "\(name): \(step.id) is \(step.status)") }
        let lead = isEvidence ? kit.everyday.lead.blocked : offers ? kit.everyday.lead.confirm : kit.everyday.lead.unfinished
        let stands = leg != "listed quote" || kit.keyStands.contains(code)
        if stands {
            #expect(sealed.status == .alert && sealed.title == KeyCustodyCopy.sealedTitle(model: s.trustModelName), "\(name): \(sealed.status) \(sealed.title)")
            #expect(verdict.heroSubtitle == "\(lead) \(sealed.detail)" && !sealed.detail.isEmpty, "\(name): \(sealed.detail) under \(verdict.heroSubtitle)")
            if home != .key {
                #expect(bound.status == .alert && bound.title.hasPrefix("key in "), "\(name): \(bound.status) \(bound.title)")
                let said: [String?] = kit.holds.values.flatMap { held -> [String?] in isEvidence ? [held.failed, held.quote, held.other] : [offers ? held.asks : held.unfinished] }
                #expect((said.contains(bound.detail) || kit.depends.values.contains { $0.waits == bound.detail }) && bound.jumpTarget != nil, "\(name): \(bound.detail)")
                #expect(!bound.detail.contains(NearFailureCopy.notConfirmed), "\(name): a proven key isn't confirmed")
                #expect(!isEvidence || bound.detail.hasSuffix(", so nothing is sent."), "\(name): \(bound.detail)")
                // A hardware row's evidence about one enclave's report: the step names the enclave.
                if isEvidence, home == .intel, let enclave = ["gateway quote": "gatewayEnclave", "model host's quote": "modelEnclave"][leg] {
                    #expect(bound.detail == kit.holds[enclave]?.failed, "\(name): \(bound.detail)")
                }
                if isEvidence, home == .gpu { #expect(bound.detail == kit.holds["gpu"]?.failed, "\(name): \(bound.detail)") }
                if leg == "listed quote" { #expect(bound.detail == kit.holds["modelEnclave"]?.failed, "\(name): \(bound.detail)") }
            }
        } else {
            #expect(sealed.status == (isEvidence ? .fail : .alert), "\(name): \(sealed.status)")
            if !offers {
                let refused = kit.everyday.refused.replacingOccurrences(of: "{device}", with: DeviceNoun.subject).replacingOccurrences(of: "{model}", with: s.trustModelName)
                #expect(sealed.title == kit.everyday.stepTitle && sealed.detail == refused, "\(name): \(sealed.title) \(sealed.detail)")
            }
            if home != .key {
                let isQuote = isEvidence && home == .intel
                #expect(bound.title == (isQuote ? kit.everyday.quoteTitle : kit.everyday.keyTitle) && (bound.status == .fail) == isQuote && bound.jumpTarget != nil,
                        "\(name): \(bound.status) \(bound.title)")
            } else if code == "binding.report_data_mismatch" {
                #expect(bound.status == .fail && bound.title == kit.everyday.notFoundTitle, "\(name): \(bound.status) \(bound.title)")
            }
        }
        #expect(bound.errors.isEmpty == (home != .key), "\(name): the key's step has \(bound.errors)")
        for nodes in [everyday, expert] {
            #expect(!nodes.contains { ($0.detail + ($0.part?.detail ?? "")).contains(kit.quotes.held) }, "\(name): every listed enclave was checked, while sending is held")
            for node in nodes { if let part = node.part { #expect(part.title == kit.everyday.whoTitle && node.status != .fail && node.status != .alert, "\(name): \(node.id) says who gets a key that isn't proven") } }
            let failed = nodes.firstIndex { $0.status == .fail } ?? 0
            #expect(!nodes[(failed + 1)...].contains { !$0.dimmed && ($0.status == .ok || $0.status == .pending) }, "\(name): \(nodes.map { "\($0.id) \($0.status)" })")
        }
    }

    /// The waiting line names the maker whose own check is open: a listed AMD machine's is AMD's, though the key was read with an Intel quote.
    @Test func theWaitNamesTheMakerWhoseCheckIsOpen() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let amd = NoIntelQuoteEnclaveTests.session(try DSV41Captures.load(DSV41Captures.sevSNP[0]))
            let leg = try #require(amd.attestation?.modelCandidates?.enclaves.first?.snpLeg)
            for isAMDs in [true, false] {
                let s = NoVerifiedClaimTests.healthy()
                var record = try #require(s.attestation)
                let listed = try #require(record.modelCandidates)
                var enclaves = listed.enclaves
                if isAMDs { enclaves[1].snpLeg = leg }
                record.modelCandidates = ModelCandidates.Listed(enclaves: enclaves, nonce: listed.nonce)
                s.attestation = record
                s.dcapVerification?.listed[1] = .unchecked("busy")
                let summary = TrustHero.summary(s, provider: nil, timedOut: false)
                #expect(summary.modelLegIsAMD == false && summary.keyUnfinished == (isAMDs ? .amd : .intel), "\(String(describing: summary.keyUnfinished))")
                let verdict = s.trustVerdict(summary: summary, audit: (nil, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
                let sealed = verdict.everydayClaims.first { $0.id == "sealed" }
                #expect(sealed?.detail == NearFailureCopy.waits(isAMDs ? .amd : .intel) || s.heldAskOffersNoSend, "\(sealed?.detail ?? "")")
            }
        }
    }

    /// The probe's row and the header name what the probe refused: the node's quote, its nonce, or its certificate.
    @Test func aRefusedProbeSaysWhatWasRefused() async throws {
        try await NearAIModelCatalog.$tierListSeenOverride.withValue(true) { () async throws in
            let kit = try JSONDecoder().decode(Kit.self, from: TestFixture.conformance("sdkerrors.json")), probe = kit.holds["probe"]
            for (i, (code, sentence, said)) in [(ErrorCode.quoteVerificationFailed, NearFailure.Sentence.readQuote, probe?.quote), (.bindingNonceMismatch, .nonce, probe?.other),
                                                (.bindingSPKIFingerprintMismatch, .nodeCertificate, kit.holds["tls"]?.failed)].enumerated() {
                let s = try await ended("tls probe", NearAIError(code), 100_000 + i), words = NearFailureCopy.text(sentence)
                let summary = TrustHero.summary(s, provider: nil, timedOut: false)
                #expect(s.expertErrors(summary, groupDrawn: true).rows[.tls]?.detail == words, "\(code)")
                #expect(s.shownFailure?.plain == words, "\(code)")
                let verdict = s.trustVerdict(summary: summary, audit: (nil, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
                let bound = s.expertChain(summary, verdict: verdict, errors: s.expertErrors(summary, groupDrawn: true)).first { $0.id == "bound" }
                #expect(bound?.title.hasPrefix("key in ") == true && bound?.detail == said, "\(code): \(bound?.detail ?? "")")
            }
        }
    }

    /// near.ai couldn't be reached at all: no key, nothing found. The errors are at the key's step of the chain, and the rest waits for it.
    @Test func noRecordIsNoFailedKey() {
        let unread = NearFailureEntry(NearFailure(NearAIError(.apiTransportFailed), on: .gateway), place: "near.ai's gateway", at: .gateway)
        var errors = TrustPageErrors.none
        errors.fetch = [unread]
        let page = ExpertErrors(.init(errors: errors, record: nil, failure: VerifyFailure(.nearUnreachable, VerifyFailure.unreachedLine), evidence: false, rows: [:], scopeSays: false))
        #expect(page.sections == [.target: SectionError(state: .unchecked, sentence: "couldn't reach near.ai to check this model.", entries: [unread], mayResolve: true)])
        let key = page.keyStep(.pending, hasKey: false, hasOwnWords: false, isVerifying: false)
        #expect(key?.dependsOn == .target && key?.state == .unchecked)
        #expect(NearFailureCopy.depends(on: .target, resolves: page.resolving.contains(.target), isRefused: false) == "waiting for the model's key.")
    }

    /// AMD was too busy for the model's own report: the key's step couldn't be checked, and the send stays blocked.
    @Test func anAMDKeyNobodyCouldCheckIsNoFailedKey() throws {
        try NearAIModelCatalog.$tierListSeenOverride.withValue(true) {
            let c = try DSV41Captures.load(DSV41Captures.sevSNP[0])
            for (verdict, status) in [(SNPVerification.amdBusy("busy"), TrustClaim.Status.alert), (.tcbNotJudged, .fail)] {
                let s = NoIntelQuoteEnclaveTests.session(c, verdicts: Array(repeating: verdict, count: c.list.count))
                s.listedTrustScopes = Array(repeating: TrustScope(binding: .bound, boot: .matches), count: c.list.count)
                let summary = TrustHero.summary(s, provider: nil, timedOut: false)
                let hero = s.trustVerdict(summary: summary, audit: (nil, nil), providerDisplayName: "near.ai", isLocal: false, isSelfHosted: false)
                #expect(s.sendPolicy == .block && hero.everydayClaims.first { $0.id == "sealed" }?.status == status, "\(verdict)")
                let key = s.expertErrors(summary, groupDrawn: true).keyStep(status, hasKey: true, hasOwnWords: false, isVerifying: false)
                #expect(key?.dependsOn == .amd && key?.state == .unchecked, "the key's step names AMD's check, and is never red for it")
            }
        }
    }
}
