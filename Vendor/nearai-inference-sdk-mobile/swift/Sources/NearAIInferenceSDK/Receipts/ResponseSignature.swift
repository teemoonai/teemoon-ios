// Ported from nearai/inference-sdk go/verification.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum ResponseSignature {
    private static func hashText(_ b: [UInt8]) -> String { Hex.encode(Bytes.sha256(b)) }

    static func verifyModelResponse(request: [UInt8], response: [UInt8], signature: CompletionSignature, attestation: VerifiedAttestation) throws {
        // A syntax error is invalid_json. Anything else without a model is missing_model.
        guard let body = GoJSON.parse(request, coerceInvalidUTF8: true) else { throw payloadMismatch("invalid_json") }
        guard let model = body.objectOrNil?["model"]?.stringOrNil, !model.isEmpty else { throw payloadMismatch("missing_model") }
        try verify(signature, kind: "provider_tee", text: "\(model):\(hashText(request)):\(hashText(response))", signer: attestation.signer)
    }

    static func verifyGatewayResponse(request: [UInt8], response: [UInt8], signature: CompletionSignature, attestation: VerifiedAttestation) throws {
        try verify(signature, kind: "gateway", text: "\(hashText(request)):\(hashText(response))", signer: attestation.signer)
    }

    static func verifyModelResponse(
        model: String, requestSHA256: [UInt8], responseSHA256: [UInt8], signature: CompletionSignature, attestation: VerifiedAttestation
    ) throws {
        try requireDigests(requestSHA256, responseSHA256)
        if model.isEmpty { throw payloadMismatch("missing_model") }
        try verify(signature, kind: "provider_tee", text: "\(model):\(Hex.encode(requestSHA256)):\(Hex.encode(responseSHA256))", signer: attestation.signer)
    }

    static func verifyGatewayResponse(requestSHA256: [UInt8], responseSHA256: [UInt8], signature: CompletionSignature, attestation: VerifiedAttestation) throws {
        try requireDigests(requestSHA256, responseSHA256)
        try verify(signature, kind: "gateway", text: "\(Hex.encode(requestSHA256)):\(Hex.encode(responseSHA256))", signer: attestation.signer)
    }

    private static let sha256Bytes = 32

    private static func requireDigests(_ request: [UInt8], _ response: [UInt8]) throws {
        for (field, digest) in [("requestSHA256", request), ("responseSHA256", response)] where digest.count != sha256Bytes {
            throw NearAIError(
                .inputInvalid,
                details: ["field": .string(field), "reason": "wrong_length", "expectedBytes": .int(sha256Bytes), "actualBytes": .int(digest.count)])
        }
    }

    private static func payloadMismatch(_ reason: String) -> NearAIError {
        NearAIError(.signaturePayloadMismatch, details: ["source": "request_model", "reason": .string(reason)])
    }

    private static func receiptHex(_ value: String, field: String, size: Int) throws -> [UInt8] {
        guard let raw = Hex.decode(value) else {
            throw NearAIError(.signatureFormatInvalid, details: ["field": .string(field), "reason": "invalid_hex"])
        }
        if raw.count != size {
            throw NearAIError(
                .signatureFormatInvalid,
                details: ["field": .string(field), "reason": "wrong_length", "expectedBytes": .int(size), "actualBytes": .int(raw.count)])
        }
        return raw
    }

    /// Later checks never hide an earlier failure: the signer is compared last.
    private static func verify(_ sig: CompletionSignature, kind: String, text: String, signer: SigningIdentity) throws {
        if !sameBytes(sig.kind.rawValue, kind) { throw NearAIError(.signatureKindMismatch) }
        if !sameBytes(sig.signedText, text) { throw NearAIError(.signaturePayloadMismatch) }
        let keySize: Int
        let signatureSize: Int
        switch sig.signer.signingAlgorithm {
        case .ed25519: (keySize, signatureSize) = (Ed25519.publicKeySize, Ed25519.signatureSize)
        case .ecdsa: (keySize, signatureSize) = (20, 65)
        }
        let key = try receiptHex(sig.signer.signingAddress, field: "signer.signingAddress", size: keySize)
        let raw = try receiptHex(sig.signature, field: "signature", size: signatureSize)
        let message = Array(text.utf8)
        let valid: Bool
        switch sig.signer.signingAlgorithm {
        case .ed25519: valid = Ed25519.verify(publicKey: key, message: message, signature: raw)
        case .ecdsa: valid = ecdsaSignerIs(address: key, message: message, raw: raw)
        }
        if !valid { throw NearAIError(.signatureInvalid) }
        if sig.signer.signingAlgorithm != signer.signingAlgorithm || !Hex.same(sig.signer.signingAddress, signer.signingAddress) {
            throw NearAIError(.signatureSignerMismatch)
        }
    }

    private static func ecdsaSignerIs(address: [UInt8], message: [UInt8], raw: [UInt8]) -> Bool {
        let v = Int(raw[64])
        let oddY: Bool
        if v <= 1 {
            oddY = v == 1
        } else if v == 27 || v == 28 {
            oddY = v == 28
        } else if v >= 35 {
            oddY = (v - 35) % 2 == 1
        } else {
            return false
        }
        let prefix = Array("\u{19}Ethereum Signed Message:\n\(message.count)".utf8)
        let digest = Keccak256.hash(prefix + message)
        guard let recovered = Secp256k1.recover(r: Array(raw[0..<32]), s: Array(raw[32..<64]), oddY: oddY, hash: digest) else { return false }
        return ethereumAddress(recovered) == address
    }

    static func ethereumAddress(_ key: Secp256k1.PublicKey) -> [UInt8] {
        Array(Keccak256.hash(Array(key.uncompressed[1...]))[12...])
    }
}
