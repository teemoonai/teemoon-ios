//
//  ReferenceSEVSNPVerifier.swift
//  SEVSNPVerifier
//
//  Test code: teemoon's own AMD chain, kept as the second reading of near.ai's shared vectors. The app uses near.ai's SDK.
//
//  Verifies an AMD SEV-SNP attestation report against AMD's pinned root: ARK → ASK → VCEK, the report's signature
//  under the VCEK, the VCEK's chip and TCB against the report's, and the report's policy. A port of dstack's
//  sev-snp-qvl (verify_amd_snp_attestation_with_cert_chain), stricter in two places: report version 2 is refused
//  and the ASK and VCEK must be inside their validity period.
//
//  NOT checked here, and a caller must not treat a report as verified without them: that REPORT_DATA carries the
//  caller's key and nonce, which guest image and app launched (`SNPLaunch`), that the image is one somebody
//  reviewed, a minimum TCB (`TCBRequirement`; none ship), and the ASK's revocation list (not implemented).
//

import Foundation
@testable import SEVSNPVerifier

public struct VerifiedSNPReport: Equatable, Sendable {
    public let report: SNPReport
    public let tcbStatus: TCBStatus
}

public enum SEVSNPVerifier {
    /// `ask` and `vcek` as PEM or DER. Throws on the first check that fails; a returned value passed all of them.
    public static func verify(report data: Data, ask: Data, vcek: Data, now: Date,
                              tcbRequirements: [TCBRequirement] = []) throws -> VerifiedSNPReport {
        let report = try SNPReport(data)
        guard let rootPEM = AMDRootKeys.pem(report.product).data(using: .utf8) else { throw SEVSNPError.chain("no pinned root") }
        try verify(report: report, ark: X509Certificate(pemOrDER: rootPEM), ask: X509Certificate(pemOrDER: ask),
                   vcek: X509Certificate(pemOrDER: vcek), now: now)
        return VerifiedSNPReport(report: report, tcbStatus: tcbStatus(report, tcbRequirements))
    }

    static func verify(report: SNPReport, ark: X509Certificate, ask: X509Certificate, vcek: X509Certificate, now: Date) throws {
        try verifyChain(ark: ark, ask: ask, vcek: vcek, now: now)
        guard case .p384(let point) = vcek.publicKey, let rs = report.signatureRS,
              AMDSignature.ecdsaP384SHA384IsValid(rs: rs, message: report.signedBytes, point: point) else {
            throw SEVSNPError.reportSignature
        }
        try verifyVCEKBindsReport(vcek, report)
        try report.checkPolicy()
    }

    static func verifyChain(ark: X509Certificate, ask: X509Certificate, vcek: X509Certificate, now: Date) throws {
        guard ark.isCA, ask.isCA else { throw SEVSNPError.chain("the ark and ask must be certificate authorities") }
        guard ark.subject == ark.issuer, ask.issuer == ark.subject, vcek.issuer == ask.subject else {
            throw SEVSNPError.chain("issuer and subject do not chain")
        }
        for (name, certificate) in [("ask", ask), ("vcek", vcek)] where now < certificate.notBefore || now > certificate.notAfter {
            throw SEVSNPError.chain("the \(name) certificate is outside its validity period")
        }
        try verifySignature(of: ark, by: ark, name: "ark")
        try verifySignature(of: ask, by: ark, name: "ask")
        try verifySignature(of: vcek, by: ask, name: "vcek")
    }

    /// Whether `ask` is, right now, an intermediate the pinned root of `product` signed: what a cache may keep.
    public static func intermediateIsTrusted(ask: Data, product: AMDProduct, now: Date) -> Bool {
        guard let ark = try? X509Certificate(pemOrDER: Data(AMDRootKeys.pem(product).utf8)), let ask = try? X509Certificate(pemOrDER: ask),
              ark.isCA, ask.isCA, ask.issuer == ark.subject, ask.notBefore <= now, now <= ask.notAfter else { return false }
        return (try? verifySignature(of: ask, by: ark, name: "ask")) != nil
    }

    /// Whether `vcek` is the key AMD certified for this report's chip at its TCB, under a trusted `ask`.
    public static func vcekIsThisReports(vcek: Data, ask: Data, report: SNPReport, now: Date) -> Bool {
        guard let ark = try? X509Certificate(pemOrDER: Data(AMDRootKeys.pem(report.product).utf8)),
              let ask = try? X509Certificate(pemOrDER: ask), let vcek = try? X509Certificate(pemOrDER: vcek) else { return false }
        return (try? verifyChain(ark: ark, ask: ask, vcek: vcek, now: now)) != nil && (try? verifyVCEKBindsReport(vcek, report)) != nil
    }

