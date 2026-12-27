// Ported from nearai/inference-sdk go/quote.go, go/internal/dcap/fetch.go and
// go/internal/dcap/collateral.go (MIT, Copyright (c) 2026 NEAR AI; the collateral helpers there are
// adapted from Phala Network's DCAP QVL Go bindings, MIT: licenses/phala-dcap-qvl.LICENSE).
import Foundation
import NearAIVerifier

/// Verifies Intel TDX quotes using Intel's production root and PCCS collateral.
public struct IntelCPUVerifier: Sendable {
    let own: DefaultIntelCPUVerifier?
    private let function: @Sendable (String) async throws -> QuoteVerificationResult

    public init(_ verify: @escaping @Sendable (_ quoteHex: String) async throws -> QuoteVerificationResult) {
        own = nil
        function = verify
    }

    init(own: DefaultIntelCPUVerifier) {
        self.own = own
        function = { quoteHex in try await own.verify(quoteHex: quoteHex) }
    }

    /// Omit the URL to use Intel's official PCS endpoint.
    public static func `default`(pccsURL: URL? = nil, environment: SDKEnvironment = .default) -> IntelCPUVerifier {
        let base = (pccsURL ?? NearAIHosts.intelPCS).absoluteString
        var invalid: NearAIError?
        if base.contains("#") || base.contains("?") || URL(string: base)?.host == nil {
            invalid = NearAIError(.inputInvalid, details: ["field": "pccsURL", "reason": "invalid_url"])
        }
        return IntelCPUVerifier(own: DefaultIntelCPUVerifier(pccsURL: base, invalid: invalid, environment: environment))
    }

    public func callAsFunction(_ quoteHex: String) async throws -> QuoteVerificationResult {
        try await function(quoteHex)
    }

    static func unhex(_ text: String) -> [UInt8]? { Hex.decode(text) }
}

struct DefaultIntelCPUVerifier: Sendable {
    let pccsURL: String
    let invalid: NearAIError?
    let environment: SDKEnvironment

    func verify(quoteHex: String) async throws -> QuoteVerificationResult {
        if let invalid { throw invalid }
        guard let raw = IntelCPUVerifier.unhex(quoteHex) else {
            throw NearAIError(.quoteVerificationFailed, cause: VerifierError.invalidInput("the quote is not hex"))
        }
        return try QuoteVerificationResult(verified: try await verify(quote: Data(raw)))
    }

    private func verify(quote: Data) async throws -> VerifiedReport {
        let environment = self.environment
        let verifier: DCAPVerifier
        let parsed: Quote
        do {
            verifier = try DCAPVerifier(limits: environment.verifierLimits)
            let core = verifier
            parsed = try await VerifierCall.run { try core.parseQuote(quote) }
        } catch {
            throw NearAIError.fromVerifierCall(error)
        }
        let client = IntelPCSClient(pccsURL: pccsURL, environment: environment)
        let request = client.request(quote: parsed, raw: [UInt8](quote)) { pem in
            try await VerifierCall.run { try verifier.parsePCKExtension(pem: pem) }
        }
        let loader = CollateralLoader(cache: environment.caches.intelCollateral)
        let embedded = IntelPCSClient.embeddedChain(parsed)
        do {
            return try await loader.verifyWith([request], evictOn: { IntelRefusal.saysExpired($0) ? [0] : [] }) { entries in
                var collateral = try IntelPCSClient.decode(entries[0].value)
                // Always use the quote's own PCK chain, never a cached one.
                if let embedded { collateral.pckCertificateChain = embedded }
                let ready = collateral
                let now = UInt64(max(0, environment.clock.now().timeIntervalSince1970))
                return try await VerifierCall.run { try verifier.verify(quote: quote, collateral: ready, now: now) }
            }
        } catch {
            throw CollateralLoader.callerError(error)
        }
    }
}

enum IntelRefusal {
    static func saysExpired(_ error: any Error) -> Bool {
        if case .rejected(let message)? = error as? VerifierError { return message.lowercased().contains("expired") }
        return false
    }
}

