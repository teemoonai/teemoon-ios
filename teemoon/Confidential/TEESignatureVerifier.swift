//
//  TEESignatureVerifier.swift
//  teemoon
//
//  Verifies per-response signatures from near.ai.
//
//  Protocol (nearai/inference-sdk core/chat.py):
//    GET /v1/signature/{id}?model={model}&signing_algo=ed25519|ecdsa
//    →  { "text", "signature", "signing_address", "signing_algo",
//         "signature_kind": "provider_tee" | "gateway" }
//
//  `.verified` needs all of: the exact text for the kind (provider_tee
//  carries the request's model prefix, gateway does not); a signature that
//  checks; and its signer being the identity of a model report that verified.
//  near.ai's shared SDK holds the last two (`NearReceipt`); the kinds, the
//  words and the timing are here. A gateway signature is at most
//  `.gatewayTrustOnly`.
//
//  Recipe validated live against near.ai (chat_verifier.py parity): the
//  request hash covers the exact request body bytes; the response hash
//  covers the raw response lines re-joined with "\n" (streaming) or the
//  whole raw body (non-streaming).
//

import CryptoKit
import Foundation
import NearAITrust
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "tee")

// MARK: - Signed exchange (content binding input)

/// The request/response content a signature is supposed to cover, captured
/// by GenerationEngine as the bytes actually sent and received.
struct SignedExchange: Sendable {
    /// Candidate request bodies: the bytes put on the wire, plus (under
    /// E2EE) the plaintext body — the signer may hash either representation.
    let requestBodyCandidates: [Data]
    /// Raw response text: streaming = each received line re-joined with "\n"
    /// (including blank SSE separators); non-streaming = the whole raw body.
    let responseText: String
}

/// The outcome of comparing a signature's signed hashes against the
/// exchange teemoon observed.
struct ContentBinding: Sendable, Equatable {
    let requestHashMatches: Bool
    let responseHashMatches: Bool
    var isBound: Bool { requestHashMatches && responseHashMatches }

    /// Parses `text` ("req_sha256:resp_sha256", optionally prefixed with the
    /// model name) and recomputes both hashes from `exchange`. nil when the
    /// text does not have the expected shape.
    static func check(text: String, exchange: SignedExchange) -> ContentBinding? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let serverRequestHash = String(parts[parts.count - 2])
        let serverResponseHash = String(parts[parts.count - 1])
        let requestHashes = exchange.requestBodyCandidates.map {
            SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
        }
        let responseHash = SHA256.hash(data: Data(exchange.responseText.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return ContentBinding(
            requestHashMatches: requestHashes.contains(serverRequestHash.lowercased()),
            responseHashMatches: responseHash == serverResponseHash.lowercased()
        )
    }
}

// MARK: - Response types

struct TEEMessageSignature: Decodable {
    /// "sha256_of_request:sha256_of_response"
    let text: String
    /// ECDSA signature hex (0x-prefixed)
    let signature: String
    /// Ethereum-style address of the signing key ("0x...")
    let signingAddress: String
    let signingAlgo: String
    /// Absent on older servers; the SDK reads absent as `provider_tee`.
    let signatureKind: String?

    enum Kind: String { case providerTEE = "provider_tee", gateway, unknown }

    var kind: Kind { Kind(rawValue: (signatureKind ?? "provider_tee").lowercased()) ?? .unknown }

    enum CodingKeys: String, CodingKey {
        case text
        case signature
        case signingAddress = "signing_address"
        case signingAlgo    = "signing_algo"
        case signatureKind  = "signature_kind"
    }
}

/// The outcome of per-response signature verification, in the shape of
/// StoreKit's `VerificationResult`: either the response is `verified` against
/// the attested signing key, or it is `unverified` with the reason. There is
/// deliberately no way to express "verified, sort of" — UI that claims
/// per-response cryptographic verification can only do so from `.verified`.
enum ResponseVerification: Sendable {
    /// Signing address matches the attestation — response is TEE-authentic.
    case verified(SignatureRecord)
    /// Per-response verification did not succeed; the reason says what
    /// guarantee (if any) remains.
    case unverified(UnverifiedReason)

    struct SignatureRecord: Sendable {
        /// Ethereum-style address of the key that signed this response.
        let signingAddress: String
    }

