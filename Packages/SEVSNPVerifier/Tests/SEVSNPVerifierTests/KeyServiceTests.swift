//
//  KeyServiceTests.swift
//  SEVSNPVerifierTests
//
//  protects: rule A (the maintainer's call, 2026-12-17: match near.ai's inference SDK). A SEV-SNP enclave whose signed
//  launch says `key_provider` "kms" verifies whether or not it names the key service; one that says anything else is
//  evidence. Over one list the names must agree: two names, a name on some entries and not others, or Intel entries
//  beside AMD ones leave no entry verified. A leg read off the load balancer counts only as one of the listed,
//  verified guests; and AMD's key server being unreachable, throttling, or out of date is never a pass and never
//  evidence.
//
//  near.ai's real launch documents name no key service and only AMD can sign a report whose HOST_DATA says otherwise,
//  so the named and non-kms vectors are the four captured 1214 attestations re-signed under a throwaway root
//  (`synthetic_pinned_1214.json`, tools/make_snp_pinned_fixture.py). They verify only through the package-internal
//  `rootPEM` seam; under AMD's pinned root they are refused, which the first test pins.
//

import Foundation
import Testing
@testable import SEVSNPVerifier

struct Pinned: Decodable {
    struct Entry: Decodable { let attestation: String, prefix: String, nonce: String, instance_id: String, vcek: String }
    let root_pem: String, ask_pem: String, crl: String, key_service: String, address: String, tls_fingerprint: String
    let pinned: [Entry], unnamed: [Entry], first_unpinned: Entry, first_not_kms: Entry, first_empty_id: Entry, first_other_service: Entry, node_leg: Entry, tls_leg: Entry, unlisted_leg: Entry

    static func load() throws -> Pinned { try JSONDecoder().decode(Pinned.self, from: try Fixture.data("synthetic_pinned_1214.json")) }
    static func compose() throws -> String { String(decoding: try Fixture.data("nearai_dsv41_1214_app_compose.json"), as: UTF8.self) }

    func verdict(_ e: Entry, prefix: Data? = nil, root: String?? = nil, now: Date = Fixture.now) throws -> SNPEnclavePolicy.Verdict {
        SNPEnclavePolicy.evaluate(attestation: Fixture.hex(e.attestation), key: prefix ?? Fixture.hex(e.prefix), nonce: Fixture.hex(e.nonce),
                                  appCompose: try Self.compose(),
                                  collateral: .init(ask: Data(ask_pem.utf8), vcek: Fixture.hex(e.vcek), revocationList: Fixture.hex(crl)),
                                  now: now, tcbFloor: SNPEnclavePolicy.tcbFloor, rootPEM: root ?? root_pem)
    }
}

@Suite("Key service: kms, and the same name or none on every listed enclave")
struct KeyServiceTests {
    typealias Policy = SNPEnclavePolicy

    @Test func theThrowawayRootIsRefusedUnderAMDsPinnedRoot() throws {
        let f = try Pinned.load()
        for entry in f.pinned + f.unnamed + [f.first_not_kms] {
            guard case .evidence(.chain) = try f.verdict(entry, root: .some(nil)) else { Issue.record("a throwaway root verified"); continue }
        }
    }

    /// Today's fleet, under AMD's own root: both captured 1214 lists verify, each entry with the limit that its
    /// signed launch names no key service.
    @Test func nearAIsCapturedFleetVerifiesWithNoKeyServiceNamed() throws {
        let base = try EnclavePolicyTests.first()
        let entries = try Fixture.nearAI()
        #expect(entries.count == 8)
        for model in Set(entries.map(\.model)) {
            let verdicts = Policy.sameKeyService(try entries.filter { $0.model == model }.map { entry in
                let attestation = Fixture.hex(entry.dstack_attestation)
                let report = try SNPReport(try DstackSNPAttestation(attestation).report)
                return Policy.evaluate(attestation: attestation, key: Fixture.hex(entry.signing_public_key), nonce: Fixture.hex(entry.nonce),
                                       appCompose: base.compose,
                                       collateral: .init(ask: base.collateral.ask, vcek: try NearAIEndToEndTests.vcek(for: report),
                                                         revocationList: base.collateral.revocationList), now: Fixture.now)
            })
            #expect(verdicts.count == 4)
            for verdict in verdicts {
                guard case .verified(let launch) = verdict else { Issue.record("\(model): \(verdict)"); continue }
                #expect(launch.mrConfig.keyProvider == "kms" && launch.keyService == nil)
            }
        }
    }

