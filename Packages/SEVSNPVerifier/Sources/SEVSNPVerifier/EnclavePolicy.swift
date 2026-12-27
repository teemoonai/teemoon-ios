//
//  EnclavePolicy.swift
//  SEVSNPVerifier
//
//  teemoon's own rules for one SEV-SNP enclave near.ai lists, on bytes near.ai's SDK verifies under AMD's root
//  (Packages/NearAITrust, NearAMDCheck.swift). No rule may be dropped to make an entry pass.
//

import Foundation

public enum SNPCollateral {
    /// AMD's key server. The path carries the chip id and the TCB the report names, nothing else.
    public static let host = "kdsintf.amd.com"

    public static func vcekURL(for report: SNPReport) -> URL? {
        let tcb = report.reportedTCB
        let levels = "blSPL=\(tcb.bootloader)&teeSPL=\(tcb.tee)&snpSPL=\(tcb.snp)&ucodeSPL=\(tcb.microcode)"
        let chip = [UInt8](report.chipID)
        func hex(_ bytes: ArraySlice<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        if report.product == .turin {
            guard let fmc = tcb.fmc else { return nil }
            return URL(string: "https://\(host)/vcek/v1/Turin/\(hex(chip.prefix(8)))?fmcSPL=\(fmc)&\(levels)")
        }
        return URL(string: "https://\(host)/vcek/v1/\(report.product.rawValue)/\(hex(chip[...]))?\(levels)")
    }
}

public enum SNPEnclavePolicy {
    /// The lowest TCB accepted per CPU. Turin 00b00f21: snp 8 is AMD-SB-3059's fix and microcode 118 is AMD-SB-3061's
    /// (0x0B002176); fmc, bootloader and tee are the level near.ai's fleet reported on 2026-12-17 (POLICY.md). Raise a
    /// level by hand when AMD publishes a higher fix; never lower one. A CPU with no entry is never verified.
    public static let tcbFloor: [TCBRequirement] = [
        TCBRequirement(cpuid: "00b00f21", minimum: SNPTCB(fmc: 1, bootloader: 3, tee: 3, snp: 8, microcode: 118)),
    ]

    /// Guest policy bits that grant something: SMT (16) is what dstack 0.6.8 launches with and is allowed; a migration
    /// agent (18), debug (19) or CXL (21) is looser than the fleet's 0x30000 and refused. Restriction bits may be set.
    public static let grantsRefused: UInt64 = 1 << 18 | 1 << 19 | 1 << 21

    public enum Evidence: Equatable, Sendable {
        case malformed(String)
        case chain(String)
        case reportSignature
        case vcekNotThisReports(String)
        case guestPolicy(String)
        case keyOrNonceNotBound
        case launchNotThisImage(String)
        case appNotBound(String)
        case composeNotBound
        case tcbBelowFloor
        case intermediateRevoked
        /// The signed launch says something other than near.ai's key service (`key_provider` "kms") gave the key.
        case keyNotFromKeyService
        /// The list names more than one key service for one key (`sameKeyService`).
        case keyServiceDiffers
        /// Some of the list's signed launches name the key service and some do not (`sameKeyService`).
        case keyServicePartlyNamed
        /// AMD and Intel entries on one list: nothing shows their key-service names are the same thing (`sameKeyService`).
        case keyServiceNotComparable
        /// A leg read off the load balancer is not one of the guests the list names (`leg(_:among:)`).
        case notAListedGuest
    }