    /// Whether `vcek` is, right now, a chip key AMD certified under a trusted `ask`, for whichever chip and TCB: what a
    /// cache may keep. It says nothing about any one report; `vcekIsThisReports` decides that.
    public static func vcekChainHolds(vcek: Data, ask: Data, product: AMDProduct, now: Date) -> Bool {
        guard let ark = try? X509Certificate(pemOrDER: Data(AMDRootKeys.pem(product).utf8)),
              let ask = try? X509Certificate(pemOrDER: ask), let vcek = try? X509Certificate(pemOrDER: vcek) else { return false }
        return (try? verifyChain(ark: ark, ask: ask, vcek: vcek, now: now)) != nil
    }

    static func verifySignature(of certificate: X509Certificate, by issuer: X509Certificate, name: String) throws {
        guard certificate.signatureAlgorithm == certificate.tbsSignatureAlgorithm else {
            throw SEVSNPError.chain("the \(name) certificate's outer signature algorithm is not the signed one")
        }
        guard AMDSignature.rsaPSSSHA384Encodings.contains(certificate.signatureAlgorithm) else {
            throw SEVSNPError.chain("the \(name) certificate is not signed with rsa-pss sha-384")
        }
        guard case .rsa(let key) = issuer.publicKey,
              AMDSignature.rsaPSSSHA384IsValid(signature: certificate.signature, message: certificate.tbs, pkcs1PublicKey: key) else {
            throw SEVSNPError.chain("the \(name) certificate's signature is invalid")
        }
    }

    /// A VCEK is derived per chip and per TCB: its hwID and SPL extensions must be the report's CHIP_ID and
    /// REPORTED_TCB, or a key from another chip or an older TCB could sign for this one.
    static func verifyVCEKBindsReport(_ vcek: X509Certificate, _ report: SNPReport) throws {
        let chip = [UInt8](report.chipID)
        guard chip.contains(where: { $0 != 0 }) else { throw SEVSNPError.vcekBinding("the report masks its chip id") }
        // Turin VCEKs may carry only the first 8 bytes; older ones the raw 64, newer ones a DER OCTET STRING.
        let lengths = report.product == .turin ? [8, 64] : [64]
        let raw = try extensionValue(vcek, "1.3.6.1.4.1.3704.1.4")
        let hwID: [UInt8]
        if lengths.contains(raw.count) {
            hwID = raw
        } else if let node = try? DERNode.only(raw[...], tag: 0x04), lengths.contains(node.content.count) {
            hwID = Array(node.content)
        } else {
            throw SEVSNPError.vcekBinding("invalid vcek hwID extension")
        }
        guard Array(chip.prefix(hwID.count)) == hwID else { throw SEVSNPError.vcekBinding("the vcek's hwID is not the report's chip id") }

        let tcb = report.reportedTCB
        var expected: [(oid: String, name: String, value: UInt8)] = [
            ("1.3.6.1.4.1.3704.1.3.1", "blSPL", tcb.bootloader), ("1.3.6.1.4.1.3704.1.3.2", "teeSPL", tcb.tee),
            ("1.3.6.1.4.1.3704.1.3.3", "snpSPL", tcb.snp), ("1.3.6.1.4.1.3704.1.3.8", "ucodeSPL", tcb.microcode),
        ]
        if report.product == .turin {
            guard let fmc = tcb.fmc else { throw SEVSNPError.vcekBinding("a turin report has no fmc level") }
            expected.append(("1.3.6.1.4.1.3704.1.3.9", "fmcSPL", fmc))
        }
        for item in expected {
            let value = try extensionValue(vcek, item.oid)
            guard let certified = try? DERNode.only(value[...], tag: 0x02).smallInteger, certified <= 255 else {
                throw SEVSNPError.vcekBinding("invalid vcek \(item.name) extension")
            }
            guard certified == Int(item.value) else {
                throw SEVSNPError.vcekBinding("the vcek's \(item.name) \(certified) is not the report's \(item.value)")
            }
        }
    }

    private static func extensionValue(_ vcek: X509Certificate, _ oid: String) throws -> [UInt8] {
        do { return Array(try vcek.uniqueExtension(oid).value) } catch SEVSNPError.certificate(let why) { throw SEVSNPError.vcekBinding(why) }
    }

    static func tcbStatus(_ report: SNPReport, _ requirements: [TCBRequirement]) -> TCBStatus {
        let mine = requirements.filter { $0.cpuid == report.cpuid }
        guard !mine.isEmpty else { return .notJudged }
        let met = mine.allSatisfy { need in
            [report.reportedTCB, report.committedTCB, report.launchTCB].allSatisfy { $0.meets(need.minimum) }
        }
        return met ? .upToDate : .outOfDate
    }
}