    @Test func theFleetVerifiesWhenEveryLaunchNamesTheSameKeyService() throws {
        let f = try Pinned.load()
        let verdicts = Policy.sameKeyService(try f.pinned.map { try f.verdict($0) })
        #expect(verdicts.count == 4)
        for (entry, verdict) in zip(f.pinned, verdicts) {
            guard case .verified(let launch) = verdict else { Issue.record("\(verdict)"); continue }
            #expect(launch.keyService == Fixture.hex(f.key_service))
            #expect(launch.mrConfig.instanceID == Fixture.hex(entry.instance_id))
            #expect(launch.osImageHash == Fixture.hex("c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b"))
        }
    }

    /// A name on some entries and not others: no entry is verified, wherever the unnamed one sits, and it borrows
    /// no neighbour's name.
    @Test func aKeyServiceNamedOnSomeEntriesOnlyVerifiesNone() throws {
        let f = try Pinned.load()
        for list in [[f.first_unpinned] + f.pinned.dropFirst(), Array(f.pinned.dropFirst()) + [f.first_unpinned],
                     [f.pinned[0]] + f.unnamed.dropFirst()] {
            let own = try list.map { try f.verdict($0) }
            #expect(own.allSatisfy { $0.isVerified }, "each entry passes on its own")
            #expect(Policy.sameKeyService(own) == Array(repeating: .evidence(.keyServicePartlyNamed), count: 4))
        }
    }

    @Test func twoKeyServicesForOneKeyVerifyNone() throws {
        let f = try Pinned.load()
        for list in [Array(f.pinned.dropFirst()) + [f.first_other_service], [f.first_other_service] + f.pinned.dropFirst()] {
            #expect(Policy.sameKeyService(try list.map { try f.verdict($0) }) == Array(repeating: .evidence(.keyServiceDiffers), count: 4))
        }
        // Two names and an entry with none is still two names.
        let three = [f.first_other_service, f.pinned[1], f.unnamed[2]]
        #expect(Policy.sameKeyService(try three.map { try f.verdict($0) }) == Array(repeating: .evidence(.keyServiceDiffers), count: 3))
    }

    /// Intel entries on the same list: their boot logs name the key service another way, and nothing shows the two
    /// names are the same thing, so no AMD entry is verified, named or not.
    @Test func amdEntriesBesideIntelEntriesVerifyNone() throws {
        let f = try Pinned.load()
        for list in [f.pinned, f.unnamed] {
            let own = try list.map { try f.verdict($0) }
            #expect(Policy.sameKeyService(own, besideIntelEntries: true) == Array(repeating: .evidence(.keyServiceNotComparable), count: 4))
            #expect(Policy.sameKeyService(own).allSatisfy { $0.isVerified })
        }
        #expect(Policy.sameKeyService([], besideIntelEntries: true).isEmpty)
    }

    /// The list rule only ever takes a pass away: what failed or could not be checked keeps its own verdict.
    @Test func theListRuleLeavesUnverifiedEntriesAsTheyWere() throws {
        let f = try Pinned.load()
        let own: [Policy.Verdict] = [try f.verdict(f.pinned[0]), .couldntCheck("x"), .evidence(.tcbBelowFloor), .tcbNotJudged(cpuid: "00b00f21")]
        #expect(Policy.sameKeyService(own) == own)
        #expect(Array(Policy.sameKeyService(own + [try f.verdict(f.unnamed[1])]).dropFirst().prefix(3)) == Array(own.dropFirst()))
    }