    public enum Verdict: Equatable, Sendable {
        /// Everything held. `launch` names the OS image, compose, app and instance the hardware vouches for. Its
        /// `keyService` is nil when the signed launch does not name the key service: a pass with that limit, as
        /// near.ai's inference SDK passes it (the maintainer's call, 2026-12-17). Show the limit; never hide it.
        case verified(SNPLaunch)
        /// A check failed: evidence, like a TDX quote that fails.
        case evidence(Evidence)
        /// Collateral is missing or the revocation list is not current: nothing was proven either way. Never a pass.
        case couldntCheck(String)
        /// A document is missing because AMD's key server answered 429 for its own URL: `couldntCheck` exactly, never a
        /// pass and never evidence; only the words differ. Never select it from a reason's text.
        case keyServerBusy(String)
        /// This phone could not run the check (a verifier module that did not load, trapped or ran out of time or
        /// memory): nothing was proven either way, and nobody else is to blame. Never a pass.
        case couldntCheckHere(String)
        /// The hardware checks hold on a CPU no TCB floor is listed for. Not a pass.
        case tcbNotJudged(cpuid: String)
    }

    /// teemoon's own rules on one report, asked of nobody: guest policy, the key and nonce it carries, the launch
    /// recomputed from the image's recipe, the app and compose it measured, the firmware floor and the key service.
    /// `.verified` here says nothing about the hardware: a caller must hold `report` to what near.ai's module verified
    /// before it counts. `key` is the 32 bytes REPORT_DATA must start with (the signing key, or an `SNPBinding`),
    /// `nonce` the 32 the report was asked with, `appCompose` the entry's `info.tcb_info.app_compose` as served.
    public static func judge(_ attestation: DstackSNPAttestation, report: SNPReport, key: Data, nonce: Data, appCompose: String,
                             tcbFloor: [TCBRequirement] = tcbFloor) -> Verdict {
        do { try report.checkPolicy() } catch SEVSNPError.policy(let why) { return .evidence(.guestPolicy(why))
        } catch { return .evidence(.malformed("\(error)")) }
        if report.policy & grantsRefused != 0 { return .evidence(.guestPolicy("guest policy grants more than the fleet's")) }
        guard key.count == 32, nonce.count == 32, report.reportData == key + nonce, attestation.reportData == report.reportData else {
            return .evidence(.keyOrNonceNotBound)
        }
        let launch: SNPLaunch
        do { launch = try SNPLaunch(report: report, vmConfig: attestation.vmConfig)
        } catch SEVSNPError.mrConfig(let why) { return .evidence(.appNotBound(why))
        } catch SEVSNPError.launch(let why) { return .evidence(.launchNotThisImage(why))
        } catch { return .evidence(.malformed("\(error)")) }
        // The document the attestation carries and the one in its config must be the same bytes HOST_DATA commits to.
        guard (try? attestation.boundMrConfig(report: report)) == launch.mrConfig else { return .evidence(.appNotBound("two launch documents")) }
        guard launch.mrConfig.composeHash == SNPLaunch.sha256(Data(appCompose.utf8)) else { return .evidence(.composeNotBound) }
        switch tcbStatus(report, tcbFloor) {
        case .outOfDate: return .evidence(.tcbBelowFloor)
        case .notJudged: return .tcbNotJudged(cpuid: report.cpuid)
        case .upToDate: break
        }
        guard launch.mrConfig.keyProvider == "kms" else { return .evidence(.keyNotFromKeyService) }
        return .verified(launch)
    }

    /// The reported, committed and launch TCBs each meet every floor listed for the report's CPU.
    static func tcbStatus(_ report: SNPReport, _ requirements: [TCBRequirement]) -> TCBStatus {
        let mine = requirements.filter { $0.cpuid == report.cpuid }
        guard !mine.isEmpty else { return .notJudged }
        let met = mine.allSatisfy { need in
            [report.reportedTCB, report.committedTCB, report.launchTCB].allSatisfy { $0.meets(need.minimum) }
        }
        return met ? .upToDate : .outOfDate
    }
}

public extension SNPEnclavePolicy.Verdict {
    /// The launch the hardware vouches for; nil unless verified.
    var launch: SNPLaunch? { if case .verified(let launch) = self { launch } else { nil } }

    var isVerified: Bool { if case .verified = self { return true }; return false }

