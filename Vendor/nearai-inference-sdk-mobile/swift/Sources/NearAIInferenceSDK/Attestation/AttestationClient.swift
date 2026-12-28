// Ported from nearai/inference-sdk go/api.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// Fetches attestation evidence and receipts. It verifies nothing.
public final class AttestationClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://cloud-api.near.ai/v1")!
    static let maxBodyBytes = 16 << 20

    let base: String
    let headers: HTTPHeaders
    let environment: SDKEnvironment
    let entropy: any Entropy

    public convenience init(
        apiKey: String? = nil, baseURL: URL = AttestationClient.defaultBaseURL, headers: HTTPHeaders = [:], environment: SDKEnvironment = .default
    ) throws {
        try self.init(apiKey: apiKey, baseURL: baseURL.absoluteString, headers: headers, environment: environment, entropy: SystemEntropy())
    }

    init(apiKey: String?, baseURL: String, headers: HTTPHeaders, environment: SDKEnvironment, entropy: any Entropy) throws {
        guard let parts = URLComponents(string: baseURL), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            !baseURL.contains("?"), !baseURL.contains("#")
        else { throw NearAIError(.apiInvalidInput) }
        var text = baseURL
        while text.hasSuffix("/") { text.removeLast() }
        base = text + "/"
        var all = HTTPHeaders(headers.map { (Self.canonicalName($0.name), $0.value) })
        if let apiKey, !apiKey.isEmpty { all = all.with("Authorization", "Bearer " + apiKey).without("Api-Key") }
        self.headers = all
        self.environment = environment
        self.entropy = entropy
    }

    static func canonicalName(_ name: String) -> String {
        var out: [UInt8] = []
        var upper = true
        for c in name.utf8 {
            let isToken = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || "!#$%&'*+-.^_`|~".utf8.contains(c)
            if !isToken { return name }
            if upper && c >= 0x61 && c <= 0x7a {
                out.append(c - 0x20)
            } else if !upper && c >= 0x41 && c <= 0x5a {
                out.append(c + 0x20)
            } else {
                out.append(c)
            }
            upper = c == UInt8(ascii: "-")
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static let hexUpper = Array("0123456789ABCDEF".utf8)

    private static func escape(_ text: String, keep: (UInt8) -> Bool, spaceAsPlus: Bool) -> String {
        var out: [UInt8] = []
        for c in text.utf8 {
            if (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || "-_.~".utf8.contains(c) || keep(c) {
                out.append(c)
            } else if c == 0x20 && spaceAsPlus {
                out.append(UInt8(ascii: "+"))
            } else {
                out.append(contentsOf: [UInt8(ascii: "%"), hexUpper[Int(c >> 4)], hexUpper[Int(c & 15)]])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func pathEscape(_ text: String) -> String { escape(text, keep: { "$&+:=@".utf8.contains($0) }, spaceAsPlus: false) }

    static func queryEscape(_ text: String) -> String { escape(text, keep: { _ in false }, spaceAsPlus: true) }

    func endpoint(_ path: String, _ query: [String: String]) throws -> URL {
        var text = base + path
        if !query.isEmpty {
            let names = query.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            text += "?" + names.map { Self.queryEscape($0) + "=" + Self.queryEscape(query[$0] ?? "") }.joined(separator: "&")
        }
        guard let url = URL(string: text) else { throw NearAIError(.apiInvalidInput) }
        return url
    }

    func nonce() -> String { Hex.encode(entropy.bytes(32)) }

    func get(_ path: String, _ query: [String: String], purpose: RequestPurpose) async throws -> (json: RawJSON, fingerprint: String) {
        var headers = self.headers
        if path == "attestation/report" && query["model"] == nil {
            for name in ["Authorization", "Api-Key", "X-Api-Key"] { headers = headers.without(name) }
        }
        headers = headers.with("X-No-Aliasing", "true")
        let request = try TransportRequest(
            method: "GET", url: try endpoint(path, query), headers: headers, timeout: environment.timeouts.attestation,
            maxResponseBytes: Self.maxBodyBytes, purpose: purpose)
        let response: TransportResponse
        do {
            response = try await environment.transport.send(request)
        } catch let error as NearAIError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw NearAIError(.apiTransportFailed, isRetryable: true, cause: error)
        }
        let status = response.status
        if status < 200 || status >= 300 {
            var details: [String: DetailValue] = ["status": .int(status)]
            if case .after(let delay) = responseRetryDelay(status: status, headers: response.headers, now: environment.clock.now()) {
                let c = delay.components
                details["retryAfterMs"] = .int(Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000))
            }
            throw NearAIError(.apiHTTPStatus, details: details, isRetryable: status == 408 || status == 425 || status == 429 || status >= 500)
        }
        let body = try Self.decoded([UInt8](response.body), encoding: response.headers["Content-Encoding"])
        if body.count > Self.maxBodyBytes { throw NearAIError(.apiBodyTooLarge) }
        guard let json = GoJSON.read(body) else { throw NearAIError(.apiInvalidJSON) }
        return (json, response.peerSPKISHA256.map { Hex.encode($0) } ?? "")
    }

    static func decoded(_ body: [UInt8], encoding: String?) throws -> [UInt8] {
        guard let encoding, sameBytes(Hex.foldASCII(Utf8.trimGoSpace(encoding)), "gzip") else { return body }
        // The platform may have decoded the body and left the header in place.
        guard Gzip.looksLikeGzip(body) else { return body }
        do {
            return try Gzip.decode(body, limit: maxBodyBytes)
        } catch Gzip.Failure.tooLarge {
            throw NearAIError(.apiBodyTooLarge)
        } catch {
            throw NearAIError(.apiInvalidResponse, cause: error)
        }
    }

    func signerQuery(algorithm: SigningAlgorithm?, address: String?) throws -> [String: String] {
        var query: [String: String] = [:]
        if let algorithm { query["signing_algo"] = algorithm.rawValue }
        if let address, !address.isEmpty {
            if let algorithm {
                guard AttestationDecoding.signingBytes(algo: algorithm.rawValue, address: address) != nil else { throw NearAIError(.inputInvalid) }
            } else {
                guard let bytes = Hex.decode(address), bytes.count == 20 || bytes.count == 32 else { throw NearAIError(.apiInvalidInput) }
            }
            query["signing_address"] = address
        }
        return query
    }

    /// Fetches a model's catalog entry.
    public func fetchModelMetadata(model: String) async throws -> ModelMetadata {
        if model.isEmpty || sameBytes(model, ".") || sameBytes(model, "..") { throw NearAIError(.apiInvalidInput) }
        let (json, _) = try await get("model/" + Self.pathEscape(model), [:], purpose: .attestation)
        var provider: String?
        var supported: Bool?
        do {
            try GoStruct.decode(json, fields: ["metadata"]) { _, value in
                try GoStruct.decode(value, fields: ["providerType", "attestationSupported"]) { field, inner in
                    if field == "providerType" {
                        try GoStruct.optionalString(inner, &provider)
                    } else {
                        try GoStruct.optionalBool(inner, &supported)
                    }
                }
            }
        } catch {
            throw AttestationDecoding.invalid(error)
        }
        guard let provider, let supported else { throw AttestationDecoding.invalid() }
        return ModelMetadata(modelID: model, providerType: provider, attestationSupported: supported)
    }

    /// Fetches the gateway's report for a fresh nonce and records the TLS peer it came from.
    public func fetchGatewayAttestation(
        signingAlgorithm: SigningAlgorithm? = nil, signingAddress: String? = nil, tlsBinding: Bool = true
    ) async throws -> FetchedGatewayAttestation {
        var query = try signerQuery(algorithm: signingAlgorithm, address: signingAddress)
        let nonce = self.nonce()
        query["nonce"] = nonce
        query["include_tls_fingerprint"] = tlsBinding ? "true" : "false"
        let (json, fingerprint) = try await get("attestation/report", query, purpose: .attestation)
        var gateway: RawJSON?
        var ohttp: AttestationDecoding.OHTTPFields?
        do {
            try GoStruct.decode(json, fields: ["gateway_attestation", "ohttp_attestation"]) { field, value in
                if field == "gateway_attestation" {
                    gateway = value
                } else {
                    try AttestationDecoding.ohttp(value, into: &ohttp)
                }
            }
        } catch {
            throw AttestationDecoding.invalid(error)
        }
        let attestation = try AttestationDecoding.decode(gateway, model: false)
        if attestation.reportedQuoteData.isEmpty || !Hex.same(attestation.nonce, nonce) || attestation.spkiFingerprint.isEmpty == tlsBinding {
            throw AttestationDecoding.invalid()
        }
        if tlsBinding && fingerprint.isEmpty { throw NearAIError(.bindingSPKIFingerprintRequired) }
        return FetchedGatewayAttestation(
            attestation: attestation, clientBinding: ClientBinding(nonce: nonce, spkiFingerprint: fingerprint.isEmpty ? nil : fingerprint),
            ohttpAttestation: ohttp?.attestation)
    }

    /// Fetches the reports of every deployment of a model for a fresh nonce.
    public func fetchModelAttestations(
        model: String, keyMode: E2EEKeyMode? = nil, signingAlgorithm: SigningAlgorithm? = nil, signingAddress: String? = nil
    ) async throws -> FetchedModelAttestations {
        let ephemeral = keyMode == .ephemeral
        let algorithm = ephemeral ? (signingAlgorithm ?? .ed25519) : signingAlgorithm
        var query = try signerQuery(algorithm: algorithm, address: signingAddress)
        let nonce = self.nonce()
        query["nonce"] = nonce
        query["include_tls_fingerprint"] = "false"
        if model.isEmpty { throw NearAIError(.apiInvalidInput) }
        query["model"] = model
        query["provider"] = "near"
        if let keyMode { query["key_mode"] = keyMode.rawValue }
        let (json, _) = try await get("attestation/report", query, purpose: .attestation)
        guard let members = json.members() else { throw AttestationDecoding.invalid() }
        var entries: [RawJSON] = []
        if let data = members.last(where: { sameBytes($0.name, "model_attestations") })?.value {
            guard let elements = data.elements() else { throw AttestationDecoding.invalid() }
            entries = elements
        }
        var attestations: [AttestationReport] = []
        var firstError: (any Error)?
        for entry in entries {
            do {
                let attestation = try AttestationDecoding.decode(entry, model: true)
                if (!ephemeral && !Hex.same(attestation.nonce, nonce)) || !attestation.spkiFingerprint.isEmpty {
                    throw AttestationDecoding.invalid()
                }
                attestations.append(attestation)
            } catch {
                if !ephemeral { throw error }
                if firstError == nil { firstError = error }
            }
        }
        if attestations.isEmpty, let firstError { throw firstError }
        var binding = ClientBinding(nonce: nonce)
        if ephemeral {
            binding.modelName = model
            binding.keyMode = keyMode
            binding.signingAlgorithm = algorithm
        }
        return FetchedModelAttestations(attestations: attestations, clientBinding: binding)
    }

    /// Fetches a completion's receipt, unverified.
    public func fetchCompletionSignature(id: String, signingAlgorithm: SigningAlgorithm) async throws -> CompletionSignature {
        if id.isEmpty || sameBytes(id, ".") || sameBytes(id, "..") { throw NearAIError(.apiInvalidInput) }
        let query = try signerQuery(algorithm: signingAlgorithm, address: nil)
        let json: RawJSON
        do {
            json = try await get("signature/" + Self.pathEscape(id), query, purpose: .signature).json
        } catch let error as NearAIError where error.code == .apiHTTPStatus && error.details["status"] == .int(404) {
            throw NearAIError(error.code, details: error.details, isRetryable: true, cause: error.cause)
        }
        var kind = "", algo = "", address = "", errorCode = "", message = ""
        var text: String?, signature: String?
        do {
            try GoStruct.decode(
                json, fields: ["signature_kind", "text", "signature", "signing_algo", "signing_address", "error_code", "message"]
            ) { field, value in
                switch field {
                case "signature_kind": try GoStruct.string(value, &kind)
                case "text": try GoStruct.optionalString(value, &text)
                case "signature": try GoStruct.optionalString(value, &signature)
                case "signing_algo": try GoStruct.string(value, &algo)
                case "signing_address": try GoStruct.string(value, &address)
                case "error_code": try GoStruct.string(value, &errorCode)
                default: try GoStruct.string(value, &message)
                }
            }
        } catch {
            throw AttestationDecoding.invalid(error)
        }
        if !errorCode.isEmpty {
            if text != nil || signature != nil || !algo.isEmpty || !address.isEmpty || !kind.isEmpty { throw AttestationDecoding.invalid() }
            throw NearAIError(
                .apiCompletionSignatureUnavailable, details: ["providerErrorCode": .string(errorCode), "providerMessage": .string(message)])
        }
        guard let text, let signature, sameBytes(kind, "gateway") || sameBytes(kind, "provider_tee") else { throw AttestationDecoding.invalid() }
        guard let (algorithm, _) = AttestationDecoding.signingBytes(algo: algo, address: address) else { throw AttestationDecoding.invalid() }
        return CompletionSignature(
            kind: CompletionSignature.Kind(rawValue: kind), signedText: text, signature: signature,
            signer: SigningIdentity(signingAlgorithm: algorithm, signingAddress: address))
    }
}
