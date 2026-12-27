//
//  LiveFleet20261222Tests.swift
//  teemoonTests
//
//  protects: what 1.2.2 concludes about near.ai's fleet as it answered on 2026-12-22, replayed offline (the same
//  recording Android replays; Android led this round): every enclave the gateway lists for each of sixteen models passes
//  the real checks at the nonce and time it was asked with, fails at any other nonce, and holds its trust scope; Kimi
//  K3.1 Pro (AMD SEV-SNP, a measured config teemoon had not met) verifies like DeepSeek-V4.1-Flash-1214.
//
//  Stood in, because the recording has none (LiveFleet20261222.swift): Intel's verdict on a TDX quote (given as "up to
//  date", and as "not answering"), and the sixteen sessions' read legs. AMD's chain is the real one, as captured on
//  2026-12-17 for the same four chips.
//

import Foundation
import NearAITrust
import SEVSNPVerifier
import Testing
@testable import teemoon

@Suite("near.ai's fleet of 2026-12-22, replayed", .serialized)
@MainActor
struct LiveFleet20261222Tests {
    typealias Fleet = LiveFleet20261222

    static let otherNonce = String(repeating: "5a", count: 32)

    /// AMD's verdict on each listed entry, at the time the list was asked (nil for a TDX entry).
    static func amdVerdicts(_ listed: ModelCandidates.Listed, at: Date) async throws -> [SNPVerification?] {
        let legs = listed.enclaves.map(\.snpLeg)
        guard legs.contains(where: { $0 != nil }) else { return legs.map { _ in nil } }
        let services = NearServices.asking(try CapturedAMD(), at: at)
        return await SNPRecordCheck.verdicts(model: nil, node: nil, listed: legs, besideIntelEntries: legs.contains { $0 == nil }) {
            await SNPRecordCheck.verdict($0, services: services)
        }.listed
    }

    static func scopes(_ listed: ModelCandidates.Listed, intel: DCAPVerification = Fleet.intelUpToDate) async -> [TrustScope] {
        await ModelCandidates.trustScopes(listed, dcap: { _, _ in intel })
    }

    @Test func theRecordingCoversSixteenModelsAndFiveDirectAnswers() {
        #expect(Set(Fleet.lists.map(\.model)) == Set(Fleet.listedInstances.keys))
        #expect(Fleet.lists.count == 16)
        #expect(Fleet.directs.map(\.n) == [20, 21, 22, 23, 24])
        #expect(Fleet.recipes.count == 85)
    }