    /// Nothing proven either way: AMD's documents were not to be had, or this phone could not run the check.
    var isUnchecked: Bool {
        switch self {
        case .couldntCheck, .keyServerBusy, .couldntCheckHere: true
        case .verified, .evidence, .tcbNotJudged: false
        }
    }
}

/// The 32 bytes each leg's REPORT_DATA starts with; the nonce is the other 32. The same layouts a TDX quote carries.
public enum SNPBinding {
    /// The model leg: the Ed25519 key a request is sealed to.
    public static func ed25519(key: Data) -> Data? { key.count == 32 ? key : nil }
    /// The node report: the 20-byte ECDSA address, then 12 zero bytes.
    public static func ecdsa(address: Data) -> Data? { address.count == 20 ? address + Data(count: 12) : nil }
    /// The TLS probe: SHA-256(address ‖ fingerprint of the certificate's key).
    public static func tls(address: Data, certificateKeyFingerprint: Data) -> Data? {
        guard address.count == 20, certificateKeyFingerprint.count == 32 else { return nil }
        return SNPLaunch.sha256(address + certificateKeyFingerprint)
    }
}

public extension SNPEnclavePolicy {
    /// One key, one key service, over the verified entries of one list. All naming the same one, or none naming any,
    /// stands. Two names, a name on some and not others, or Intel entries beside them (`besideIntelEntries`) leaves no
    /// entry verified. Never let an unnamed entry borrow a neighbour's name.
    static func sameKeyService(_ listed: [Verdict], besideIntelEntries: Bool = false) -> [Verdict] {
        let named = listed.compactMap { $0.launch.map(\.keyService) }
        let problem: Evidence? = if !named.isEmpty, besideIntelEntries { .keyServiceNotComparable }
            else if Set(named.compactMap { $0 }).count > 1 { .keyServiceDiffers }
            else if named.contains(nil), named.contains(where: { $0 != nil }) { .keyServicePartlyNamed }
            else { nil }
        guard let problem else { return listed }
        return listed.map { $0.isVerified ? .evidence(problem) : $0 }
    }

    /// A report read off a model's host comes from whichever guest the load balancer picked: it must be one the list
    /// names, launched from the same document, and it is worth no more than that listed guest's own verdict. With no
    /// list (`listed` empty) the leg keeps its own verdict: the missing list blocks on its own.
    static func leg(_ leg: Verdict, among listed: [Verdict]) -> Verdict {
        guard !listed.isEmpty, let launch = leg.launch else { return leg }
        if let match = listed.first(where: { $0.launch == launch }) { return match.isVerified ? leg : match }
        // A listed guest AMD could not be asked about names no instance, and this leg may be that one: not evidence, not a pass.
        if let unread = listed.first(where: { $0.isUnchecked }) { return unread }
        return .evidence(.notAListedGuest)
    }
}

/// What a `dstack_attestation` says about itself before AMD's signature is checked: enough to name the guest and to
/// see that its own documents agree, as replaying a TDX boot log does. Proves nothing about the hardware.
public struct SNPSelfDescription: Equatable, Sendable {
    public let report: SNPReport
    /// The launch document HOST_DATA commits to.
    public let mrConfig: MrConfigV3

    public init(attestation data: Data) throws {
        let attestation = try DstackSNPAttestation(data)
        report = try SNPReport(attestation.report)
        mrConfig = try attestation.boundMrConfig(report: report)
    }

    public var instanceID: String? { mrConfig.instanceID.map(Self.hex) }
    public var appID: String? { mrConfig.appID.map(Self.hex) }
    public var keyProviderID: String? { mrConfig.keyProviderID.flatMap { $0.isEmpty ? nil : Self.hex($0) } }
    public var composeHash: String { Self.hex(mrConfig.composeHash) }

    public func startsWith(_ prefix: Data) -> Bool { prefix.count == 32 && report.reportData.prefix(32) == prefix }
    public func echoes(nonce: Data) -> Bool { nonce.count == 32 && report.reportData.suffix(32) == nonce }
    public func commits(toCompose appCompose: String) -> Bool { mrConfig.composeHash == SNPLaunch.sha256(Data(appCompose.utf8)) }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
