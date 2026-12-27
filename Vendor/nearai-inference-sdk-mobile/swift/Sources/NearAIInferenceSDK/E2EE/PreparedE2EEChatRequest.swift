// Ported from nearai/inference-sdk go/e2ee.go, go/e2ee_v4.go and go/stream.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import Synchronization

/// One encrypted request and the only key that can decrypt its reply.
public struct PreparedE2EEChatRequest: Sendable {
    public static let noAliasingHeader = "X-No-Aliasing"

    public let request: TransportRequest
    private let key: E2EEKey
    private let version: E2EEVersion
    private let v4Nonce: [UInt8]
    private let v4Shared: [UInt8]
    private let v4Endpoint: String
    private let v4OuterStream: Bool

    private init(request: TransportRequest, key: E2EEKey, version: E2EEVersion, v4Nonce: [UInt8], v4Shared: [UInt8], v4Endpoint: String, v4OuterStream: Bool) {
        self.request = request
        self.key = key
        self.version = version
        self.v4Nonce = v4Nonce
        self.v4Shared = v4Shared
        self.v4Endpoint = v4Endpoint
        self.v4OuterStream = v4OuterStream
    }

    public init(request: TransportRequest, key: E2EEModelKey, version: E2EEVersion = .v4, keyMode: E2EEKeyMode? = nil) throws {
        try self.init(request: request, key: key, version: version, keyMode: keyMode?.rawValue, clock: SystemClock(), entropy: SystemEntropy())
    }

    @_disfavoredOverload
    package init(request: TransportRequest, key: E2EEModelKey, version: E2EEVersion = .v4, keyMode: E2EEKeyMode? = nil, clock: any SDKClock) throws {
        try self.init(request: request, key: key, version: version, keyMode: keyMode?.rawValue, clock: clock, entropy: SystemEntropy())
    }

    public init(v4Request: TransportRequest, key: E2EEModelKey, endpointPath: String = "", keyMode: E2EEKeyMode? = nil) throws {
        try self.init(v4Request: v4Request, key: key, endpointPath: endpointPath, keyMode: keyMode?.rawValue, clock: SystemClock(), entropy: SystemEntropy())
    }

    @_disfavoredOverload
    package init(v4Request: TransportRequest, key: E2EEModelKey, endpointPath: String = "", keyMode: E2EEKeyMode? = nil, clock: any SDKClock) throws {
        try self.init(v4Request: v4Request, key: key, endpointPath: endpointPath, keyMode: keyMode?.rawValue, clock: clock, entropy: SystemEntropy())
    }

    init(request: TransportRequest, key: E2EEModelKey, version: E2EEVersion, keyMode: String?, clock: any SDKClock, entropy: any Entropy) throws {
        if let keyMode, !keyMode.isEmpty, !sameBytes(keyMode, "ephemeral") || version != .v4 {
            throw failure(.apiInvalidInput)
        }
        switch version {
        case .v3: self = try Self.prepareV3(request, key: key, entropy: entropy)
        case .v4: self = try Self.prepareV4(request, modelKey: key, endpointPath: "/v1/chat/completions", keyMode: keyMode, clock: clock, entropy: entropy)
        }
    }

    init(v4Request: TransportRequest, key: E2EEModelKey, endpointPath: String, keyMode: String?, clock: any SDKClock, entropy: any Entropy) throws {
        self = try Self.prepareV4(v4Request, modelKey: key, endpointPath: endpointPath, keyMode: keyMode, clock: clock, entropy: entropy)
    }

    /// Decrypts a complete reply.
    public func decryptJSON(_ wire: Data) throws -> Data {
        if version == .v4 {
            if v4OuterStream { throw e2eeDecryptionFailed() }
            let body = try Self.decodeObject([UInt8](wire))
            let inner = try E2EEv4.decryptResponse(
                body, algo: key.algo, replyPublic: key.public, sharedSecret: v4Shared, requestNonce: v4Nonce, endpointPath: v4Endpoint)
            return Data(GoJSON.encode(.object(inner)))
        }
        let body = try Self.decodeObject([UInt8](wire))
        try E2EEv3.decryptChat(body, key: key, stream: false)
        return Data(GoJSON.encode(.object(body)))
    }

    /// Decrypts a streamed reply, retaining SSE controls.
    public func decryptSSE<Source: AsyncSequence>(_ source: sending Source) -> DecryptedSSEStream where Source.Element == Data {
        DecryptedSSEStream(pump: SSEPump(source: source, core: newSSECore()))
    }

    func newSSECore(maxRecordBytes: Int = SSEDecryptCore.defaultMaxRecordBytes) -> SSEDecryptCore {
        let parts = sseParts()
        return SSEDecryptCore(decrypt: parts.decrypt, finish: parts.finish, strictTail: version == .v4, maxRecordBytes: maxRecordBytes)
    }