    /// `key_provider` must be "kms": a launch that says the key came from anywhere else is evidence, named or not.
    @Test func aKeyThatDidNotComeFromTheKeyServiceIsEvidence() throws {
        let f = try Pinned.load()
        #expect(try f.verdict(f.first_not_kms) == .evidence(.keyNotFromKeyService))
        #expect(try SNPSelfDescription(attestation: Fixture.hex(f.first_not_kms.attestation)).mrConfig.keyProvider == "local")
    }

    /// An empty id names nothing: it reads as unnamed, never as a name that differs.
    @Test func anEmptyIdNamesNoKeyService() throws {
        let doc = #"{"app_epoch":0,"compose_hash":"\#(String(repeating: "ab", count: 32))","key_provider":"kms","key_provider_id":"","version":3}"#
        #expect(try MrConfigV3(document: doc).keyProviderID?.isEmpty == true)
        let f = try Pinned.load()
        let listed = Policy.sameKeyService(try ([f.first_empty_id] + f.unnamed.dropFirst()).map { try f.verdict($0) })
        #expect(listed.allSatisfy { $0.isVerified && $0.launch?.keyService == nil })
        #expect(try SNPSelfDescription(attestation: Fixture.hex(f.first_empty_id.attestation)).keyProviderID == nil)
    }
}

@Suite("Read legs: the same bindings as TDX, and one of the listed guests")
struct ReadLegTests {
    typealias Policy = SNPEnclavePolicy

    @Test func theNodeReportBindsItsAddressTwelveZeroBytesAndTheNonce() throws {
        let f = try Pinned.load()
        let address = Fixture.hex(f.address)
        let prefix = try #require(SNPBinding.ecdsa(address: address))
        #expect(prefix == address + Data(count: 12))
        #expect(try f.verdict(f.node_leg, prefix: prefix).isVerified)
        var other = address; other[0] ^= 1
        let otherPrefix = try #require(SNPBinding.ecdsa(address: other))
        #expect(try f.verdict(f.node_leg, prefix: otherPrefix) == .evidence(.keyOrNonceNotBound))
        #expect(SNPBinding.ecdsa(address: address + Data([0])) == nil)
        // The model leg's layout (a 32-byte key) is not the node leg's.
        #expect(try f.verdict(f.node_leg, prefix: Fixture.hex(f.pinned[1].prefix)) == .evidence(.keyOrNonceNotBound))
    }

    @Test func theTLSProbeBindsTheHashOfAddressAndCertificateKey() throws {
        let f = try Pinned.load()
        let prefix = try #require(SNPBinding.tls(address: Fixture.hex(f.address), certificateKeyFingerprint: Fixture.hex(f.tls_fingerprint)))
        #expect(try f.verdict(f.tls_leg, prefix: prefix).isVerified)
        var otherKey = Fixture.hex(f.tls_fingerprint); otherKey[31] ^= 1
        let wrong = try #require(SNPBinding.tls(address: Fixture.hex(f.address), certificateKeyFingerprint: otherKey))
        #expect(try f.verdict(f.tls_leg, prefix: wrong) == .evidence(.keyOrNonceNotBound))
    }

