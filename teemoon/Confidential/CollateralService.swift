//
//  CollateralService.swift
//  teemoon
//
//  Fetches Intel PCS collateral for a DCAP quote and assembles the JSON
//  dcap-qvl's verify() expects — a Swift port of the fetch recipe in
//  dcap_qvl::collateral::CollateralClient, validated end-to-end against a
//  real near.ai quote.
//
//  Two correctness traps the port preserves (both silently break
//  verification if violated):
//  - `tcb_info` / `qe_identity` must be the BYTE-EXACT sub-object from the
//    PCS response body — the Intel signature covers those exact bytes, so
//    they are extracted as raw substrings, never parsed-and-re-serialized.
//  - Collateral is time-varying (fresh issueDate/nextUpdate per fetch), so
//    verify(nowSecs:) must be given a time inside the returned window.
//
//  Fail-closed: any fetch or parse failure yields nil collateral, which
//  DCAPVerifier reports as an explicit verification failure.
//

import DcapQvl
import Foundation
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "collateral")

/// Minimal HTTP seam so tests can stub the PCS responses.
protocol CollateralHTTPClient: Sendable {
    /// GETs `url`; returns the body and response headers for HTTP 2xx, throws otherwise.
    func get(_ url: URL) async throws -> (body: Data, headers: [String: String])
}

struct URLSessionCollateralHTTP: CollateralHTTPClient {
    let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    func get(_ url: URL) async throws -> (body: Data, headers: [String: String]) {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw CollateralHTTPError(status: -1, host: url.host ?? url.absoluteString, path: url.path)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CollateralHTTPError(status: http.statusCode, host: url.host ?? "", path: url.path)
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key] = value }
        }
        return (data, headers)
    }
}

/// A non-2xx (or missing) response from a collateral endpoint, carrying the
/// status + which host/path failed so the reason survives to the UI.
struct CollateralHTTPError: Error, CustomStringConvertible {
    let status: Int
    let host: String
    let path: String
    /// Intel refusing a request built from the quote's own fields (FMSPC, CA) is an answer about the quote: hard.
    /// Do not widen this to other endpoints or statuses; those are outages (sendgate.json pcsStatus).
    var isEvidence: Bool {
        (path.hasSuffix("/tcb") || path.hasSuffix("/pckcrl")) && [400, 404, 422].contains(status)
    }
    var description: String {
        let resource = path.split(separator: "/").last.map(String.init) ?? path
        return status < 0 ? "no response from \(host)" : "HTTP \(status) from \(host) (\(resource))"
    }
}