    var isV4: Bool { version == .v4 }
    var expectsEventStream: Bool { v4OuterStream }

    func sseParts() -> (decrypt: ([UInt8]) throws -> [UInt8]?, finish: (() throws -> Void)?, streamID: (() -> String)?) {
        if version != .v4 {
            let key = self.key
            return ({ try Self.transformSSE($0, key: key) }, nil, nil)
        }
        let decryptor = E2EEv4.StreamDecryptor(key: key, shared: v4Shared, requestNonce: v4Nonce, endpoint: v4Endpoint, outerStream: v4OuterStream)
        return (decryptor.decrypt, decryptor.finish, { decryptor.streamID })
    }

    private static func transformSSE(_ record: [UInt8], key: E2EEKey) throws -> [UInt8] {
        let fields = SSE.fields(record)
        if fields.data.isEmpty || fields.data == SSE.done || fields.event == Array("error".utf8) { return record }
        let body = try decodeObject(fields.data)
        if !body.has("choices") { return record }
        try E2EEv3.decryptChat(body, key: key, stream: true)
        return SSE.replaceData(record, with: GoJSON.encode(.object(body)))
    }

    static let e2eeHeaders = ["X-Signing-Algo", "X-Client-Pub-Key", "X-Model-Pub-Key", "X-Encryption-Version", "X-Encrypt-All-Fields", "X-Key-Mode"]
    static let bodyHeaders = [
        "Content-Length", "Transfer-Encoding", "Trailer", "Content-MD5", "Digest", "Content-Digest", "Repr-Digest",
        "Content-Encoding", "ETag", "Last-Modified",
    ]

    private static func decodeObject(_ bytes: [UInt8]) throws -> JSONObject {
        guard let object = GoJSON.parseObject(bytes) else { throw failure(.apiInvalidResponse) }
        return object
    }

    private static func headers(_ original: HTTPHeaders, set: [(String, String)]) -> HTTPHeaders {
        var h = original
        for name in bodyHeaders + e2eeHeaders { h = h.without(name) }
        for (name, value) in set { h = h.with(name, value) }
        return h
    }

    private static func prepareV3(_ request: TransportRequest, key: E2EEModelKey, entropy: any Entropy) throws -> PreparedE2EEChatRequest {
        guard sameBytes(request.method, "POST"), let b = request.body else { throw failure(.apiInvalidInput) }
        let body = try decodeObject([UInt8](b))
        guard let model = body["model"]?.stringOrNil, !model.isEmpty else { throw failure(.apiInvalidInput) }
        let clientKey = try E2EEKey.generate(key.signingAlgorithm, entropy: entropy)
        let aad = try E2EEv3.requestAAD(key.signingAlgorithm, replyPublic: clientKey.public)
        try E2EEv3.encryptChat(body, key: key, aad: aad, entropy: entropy)
        var prepared = request
        prepared.body = Data(GoJSON.encode(.object(body)))
        prepared.headers = headers(
            request.headers,
            set: [
                ("Content-Type", "application/json"),
                ("X-Signing-Algo", key.signingAlgorithm.rawValue),
                ("X-Client-Pub-Key", clientKey.public),
                ("X-Model-Pub-Key", key.publicKey),
                ("X-Encrypt-All-Fields", "true"),
                (noAliasingHeader, "true"),
                ("X-Encryption-Version", "3"),
            ])
        return PreparedE2EEChatRequest(
            request: prepared, key: clientKey, version: .v3, v4Nonce: [UInt8](repeating: 0, count: 16), v4Shared: [], v4Endpoint: "", v4OuterStream: false)
    }