    enum UnverifiedReason: Sendable {
        /// A valid `gateway`-kind signature by the attested, quote-bound
        /// gateway key. Proves the gateway relayed these bytes, not that the
        /// model wrote them; rendered distinctly, never as verified.
        case gatewayTrustOnly(signingAddress: String)
        /// A valid model-node signature whose key is not bound to a quote
        /// (no GPU quote, or report_data does not carry the address).
        case signerUnattested(signingAddress: String)
        /// Signing address mismatch — possible tampering or wrong attestation.
        case signatureMismatch(expected: String, got: String)
        /// The signed request/response hashes do not match the content
        /// teemoon actually sent/received — possible tampering in transit.
        case contentMismatch(detail: String)
        /// Signature not yet available (TEE stores signatures asynchronously).
        case signatureUnavailable
        /// Network or parse error while fetching the signature.
        case fetchFailed(Error)
    }
}

// MARK: - Verifier

enum TEESignatureVerifier {

    /// Fetches the signature for a completed chat response and evaluates it.
    /// Asks for ed25519 first when the model key is attested: a model-node
    /// signature then checks against the key the model quote binds. A
    /// gateway signature is refetched as ecdsa, the only gateway key attested.
    /// `plainTail`: something nobody authenticates stood before the stream's `[DONE]` (`SealedReplyBytes.hasPlainTail`). A response hash
    /// that alone doesn't fit then says nothing of the reply; anything else that doesn't fit is a mismatch as ever.
    /// `mayAsk` is read before each request, which carry the key: false once the setup or its key is not the turn's any more.
    static func verify(chatID: String, ctx: TEEContext, exchange: SignedExchange? = nil, plainTail: Bool = false, over wire: NearWire = NearAI.wire,
                       mayAsk: @Sendable () async -> Bool = { true }) async -> ResponseVerification {
        let att = ctx.attestation
        let attestedSigners = [att.signingAddress, att.gpuSigningAddress].compactMap { $0 }.filter { !$0.isEmpty }
        guard !attestedSigners.isEmpty || att.modelEd25519PubKey != nil else { return .unverified(.signatureUnavailable) }
        guard let exchange else { return .unverified(.contentMismatch(detail: "no captured exchange to bind")) }

        // Wait 2s — the TEE stores signatures asynchronously after stream completion.
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        let first = att.modelEd25519PubKey != nil ? "ed25519" : "ecdsa"
        var fetched = await fetch(chatID: chatID, ctx: ctx, algo: first, over: wire, mayAsk: mayAsk)
        if case .success(let sig) = fetched, sig.kind == .gateway, sig.signingAlgo.lowercased() != "ecdsa" {
            fetched = await fetch(chatID: chatID, ctx: ctx, algo: "ecdsa", over: wire, mayAsk: mayAsk)
        }
        switch fetched {
        case .success(let sig):
            if plainTail, SignedText.onlyResponseDiffers(text: sig.text, kind: sig.kind, exchange: exchange) { return .unverified(.signatureUnavailable) }
            let byAModelNode = sig.kind == .providerTEE && sig.signingAlgo.lowercased() == "ecdsa"
            if byAModelNode, await !mayAsk() { return .unverified(.signatureUnavailable) }   // the signers' list goes with the key too
            return evaluate(sig, attestation: att, exchange: exchange, ecdsa: byAModelNode ? await ECDSASigners.shared.of(ctx) : nil)
        case .failure(let verdict): return verdict
        }
    }

    private enum Fetched { case success(TEEMessageSignature), failure(ResponseVerification) }