    /// The list, as the fetch checks it: each entry's key is the sealed key, it binds the key and the nonce the list was
    /// asked with, and its launch is the compose it serves. The same answers held to another nonce fail on every entry.
    @Test func everyListedEnclaveOfEveryModelPassesAtTheNonceItWasAskedWith() throws {
        for answer in Fleet.lists {
            let listed = try answer.listed()
            #expect(listed.enclaves.map { String($0.instanceID.prefix(8)) } == Fleet.listedInstances[answer.model], "\(answer.model)")
            #expect(listed.enclaves.allSatisfy { $0.result == .clean }, "\(answer.model): \(listed.enclaves.map(\.result))")
            let snp = Fleet.sevSNPModels.contains(answer.model)
            #expect(listed.enclaves.allSatisfy { e in
                snp ? e.snpLeg != nil && (e.quoteHex ?? "").isEmpty && !e.noIntelQuote : e.snpLeg == nil && !(e.quoteHex ?? "").isEmpty
            }, "\(answer.model)")
            // one key service on every entry (TDX: the boot log's key-provider event), none named on SEV-SNP
            #expect(Set(listed.enclaves.map(\.keyProviderID)).count == 1, "\(answer.model)")
            #expect((listed.enclaves[0].keyProviderID == nil) == snp, "\(answer.model)")
            var record = AttestationRecord.preview
            record.modelCandidates = listed
            #expect(!record.candidatesBroken, "\(answer.model)")
            let replayed = try answer.listed(nonce: Self.otherNonce)
            #expect(replayed.enclaves.allSatisfy { $0.result == .mismatch(.nonce) }, "\(answer.model): \(replayed.enclaves.map(\.result))")
        }
    }

    /// Every SEV-SNP guest under AMD's root, at the time it was asked: genuine hardware, the recorded image, no key
    /// service named in the signed launch. A year before AMD issued these chips' certificates nothing verifies.
    @Test func everySevSnpGuestVerifiesUnderAMDsRootAtTheTimeItWasAsked() async throws {
        for model in Fleet.sevSNPModels {
            let answer = try Fleet.list(for: model)
            let listed = try answer.listed()
            let verdicts = try await Self.amdVerdicts(listed, at: answer.at)
            #expect(verdicts.count == 2)
            for (enclave, verdict) in zip(listed.enclaves, verdicts) {
                guard case .verified(let launch)? = verdict else { Issue.record("\(model): \(String(describing: verdict))"); continue }
                #expect(launch.instanceID == enclave.instanceID, "\(model)")
                #expect(launch.osImageHash.hasPrefix("c85866a6"), "\(model)")
                #expect(launch.keyService == nil, "\(model)")
                #expect(verdict?.asDCAP == .verifiedByAMD, "\(model)")
            }
            let early = try await Self.amdVerdicts(listed, at: answer.at.addingTimeInterval(-365 * 24 * 3600))
            #expect(early.allSatisfy { $0?.isVerified == false }, "\(model): the time is checked, not assumed")
        }
    }

    /// Kimi K3.1 Pro's guests are the 1214 kind (the same guest OS) under another measured config.
    @Test func kimiIsTheSameMachineKindAndGuestOsAs1214UnderAnotherMeasuredConfig() async throws {
        let kimiAnswer = try Fleet.list(for: "moonshotai/kimi-k3.1-pro"), dsAnswer = try Fleet.list(for: "deepseek-ai/DeepSeek-V4.1-Flash-1214")
        let kimi = try kimiAnswer.listed().enclaves, ds = try dsAnswer.listed().enclaves
        #expect(Set((kimi + ds).map { String(($0.osImageHash ?? "").prefix(8)) }) == ["c85866a6"])
        #expect(Set(kimi.map { String($0.composeHash.prefix(8)) }) == ["97bd7c46"])
        #expect(Set(ds.map { String($0.composeHash.prefix(8)) }) == ["ae58532f"])
        #expect((kimi + ds).allSatisfy { $0.snpLeg != nil && $0.result == .clean })
        // the same four chips AMD's captured certificates are for, so the same root and the same rule
        let verdicts = try await Self.amdVerdicts(try kimiAnswer.listed(), at: kimiAnswer.at)
        #expect(verdicts.allSatisfy { $0?.isVerified == true }, "\(verdicts)")
    }

    /// The direct hosts' own model legs: clean against their nonce, answered by a guest the model's list names, and not
    /// against another nonce.
    @Test func eachDirectAnswerIsCleanAndFromAListedGuest() throws {
        for direct in Fleet.directs {
            let key = try direct.key
            let listed = try Fleet.list(for: direct.model).listed()
            #expect(ModelCandidates.check(direct.json, sealedKey: key, nonceHex: direct.nonce) == .clean, "\(direct.n)")
            #expect(ModelCandidates.check(direct.json, sealedKey: key, nonceHex: Self.otherNonce) == .mismatch(.nonce), "\(direct.n)")
            let instance = SNPLeg.instanceID(inReport: direct.json)
                ?? BootLogReplay.instanceID(info: direct.json["info"] as? [String: Any], nodeQuoteHex: direct.json["intel_quote"] as? String)
            #expect(listed.enclaves.contains { $0.instanceID == instance }, "\(direct.n): \(String(describing: instance))")
        }
        // the 1214 host answered from both listed guests in two samples
        var two: Set<String> = []
        for n in [20, 24] {
            let info = try Fleet.answer(n).json["info"] as? [String: Any]
            two.insert(String((info?["instance_id"] as? String ?? "").prefix(8)))
        }
        #expect(two == ["1c610454", "1ca6cfae"])
    }

    /// Each listed enclave's scope. A TDX guest: its action log is the one its compose manager's quote signs for this
    /// nonce, and its boot log replays to the quote's RTMR3; every file its log names as running hashes to its pin
    /// (the files as fetched that day). An SEV-SNP guest serves no action log: not bound, never a break.
    @Test func everyListedScopeHoldsAndIntelNotAnsweringIsNeverABreak() async throws {
        for answer in Fleet.lists {
            let listed = try answer.listed()
            let scopes = await Self.scopes(listed)
            #expect(scopes.count == listed.enclaves.count)
            for (i, scope) in scopes.enumerated() {
                let who = "\(answer.model) \(listed.enclaves[i].instanceID.prefix(8))"
                #expect(scope.boot == .matches, "\(who): \(scope.boot)")
                #expect(!scope.hardBreak, "\(who)")
                if listed.enclaves[i].snpLeg != nil {
                    #expect(scope.binding == .notBound, "\(who): \(scope.binding)")
                    #expect(Fleet.actions(answer.list[i]) == nil, "\(who)")
                } else {
                    #expect(scope.binding == .bound, "\(who): \(scope.binding)")
                    let actions = try #require(Fleet.actions(answer.list[i]))
                    let running = Fleet.running(answer.list[i])
                    #expect(!running.rows.isEmpty && running.rows.allSatisfy { !$0.service.service.isEmpty }, "\(who)")
                    // every running revision's pin is the hash of the file as fetched that day
                    for source in Set(running.rows.map(\.service.source)) {
                        #expect(Fleet.recipes["\(source.commit)/\(source.file)"]?.sha256 == source.fileSHA256, "\(who) \(source.file)")
                    }
                    #expect(actions.contains { $0["action"] as? String == "compose_up" }, "\(who)")
                }
            }
            // Intel not answering about a TDX quote is "not checked": never a pass and never a break
            let unanswered = await Self.scopes(listed, intel: .unchecked("intel's collateral for this quote was not recorded"))
            for (i, scope) in unanswered.enumerated() where listed.enclaves[i].snpLeg == nil {
                #expect(scope.binding == .unchecked && !scope.hardBreak, "\(answer.model): \(scope.binding)")
            }
        }
    }

    /// near.ai's own ids are sealed on the catalogue's word (`owned_by`), never on a guess: Kimi's namespace is not one
    /// teemoon assumes, and an `openai/` name is refused whatever the catalogue says (speech to text and a classifier).
    @Test func kimiWaitsForTheCatalogueAndAnOpenAINameIsNeverUpgraded() {
        #expect(NearAIModelCatalog.classify("moonshotai/kimi-k3.1-pro") == .unknown)
        #expect(NearAIModelCatalog.tierFromOwnedBy("nearai") == .teeOwn)
        #expect(NearAIModelCatalog.classify("deepseek-ai/DeepSeek-V4.1-Flash-1214") == .teeOwn)
        for id in ["openai/whisper-large-v3", "openai/privacy-filter"] {
            #expect(NearAIModelCatalog.confidentiality(forID: id) == .proxied, "\(id)")
        }
    }
}