/// Fetches PCCS collateral from Intel PCS (the collateral authority itself —
/// no third-party PCCS in the trust path) and assembles dcap-qvl's
/// `QuoteCollateralV3` JSON.
///
/// An actor because it caches the per-FMSPC collateral (TCB info, QE identity,
/// CRLs — identical for every machine of the same CPU SKU) so a record's
/// gateway/model/GPU quotes cost one PCS round trip, not three. Crucially the
/// PCK certificate chain is NOT part of that cache: it is machine-specific
/// (two machines share an FMSPC but not a PCK cert), so it is taken from each
/// quote individually. Caching it — as the previous JSON-level cache did —
/// served one machine's PCK chain for another's quote, which dcap-qvl rejects
/// as "Signature is invalid for qe_report in quote".
actor IntelPCSCollateralProvider: CollateralProvider {
    let http: CollateralHTTPClient
    /// PCS base URL, e.g. `https://api.trustedservices.intel.com`.
    let baseURL: String

    /// Per-FMSPC collateral fields (everything except pck_certificate_chain),
    /// keyed by "tee|fmspc|ca". Kept until dcap-qvl rejects a verify that used it
    /// (`discardCollateral`); never keep a rejected copy, never skip dcap-qvl's window check.
    private var fmspcCache: [String: Cached] = [:]
    /// A fetch in flight per key: a record's quotes and its trust scopes ask at once, and Intel answers once.
    private var fmspcInFlight: [String: Task<FMSPCFields, Error>] = [:]

    struct FMSPCFields: Sendable { let fields: [String: String] }

    /// `kept` is set for a copy read from disk: it is dropped at its nextUpdate, never used past it.
    private struct Cached {
        let fields: [String: String]
        let kept: CollateralDiskCache.Kept?
    }

    /// Across launches; nil keeps the cache in memory only.
    let disk: CollateralDiskCache?

    static let intelPCS = "https://api.trustedservices.intel.com"

    init(http: CollateralHTTPClient = URLSessionCollateralHTTP(),
         baseURL: String = IntelPCSCollateralProvider.intelPCS,
         disk: CollateralDiskCache? = nil) {
        self.http = http
        self.baseURL = baseURL
        self.disk = disk
    }

    func collateralJSON(forQuote rawQuote: Data) async throws -> Data {
        do {
            return try await assemble(rawQuote: rawQuote)
        } catch {
            logger.error("[collateral] fetch/assembly failed: \(error)")
            throw error
        }
    }

    enum CollateralError: Error, CustomStringConvertible {
        case quoteMissingPCKChain
        /// The quote's own FMSPC or CA can't form a collateral URL: a fault in the quote, not in Intel.
        case quoteFieldsInvalid(String)
        case missingHeader(String)
        case malformedResponse(String)

        var description: String {
            switch self {
            case .quoteMissingPCKChain:
                return "quote does not embed a PCK certificate chain (cert_type != 5)"
            case .quoteFieldsInvalid(let what): return "quote fields can't name collateral: \(what)"
            case .missingHeader(let name): return "PCS response missing header \(name)"
            case .malformedResponse(let what): return "malformed PCS response: \(what)"
            }
        }
    }

    /// dcap-qvl rejected collateral for this quote: the next fetch for its FMSPC goes to Intel.
    func discardCollateral(forQuote rawQuote: Data) {
        guard let quote = try? DcapQvl.parseQuote(rawQuote: rawQuote),
              let fmspc = quote.fmspc, let ca = quote.ca else { return }
        let key = Self.cacheKey(fmspc: fmspc, ca: ca, tee: quote.kind == .sgx ? "sgx" : "tdx")
        fmspcCache[key] = nil
        disk?.remove(key)
    }

    private static func cacheKey(fmspc: String, ca: String, tee: String) -> String {
        "\(tee)|\(fmspc.lowercased())|\(ca)"
    }

    private func assemble(rawQuote: Data) async throws -> Data {
        let quote = try DcapQvl.parseQuote(rawQuote: rawQuote)
        // near.ai quotes embed the PCK chain (cert_type 5); the encrypted-PPID
        // PCK lookup path is deliberately unsupported (fail-closed).
        guard let pckChain = quote.certChainPem, let fmspc = quote.fmspc, let ca = quote.ca else {
            throw CollateralError.quoteMissingPCKChain
        }
        let tee = quote.kind == .sgx ? "sgx" : "tdx"

        // Shared per-FMSPC fields (cached), then this quote's own PCK chain. Sorted keys: the same bytes from disk or Intel.
        var collateral = try await fmspcFields(fmspc: fmspc, ca: ca, tee: tee)
        collateral["pck_certificate_chain"] = pckChain
        return try JSONSerialization.data(withJSONObject: collateral, options: [.sortedKeys])
    }

    /// The eight collateral fields that are identical for every machine of the
    /// same FMSPC (TCB info, QE identity, PCK CRL, root CA CRL + their issuer
    /// chains/signatures). Fetched once per FMSPC and cached; the machine-
    /// specific `pck_certificate_chain` is added by the caller, never here.
    private func fmspcFields(fmspc: String, ca: String, tee: String) async throws -> [String: String] {
        let key = Self.cacheKey(fmspc: fmspc, ca: ca, tee: tee)
        if let cached = fmspcCache[key] {
            if let kept = cached.kept, let disk, kept.expired(at: disk.clock.read()) {
                fmspcCache[key] = nil
            } else {
                return cached.fields
            }
        }
        if let running = fmspcInFlight[key] { return try await running.value.fields }
        if let kept = disk?.fields(for: key) {
            fmspcCache[key] = Cached(fields: kept.fields, kept: kept)
            return kept.fields
        }
        let running = Task { try await self.fetchFMSPCFields(fmspc: fmspc, ca: ca, tee: tee) }
        fmspcInFlight[key] = running
        defer { fmspcInFlight[key] = nil }
        let fields = try await running.value.fields
        fmspcCache[key] = Cached(fields: fields, kept: nil)
        disk?.store(fields, for: key)
        return fields
    }

    /// The four requests run at once (the root CRL after the QE identity that names it), but are read in the serial
    /// order: when two fail, the error is the one the serial fetch threw (sendgate.json `pcsStatus`).
    private func fetchFMSPCFields(fmspc: String, ca: String, tee: String) async throws -> FMSPCFields {
        let base = baseURL
        let http = http
        let tcbTask = Task { try await Self.get("\(base)/\(tee)/certification/v4/tcb?fmspc=\(fmspc.lowercased())", http) }
        let qeTask = Task { try await Self.get("\(base)/\(tee)/certification/v4/qe/identity?update=standard", http) }
        let pckCRLTask = Task { try await Self.get("\(base)/sgx/certification/v4/pckcrl?ca=\(ca)&encoding=der", http) }
        // Root CA CRL. Intel PCS has no /rootcacrl endpoint — the CRL lives at
        // the distribution point named by the (pinned-root-validated) root
        // cert of the QE identity issuer chain. Non-Intel PCCS bases serve it
        // hex-encoded at /rootcacrl; fall back to the distribution point.
        let rootTask = Task { () throws -> Data in
            let qe = try await qeTask.value
            let chain = try Self.issuerChain(qe.headers, "SGX-Enclave-Identity-Issuer-Chain")
            return try await Self.fetchRootCACRL(qeIssuerChain: chain, baseURL: base, http: http)
        }
        defer { tcbTask.cancel(); qeTask.cancel(); pckCRLTask.cancel(); rootTask.cancel() }

        // TCB info (tee-specific, by FMSPC).
        let tcb = try await tcbTask.value
        let tcbIssuerChain = try Self.issuerChain(tcb.headers, "TCB-Info-Issuer-Chain", "SGX-TCB-Info-Issuer-Chain")
        let (tcbInfo, tcbSignature) = try signedBody(tcb.body, key: "tcbInfo", what: "TCB info")

        // QE identity (tee-specific).
        let qe = try await qeTask.value
        let qeIssuerChain = try Self.issuerChain(qe.headers, "SGX-Enclave-Identity-Issuer-Chain")
        let (qeIdentity, qeSignature) = try signedBody(qe.body, key: "enclaveIdentity", what: "QE identity")

        // PCK CRL (always under /sgx/, DER body).
        let pckCRL = try await pckCRLTask.value
        let pckCRLIssuerChain = try Self.issuerChain(pckCRL.headers, "SGX-PCK-CRL-Issuer-Chain")

        let rootCACRL = try await rootTask.value

        // Byte fields are hex strings: dcap-qvl's collateral serde uses the
        // serde-human-bytes crate, which is hex in human-readable formats.
        let fields: [String: String] = [
            "pck_crl_issuer_chain": pckCRLIssuerChain,
            "root_ca_crl": rootCACRL.hexString,
            "pck_crl": pckCRL.body.hexString,
            "tcb_info_issuer_chain": tcbIssuerChain,
            "tcb_info": tcbInfo,
            "tcb_info_signature": tcbSignature.hexString,
            "qe_identity_issuer_chain": qeIssuerChain,
            "qe_identity": qeIdentity,
            "qe_identity_signature": qeSignature.hexString,
        ]
        return FMSPCFields(fields: fields)
    }

    private static func get(_ url: String, _ http: CollateralHTTPClient) async throws -> (body: Data, headers: [String: String]) {
        guard let url = URL(string: url) else {
            throw CollateralError.quoteFieldsInvalid("bad URL \(url)")
        }
        return try await http.get(url)
    }

    /// Returns the first present issuer-chain header, URL-decoded to PEM.
    private static func issuerChain(_ headers: [String: String], _ names: String...) throws -> String {
        for name in names {
            guard let raw = headers.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
            else { continue }
            guard let pem = raw.removingPercentEncoding else {
                throw CollateralError.malformedResponse("undecodable header \(name)")
            }
            return pem
        }
        throw CollateralError.missingHeader(names[0])
    }

    /// Splits a signed PCS body `{"<key>":{…},"signature":"hex"}` into the
    /// byte-exact raw sub-object (the signature covers those exact bytes)
    /// and the decoded signature.
    private func signedBody(_ body: Data, key: String, what: String) throws -> (raw: String, signature: Data) {
        guard let raw = Self.rawJSONObject(forKey: key, in: body) else {
            throw CollateralError.malformedResponse("\(what) missing \"\(key)\" object")
        }
        guard let envelope = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let signatureHex = envelope["signature"] as? String,
              let signature = try? Data(hexString: signatureHex) else {
            throw CollateralError.malformedResponse("\(what) missing signature")
        }
        return (raw, signature)
    }

    private static func fetchRootCACRL(qeIssuerChain: String, baseURL: String,
                                       http: CollateralHTTPClient) async throws -> Data {
        if baseURL != intelPCS,
           let (body, _) = try? await get("\(baseURL)/sgx/certification/v4/rootcacrl", http),
           let hex = String(data: body, encoding: .utf8),
           let der = try? Data(hexString: hex) {
            return der
        }
        guard let rootDER = pemCertificatesDER(qeIssuerChain).last,
              let crlURL = crlDistributionPointURI(certDER: rootDER) else {
            throw CollateralError.malformedResponse("no CRL distribution point in root CA cert")
        }
        return try await get(crlURL, http).body
    }

    // MARK: - Byte-exact JSON sub-object extraction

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
    /// ProvenanceVerifier.subjectAltNameURI — iOS lacks SecCertificateCopyValues.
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