struct IntelDocument: Sendable, Equatable {
    let headers: HTTPHeaders
    let body: Data

    var weight: Int {
        var bytes = body.count
        for field in headers { bytes += field.name.utf8.count + field.value.utf8.count }
        return bytes
    }
}

struct IntelPCSClient: Sendable {
    static let service = "intel_pcs"
    static let maxBodyBytes = 16 << 20
    static let certificateService = "https://" + (NearAIHosts.intelCertificates.host ?? "")

    static func maxCollateralBytes(_ limits: VerifierLimits) -> Int {
        min(maxBodyBytes, limits.maxInputBytes)
    }

    let pccsURL: String
    let base: String
    let environment: SDKEnvironment

    init(pccsURL: String, environment: SDKEnvironment) {
        self.pccsURL = pccsURL
        self.environment = environment
        var base = pccsURL
        while base.hasSuffix("/") { base.removeLast() }
        for suffix in ["/sgx/certification/v4", "/tdx/certification/v4"] where base.hasSuffix(suffix) {
            base.removeLast(suffix.count)
        }
        self.base = base
    }

    var isPCS: Bool { base.hasPrefix(NearAIHosts.intelPCS.absoluteString) }

    var downloads: ServiceDownloads {
        ServiceDownloads(
            service: Self.service, holds: environment.caches.intelPCSHolds, budget: environment.timeouts.intelPCS,
            maxBodyBytes: Self.maxBodyBytes, retry: .never, purpose: .intelPCS, accepts: { (200..<300).contains($0) },
            transport: environment.transport, clock: environment.clock)
    }

    static func embeddedChain(_ quote: Quote) -> String? {
        guard quote.certType == 5, let chain = quote.certChainPEM, !chain.isEmpty else { return nil }
        return chain
    }

    func cacheKey(quote: Quote, raw: [UInt8]) -> String {
        let embedded = Self.embeddedChain(quote)
        let digest = SDKDigest.hex(SDKDigest.sha256(embedded.map { Array($0.utf8) } ?? raw))
        return "intel-collateral-v1\n\(pccsURL)\n\(quote.header.teeType)\n\(embedded != nil)\n\(digest)"
    }

    func request(quote: Quote, raw: [UInt8], pckExtension: @escaping @Sendable (Data) async throws -> PCKExtension) -> CollateralRequest {
        let downloads = self.downloads, documents = self.documents
        let used = UsedDocuments()
        return CollateralRequest(key: cacheKey(quote: quote, raw: raw), preflight: {
            guard let plan = try? plan(quote) else { return }
            for (piece, url) in plan.known where piece != "root_ca_crl" {
                if await inMemory(url) { continue }
                if let held = downloads.heldPastBudget(url.absoluteString, piece: piece) { throw held }
            }
        }, forget: {
            await documents.clear()
        }, verified: {
            for document in used.take() { await documents.remember(document) }
        }, fetch: {
            let (collateral, parts) = try await fetchCollateral(quote: quote, pckExtension: pckExtension)
            used.set(parts)
            return collateral
        })
    }

    private var documents: VerifiedCache<String, IntelDocument> { environment.caches.intelDocuments }

