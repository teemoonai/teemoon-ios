// Ported from nearai/inference-sdk go/ohttp.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import Synchronization

/// Sends same-origin requests through the gateway's OHTTP relay under an authenticated key.
public struct OHTTPTransport: HTTPTransport {
    private let header: [UInt8]
    private let publicKey: [UInt8]
    private let relayScheme: String
    private let relayAuthority: String
    private let forwarded: Set<String>
    private let base: any HTTPTransport
    private let entropy: any Entropy

    private static let requestLabel = Array("message/bhttp chunked request".utf8)
    private static let responseLabel = Array("message/bhttp chunked response".utf8)
    private static let neverForwarded: Set<String> = [
        "x-signing-algo", "x-client-pub-key", "x-model-pub-key", "x-encryption-version", "x-key-mode", "x-encrypt-all-fields",
    ]

    public init(keyConfig: VerifiedOHTTPKeyConfig, baseURL: URL, base: any HTTPTransport, forwardedHeaders: [String] = []) throws {
        try self.init(keyConfig: [UInt8](keyConfig.bytes), baseURL: baseURL, base: base, forwardedHeaders: forwardedHeaders, entropy: SystemEntropy())
    }

    init(keyConfig: [UInt8], baseURL: URL, base: any HTTPTransport, forwardedHeaders: [String], entropy: any Entropy) throws {
        let parsed = try OHTTPKeyConfig.parse(keyConfig)
        header = [parsed.keyID, 0, 32, 0, 1, 0, 1]
        publicKey = parsed.publicKey
        guard let origin = URLOrigin.parse(baseURL), !origin.hasUserInfo else { throw NearAIError(.apiInvalidInput) }
        relayScheme = origin.scheme
        relayAuthority = origin.authority
        forwarded = Set(forwardedHeaders.map(BinaryHTTP.lower) + ["authorization"])
        self.base = base
        self.entropy = entropy
    }

    public var relayURL: String { "\(relayScheme)://\(relayAuthority)/ohttp" }

    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        let response = try await stream(request)
        defer { response.close() }
        var body = Data()
        for try await piece in response.body { body.append(piece) }
        // A cancelled body stream ends without an error. Never return part of a body.
        try Task.checkCancellation()
        return TransportResponse(status: response.status, headers: response.headers, body: body, peerSPKISHA256: response.peerSPKISHA256)
    }

    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        guard let url = URLOrigin.parse(request.url), sameBytes(url.scheme, relayScheme), sameBytes(url.authority, relayAuthority) else {
            throw NearAIError(.apiInvalidInput)
        }
        let plain = try BinaryHTTP.encodeRequest(
            method: request.method, scheme: url.scheme, authority: url.authority, requestURI: url.requestURI, headers: request.headers,
            body: request.body ?? Data())
        guard var sender = try Hpke.setupBaseSender(recipientPublicKey: publicKey, info: Self.requestLabel + [0] + header, entropy: entropy) else {
            throw NearAIError(.ohttpEncryptionFailed)
        }
        let chunks = plain.count / BinaryHTTP.chunkSize
        let sealedSize = BinaryHTTP.chunkSize + 16
        let wireSize = header.count + sender.enc.count + chunks * sealedSize + (chunks - 1) * BinaryHTTP.varint(UInt64(sealedSize)).count + 1
        var wire = Data(capacity: wireSize)
        wire.append(contentsOf: header)
        wire.append(contentsOf: sender.enc)
        var buffer = [UInt8](repeating: 0, count: BinaryHTTP.chunkSize)
        for index in 0..<chunks {
            let final = index == chunks - 1
            plain.copy(from: index * BinaryHTTP.chunkSize, into: &buffer)
            let chunk = try sender.seal(buffer, aad: final ? OHTTPChunkReader.finalAAD : nil)
            wire.append(contentsOf: BinaryHTTP.varint(final ? 0 : UInt64(chunk.count)))
            wire.append(contentsOf: chunk)
        }
        precondition(wire.count == wireSize, "OHTTP request size")

        let hop = BinaryHTTP.hopHeaders(request.headers)
        var outerFields: [(String, String)] = []
        for field in request.headers {
            let n = BinaryHTTP.lower(field.name)
            if forwarded.contains(n) && !n.utf8.starts(with: "content-".utf8) && !hop.contains(n) && !sameBytes(n, "host") && !Self.neverForwarded.contains(n) {
                outerFields.append((field.name, field.value))
            }
        }
        // These replace any forwarded header of the same name.
        let outerHeaders = HTTPHeaders(outerFields).with("Content-Type", "message/ohttp-chunked-req").with("Incremental", "?1")
            .with("Accept-Encoding", "identity")
        // The encrypted body carries chunk tags, lengths and framing as well.
        let (sum, overflow) = request.maxResponseBytes.addingReportingOverflow(request.maxResponseBytes / 512 + (2 << 20))
        guard let relay = URL(string: relayURL) else { throw NearAIError(.apiInvalidInput) }
        let outer = try TransportRequest(
            method: "POST", url: relay, headers: outerHeaders, body: wire, timeout: request.timeout,
            maxResponseBytes: overflow ? Int.max : sum, pinnedSPKISHA256: request.pinnedSPKISHA256, purpose: .ohttpRelay)

        let response = try await base.stream(outer)
        let closer = Closer(response)
        if response.status < 200 || response.status >= 300 {
            closer.close()
            // The client's retry rules need the relay's status and headers.
            throw NearAIError(
                .apiHTTPStatus, details: ["status": .int(response.status)], isRetryable: response.status == 429 || response.status >= 500,
                cause: RelayStatus(status: response.status, headers: response.headers))
        }
        do {
            let contentType = BinaryHTTP.lower(
                Utf8.trimGoSpace(String(decoding: (response.headers["Content-Type"] ?? "").utf8.prefix { $0 != UInt8(ascii: ";") }, as: UTF8.self)))
            let encoding = BinaryHTTP.lower(Utf8.trimGoSpace(response.headers["Content-Encoding"] ?? ""))
            if !sameBytes(contentType, "message/ohttp-chunked-res") || (!encoding.isEmpty && !sameBytes(encoding, "identity")) {
                throw ohttpDecryptionFailed()
            }
            let outerReader = OuterReader(BodySource(response.body))
            let enc = sender.enc
            let secret = try sender.export(context: Self.responseLabel, length: 16)
            let method = request.method
            let reader = try await Self.guarded {
                let responseNonce = try await outerReader.readExact(16)
                let prk = Hkdf.extract(salt: enc + responseNonce, ikm: secret)
                let aead = try AESGCM(key: Hkdf.expand(prk: prk, info: Array("key".utf8), length: 16))
                let nonce = Hkdf.expand(prk: prk, info: Array("nonce".utf8), length: 12)
                return BHTTPResponseReader(plain: PlainReader(OHTTPChunkReader(outer: outerReader, aead: aead, nonce: nonce)), method: method)
            }
            let head = try await Self.guarded { try await reader.readHead() }
            if head.empty {
                closer.close()
                return TransportStreamingResponse(
                    status: head.status, headers: head.headers, body: AsyncThrowingStream { $0.finish() }, peerSPKISHA256: response.peerSPKISHA256)
            }
            let pump = BodyPump(reader: reader, limit: request.maxResponseBytes, closer: closer)
            return TransportStreamingResponse(
                status: head.status, headers: head.headers, body: AsyncThrowingStream(unfolding: { try await pump.next() }),
                peerSPKISHA256: response.peerSPKISHA256, onClose: { closer.close() })
        } catch {
            closer.close()
            throw error
        }
    }

    fileprivate static func guarded<T>(_ block: () async throws -> T) async throws -> T {
        do {
            return try await block()
        } catch let error as CancellationError {
            throw error
        } catch let error as NearAIError where error.code == .ohttpDecryptionFailed {
            throw error
        } catch {
            throw ohttpDecryptionFailed(error)
        }
    }
}