    private static func fetch(chatID: String, ctx: TEEContext, algo: String, over wire: NearWire, mayAsk: @Sendable () async -> Bool) async -> Fetched {
        guard var components = URLComponents(url: ctx.baseURL.appendingPathComponent("signature/\(chatID)"),
                                             resolvingAgainstBaseURL: false) else {
            return .failure(.unverified(.signatureUnavailable))
        }
        components.queryItems = [URLQueryItem(name: "model", value: ctx.model),
                                 URLQueryItem(name: "signing_algo", value: algo)]
        guard let sigURL = components.url else { return .failure(.unverified(.signatureUnavailable)) }
        let headers = !KeyEntry.isClean(ctx.apiKey) ? [:] : ["Authorization": "Bearer \(ctx.apiKey)"]

        // 2 attempts: immediately, then after 4s.
        for attempt in 1...2 {
            guard await mayAsk() else { return .failure(.unverified(.signatureUnavailable)) }
            do {
                // The API key goes with it: on the chat's own terms, pinned to the gateway's attested key whenever there is one.
                let (status, data) = try await wire.get(sigURL, headers: headers, pin: ctx.pinnedFingerprint)
                logger.debug("Attempt \(attempt): HTTP \(status) algo=\(algo, privacy: .public)")
                if status == 404 {
                    if attempt == 1 { try? await Task.sleep(nanoseconds: 4_000_000_000) }
                    continue
                }
                // A 2xx `{error_code, message}` envelope is "not available", not a parse failure.
                guard let sig = try? JSONDecoder().decode(TEEMessageSignature.self, from: data) else {
                    if (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error_code"] != nil {
                        return .failure(.unverified(.signatureUnavailable))
                    }
                    return .failure(.unverified(.fetchFailed(URLError(.cannotParseResponse))))
                }
                return .success(sig)
            } catch {
                return .failure(.unverified(.fetchFailed(error)))
            }
        }
        logger.info("Signature unavailable after retries")
        return .failure(.unverified(.signatureUnavailable))
    }

    /// Pure verdict for one signature. `.verified` only for a model node's (`provider_tee`) signature by the identity of a
    /// verified report; a gateway's is never more than `.gatewayTrustOnly`. `signing_address` is only ever a claim: the SDK
    /// checks the signature first. `ecdsa`: the listed enclaves' ECDSA identities; nil when none were asked for.
    static func evaluate(_ sig: TEEMessageSignature, attestation att: AttestationRecord, exchange: SignedExchange,
                         ecdsa: NearReceipt.Signers? = nil) -> ResponseVerification {
        let kind = sig.kind, claimed = sig.signingAddress.lowercased(), algorithm = sig.signingAlgo.lowercased()
        guard kind != .unknown else {
            return .unverified(.signatureMismatch(expected: "a provider_tee or gateway signature",
                                                  got: "signature_kind \(sig.signatureKind ?? "")"))
        }
        // Which half differs, in words; the SDK compares the whole text again.
        if let mismatch = SignedText.mismatch(text: sig.text, kind: kind, exchange: exchange) {
            logger.warning("[TEE] content binding failed — \(mismatch, privacy: .public)")
            return .unverified(.contentMismatch(detail: mismatch))
        }
        guard ["ecdsa", "ed25519"].contains(algorithm) else {
            return .unverified(.signatureMismatch(expected: "ecdsa or ed25519", got: "unsupported signing_algo \(sig.signingAlgo)"))
        }
        func check(_ signers: NearReceipt.Signers) -> NearReceipt.Verdict {
            var worst = NearReceipt.Verdict.mismatch("the signed text")
            for body in exchange.requestBodyCandidates where SignedText.expected(kind: kind, exchange: .init(requestBodyCandidates: [body], responseText: exchange.responseText)) == [sig.text] {
                worst = NearReceipt.check(kind: kind == .gateway ? .gateway : .model, text: sig.text, signature: sig.signature, signingAddress: sig.signingAddress,
                                          algorithm: algorithm, model: SignedText.model(of: body) ?? "", requestSHA256: Data(SHA256.hash(data: body)),
                                          responseSHA256: Data(SHA256.hash(data: Data(exchange.responseText.utf8))), signers: signers)
                if worst == .signed { break }
            }
            return worst
        }

        switch (kind, algorithm) {
        case (.gateway, _):
            // The gateway's Ed25519 key is in no report.
            guard algorithm == "ecdsa", check(.init([att.gatewayCheck])) == .signed else {
                return .unverified(.signatureMismatch(expected: att.signingAddress?.lowercased() ?? "an attested gateway key", got: claimed))
            }
            return .unverified(.gatewayTrustOnly(signingAddress: claimed))
        case (_, "ed25519"):
            guard check(.init([att.modelCheck])) == .signed else {
                return .unverified(.signatureMismatch(expected: "a valid ed25519 signature by the attested model key", got: claimed))
            }
            return .verified(.init(signingAddress: claimed))
        default:
            // No verified report says which enclaves sign so: never a mismatch, and never a gate.
            guard let ecdsa, !ecdsa.isEmpty else { return .unverified(.signerUnattested(signingAddress: claimed)) }
            switch check(ecdsa) {
            // NVIDIA was never asked about that machine: neither verified nor a mismatch.
            case .otherSigner where check(ecdsa.gpuUnasked) == .signed: return .unverified(.signerUnattested(signingAddress: claimed))
            case .signed: return .verified(.init(signingAddress: claimed))
            case .mismatch(let why): return .unverified(.signatureMismatch(expected: "a valid ecdsa signature", got: why))
            case .otherSigner:
                let node = att.gpuSigningAddress?.lowercased()
                // The address the model's own host gives as its own, in no verified report.
                return .unverified(node == claimed ? .signerUnattested(signingAddress: claimed)
                    : .signatureMismatch(expected: node ?? "an attested model key", got: claimed))
            }
        }
    }
}

/// The listed enclaves by the key they sign answers with in ECDSA: asked for once a record, on its first such signature.
actor ECDSASigners {
    static let shared = ECDSASigners()
    private var asked: (record: String, answer: Task<NearReceipt.Signers, Never>)?

    /// nil without a gateway to pin the key to: it never goes to one that isn't verified.
    func of(_ ctx: TEEContext) async -> NearReceipt.Signers? {
        guard let pin = ctx.pinnedFingerprint.flatMap({ try? Data(hexString: $0) }) else { return nil }
        let record = SentBeforeConfirmed.recordKey(for: ctx.attestation)
        if let asked, asked.record == record { return await asked.answer.value }
        let listed = Set((ctx.attestation.modelCandidates?.enclaves ?? []).map(\.instanceID).filter { !$0.isEmpty })
        let answer = Task {
            await NearAI.reports.ecdsaSigners(ctx.baseURL, model: ctx.model, apiKey: ctx.apiKey, pin: pin) { ModelCandidates.measuredInstance(ofEntry: $0).map(listed.contains) == true }
        }
        asked = (record, answer)
        let signers = await answer.value
        // An outage is asked again with the next signature.
        if signers.isEmpty, asked?.record == record { asked = nil }
        return signers
    }
}

/// The exact text each signature kind must sign (near.ai inference-sdk
/// `core/chat.py`): `provider_tee` = "<request model>:<req sha256>:<resp sha256>",
/// `gateway` = "<req sha256>:<resp sha256>". Compared whole, never split.
enum SignedText {
    static func expected(kind: TEEMessageSignature.Kind, exchange: SignedExchange) -> [String] {
        let resp = sha256Hex(Data(exchange.responseText.utf8))
        return exchange.requestBodyCandidates.compactMap { body in
            let req = sha256Hex(body)
            switch kind {
            case .gateway: return "\(req):\(resp)"
            case .providerTEE:
                return model(of: body).map { "\($0):\(req):\(resp)" }
            case .unknown: return nil
            }
        }
    }