    @Test func aLegCountsOnlyAsOneOfTheListedVerifiedGuests() throws {
        let f = try Pinned.load()
        let listed = Policy.sameKeyService(try f.pinned.map { try f.verdict($0) })
        let nodePrefix = try #require(SNPBinding.ecdsa(address: Fixture.hex(f.address)))
        let node = try f.verdict(f.node_leg, prefix: nodePrefix)
        #expect(Policy.leg(node, among: listed).isVerified)

        // Genuine hardware, the right image and app, the list's key service: and still not a guest the list names.
        let unlisted = try f.verdict(f.unlisted_leg)
        #expect(unlisted.isVerified)
        #expect(Policy.leg(unlisted, among: listed) == .evidence(.notAListedGuest))

        // Its listed copy is not verified: the leg is worth no more.
        var oneDown = listed
        oneDown[1] = .couldntCheck("amd's revocation list is not available")
        #expect(Policy.leg(node, among: oneDown) == .couldntCheck("amd's revocation list is not available"))
        oneDown[1] = .evidence(.tcbBelowFloor)
        #expect(Policy.leg(node, among: oneDown) == .evidence(.notAListedGuest))

        // A leg whose signed launch names a key service is not the listed guest whose launch names none, and the
        // other way round: the launch documents differ, so the names can never be partly present across a leg.
        let unnamedList = Policy.sameKeyService(try f.unnamed.map { try f.verdict($0) })
        #expect(unnamedList.allSatisfy { $0.isVerified })
        #expect(Policy.leg(node, among: unnamedList) == .evidence(.notAListedGuest))
        #expect(Policy.leg(try f.verdict(f.unnamed[1]), among: listed) == .evidence(.notAListedGuest))
        #expect(Policy.leg(try f.verdict(f.unnamed[1]), among: unnamedList).isVerified)

        // No list at all gates on its own; a leg that failed keeps its own verdict.
        #expect(Policy.leg(node, among: []).isVerified)
        #expect(Policy.leg(.evidence(.reportSignature), among: listed) == .evidence(.reportSignature))
        #expect(Policy.leg(.couldntCheck("x"), among: listed) == .couldntCheck("x"))
    }

    /// The real captures: each direct-host leg is one of near.ai's listed guests and gets that guest's verdict.
    @Test func nearAIsDirectLegsGetTheirListedGuestsVerdict() throws {
        struct Direct: Decodable { let entries: [Entry]; struct Entry: Decodable {
            let model: String, nonce: String, signing_public_key: String, dstack_attestation: String } }
        let base = try EnclavePolicyTests.first()
        func verdict(_ attestation: Data, _ key: String, _ nonce: String) throws -> Policy.Verdict {
            let report = try SNPReport(try DstackSNPAttestation(attestation).report)
            return Policy.evaluate(attestation: attestation, key: Fixture.hex(key), nonce: Fixture.hex(nonce), appCompose: base.compose,
                                   collateral: .init(ask: base.collateral.ask, vcek: try NearAIEndToEndTests.vcek(for: report),
                                                     revocationList: base.collateral.revocationList), now: Fixture.now)
        }
        for leg in try JSONDecoder().decode(Direct.self, from: try Fixture.data("nearai_dsv41_1214_direct_20261217.json")).entries {
            let listed = Policy.sameKeyService(try Fixture.nearAI().filter { $0.model == leg.model }.map {
                try verdict(Fixture.hex($0.dstack_attestation), $0.signing_public_key, $0.nonce)
            })
            #expect(listed.count == 4)
            let judged = Policy.leg(try verdict(Fixture.hex(leg.dstack_attestation), leg.signing_public_key, leg.nonce), among: listed)
            #expect(judged.isVerified && judged.launch?.keyService == nil, "\(judged)")
        }
    }

    @Test func anAttestationNamesItsGuestBeforeAMDIsAsked() throws {
        let entry = try #require(try Fixture.nearAI().first)
        let own = try SNPSelfDescription(attestation: Fixture.hex(entry.dstack_attestation))
        #expect(own.instanceID == entry.instance_id)
        #expect(own.appID == entry.app_id)
        #expect(own.composeHash == entry.app_compose_sha256)
        #expect(own.keyProviderID == nil)
        #expect(own.startsWith(Fixture.hex(entry.signing_public_key)) && own.echoes(nonce: Fixture.hex(entry.nonce)))
        #expect(!own.echoes(nonce: Data(count: 32)))
        let compose = try Pinned.compose()
        #expect(own.commits(toCompose: compose) && !own.commits(toCompose: compose + " "))
        #expect(try SNPSelfDescription(attestation: Fixture.hex(try Pinned.load().pinned[0].attestation)).keyProviderID == String(repeating: "a1", count: 32))
        #expect(throws: (any Error).self) { try SNPSelfDescription(attestation: Data([0, 3, 0])) }
    }
}
