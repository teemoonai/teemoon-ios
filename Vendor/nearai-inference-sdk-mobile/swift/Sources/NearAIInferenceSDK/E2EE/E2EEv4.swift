// Ported from nearai/inference-sdk go/e2ee_v4.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

enum E2EEv4 {
    private static let requestDomain = Array("nearai-e2ee-request-v4".utf8)
    private static let responseKeyDomain = Array("nearai-e2ee-response-key-v4".utf8)
    private static let responseDomain = Array("nearai-e2ee-response-v4".utf8)
    static let requestMinPadBlock = 256
    static let responseMinPadBlock = 64
    static let requestHeaderLength = 1 + 8 + 16 + 4
    static let responseHeaderLength = 4
    static let responseSaltLength = 16
    static let frameVersion: UInt8 = 4

    static let frameKindResponse: UInt8 = 1
    static let frameKindStreamEvent: UInt8 = 2
    static let frameKindStreamEnd: UInt8 = 3
    static let frameKindStreamAbort: UInt8 = 4

    static let supportedEndpoints = [
        "/v1/chat/completions",
        "/v1/completions",
        "/v1/embeddings",
        "/v1/rerank",
        "/v1/score",
        "/v1/images/generations",
    ]

    private static let allowedOuterMetadataKeys: Set<[UInt8]> = Set(
        ["id", "object", "created", "model", "service_tier", "usage"].map { Array($0.utf8) })

    static func validateOuterEnvelope(_ body: JSONObject, _ allowedCiphertextKeys: String...) throws {
        let ciphertextKeys = allowedCiphertextKeys.map { Array($0.utf8) }
        for (k, v) in body.fields {
            if ciphertextKeys.contains(k) { continue }
            if !allowedOuterMetadataKeys.contains(k) { throw e2eeDecryptionFailed() }
            if v.isNull { continue }
            let ok: Bool
            switch String(decoding: k, as: UTF8.self) {
            case "id": ok = !(v.stringOrNil ?? "").isEmpty
            case "object", "model", "service_tier": ok = v.stringOrNil != nil
            case "created": ok = parseExactInt64(v) != nil
            default: ok = v.objectOrNil != nil
            }
            if !ok { throw e2eeDecryptionFailed() }
        }
    }

    static func supportsStream(_ endpointPath: String) -> Bool {
        sameBytes(endpointPath, "/v1/chat/completions") || sameBytes(endpointPath, "/v1/completions")
    }

    /// Padmé leaks at most O(log log n) bits of the length.
    static func padmeLen(_ length: Int) -> Int {
        if length <= 1 { return length }
        let e = Int.bitWidth - 1 - length.leadingZeroBitCount
        let s = Int.bitWidth - e.leadingZeroBitCount
        let z = e - s
        if z <= 0 { return length }
        let mask = (1 << z) - 1
        return (length + mask) & ~mask
    }

    static func paddedFrameLen(_ unpaddedLength: Int, minBlock: Int) -> Int {
        let p = max(padmeLen(unpaddedLength), minBlock)
        let rem = p % minBlock
        return rem == 0 ? p : p + (minBlock - rem)
    }

    static func requestAAD(_ algo: SigningAlgorithm, replyPublic: String, endpointPath: String, outerModel: String, outerStream: Bool) throws -> [UInt8] {
        let (suite, canonical) = try E2EECipher.canonicalReplyKey(algo, replyPublic)
        return requestDomain + [suite] + canonical + [0] + Array(endpointPath.utf8) + [0] + Array(outerModel.utf8) + [0, outerStream ? 1 : 0]
    }

    static func deriveResponseKey(sharedSecret: [UInt8], responseSalt: [UInt8], algo: SigningAlgorithm, replyPublic: String, requestNonce: [UInt8]) throws -> [UInt8] {
        if sharedSecret.count != 32 || responseSalt.count != responseSaltLength || requestNonce.count != 16 { throw e2eeDecryptionFailed() }
        let (suite, canonical) = try E2EECipher.canonicalReplyKey(algo, replyPublic)
        let info = responseKeyDomain + [suite] + canonical + [0] + requestNonce
        return Hkdf.derive(ikm: sharedSecret, salt: responseSalt, info: info)
    }