    static func model(of body: Data) -> String? {
        guard let model = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["model"] as? String, !model.isEmpty else { return nil }
        return model
    }

    /// `text` is what `kind` must sign for this exchange but for the response's hash: the model's name, the request and the form all fit.
    static func onlyResponseDiffers(text: String, kind: TEEMessageSignature.Kind, exchange: SignedExchange) -> Bool {
        let expected = expected(kind: kind, exchange: exchange)
        guard !expected.contains(text), let colon = text.lastIndex(of: ":") else { return false }
        let hash = text[text.index(after: colon)...]
        return hash.count == 64 && hash.allSatisfy(\.isHexDigit) && expected.contains { $0.hasPrefix(text[...colon]) }
    }

    /// nil when `text` is exactly what `kind` must sign for this exchange.
    static func mismatch(text: String, kind: TEEMessageSignature.Kind, exchange: SignedExchange) -> String? {
        if expected(kind: kind, exchange: exchange).contains(text) { return nil }
        guard let binding = ContentBinding.check(text: text, exchange: exchange) else {
            return "unrecognized signed-text format"
        }
        if binding.isBound { return "signed text has the wrong prefix for a \(kind.rawValue) signature" }
        let what = binding.requestHashMatches ? "response" : (binding.responseHashMatches ? "request" : "request and response")
        return "signed \(what) hash does not match observed content"
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
