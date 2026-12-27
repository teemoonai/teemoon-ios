import Foundation

/// Every request goes through this. A custom transport is part of the trust boundary: it must verify TLS, follow no redirect and
/// enforce the pin.
public protocol HTTPTransport: Sendable {
    func send(_ request: TransportRequest) async throws -> TransportResponse
    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse
}

public enum RequestPurpose: String, Sendable, CaseIterable {
    case attestation, signature, inference, ohttpRelay, intelPCS, amdKDS, nvidiaNRAS, goldenMeasurements
    case provenance
}

public struct HTTPHeaders: Sendable, Equatable, Sequence, ExpressibleByDictionaryLiteral {
    public struct Field: Sendable, Equatable {
        public let name: String
        public let value: String
        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public private(set) var fields: [Field]

    public init(_ fields: [(String, String)] = []) {
        self.fields = fields.map { Field(name: $0.0, value: $0.1) }
    }

    public init(dictionaryLiteral elements: (String, String)...) {
        self.init(elements)
    }

    public subscript(name: String) -> String? {
        fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func values(_ name: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    public func with(_ name: String, _ value: String) -> HTTPHeaders {
        var copy = without(name)
        copy.fields.append(Field(name: name, value: value))
        return copy
    }

    public func adding(_ name: String, _ value: String) -> HTTPHeaders {
        var copy = self
        copy.fields.append(Field(name: name, value: value))
        return copy
    }

    public func without(_ name: String) -> HTTPHeaders {
        var copy = self
        copy.fields.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return copy
    }

    public var count: Int { fields.count }

    public func makeIterator() -> IndexingIterator<[Field]> { fields.makeIterator() }
}

public struct TransportRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: HTTPHeaders
    public var body: Data?
    public var timeout: Duration
    /// Reading stops past this with `api.body_too_large`.
    public var maxResponseBytes: Int
    /// SHA-256 of the SubjectPublicKeyInfo that the server's certificate must carry.
    public var pinnedSPKISHA256: Data?
    public var purpose: RequestPurpose

    public init(
        method: String, url: URL, headers: HTTPHeaders = [:], body: Data? = nil, timeout: Duration = .seconds(30),
        maxResponseBytes: Int = 16 << 20, pinnedSPKISHA256: Data? = nil, purpose: RequestPurpose
    ) throws {
        guard maxResponseBytes >= 0 else { throw NearAIError.detail(.apiInvalidInput, "field", "maxResponseBytes") }
        guard pinnedSPKISHA256 == nil || pinnedSPKISHA256?.count == 32 else {
            throw NearAIError.detail(.apiInvalidInput, "field", "pinnedSPKISHA256")
        }
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.maxResponseBytes = maxResponseBytes
        self.pinnedSPKISHA256 = pinnedSPKISHA256
        self.purpose = purpose
    }

    var isHTTPS: Bool { url.scheme?.lowercased() == "https" }
}

public struct TransportResponse: Sendable {
    public var status: Int
    public var headers: HTTPHeaders
    public var body: Data
    /// The key observed on this connection. Never copy the pin here.
    public var peerSPKISHA256: Data?

    public init(status: Int, headers: HTTPHeaders = [:], body: Data = Data(), peerSPKISHA256: Data? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.peerSPKISHA256 = peerSPKISHA256
    }
}

public typealias HTTPBodyStream = AsyncThrowingStream<Data, any Error>

/// Close it when its body is not read to the end.
public struct TransportStreamingResponse: Sendable {
    public var status: Int
    public var headers: HTTPHeaders
    public var body: HTTPBodyStream
    public var peerSPKISHA256: Data?
    private let onClose: @Sendable () -> Void

    public init(status: Int, headers: HTTPHeaders, body: HTTPBodyStream, peerSPKISHA256: Data?, onClose: @escaping @Sendable () -> Void = {}) {
        self.status = status
        self.headers = headers
        self.body = body
        self.peerSPKISHA256 = peerSPKISHA256
        self.onClose = onClose
    }

    public func close() { onClose() }
}