    private static func prepareV4(
        _ request: TransportRequest, modelKey: E2EEModelKey, endpointPath: String, keyMode: String?, clock: any SDKClock, entropy: any Entropy
    ) throws -> PreparedE2EEChatRequest {
        var key = modelKey
        let mode = keyMode ?? ""
        if !mode.isEmpty && !sameBytes(mode, "ephemeral") { throw failure(.apiInvalidInput) }
        guard sameBytes(request.method, "POST"), let b = request.body else { throw failure(.apiInvalidInput) }
        let endpoint = try E2EEv4.resolveEndpointPath(endpointPath.isEmpty ? urlPath(request.url) : endpointPath)
        if !mode.isEmpty {
            if !sameBytes(endpoint, "/v1/chat/completions") { throw failure(.apiInvalidInput) }
            var canonical = try E2EECipher.canonicalReplyKey(key.signingAlgorithm, key.publicKey).key
            if key.signingAlgorithm == .ecdsa { canonical.removeFirst() }
            key = E2EEModelKey(signingAlgorithm: key.signingAlgorithm, publicKey: Hex.encode(canonical))
        }
        let inner = [UInt8](b)
        let body = try decodeObject(inner)
        guard let outerModel = body["model"]?.stringOrNil, !outerModel.unicodeScalars.allSatisfy({ Utf8.isGoSpace($0.value) }) else {
            throw failure(.apiInvalidInput)
        }
        let supportsStream = E2EEv4.supportsStream(endpoint)
        var outerStream = false
        if supportsStream, let rawStream = body.nonNull("stream") {
            guard case .bool(let flag) = rawStream else { throw failure(.apiInvalidInput) }
            outerStream = flag
        }
        let clientKey = try E2EEKey.generate(key.signingAlgorithm, entropy: entropy)
        let nonce = entropy.bytes(16)
        let aad = try E2EEv4.requestAAD(key.signingAlgorithm, replyPublic: clientKey.public, endpointPath: endpoint, outerModel: outerModel, outerStream: outerStream)
        // An unusable clock is an invalid input, not a trap.
        guard let unixSeconds = Int64(whole: clock.now().timeIntervalSince1970.rounded(.down)) else { throw failure(.apiInvalidInput) }
        let seconds = UInt64(bitPattern: unixSeconds)
        let frame = try E2EEv4.encodeRequestFrame(clientUnixSeconds: seconds, requestNonce: nonce, innerJSON: inner)
        let sealed = try E2EECipher.encrypt(frame, key: key, aad: aad, entropy: entropy)
        let outer = JSONObject()
        outer["model"] = .string(outerModel)
        outer["encrypted_request"] = .string(sealed.hex)
        if supportsStream { outer["stream"] = .bool(outerStream) }
        var set = [
            ("Content-Type", "application/json"),
            ("X-Signing-Algo", key.signingAlgorithm.rawValue),
            ("X-Client-Pub-Key", clientKey.public),
            ("X-Model-Pub-Key", key.publicKey),
            (noAliasingHeader, "true"),
            ("X-Encryption-Version", "4"),
        ]
        if !mode.isEmpty { set.append(("X-Key-Mode", mode)) }
        var prepared = request
        prepared.body = Data(GoJSON.encode(.object(outer)))
        prepared.headers = headers(request.headers, set: set)
        return PreparedE2EEChatRequest(
            request: prepared, key: clientKey, version: .v4, v4Nonce: nonce, v4Shared: sealed.sharedSecret, v4Endpoint: endpoint, v4OuterStream: outerStream)
    }

    private static func urlPath(_ url: URL) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw failure(.apiInvalidInput) }
        return components.path
    }
}

extension PreparedE2EEChatRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PreparedE2EEChatRequest(v\(version.rawValue), \(key.algo.rawValue))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

public struct DecryptedSSEStream: AsyncSequence, Sendable {
    public typealias Element = Data

    fileprivate let pump: SSEPump

    public struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate let pump: SSEPump

        public mutating func next() async throws -> Data? {
            try Task.checkCancellation()
            return try await pump.next()
        }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(pump: pump) }
}

struct ReadyRecords {
    private var records: [[UInt8]] = []
    private var at = 0
    private(set) var touches = 0

    mutating func load(_ records: [[UInt8]]) {
        self.records = records
        at = 0
        touches += records.count
    }

    mutating func next() -> [UInt8]? {
        guard at < records.count else { return nil }
        at += 1
        touches += 1
        return records[at - 1]
    }
}

fileprivate final class SSEPump: @unchecked Sendable {
    private let nextChunk: () async throws -> Data?
    private let core: SSEDecryptCore
    private var ready = ReadyRecords()
    private var ended = false
    private var failure: (any Error)?
    private let reading = Mutex(false)

    init<Source: AsyncSequence>(source: sending Source, core: SSEDecryptCore) where Source.Element == Data {
        var iterator = source.makeAsyncIterator()
        self.nextChunk = { try await iterator.next() }
        self.core = core
    }

    func next() async throws -> Data? {
        let entered = reading.withLock { inside -> Bool in
            if inside { return false }
            inside = true
            return true
        }
        guard entered else { throw NearAIError(.apiInvalidInput, details: ["reason": "concurrent_iteration"]) }
        defer { reading.withLock { $0 = false } }
        return try await nextRecord()
    }

    private func nextRecord() async throws -> Data? {
        while true {
            if let record = ready.next() { return Data(record) }
            if ended {
                // Deliver complete records before reporting the defect.
                try core.throwIfFailed()
                return nil
            }
            // After a failure the source may answer "end". Never take that for a complete stream.
            if let failure { throw failure }
            let chunk: Data?
            do {
                chunk = try await nextChunk()
                // A cancelled source ends without an error. That is not the end of the stream.
                if chunk == nil { try Task.checkCancellation() }
            } catch {
                failure = error
                throw error
            }
            ready.load([])
            if let chunk {
                ready.load(try core.feed([UInt8](chunk)))
            } else {
                ended = true
                ready.load(try core.end())
            }
        }
    }
}