private final class Closer: Sendable {
    private let response: Mutex<TransportStreamingResponse?>
    init(_ response: TransportStreamingResponse) { self.response = Mutex(response) }
    func close() {
        let taken = response.withLock { r in
            defer { r = nil }
            return r
        }
        taken?.close()
    }
}

private final class BodySource: ChunkSource, @unchecked Sendable {
    private var iterator: HTTPBodyStream.AsyncIterator
    init(_ body: HTTPBodyStream) { iterator = body.makeAsyncIterator() }

    func next() async throws -> [UInt8]? {
        var it = iterator
        let chunk = try await it.next()
        iterator = it
        guard let chunk else {
            // A cancelled source ends without an error. That is not the end of the body.
            try Task.checkCancellation()
            return nil
        }
        return [UInt8](chunk)
    }
}

private final class BodyPump: @unchecked Sendable {
    private let reader: BHTTPResponseReader
    private let limit: Int
    private let closer: Closer
    private var received = 0
    private var finished = false

    init(reader: BHTTPResponseReader, limit: Int, closer: Closer) {
        self.reader = reader
        self.limit = limit
        self.closer = closer
    }

    func next() async throws -> Data? {
        if finished { return nil }
        do {
            let reader = self.reader
            guard let piece = try await OHTTPTransport.guarded({ try await reader.nextBody() }) else {
                finished = true
                closer.close()
                return nil
            }
            received += piece.count
            if received > limit { throw NearAIError(.apiBodyTooLarge) }
            return Data(piece)
        } catch {
            finished = true
            closer.close()
            throw error
        }
    }
}

struct URLOrigin {
    let scheme: String
    let authority: String
    let requestURI: String
    let hasUserInfo: Bool

    static func parse(_ url: URL) -> URLOrigin? {
        let text = Array(url.absoluteString.utf8)
        guard let colon = text.firstIndex(of: UInt8(ascii: ":")) else { return nil }
        let scheme = BinaryHTTP.lower(String(decoding: text[..<colon], as: UTF8.self))
        guard sameBytes(scheme, "http") || sameBytes(scheme, "https") else { return nil }
        let rest = text[(colon + 1)...]
        guard rest.starts(with: "//".utf8) else { return nil }
        let afterSlashes = rest.dropFirst(2)
        let authorityEnd = afterSlashes.firstIndex { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#") } ?? afterSlashes.endIndex
        let rawAuthority = afterSlashes[..<authorityEnd]
        var host = rawAuthority
        var hasUserInfo = false
        if let at = rawAuthority.lastIndex(of: UInt8(ascii: "@")) {
            hasUserInfo = true
            host = rawAuthority[(at + 1)...]
        }
        if host.isEmpty || host.first == UInt8(ascii: ":") { return nil }
        var tail = afterSlashes[authorityEnd...]
        if let fragment = tail.firstIndex(of: UInt8(ascii: "#")) { tail = tail[..<fragment] }
        var requestURI = String(decoding: tail, as: UTF8.self)
        if tail.isEmpty || tail.first == UInt8(ascii: "?") { requestURI = "/" + requestURI }
        return URLOrigin(scheme: scheme, authority: String(decoding: host, as: UTF8.self), requestURI: requestURI, hasUserInfo: hasUserInfo)
    }
}

struct RelayStatus: Error, Sendable {
    let status: Int
    let headers: HTTPHeaders
}
