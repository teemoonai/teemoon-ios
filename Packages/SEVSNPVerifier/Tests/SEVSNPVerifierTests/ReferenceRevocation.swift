//
//  Revocation.swift
//  SEVSNPVerifier
//
//  AMD's per-family revocation list (`<key server>/<Product>/crl`). It revokes intermediates (ASK); a VCEK is retired
//  by a TCB update instead. A port of dstack sev-snp-qvl `crl_revokes_ask`: the list must be signed by the pinned
//  root, current, and free of critical extensions. A list that fails any of that proves nothing: it throws.
//

import Foundation
@testable import SEVSNPVerifier

public extension SEVSNPVerifier {
    /// Whether AMD's list for the ASK's family revokes it. `crl` is DER, `ask` PEM or DER.
    static func askIsRevoked(crl: Data, ask: Data, product: AMDProduct, now: Date) throws -> Bool {
        try askIsRevoked(crl: [UInt8](crl), ark: X509Certificate(pemOrDER: Data(AMDRootKeys.pem(product).utf8)),
                         ask: X509Certificate(pemOrDER: ask), now: now)
    }

    /// The window of a list the pinned root signed; throws for any other list. What a cache may keep, and until when.
    static func revocationListWindow(crl: Data, product: AMDProduct) throws -> (thisUpdate: Date, nextUpdate: Date) {
        let list = try trustedList([UInt8](crl), ark: X509Certificate(pemOrDER: Data(AMDRootKeys.pem(product).utf8)))
        return (list.thisUpdate, list.nextUpdate)
    }

    /// The list's fields once its issuer and signature are the root's. Its window is the caller's to judge.
    private static func trustedList(_ crl: [UInt8], ark: X509Certificate) throws -> (fields: [DERNode], thisUpdate: Date, nextUpdate: Date) {
        let parts = try DERNode.only(crl[...], tag: 0x30).children
        guard parts.count == 3, parts[0].tag == 0x30, parts[1].tag == 0x30 else { throw SEVSNPError.revocation("not a revocation list") }
        let signature = Array(try parts[2].bitString)
        var fields = try parts[0].children[...]
        if fields.first?.tag == 0x02 { fields = fields.dropFirst() }
        guard fields.count >= 4 else { throw SEVSNPError.revocation("revocation list is missing fields") }
        let f = Array(fields)
        guard f[0].tag == 0x30, f[1].tag == 0x30 else { throw SEVSNPError.revocation("unexpected revocation list layout") }
        guard Array(f[1].whole) == ark.subject else { throw SEVSNPError.revocation("the list is not issued by this root") }
        let algorithm = Array(parts[1].whole)
        guard algorithm == Array(f[0].whole), AMDSignature.rsaPSSSHA384Encodings.contains(algorithm), case .rsa(let key) = ark.publicKey,
              AMDSignature.rsaPSSSHA384IsValid(signature: signature, message: Array(parts[0].whole), pkcs1PublicKey: key) else {
            throw SEVSNPError.revocation("the list's signature is invalid")
        }
        guard let thisUpdate = try? X509Certificate.time(f[2]), let nextUpdate = try? X509Certificate.time(f[3]) else {
            throw SEVSNPError.revocation("the list has no validity window")
        }
        return (f, thisUpdate, nextUpdate)
    }

    internal static func askIsRevoked(crl: [UInt8], ark: X509Certificate, ask: X509Certificate, now: Date) throws -> Bool {
        guard ask.issuer == ark.subject else { throw SEVSNPError.revocation("the list is not issued by this root") }
        let (f, thisUpdate, nextUpdate) = try trustedList(crl, ark: ark)
        guard thisUpdate <= now, now < nextUpdate else { throw SEVSNPError.revocation("the list is not current") }
        var revoked = false
        for field in f.dropFirst(4) {
            switch field.tag {
            case 0x30:
                for entry in try field.children {
                    let item = try entry.children
                    guard entry.tag == 0x30, item.count >= 2, item[0].tag == 0x02 else { throw SEVSNPError.revocation("malformed revoked entry") }
                    for extensions in item.dropFirst(2) where try Self.hasCriticalExtension(extensions) {
                        throw SEVSNPError.revocation("the list has a critical extension")
                    }
                    if Array(item[0].content) == ask.serial { revoked = true }
                }
            case 0xA0:
                if try Self.hasCriticalExtension(try DERNode.only(field.content, tag: 0x30)) {
                    throw SEVSNPError.revocation("the list has a critical extension")
                }
            default:
                throw SEVSNPError.revocation("unexpected revocation list field")
            }
        }
        return revoked
    }

    private static func hasCriticalExtension(_ extensions: DERNode) throws -> Bool {
        guard extensions.tag == 0x30 else { throw SEVSNPError.revocation("malformed extensions") }
        return try extensions.children.contains { ext in
            let parts = try ext.children
            guard (2...3).contains(parts.count) else { throw SEVSNPError.revocation("malformed extensions") }
            return parts.count == 3 && parts[1].tag == 0x01 && parts[1].content.first != 0
        }
    }
}