    static func responseAAD(
        _ algo: SigningAlgorithm, replyPublic: String, requestNonce: [UInt8], responseSalt: [UInt8], endpointPath: String,
        outerStream: Bool, frameKind: UInt8, chunkSeq: UInt64, isFinal: Bool
    ) throws -> [UInt8] {
        if responseSalt.count != responseSaltLength || requestNonce.count != 16 { throw e2eeDecryptionFailed() }
        let (suite, canonical) = try E2EECipher.canonicalReplyKey(algo, replyPublic)
        let seq = (0..<8).map { UInt8(truncatingIfNeeded: chunkSeq >> (8 * UInt64(7 - $0))) }
        var out = responseDomain + [suite] + canonical + [0] + requestNonce + [0] + responseSalt
        out += [0] + Array(endpointPath.utf8)
        out += [0, outerStream ? 1 : 0, 0, frameKind, 0] + seq + [isFinal ? 1 : 0]
        return out
    }

    static func encodeRequestFrame(clientUnixSeconds: UInt64, requestNonce: [UInt8], innerJSON: [UInt8]) throws -> [UInt8] {
        guard requestNonce.count == 16 else { throw CryptoUsageError(reason: "request nonce size") }
        if UInt64(innerJSON.count) > UInt64(UInt32.max) { throw failure(.apiInvalidInput) }
        var out = [UInt8](repeating: 0, count: paddedFrameLen(requestHeaderLength + innerJSON.count, minBlock: requestMinPadBlock))
        out[0] = frameVersion
        for i in 0..<8 { out[1 + i] = UInt8(truncatingIfNeeded: clientUnixSeconds >> (8 * UInt64(7 - i))) }
        out.replaceSubrange(9..<25, with: requestNonce)
        for i in 0..<4 { out[25 + i] = UInt8(truncatingIfNeeded: innerJSON.count >> (8 * (3 - i))) }
        out.replaceSubrange(requestHeaderLength..<(requestHeaderLength + innerJSON.count), with: innerJSON)
        return out
    }

    static func decodeResponseFrame(_ frame: [UInt8]) throws -> [UInt8] {
        if frame.count < responseHeaderLength { throw e2eeDecryptionFailed() }
        var innerLength: UInt64 = 0
        for i in 0..<4 { innerLength = innerLength << 8 | UInt64(frame[i]) }
        if innerLength == 0 || UInt64(responseHeaderLength) + innerLength > UInt64(frame.count) { throw e2eeDecryptionFailed() }
        let payloadEnd = responseHeaderLength + Int(innerLength)
        if frame.count != paddedFrameLen(payloadEnd, minBlock: responseMinPadBlock) { throw e2eeDecryptionFailed() }
        var padding: UInt8 = 0
        for b in frame[payloadEnd...] { padding |= b }
        if padding != 0 { throw e2eeDecryptionFailed() }
        return Array(frame[responseHeaderLength..<payloadEnd])
    }

    static func resolveEndpointPath(_ path: String) throws -> String {
        let bytes = Array(path.utf8)
        for supported in supportedEndpoints where bytes.count >= supported.utf8.count && bytes.suffix(supported.utf8.count).elementsEqual(supported.utf8) {
            return supported
        }
        throw failure(.apiInvalidInput)
    }

    struct Payload {
        let body: JSONObject
        let salt: [UInt8]
    }