    private final class UsedDocuments: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Download<String, IntelDocument>] = []

        func set(_ new: [Download<String, IntelDocument>]) { lock.withLock { entries = new } }
        func take() -> [Download<String, IntelDocument>] {
            lock.withLock {
                defer { entries = [] }
                return entries
            }
        }
    }

    private func documentLimit(weight: Int) -> Int { Allowance(left: Self.maxCollateralBytes(environment.verifierLimits)).limit(weight: weight) }

    private func documentKey(_ url: URL, limit: Int) -> String { "\(limit)\n\(url.absoluteString)" }

    private func inMemory(_ url: URL) async -> Bool {
        for weight in [1, 2] where await documents.peek(documentKey(url, limit: documentLimit(weight: weight))) != nil { return true }
        return false
    }

    private struct Document: Sendable {
        let entry: Download<String, IntelDocument>
        let since: ContinuousClock.Instant?
        var headers: HTTPHeaders { entry.value.headers }
        var body: Data { entry.value.body }
    }

    private func document(_ piece: String, _ url: URL, weight: Int, began: ContinuousClock.Instant) async throws -> Document {
        let downloads = self.downloads, documents = self.documents
        let limit = documentLimit(weight: weight)
        let key = documentKey(url, limit: limit)
        let known = await documents.peek(key)
        let entry: Download<String, IntelDocument>
        if let known {
            entry = known
        } else {
            entry = try await documents.get(key) {
                let response = try await downloads.download(url, key: url.absoluteString, piece: piece, maxBodyBytes: limit)
                return IntelDocument(headers: response.headers, body: response.body)
            }
        }
        let arrived = documents.arrived(entry)
        return Document(entry: entry, since: known != nil || arrived < began ? arrived : nil)
    }

    struct Plan: Sendable {
        let tee: String
        let pckCertificate: URL?
        let lookup: (fmspc: String, ca: String)?
        let known: [(String, URL)]
    }

    struct Refused: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    func invalid(_ message: String, _ piece: String? = nil, cause: (any Error)? = nil) -> CollateralUnavailable {
        downloads.failure(.invalid, piece, cause: cause ?? Refused(message))
    }

    private func endpoint(_ tee: String, _ path: String, _ piece: String) throws -> URL {
        guard let url = URL(string: "\(base)/\(tee)/certification/v4/\(path)") else { throw invalid("invalid PCCS URL", piece) }
        return url
    }

    func urls(tee: String, fmspc: String, ca: String) throws -> [(String, URL)] {
        var all = [
            ("pck_crl", try endpoint("sgx", "pckcrl?ca=\(ca)&encoding=der", "pck_crl")),
            ("tcb_info", try endpoint(tee, "tcb?fmspc=\(fmspc)", "tcb_info")),
            ("qe_identity", try endpoint(tee, "qe/identity?update=standard", "qe_identity")),
        ]
        if !isPCS { all.append(("root_ca_crl", try endpoint("sgx", "rootcacrl", "root_ca_crl"))) }
        return all
    }

    func plan(_ quote: Quote) throws -> Plan {
        let tee = quote.quoteType == "SGX" ? "sgx" : "tdx"
        switch quote.certType {
        case 5:
            guard Self.embeddedChain(quote) != nil, let fmspc = quote.fmspc?.uppercased(), let ca = quote.ca,
                fmspc.utf8.count == 12, Self.isHex(fmspc), ca == "processor" || ca == "platform"
            else { throw invalid("dcap: failed to extract FMSPC/CA") }
            return Plan(tee: tee, pckCertificate: nil, lookup: (fmspc, ca), known: try urls(tee: tee, fmspc: fmspc, ca: ca))
        case 2, 3:
            guard let pcesvn = quote.certPCESVN else {
                throw invalid("dcap: cert_type \(quote.certType) but missing encrypted PPID params")
            }
            let fields = [quote.qeID, quote.encryptedPPID, quote.certCPUSVN, quote.certPCEID].map { ($0 ?? "").uppercased() }
            guard fields.allSatisfy(Self.isHex) else { throw invalid("dcap: failed to fetch PCK certificate", "pck_certificate") }
            let svn = Hex.encode([UInt8(pcesvn & 0xff), UInt8(pcesvn >> 8)]).uppercased()
            let url = try endpoint(
                "sgx", "pckcert?qeid=\(fields[0])&encrypted_ppid=\(fields[1])&cpusvn=\(fields[2])&pcesvn=\(svn)&pceid=\(fields[3])",
                "pck_certificate")
            return Plan(tee: tee, pckCertificate: url, lookup: nil, known: [("pck_certificate", url)])
        default:
            throw invalid("dcap: unsupported cert_type \(quote.certType)")
        }
    }

    static func isHex(_ text: String) -> Bool {
        text.utf8.count % 2 == 0 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    private struct Allowance {
        var left: Int

        func limit(weight: Int) -> Int { min(IntelPCSClient.maxBodyBytes, left / weight) }

        mutating func take(_ bytes: Int, weight: Int = 1) { left -= bytes * weight }
    }

    func getCollateral(quote: Quote, pckExtension: @Sendable (Data) async throws -> PCKExtension) async throws -> [UInt8] {
        try await fetchCollateral(quote: quote, pckExtension: pckExtension).0.bytes
    }

    private func fetchCollateral(
        quote: Quote, pckExtension: @Sendable (Data) async throws -> PCKExtension
    ) async throws -> (Fetched, [Download<String, IntelDocument>]) {
        let began = documents.monotonic()
        let limit = Self.maxCollateralBytes(environment.verifierLimits)
        var allowance = Allowance(left: limit)
        let plan = try plan(quote)
        let downloads = self.downloads

        func get(_ piece: String, _ url: URL, weight: Int = 1) async throws -> TransportResponse {
            guard allowance.limit(weight: weight) > 0 else { throw downloads.failure(.bodyTooLarge, piece) }
            let response = try await downloads.download(url, key: url.absoluteString, piece: piece, maxBodyBytes: allowance.limit(weight: weight))
            allowance.take(response.body.count, weight: weight)
            return response
        }
        func chain(_ headers: HTTPHeaders, _ names: String..., piece: String) throws -> String {
            let chain = try Self.issuerChain(headers, names) ?? { throw invalid("missing header \"\(names[0])\"", piece) }()
            allowance.take(chain.utf8.count)
            return chain
        }

        var pckChain: String?
        var lookup = plan.lookup
        if let url = plan.pckCertificate {
            let response = try await get("pck_certificate", url)
            let fetched = try decodePCKCertificate(quote: quote, response)
            allowance.take(fetched.utf8.count)
            guard let leaf = CertificateFields.pemCertificates(fetched).first, let platform = CertificateFields.issuerNamesThePlatformCA(leaf) else {
                throw invalid("dcap: failed to extract FMSPC/CA", "pck_certificate")
            }
            let fmspc: String
            do {
                fmspc = try await pckExtension(Data(fetched.utf8)).fmspc.uppercased()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw invalid("dcap: failed to extract FMSPC/CA", "pck_certificate", cause: error)
            }
            guard fmspc.utf8.count == 12, Self.isHex(fmspc) else { throw invalid("dcap: failed to extract FMSPC/CA", "pck_certificate") }
            lookup = (fmspc, platform ? "platform" : "processor")
            pckChain = fetched
        }
        guard let lookup else { throw invalid("dcap: failed to extract FMSPC/CA") }
        let urls = try urls(tee: plan.tee, fmspc: lookup.fmspc, ca: lookup.ca)

        // These documents do not depend on each other.
        let start = allowance
        @Sendable func fetch(_ piece: String, _ url: URL, weight: Int, left: Allowance) async -> Result<Document, any Error> {
            guard left.limit(weight: weight) > 0 else { return .failure(downloads.failure(.bodyTooLarge, piece)) }
            do { return .success(try await document(piece, url, weight: weight, began: began)) } catch { return .failure(error) }
        }
        func taken(_ outcome: Result<Document, any Error>, _ piece: String, weight: Int) throws -> Document {
            let response = try outcome.get()
            guard response.body.count <= allowance.limit(weight: weight) else { throw downloads.failure(.bodyTooLarge, piece) }
            allowance.take(response.body.count, weight: weight)
            return response
        }
        let pccs = !isPCS
        async let pckCRLOutcome = fetch(urls[0].0, urls[0].1, weight: 2, left: start)
        async let tcbOutcome = fetch(urls[1].0, urls[1].1, weight: 1, left: start)
        async let qeOutcome = fetch(urls[2].0, urls[2].1, weight: 1, left: start)
        async let pccsRootOutcome: Result<Document, any Error>? = pccs ? fetch(urls[3].0, urls[3].1, weight: 1, left: start) : nil

        let pckCRLResponse = try taken(await pckCRLOutcome, urls[0].0, weight: 2)
        let pckCRLIssuerChain = try chain(pckCRLResponse.headers, "SGX-PCK-CRL-Issuer-Chain", piece: "pck_crl")
        let tcbResponse = try taken(await tcbOutcome, urls[1].0, weight: 1)
        let tcbInfoIssuerChain = try chain(tcbResponse.headers, "SGX-TCB-Info-Issuer-Chain", "TCB-Info-Issuer-Chain", piece: "tcb_info")
        let qeResponse = try taken(await qeOutcome, urls[2].0, weight: 1)
        let qeIdentityIssuerChain = try chain(qeResponse.headers, "SGX-Enclave-Identity-Issuer-Chain", piece: "qe_identity")

        var rootCACRL: [UInt8]?
        var root: Document?
        if let outcome = await pccsRootOutcome {
            // Fall back to Intel's own copy when the PCCS cannot serve the root CRL.
            do {
                let response = try taken(outcome, urls[3].0, weight: 1)
                root = response
                rootCACRL = Hex.decodePlain(String(decoding: response.body, as: UTF8.self))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                rootCACRL = nil
            }
        }
        try Task.checkCancellation()
        if rootCACRL == nil {
            let certificates = CertificateFields.pemCertificates(qeIdentityIssuerChain)
            guard let certificate = certificates.last else { throw invalid("no certificates in QE identity issuer chain", "root_ca_crl") }
            guard let named = CertificateFields.firstCRLDistributionPoint(certificate) else {
                throw invalid("failed to extract CRL URL from root cert", "root_ca_crl")
            }
            guard let url = Self.trustedRootCRLURL(named) else { throw invalid("untrusted root CA CRL URL", "root_ca_crl") }
            let response = try taken(await fetch("root_ca_crl", url, weight: 2, left: allowance), "root_ca_crl", weight: 2)
            root = response
            rootCACRL = [UInt8](response.body)
        }

        guard let tcb = Self.signedDocument([UInt8](tcbResponse.body), field: "tcbInfo") else {
            throw invalid("failed to parse TCB info JSON", "tcb_info")
        }
        guard let qe = Self.signedDocument([UInt8](qeResponse.body), field: "enclaveIdentity") else {
            throw invalid("failed to parse QE identity JSON", "qe_identity")
        }
        let collateral = QuoteCollateralV3(
            pckCRLIssuerChain: pckCRLIssuerChain, rootCACRL: Hex.encode(rootCACRL ?? []), pckCRL: Hex.encode(pckCRLResponse.body),
            tcbInfoIssuerChain: tcbInfoIssuerChain, tcbInfo: tcb.document, tcbInfoSignature: Hex.encode(tcb.signature),
            qeIdentityIssuerChain: qeIdentityIssuerChain, qeIdentity: qe.document, qeIdentitySignature: Hex.encode(qe.signature),
            pckCertificateChain: pckChain)
        let encoded = try Self.encode(collateral)
        guard encoded.count <= limit else { throw downloads.failure(.bodyTooLarge, nil) }
        let parts = [pckCRLResponse, tcbResponse, qeResponse] + (root.map { [$0] } ?? [])
        return (Fetched(bytes: encoded, since: parts.compactMap(\.since).min()), parts.map(\.entry))
    }

    static func encode(_ collateral: QuoteCollateralV3) throws -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return [UInt8](try encoder.encode(collateral))
    }

    static func decode(_ bytes: [UInt8]) throws -> QuoteCollateralV3 {
        do {
            return try JSONDecoder().decode(QuoteCollateralV3.self, from: Data(bytes))
        } catch {
            throw VerifierError.invalidInput("the cached Intel collateral is not one QuoteCollateralV3 JSON object")
        }
    }

    static func issuerChain(_ headers: HTTPHeaders, _ names: [String]) throws -> String? {
        for name in names {
            guard let value = headers[name], !value.isEmpty else { continue }
            guard let decoded = pathUnescape(value) else {
                throw CollateralUnavailable(reason: .invalid, service: service, collateral: nil, cause: Refused("invalid URL escape in \(name)"))
            }
            return decoded
                .replacingOccurrences(of: "-----BEGIN+CERTIFICATE-----", with: "-----BEGIN CERTIFICATE-----")
                .replacingOccurrences(of: "-----END+CERTIFICATE-----", with: "-----END CERTIFICATE-----")
        }
        return nil
    }

    static func pathUnescape(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%") {
                guard i + 2 < bytes.count, let byte = Hex.decode(String(decoding: bytes[(i + 1)...(i + 2)], as: UTF8.self))?.first else { return nil }
                out.append(byte)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return Utf8.decode(out)
    }

    static func signedDocument(_ body: [UInt8], field: String) -> (document: String, signature: [UInt8])? {
        if case .null? = GoJSON.parse(body, coerceInvalidUTF8: true) { return ("", []) }
        guard let members = GoJSON.rawMembers(body) else { return nil }
        var document = ""
        var signature = ""
        for (name, value) in members {
            if Hex.foldASCII(name) == Hex.foldASCII(field) {
                document = String(decoding: value, as: UTF8.self)
            } else if Hex.foldASCII(name) == "signature" {
                switch GoJSON.parse(Array(value), coerceInvalidUTF8: true) {
                case .string(let text)?: signature = text
                case .null?: break
                default: return nil
                }
            }
        }
        guard let decoded = Hex.decodePlain(signature) else { return nil }
        return (document, decoded)
    }

    func decodePCKCertificate(quote: Quote, _ response: TransportResponse) throws -> String {
        let piece = "pck_certificate"
        guard let pcesvn = quote.certPCESVN, let cpusvn = Hex.decode(quote.certCPUSVN ?? ""), cpusvn.count == 16 else {
            throw invalid("expected an encrypted PPID quote", piece)
        }
        let levels = response.headers.values("SGX-TCBm")
        if !levels.isEmpty {
            guard levels.count == 1, let level = Hex.decodePlain(levels[0]), level.count == 18 else { throw invalid("invalid SGX-TCBm header", piece) }
            guard Array(level[..<16]) == cpusvn, UInt16(level[16]) | UInt16(level[17]) << 8 == pcesvn else {
                throw invalid("SGX-TCBm does not match quote CPU and PCE versions", piece)
            }
        }
        guard let chain = try Self.issuerChain(response.headers, ["SGX-PCK-Certificate-Issuer-Chain"]) else {
            throw invalid("missing header \"SGX-PCK-Certificate-Issuer-Chain\"", piece)
        }
        guard let body = Utf8.decode([UInt8](response.body)) else { throw invalid("the PCK certificate is not text", piece) }
        return Utf8.trimGoSpace(body) + "\n" + chain
    }

    /// Only Intel's certificate service may serve the root CRL that a certificate names.
    static func trustedRootCRLURL(_ named: String) -> URL? {
        let host = NearAIHosts.intelCertificates.host ?? ""
        for scheme in ["https://", "http://"] where named.hasPrefix(scheme + host) {
            var rest = named.dropFirst(scheme.count + host.count)
            var port = ""
            for allowed in [":443", ":80"] where rest.hasPrefix(allowed) && port.isEmpty {
                // ":80" must not match ":8080".
                let after = rest.dropFirst(allowed.count)
                if after.isEmpty || after.hasPrefix("/") {
                    port = allowed
                    rest = after
                }
            }
            guard rest.isEmpty || rest.hasPrefix("/") else { return nil }
            let path = String(rest)
            guard !path.contains("#"), !path.contains("\\"), !path.hasPrefix("//"), path.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7f }),
                !SNPCollateralClient.hasDotSegment(path)
            else { return nil }
            return URL(string: certificateService + port + path)
        }
        return nil
    }
}
