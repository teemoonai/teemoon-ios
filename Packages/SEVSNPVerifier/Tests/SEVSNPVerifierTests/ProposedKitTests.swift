//
//  ProposedKitTests.swift
//  SEVSNPVerifierTests
//
//  protects: every row under `snp` in conformance/sendgate.json (the SEV-SNP rules Android mirrors) is what
//  this package answers. The kit file is read from the source tree, so these run under `swift test` and are skipped
//  where there is no checkout.
//

import Foundation
import Testing
@testable import SEVSNPVerifier

struct ProposedKit: Decodable {
    struct Judged: Decodable {
        struct Facts: Decodable { let certs: String?, list: String?, bound: Bool?, app: Bool?, tcb: String?, chain: Bool?, kms: Bool?, keyNamed: Bool? }
        let name: String, facts: Facts, outcome: String, limit: String?
    }
    struct KeyService: Decodable { let name: String, listed: [String?], besideIntelEntries: Bool, outcomes: [String], policy: String, evidence: String?, reason: String?, limit: String? }
    struct Leg: Decodable { let leg: String, key: String?, address: String?, certKeyFingerprint: String?, prefix: String }
    struct Among: Decodable { let name: String, leg: String, listedCopy: String, outcome: String }
    struct Collateral: Decodable { let name: String, cached: Bool, listAge: String, amd: String, result: String, asksAMD: Bool }
    struct Outcome: Decodable { let policy: String, choices: [String]? }
    struct Limit: Decodable { let policy: String, line: String }
    let outcomes: [String: Outcome], limits: [String: Limit], reasons: [String: String], judged: [Judged], keyService: [KeyService], legs: [Leg], legAmongListed: [Among], collateral: [Collateral]

    static let url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance/sendgate.json")
    static var reachable: Bool { FileManager.default.fileExists(atPath: url.path) }
    /// The rows sit under `snp`, beside the gate's other vectors.
    private struct File: Decodable { let kitVersion: String, snp: ProposedKit }
    static func load() throws -> ProposedKit {
        let file = try JSONDecoder().decode(File.self, from: try Data(contentsOf: url))
        // The number the rows joined the kit under; a later kit may only add to them.
        guard file.kitVersion.compare("0.9.13", options: .numeric) != .orderedAscending else { throw CocoaError(.fileReadCorruptFile) }
        return file.snp
    }
}

extension SNPEnclavePolicy.Verdict {
    /// formal/HardwareRoot.tla's name for this verdict.
    var outcome: String {
        switch self {
        case .verified: "verified"
        case .evidence: "evidence"
        case .couldntCheck, .keyServerBusy, .couldntCheckHere: "unchecked"
        case .tcbNotJudged: "unjudged"
        }
    }
}

@Suite("sendgate kit: the SEV-SNP rows", .enabled(if: ProposedKit.reachable))
struct ProposedKitTests {
    typealias Policy = SNPEnclavePolicy

    @Test func onlyVerifiedAllowsAndAnOutageNeverOffersSendAnyway() throws {
        let kit = try ProposedKit.load()
        #expect(Set(kit.outcomes.keys) == ["verified", "evidence", "unjudged", "unchecked"])
        for (name, outcome) in kit.outcomes { #expect((outcome.policy == "allow") == (name == "verified")) }
        #expect(kit.outcomes["unchecked"]?.choices == ["retryVerification", "dontSend"])
        // The one limit is a pass with a line, never a block, and no reason line is left for an unnamed key service.
        #expect(Array(kit.limits.keys) == ["keyServiceUnnamed"] && kit.limits["keyServiceUnnamed"]?.policy == "allow")
        #expect(kit.limits["keyServiceUnnamed"]?.line == "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this enclave its key.")
        #expect(Set(kit.reasons.keys) == ["note", "amdUnreachable", "amdFailed", "tcbNotJudged", "otherKeyService", "keyServicesDisagree"])
        // Approved wording (the maintainer, 2026-12-17), byte for byte what Android shows.
        #expect(kit.reasons["keyServicesDisagree"] == "near.ai's hardware reports don't agree on which key service gave this enclave its key.")
        #expect(kit.reasons["otherKeyService"] == "near.ai's enclaves for this model name different key services for the same key.")
    }

    @Test func eachCombinationOfFactsIsJudgedAsTheKitSays() throws {
        let kit = try ProposedKit.load(), f = try Pinned.load()
        #expect(kit.judged.count >= 14)
        for row in kit.judged {
            let entry = row.facts.kms == false ? f.first_not_kms : row.facts.keyNamed == false ? f.first_unpinned : f.pinned[0]
            var collateral = Policy.Collateral(ask: Data(f.ask_pem.utf8), vcek: Fixture.hex(entry.vcek), revocationList: Fixture.hex(f.crl))
            if row.facts.certs == "missing" { collateral.ask = nil; collateral.vcek = nil }
            if row.facts.list == "missing" { collateral.revocationList = nil }
            // The throwaway list runs to 2027-06-01; its certificates to 2046.
            let now = row.facts.list == "stale" ? Date(timeIntervalSince1970: 1_812_000_000) : Fixture.now
            let floor: [TCBRequirement]
            switch row.facts.tcb {
            case "below": floor = [TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 9, microcode: 118))]
            case "noFloor": floor = []
            default: floor = Policy.tcbFloor
            }
            let prefix = row.facts.bound == false ? Data(repeating: 9, count: 32) : Fixture.hex(entry.prefix)
            let compose = try Pinned.compose() + (row.facts.app == false ? "\n" : "")
            let verdict = Policy.evaluate(attestation: Fixture.hex(entry.attestation), key: prefix, nonce: Fixture.hex(entry.nonce),
                                          appCompose: compose, collateral: collateral, now: now, tcbFloor: floor,
                                          rootPEM: row.facts.chain == false ? nil : f.root_pem)
            #expect(verdict.outcome == row.outcome, "\(row.name): \(verdict)")
            if verdict.isVerified { #expect((verdict.launch?.keyService == nil) == (row.limit == "keyServiceUnnamed"), "\(row.name)") }
        }
    }