    static func decryptPayload(
        _ ciphertext: String, algo: SigningAlgorithm, replyPublic: String, sharedSecret: [UInt8], requestNonce: [UInt8],
        endpointPath: String, outerStream: Bool, frameKind: UInt8, chunkSeq: UInt64, isFinal: Bool, expectedSalt: [UInt8]?
    ) throws -> Payload {
        if ciphertext.isEmpty { throw e2eeDecryptionFailed() }
        guard let blob = Hex.decode(ciphertext) else { throw e2eeDecryptionFailed() }
        let nonceLength = algo == .ecdsa ? 12 : 24
        let headerLength = responseSaltLength + nonceLength
        if blob.count < headerLength + aeadTagSize { throw e2eeDecryptionFailed() }
        let salt = Array(blob[0..<responseSaltLength])
        if let expectedSalt, !Bytes.constantTimeEquals(salt, expectedSalt) { throw e2eeDecryptionFailed() }
        let opened: [UInt8]?
        do {
            let responseKey = try deriveResponseKey(sharedSecret: sharedSecret, responseSalt: salt, algo: algo, replyPublic: replyPublic, requestNonce: requestNonce)
            let aad = try responseAAD(
                algo, replyPublic: replyPublic, requestNonce: requestNonce, responseSalt: salt, endpointPath: endpointPath,
                outerStream: outerStream, frameKind: frameKind, chunkSeq: chunkSeq, isFinal: isFinal)
            opened = try E2EECipher.symmetricAEAD(algo, key: responseKey)
                .open(nonce: Array(blob[responseSaltLength..<headerLength]), ciphertext: Array(blob[headerLength...]), aad: aad)
        } catch {
            throw e2eeDecryptionFailed(error)
        }
        guard let frame = opened else { throw e2eeDecryptionFailed() }
        let inner = try decodeResponseFrame(frame)
        guard let body = GoJSON.parseObject(inner) else { throw e2eeDecryptionFailed() }
        return Payload(body: body, salt: salt)
    }

    static func decryptResponse(
        _ body: JSONObject, algo: SigningAlgorithm, replyPublic: String, sharedSecret: [UInt8], requestNonce: [UInt8], endpointPath: String
    ) throws -> JSONObject {
        try validateOuterEnvelope(body, "encrypted_response")
        guard let encrypted = body["encrypted_response"]?.stringOrNil, !encrypted.isEmpty else { throw e2eeDecryptionFailed() }
        let payload = try decryptPayload(
            encrypted, algo: algo, replyPublic: replyPublic, sharedSecret: sharedSecret, requestNonce: requestNonce, endpointPath: endpointPath,
            outerStream: false, frameKind: frameKindResponse, chunkSeq: 0, isFinal: true, expectedSalt: nil
        ).body
        if let outerID = body.nonNull("id") {
            guard let outer = outerID.stringOrNil, let inner = payload["id"]?.stringOrNil, sameBytes(inner, outer) else { throw e2eeDecryptionFailed() }
        }
        return payload
    }

