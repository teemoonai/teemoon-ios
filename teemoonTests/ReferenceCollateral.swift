//
//  ReferenceCollateral.swift
//  teemoonTests
//
//  teemoon's own assembly of Intel's documents for a quote, kept only for the shared vectors (conformance/
//  collateral.json) that both apps read. The app itself asks near.ai's SDK.
//

import Foundation
@testable import teemoon

/// A near.ai gateway quote with Intel's answers for it, recorded 2026-07-11.
struct CollateralSnapshot: Decodable {
    let quoteHex: String
    let nowSecs: UInt64
    let responses: [String: Response]
    var day: Date { Date(timeIntervalSince1970: TimeInterval(nowSecs)) }

    struct Response: Decodable {
        let bodyB64: String
        let headers: [String: String]
        enum CodingKeys: String, CodingKey { case bodyB64 = "body_b64", headers }
    }
    enum CodingKeys: String, CodingKey { case quoteHex = "quote_hex", nowSecs = "now_secs", responses }

    static func load(file: String = #filePath) throws -> CollateralSnapshot {
        try JSONDecoder().decode(CollateralSnapshot.self, from: TestFixture.data("dcap_pcs_snapshot.json", file: file))
    }

    /// Intel's answer for `path`, whatever the query's spelling.
    func answer(_ url: URL) -> Response? { responses.first { URL(string: $0.key)?.path == url.path }?.value }
}

enum ReferenceCollateral {
    struct Missing: Error { let what: String }

    /// The fields dcap verification takes, from the recorded answers.
    static func fields(_ snapshot: CollateralSnapshot) throws -> [String: String] {
        func part(_ mark: String) throws -> (body: Data, headers: [String: String]) {
            guard let one = snapshot.responses.first(where: { $0.key.contains(mark) })?.value, let body = Data(base64Encoded: one.bodyB64) else { throw Missing(what: mark) }
            return (body, one.headers)
        }
        func chain(_ headers: [String: String], _ names: String...) throws -> String {
            for name in names {
                if let pem = headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value.removingPercentEncoding { return pem }
            }
            throw Missing(what: names[0])
        }
        func signed(_ body: Data, _ key: String) throws -> (raw: String, signature: String) {
            guard let raw = rawJSONObject(forKey: key, in: body),
                  let signature = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["signature"] as? String else { throw Missing(what: key) }
            return (raw, signature.lowercased())
        }
        let tcb = try part("/tcb?"), qe = try part("/qe/identity"), crl = try part("/pckcrl?"), root = try part("RootCA.der")
        let tcbInfo = try signed(tcb.body, "tcbInfo"), identity = try signed(qe.body, "enclaveIdentity")
        return ["pck_crl_issuer_chain": try chain(crl.headers, "SGX-PCK-CRL-Issuer-Chain"), "root_ca_crl": root.body.hexString, "pck_crl": crl.body.hexString,
                "tcb_info_issuer_chain": try chain(tcb.headers, "TCB-Info-Issuer-Chain", "SGX-TCB-Info-Issuer-Chain"),
                "tcb_info": tcbInfo.raw, "tcb_info_signature": tcbInfo.signature,
                "qe_identity_issuer_chain": try chain(qe.headers, "SGX-Enclave-Identity-Issuer-Chain"),
                "qe_identity": identity.raw, "qe_identity_signature": identity.signature,
                "pck_certificate_chain": try pckChain(in: Data(hexString: snapshot.quoteHex))]
    }

    /// The chain the quote carries.
    static func pckChain(in quote: Data) throws -> String {
        guard let first = quote.range(of: Data("-----BEGIN CERTIFICATE-----".utf8)),
              let last = quote.range(of: Data("-----END CERTIFICATE-----\n".utf8), options: .backwards) else { throw Missing(what: "pck chain") }
        return String(decoding: quote[first.lowerBound..<last.upperBound], as: UTF8.self)
    }