    @Test func oneKeyServicePerListAsTheKitSays() throws {
        let kit = try ProposedKit.load(), f = try Pinned.load()
        #expect(kit.keyService.count >= 10)
        for row in kit.keyService {
            // "A" or no name exist for every captured guest; "B" for the first only, which that row then keeps for it.
            var free = Array(row.listed.contains("B") ? 1..<4 : 0..<4)
            let entries: [Pinned.Entry] = row.listed.map { id in
                switch id {
                case "B": f.first_other_service
                case "A": f.pinned[free.removeFirst()]
                default: f.unnamed[free.removeFirst()]
                }
            }
            let verdicts = Policy.sameKeyService(try entries.map { try f.verdict($0) }, besideIntelEntries: row.besideIntelEntries)
            #expect(verdicts.map(\.outcome) == row.outcomes, "\(row.name)")
            #expect((row.policy == "allow") == verdicts.allSatisfy { $0.isVerified }, "\(row.name)")
            if let evidence = row.evidence {
                #expect(verdicts.allSatisfy { if case .evidence(let e) = $0 { "\(e)" == evidence } else { false } }, "\(row.name): \(verdicts)")
                // Two names keep 0.9.7's line; a name on some entries only, or AMD beside Intel, read the other.
                #expect(row.reason == (evidence == "keyServiceDiffers" ? "otherKeyService" : "keyServicesDisagree"), "\(row.name)")
                #expect(row.reason.flatMap { kit.reasons[$0] } != nil, "\(row.name)")
            } else {
                #expect(row.reason == nil, "\(row.name)")
            }
            if row.policy == "allow" {
                #expect(verdicts.allSatisfy { ($0.launch?.keyService == nil) == (row.limit == "keyServiceUnnamed") }, "\(row.name)")
            }
        }
    }

    @Test func theThreeReportDataLayoutsAreTheKits() throws {
        let kit = try ProposedKit.load()
        #expect(kit.legs.map(\.leg) == ["model", "node", "tlsProbe"])
        for row in kit.legs {
            let prefix: Data? = switch row.leg {
            case "model": SNPBinding.ed25519(key: Fixture.hex(row.key ?? ""))
            case "node": SNPBinding.ecdsa(address: Fixture.hex(row.address ?? ""))
            default: SNPBinding.tls(address: Fixture.hex(row.address ?? ""), certificateKeyFingerprint: Fixture.hex(row.certKeyFingerprint ?? ""))
            }
            #expect(prefix == Fixture.hex(row.prefix), "\(row.leg)")
        }
    }

    @Test func aLegIsWorthItsListedGuestAsTheKitSays() throws {
        let kit = try ProposedKit.load(), f = try Pinned.load()
        let listed = Policy.sameKeyService(try f.pinned.map { try f.verdict($0) })
        let nodePrefix = try #require(SNPBinding.ecdsa(address: Fixture.hex(f.address)))
        let node = try f.verdict(f.node_leg, prefix: nodePrefix)
        for row in kit.legAmongListed {
            let leg: Policy.Verdict = switch row.leg {
            case "unnamed": try f.verdict(f.unnamed[1])
            case "verified": row.listedCopy == "absent" ? try f.verdict(f.unlisted_leg) : node
            case "evidence": .evidence(.reportSignature)
            default: .couldntCheck("x")
            }
            var list = listed
            switch row.listedCopy {
            case "unchecked": list[1] = .couldntCheck("x")
            case "evidence": list[1] = .evidence(.tcbBelowFloor)
            case "noList": list = []
            case "namesNoKeyService": list = Policy.sameKeyService(try f.unnamed.map { try f.verdict($0) })
            default: break
            }
            #expect(Policy.leg(leg, among: list).outcome == row.outcome, "\(row.name)")
        }
    }
}