    static func parseExactInt64(_ v: JSONValue?) -> Int64? {
        guard case .number(let s)? = v else { return nil }
        if s.isEmpty || s.utf8.contains(where: { $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") || $0 == UInt8(ascii: "+") }) {
            return nil
        }
        return Int64(s)
    }

    static func parseExactUint64(_ v: JSONValue?) -> UInt64? {
        guard case .number(let s)? = v else { return nil }
        if s.isEmpty || s.utf8.contains(where: { $0 < UInt8(ascii: "0") || $0 > UInt8(ascii: "9") }) { return nil }
        return UInt64(s)
    }

    final class StreamDecryptor {
        private let key: E2EEKey
        private let shared: [UInt8]
        private let requestNonce: [UInt8]
        private let endpoint: String
        private let outerStream: Bool
        private var chunkSeq: UInt64 = 0
        private var pinnedSalt: [UInt8]?
        private(set) var streamID = ""
        private var endSeen = false
        private var doneSeen = false

        init(key: E2EEKey, shared: [UInt8], requestNonce: [UInt8], endpoint: String, outerStream: Bool) {
            self.key = key
            self.shared = shared
            self.requestNonce = requestNonce
            self.endpoint = endpoint
            self.outerStream = outerStream
        }

        private func open(_ ciphertext: JSONValue?, kind: UInt8, isFinal: Bool) throws -> JSONObject {
            guard let ct = ciphertext?.stringOrNil, !ct.isEmpty else { throw e2eeDecryptionFailed() }
            let payload = try decryptPayload(
                ct, algo: key.algo, replyPublic: key.public, sharedSecret: shared, requestNonce: requestNonce, endpointPath: endpoint,
                outerStream: true, frameKind: kind, chunkSeq: chunkSeq, isFinal: isFinal, expectedSalt: pinnedSalt)
            if pinnedSalt == nil { pinnedSalt = payload.salt }
            return payload.body
        }

        func decrypt(_ record: [UInt8]) throws -> [UInt8]? {
            if !outerStream { throw e2eeDecryptionFailed() }
            if doneSeen {
                if Utf8.isBlank(record) { return nil }
                throw e2eeDecryptionFailed()
            }
            let fields = SSE.fields(record)
            if fields.event == Array("error".utf8) { throw e2eeDecryptionFailed() }
            if !SSE.hasDataLine(record) { return nil }
            if fields.data.isEmpty { throw e2eeDecryptionFailed() }
            if fields.data == SSE.done {
                if !endSeen { throw e2eeDecryptionFailed() }
                doneSeen = true
                return Array("data: [DONE]\n\n".utf8)
            }
            guard let body = GoJSON.parseObject(fields.data) else { throw e2eeDecryptionFailed() }
            try validateOuterEnvelope(body, "encrypted_event", "encrypted_end", "encrypted_abort")
            let hasEvent = body.has("encrypted_event")
            let hasEnd = body.has("encrypted_end")
            let hasAbort = body.has("encrypted_abort")
            if [hasEvent, hasEnd, hasAbort].filter({ $0 }).count != 1 || endSeen { throw e2eeDecryptionFailed() }
            let outerID = body["id"]?.stringOrNil ?? ""

            if hasEvent {
                let payload = try open(body["encrypted_event"], kind: frameKindStreamEvent, isFinal: false)
                var innerID = ""
                if let rawID = payload.nonNull("id") {
                    guard let id = rawID.stringOrNil, !id.isEmpty else { throw e2eeDecryptionFailed() }
                    if !streamID.isEmpty && !sameBytes(streamID, id) { throw e2eeDecryptionFailed() }
                    streamID = id
                    innerID = id
                }
                if !outerID.isEmpty && !sameBytes(innerID, outerID) { throw e2eeDecryptionFailed() }
                chunkSeq += 1
                return Array("data: ".utf8) + GoJSON.encode(.object(payload)) + Array("\n\n".utf8)
            }

            if hasEnd {
                let payload = try open(body["encrypted_end"], kind: frameKindStreamEnd, isFinal: true)
                guard payload.fields.count == 1, let count = parseExactUint64(payload["chunk_count"]), count == chunkSeq else { throw e2eeDecryptionFailed() }
                if !outerID.isEmpty && !streamID.isEmpty && !sameBytes(outerID, streamID) { throw e2eeDecryptionFailed() }
                endSeen = true
                return nil
            }

            let payload = try open(body["encrypted_abort"], kind: frameKindStreamAbort, isFinal: true)
            guard payload.fields.count == 2, let count = parseExactUint64(payload["chunk_count"]), count == chunkSeq,
                let error = payload["error"]?.objectOrNil
            else { throw e2eeDecryptionFailed() }
            if !outerID.isEmpty && !streamID.isEmpty && !sameBytes(outerID, streamID) { throw e2eeDecryptionFailed() }
            guard let message = error["message"]?.stringOrNil, !message.isEmpty, let type = error["type"]?.stringOrNil, !type.isEmpty,
                error.has("code")
            else { throw e2eeDecryptionFailed() }
            let code: String
            switch error.nonNull("code") {
            case nil: code = ""
            case .string(let s)?: code = s
            case let other?:
                guard let n = parseExactInt64(other) else { throw e2eeDecryptionFailed() }
                code = String(n)
            }
            throw NearAIError(
                .apiStreamAborted,
                details: ["providerErrorType": .string(type), "providerErrorCode": .string(code), "providerMessage": .string(message)])
        }

        func finish() throws {
            if !outerStream || !endSeen || !doneSeen { throw e2eeDecryptionFailed() }
        }
    }
}