    /// Returns the raw `{…}` object following `"key":` in `body`, byte-exact
    /// (brace-balanced, string- and escape-aware). UTF-8 decoding is lossless
    /// here, so the returned String re-encodes to the identical bytes.
    static func rawJSONObject(forKey key: String, in body: Data) -> String? {
        let bytes = [UInt8](body)
        let pattern = [UInt8]("\"\(key)\"".utf8)
        guard var i = firstRange(of: pattern, in: bytes).map({ $0 + pattern.count }) else { return nil }
        while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
        guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { return nil }
        i += 1
        while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
        guard i < bytes.count, bytes[i] == UInt8(ascii: "{") else { return nil }
        let start = i
        var depth = 0
        var inString = false
        var escaped = false
        while i < bytes.count {
            let b = bytes[i]
            if inString {
                if escaped { escaped = false }
                else if b == UInt8(ascii: "\\") { escaped = true }
                else if b == UInt8(ascii: "\"") { inString = false }
            } else {
                switch b {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"): depth += 1
                case UInt8(ascii: "}"):
                    depth -= 1
                    if depth == 0 {
                        return String(bytes: bytes[start...i], encoding: .utf8)
                    }
                default: break
                }
            }
            i += 1
        }
        return nil
    }

    // MARK: - Root CA CRL distribution point (minimal DER walk)

    /// Extracts the first http(s) URI from the certificate's CRL Distribution
    /// Points extension (OID 2.5.29.31). Same minimal-DER-walk approach as
    /// the one ProvenanceVerifier had — iOS lacks SecCertificateCopyValues.
    static func crlDistributionPointURI(certDER: Data) -> String? {
        let bytes = [UInt8](certDER)
        // OID 2.5.29.31 = 55 1D 1F.
        let crlOID: [UInt8] = [0x06, 0x03, 0x55, 0x1D, 0x1F]
        guard let oidIdx = firstRange(of: crlOID, in: bytes) else { return nil }
        var i = oidIdx + crlOID.count
        // Optional BOOLEAN "critical" (01 01 FF).
        if i < bytes.count, bytes[i] == 0x01 { i += 3 }
        // OCTET STRING wrapper around the DistributionPoints SEQUENCE.
        guard i < bytes.count, bytes[i] == 0x04 else { return nil }
        i += 1
        guard let (octetLen, afterLen) = derLength(bytes, i) else { return nil }
        i = afterLen
        let octetEnd = min(i + octetLen, bytes.count)
        // Inside: nested SEQUENCE / [0] / [0] wrappers around GeneralNames;
        // scan for the URI tag [6] (0x86) whose value is an http(s) URL.
        while i < octetEnd {
            if bytes[i] == 0x86, let (len, after) = derLength(bytes, i + 1), after + len <= octetEnd,
               let uri = String(bytes: bytes[after..<after + len], encoding: .utf8),
               uri.hasPrefix("http") {
                return uri
            }
            i += 1
        }
        return nil
    }

    /// Extracts the DER bytes of each PEM certificate in `pem`, in order.
    static func pemCertificatesDER(_ pem: String) -> [Data] {
        var certs: [Data] = []
        var rest = Substring(pem)
        while let begin = rest.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = rest.range(of: "-----END CERTIFICATE-----") {
            let base64 = rest[begin.upperBound..<end.lowerBound]
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
            if let der = Data(base64Encoded: base64) { certs.append(der) }
            rest = rest[end.upperBound...]
        }
        return certs
    }

    private static func derLength(_ bytes: [UInt8], _ idx: Int) -> (Int, Int)? {
        guard idx < bytes.count else { return nil }
        let first = bytes[idx]
        if first & 0x80 == 0 { return (Int(first), idx + 1) }
        let count = Int(first & 0x7F)
        guard count > 0, count <= 4, idx + count < bytes.count else { return nil }
        var len = 0
        for j in 0..<count { len = (len << 8) | Int(bytes[idx + 1 + j]) }
        return (len, idx + 1 + count)
    }

    private static func firstRange(of pattern: [UInt8], in bytes: [UInt8]) -> Int? {
        guard !pattern.isEmpty, bytes.count >= pattern.count else { return nil }
        for start in 0...(bytes.count - pattern.count)
        where Array(bytes[start..<start + pattern.count]) == pattern {
            return start
        }
        return nil
    }
}
