//
//  ReferenceEvaluate.swift
//  SEVSNPVerifierTests
//
//  The whole verdict with teemoon's own chain check, as it was before near.ai's SDK took the hardware: the shared vectors'
//  second opinion. The rules after the chain are the app's (`SNPEnclavePolicy.judge`).
//

import Foundation
@testable import SEVSNPVerifier

extension SNPEnclavePolicy {
    public struct Collateral: Equatable, Sendable {
        public var ask: Data?
        public var vcek: Data?
        public var revocationList: Data?
        /// The certificates (ASK or VCEK) are missing because AMD's key server answered 429 for their own URL (after the
        /// retry, or inside the hold). Words only: a busy key server is couldn't-check exactly as an unreachable one,
        /// never a pass and never evidence. Never set it for another document's 429.
        public var certificatesBusy: Bool
        /// The same, for the revocation list.
        public var revocationListBusy: Bool

        public init(ask: Data? = nil, vcek: Data? = nil, revocationList: Data? = nil, certificatesBusy: Bool = false,
                    revocationListBusy: Bool = false) {
            self.ask = ask; self.vcek = vcek; self.revocationList = revocationList
            self.certificatesBusy = certificatesBusy; self.revocationListBusy = revocationListBusy
        }

        /// Every document missing for AMD's 429, or none.
        public init(ask: Data? = nil, vcek: Data? = nil, revocationList: Data? = nil, keyServerBusy: Bool) {
            self.init(ask: ask, vcek: vcek, revocationList: revocationList, certificatesBusy: keyServerBusy, revocationListBusy: keyServerBusy)
        }

        /// Some document is missing for AMD's 429.
        public var keyServerBusy: Bool { certificatesBusy || revocationListBusy }

        /// The verdict for missing certificates: busy when AMD's 429 for them is why, else couldn't-check.
        public func certificatesMissing(_ why: String) -> Verdict { certificatesBusy ? .keyServerBusy(why) : .couldntCheck(why) }

        /// The verdict for a missing list: busy when AMD's 429 for it is why, else couldn't-check.
        public func listMissing(_ why: String) -> Verdict { revocationListBusy ? .keyServerBusy(why) : .couldntCheck(why) }
    }

    /// `attestation` is the entry's `dstack_attestation` bytes; `key` the 32 bytes REPORT_DATA must start with (the
    /// signing key, or an `SNPBinding`); `nonce` the 32 bytes the report was asked with; `appCompose` the entry's
    /// `info.tcb_info.app_compose` text as served.
    public static func evaluate(attestation data: Data, key: Data, nonce: Data, appCompose: String, collateral: Collateral,
                                now: Date, tcbFloor: [TCBRequirement] = tcbFloor) -> Verdict {
        evaluate(attestation: data, key: key, nonce: nonce, appCompose: appCompose, collateral: collateral, now: now,
                 tcbFloor: tcbFloor, rootPEM: nil)
    }

    /// `rootPEM` replaces AMD's pinned root. Tests only: it is internal so that no caller outside this package can
    /// name a root. Never make it public.
    static func evaluate(attestation data: Data, key: Data, nonce: Data, appCompose: String, collateral: Collateral,
                         now: Date, tcbFloor: [TCBRequirement], rootPEM: String?) -> Verdict {
        let attestation: DstackSNPAttestation, parsed: SNPReport
        do {
            attestation = try DstackSNPAttestation(data)
            parsed = try SNPReport(attestation.report)
        } catch { return .evidence(.malformed("\(error)")) }

        // Certificates the guest attached win; otherwise the caller fetched them.
        var ask = collateral.ask, vcek = collateral.vcek
        if attestation.certificateChain.count == 2 { ask = attestation.certificateChain[0]; vcek = attestation.certificateChain[1] }
        guard let ask, let vcek else { return collateral.certificatesMissing("amd's certificates for this chip are not available") }

        let verified: VerifiedSNPReport, ark: X509Certificate
        do {
            ark = try X509Certificate(pemOrDER: Data((rootPEM ?? AMDRootKeys.pem(parsed.product)).utf8))
            try SEVSNPVerifier.verify(report: parsed, ark: ark, ask: X509Certificate(pemOrDER: ask), vcek: X509Certificate(pemOrDER: vcek), now: now)
            verified = VerifiedSNPReport(report: parsed, tcbStatus: SEVSNPVerifier.tcbStatus(parsed, tcbFloor))
        } catch SEVSNPError.reportSignature { return .evidence(.reportSignature)
        } catch SEVSNPError.chain(let why) { return .evidence(.chain(why))
        } catch SEVSNPError.certificate(let why) { return .evidence(.chain(why))
        } catch SEVSNPError.vcekBinding(let why) { return .evidence(.vcekNotThisReports(why))
        } catch SEVSNPError.policy(let why) { return .evidence(.guestPolicy(why))
        } catch { return .evidence(.malformed("\(error)")) }
        let report = verified.report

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

        switch verified.tcbStatus {
        case .outOfDate: return .evidence(.tcbBelowFloor)
        case .notJudged: return .tcbNotJudged(cpuid: report.cpuid)
        case .upToDate: break
        }

        guard let list = collateral.revocationList else { return collateral.listMissing("amd's revocation list is not available") }
        do {
            if try SEVSNPVerifier.askIsRevoked(crl: [UInt8](list), ark: ark, ask: X509Certificate(pemOrDER: ask), now: now) {
                return .evidence(.intermediateRevoked)
            }
        } catch SEVSNPError.revocation("the list is not current") {
            return .couldntCheck("amd's revocation list is out of date")
        } catch { return .couldntCheck("amd's revocation list could not be read") }

        guard launch.mrConfig.keyProvider == "kms" else { return .evidence(.keyNotFromKeyService) }
        return .verified(launch)
    }
}
