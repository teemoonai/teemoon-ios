// Ported from nearai/inference-sdk go/ohttp.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

func ohttpDecryptionFailed(_ cause: (any Error)? = nil) -> NearAIError { NearAIError(.ohttpDecryptionFailed, cause: cause) }

protocol ChunkSource: AnyObject {
    func next() async throws -> [UInt8]?
}

enum BinaryHTTP {
    static let chunkSize = 16384
    static let maxMessageBytes: UInt64 = 1 << 30
    static let maxFieldSectionBytes = 1 << 20
    static let maxInformationalResponses = 32

    static func varint(_ v: UInt64) -> [UInt8] {
        precondition(v < (1 << 62), "varint range")
        if v < (1 << 6) { return [UInt8(v)] }
        if v < (1 << 14) { return [UInt8(v >> 8) | 0x40, UInt8(v & 255)] }
        if v < (1 << 30) { return [UInt8(v >> 24) | 0x80, UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
        return (0..<8).map { i in UInt8((v >> (8 * UInt64(7 - i))) & 255) | (i == 0 ? 0xc0 : 0) }
    }

    private static func vector(_ b: [UInt8]) -> [UInt8] { varint(UInt64(b.count)) + b }

    private static let hop: Set<String> = ["connection", "proxy-connection", "keep-alive", "transfer-encoding", "upgrade", "te", "trailer"]

    static func lower(_ s: String) -> String {
        String(decoding: s.utf8.map { $0 >= 0x41 && $0 <= 0x5a ? $0 + 32 : $0 }, as: UTF8.self)
    }

    static func hopHeaders(_ headers: HTTPHeaders) -> Set<String> {
        var skip = hop
        for field in headers where sameBytes(lower(field.name), "connection") {
            for token in field.value.utf8.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false) {
                skip.insert(lower(Utf8.trimGoSpace(String(decoding: token, as: UTF8.self))))
            }
        }
        return skip
    }

    struct RequestMessage {
        let head: [UInt8]
        let body: Data
        let tail: [UInt8]

        var count: Int { head.count + body.count + tail.count }

        func copy(from offset: Int, into buffer: inout [UInt8]) {
            let length = buffer.count
            precondition(offset >= 0 && offset + length <= count, "Binary HTTP message range")
            buffer.withUnsafeMutableBytes { out in
                var written = 0
                var start = 0
                func part(_ size: Int, _ copy: (_ from: Int, _ count: Int, _ to: UnsafeMutableRawBufferPointer) -> Void) {
                    let from = max(offset + written, start)
                    let to = min(offset + length, start + size)
                    if from < to {
                        copy(from - start, to - from, UnsafeMutableRawBufferPointer(rebasing: out[written..<(written + to - from)]))
                        written += to - from
                    }
                    start += size
                }
                part(head.count) { from, n, to in head.withUnsafeBytes { to.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[from..<(from + n)])) } }
                part(body.count) { from, n, to in body.copyBytes(to: to, from: (body.startIndex + from)..<(body.startIndex + from + n)) }
                part(tail.count) { from, n, to in tail.withUnsafeBytes { to.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[from..<(from + n)])) } }
            }
        }

        var bytes: [UInt8] {
            var out = [UInt8](repeating: 0, count: count)
            copy(from: 0, into: &out)
            return out
        }
    }

    static func encodeRequest(method: String, scheme: String, authority: String, requestURI: String, headers: HTTPHeaders, body: Data) throws -> RequestMessage {
        let skip = hopHeaders(headers)
        var fields: [UInt8] = []
        for field in headers {
            let n = lower(field.name)
            if sameBytes(n, "host") || skip.contains(n) { continue }
            fields += vector(Array(n.utf8)) + vector(Array(field.value.utf8))
        }
        var head: [UInt8] = [0]
        for v in [method, scheme, authority, requestURI] { head += vector(Array(v.utf8)) }
        head += vector(fields)
        head += varint(UInt64(body.count))
        let unpadded = UInt64(head.count) + UInt64(body.count) + 1
        let padding = (UInt64(chunkSize) - unpadded % UInt64(chunkSize)) % UInt64(chunkSize)
        if unpadded + padding > maxMessageBytes { throw NearAIError(.ohttpEncryptionFailed) }
        return RequestMessage(head: head, body: body, tail: [UInt8](repeating: 0, count: 1 + Int(padding)))
    }

    private static let tokenChars = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyz".utf8)

    static func validFieldName(_ name: [UInt8]) -> Bool {
        name.allSatisfy { tokenChars.contains($0 >= 0x41 && $0 <= 0x5a ? $0 + 32 : $0) }
    }

    static func validFieldValue(_ value: [UInt8]) -> Bool { !value.contains { $0 == 0 || $0 == 0x0d || $0 == 0x0a } }

    static func contentLength(_ headers: HTTPHeaders, method: String, status: Int) throws -> Int64 {
        var length: Int64 = -1
        for value in headers.values("Content-Length") {
            for part in value.utf8.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false) {
                let s = Utf8.trimGoSpace(String(decoding: part, as: UTF8.self))
                if s.isEmpty || s.utf8.contains(where: { $0 < 0x30 || $0 > 0x39 }) { throw ohttpDecryptionFailed() }
                guard let n = Int64(s) else { throw ohttpDecryptionFailed() }
                if length >= 0 && n != length { throw ohttpDecryptionFailed() }
                length = n
            }
        }
        if (length >= 0 && (status < 200 || status == 204)) || (status == 205 && length > 0) { throw ohttpDecryptionFailed() }
        if sameBytes(method, "HEAD") || status == 204 || status == 205 || status == 304 { return 0 }
        return length
    }
}

final class OuterReader {
    private let source: any ChunkSource
    private var buffer: [UInt8] = []
    private var at = 0
    private var ended = false

    init(_ source: any ChunkSource) { self.source = source }

    private func fill() async throws -> Bool {
        while at >= buffer.count {
            if ended { return false }
            guard let next = try await source.next() else {
                ended = true
                return false
            }
            buffer = next
            at = 0
        }
        return true
    }

    func readByte() async throws -> UInt8? {
        guard try await fill() else { return nil }
        at += 1
        return buffer[at - 1]
    }

    func readExact(_ count: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        while out.count < count {
            guard try await fill() else { throw ohttpDecryptionFailed() }
            let take = min(count - out.count, buffer.count - at)
            out += buffer[at..<(at + take)]
            at += take
        }
        return out
    }

    func readRest(limit: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        while try await fill() {
            if out.count + (buffer.count - at) > limit { throw ohttpDecryptionFailed() }
            out += buffer[at...]
            at = buffer.count
        }
        return out
    }
}

final class OHTTPChunkReader {
    static let finalAAD = Array("final".utf8)

    private let outer: OuterReader
    private let aead: any AEAD
    private let nonce: [UInt8]
    private var counter: UInt64 = 0
    private var total: UInt64 = 0
    private var final = false

    init(outer: OuterReader, aead: any AEAD, nonce: [UInt8]) {
        self.outer = outer
        self.aead = aead
        self.nonce = nonce
    }

    func next() async throws -> [UInt8]? {
        if final { return nil }
        let size = try await readVarint()
        if counter >= (1 << 32) || size > UInt64(BinaryHTTP.chunkSize + aeadTagSize) { throw ohttpDecryptionFailed() }
        final = size == 0
        let encrypted = final ? try await outer.readRest(limit: BinaryHTTP.chunkSize + aeadTagSize) : try await outer.readExact(Int(size))
        if encrypted.count < aeadTagSize || (!final && encrypted.count == aeadTagSize) { throw ohttpDecryptionFailed() }
        var n = nonce
        for i in 0..<8 { n[n.count - 1 - i] ^= UInt8(truncatingIfNeeded: counter >> (8 * UInt64(i))) }
        guard let plain = aead.open(nonce: n, ciphertext: encrypted, aad: final ? Self.finalAAD : nil) else { throw ohttpDecryptionFailed() }
        counter += 1
        total += UInt64(plain.count)
        if total > BinaryHTTP.maxMessageBytes { throw ohttpDecryptionFailed() }
        return plain
    }

    private func readVarint() async throws -> UInt64 {
        guard let first = try await outer.readByte() else { throw ohttpDecryptionFailed() }
        var v = UInt64(first & 63)
        for _ in 1..<(1 << Int(first >> 6)) {
            guard let b = try await outer.readByte() else { throw ohttpDecryptionFailed() }
            v = v << 8 | UInt64(b)
        }
        return v
    }
}

final class PlainReader {
    private let chunks: OHTTPChunkReader
    private var buffer: [UInt8] = []
    private var at = 0

    init(_ chunks: OHTTPChunkReader) { self.chunks = chunks }

    private func fill() async throws -> Bool {
        while at >= buffer.count {
            guard let next = try await chunks.next() else { return false }
            buffer = next
            at = 0
        }
        return true
    }

    func readByte() async throws -> UInt8? {
        guard try await fill() else { return nil }
        at += 1
        return buffer[at - 1]
    }

    func readVarint(endIsZero: Bool) async throws -> UInt64 {
        guard let first = try await readByte() else {
            if endIsZero { return 0 }
            throw ohttpDecryptionFailed()
        }
        var v = UInt64(first & 63)
        for _ in 1..<(1 << Int(first >> 6)) {
            guard let b = try await readByte() else { throw ohttpDecryptionFailed() }
            v = v << 8 | UInt64(b)
        }
        return v
    }

    func readExact(_ count: UInt64, limit: Int) async throws -> [UInt8] {
        if count > UInt64(limit) { throw ohttpDecryptionFailed() }
        var out: [UInt8] = []
        out.reserveCapacity(Int(count))
        while out.count < Int(count) {
            guard try await fill() else { throw ohttpDecryptionFailed() }
            let take = min(Int(count) - out.count, buffer.count - at)
            out += buffer[at..<(at + take)]
            at += take
        }
        return out
    }

    func readSome(max: UInt64) async throws -> [UInt8] {
        guard try await fill() else { throw ohttpDecryptionFailed() }
        let take = Int(min(max, UInt64(buffer.count - at)))
        at += take
        return Array(buffer[(at - take)..<at])
    }
}

private struct SectionReader {
    let b: [UInt8]
    var at = 0
    var exhausted: Bool { at >= b.count }

    mutating func varint() throws -> UInt64 {
        guard at < b.count else { throw ohttpDecryptionFailed() }
        let first = b[at]
        at += 1
        var v = UInt64(first & 63)
        for _ in 1..<(1 << Int(first >> 6)) {
            guard at < b.count else { throw ohttpDecryptionFailed() }
            v = v << 8 | UInt64(b[at])
            at += 1
        }
        return v
    }

    mutating func exact(_ count: UInt64) throws -> [UInt8] {
        guard count <= UInt64(b.count - at) else { throw ohttpDecryptionFailed() }
        at += Int(count)
        return Array(b[(at - Int(count))..<at])
    }
}

/// Reads a Binary HTTP response from the decrypted stream.
final class BHTTPResponseReader {
    struct Head {
        let status: Int
        let headers: HTTPHeaders
        let contentLength: Int64
        let empty: Bool
    }

    private let plain: PlainReader
    private let method: String
    private var known = false
    private var remaining: UInt64 = 0
    private var received: Int64 = 0
    private var expected: Int64 = -1
    private var done = false

    init(plain: PlainReader, method: String) {
        self.plain = plain
        self.method = method
    }

    func readHead() async throws -> Head {
        let framing = try await plain.readVarint(endIsZero: false)
        if framing != 1 && framing != 3 { throw ohttpDecryptionFailed() }
        known = framing == 1
        var informational = 0
        var status: UInt64
        var headers: HTTPHeaders
        while true {
            status = try await plain.readVarint(endIsZero: false)
            if status < 100 || status > 599 { throw ohttpDecryptionFailed() }
            if status < 200 {
                informational += 1
                if informational > BinaryHTTP.maxInformationalResponses { throw ohttpDecryptionFailed() }
            }
            headers = try await readFields()
            expected = try BinaryHTTP.contentLength(headers, method: method, status: Int(status))
            if status >= 200 { break }
        }
        let size = try await plain.readVarint(endIsZero: true)
        if size > BinaryHTTP.maxMessageBytes || (expected == 0 && size != 0) { throw ohttpDecryptionFailed() }
        remaining = size
        if size == 0 {
            // Callers need not read empty bodies, so authenticate the final frame now.
            try await finish()
            return Head(status: Int(status), headers: headers, contentLength: 0, empty: true)
        }
        return Head(status: Int(status), headers: headers, contentLength: expected, empty: false)
    }

    private func readFields() async throws -> HTTPHeaders {
        var fields: [(String, String)] = []
        var total = 0
        func add(_ name: [UInt8], _ value: [UInt8]) throws {
            total += name.count + value.count
            if total > BinaryHTTP.maxFieldSectionBytes { throw ohttpDecryptionFailed() }
            if !BinaryHTTP.validFieldName(name) || !BinaryHTTP.validFieldValue(value) { throw ohttpDecryptionFailed() }
            let text = Utf8.decode(value) ?? String(String.UnicodeScalarView(value.map { Unicode.Scalar($0) }))
            fields.append((String(decoding: name, as: UTF8.self), text))
        }
        if known {
            let size = try await plain.readVarint(endIsZero: true)
            var section = SectionReader(b: try await plain.readExact(size, limit: BinaryHTTP.maxFieldSectionBytes))
            while !section.exhausted {
                let nameSize = try section.varint()
                if nameSize == 0 { throw ohttpDecryptionFailed() }
                let name = try section.exact(nameSize)
                try add(name, try section.exact(try section.varint()))
            }
        } else {
            while true {
                let nameSize = try await plain.readVarint(endIsZero: fields.isEmpty)
                if nameSize == 0 { break }
                let name = try await plain.readExact(nameSize, limit: BinaryHTTP.maxFieldSectionBytes)
                let valueSize = try await plain.readVarint(endIsZero: false)
                try add(name, try await plain.readExact(valueSize, limit: BinaryHTTP.maxFieldSectionBytes))
            }
        }
        return HTTPHeaders(fields)
    }

    func nextBody() async throws -> [UInt8]? {
        if done { return nil }
        if remaining == 0 {
            if known {
                try await finish()
                return nil
            }
            let size = try await plain.readVarint(endIsZero: false)
            if size == 0 {
                try await finish()
                return nil
            }
            if size > BinaryHTTP.maxMessageBytes { throw ohttpDecryptionFailed() }
            remaining = size
        }
        let piece = try await plain.readSome(max: remaining)
        remaining -= UInt64(piece.count)
        received += Int64(piece.count)
        if expected >= 0 && received > expected { throw ohttpDecryptionFailed() }
        if (known && remaining == 0) || (expected >= 0 && received == expected) {
            if !known {
                if remaining != 0 { throw ohttpDecryptionFailed() }
                if try await plain.readVarint(endIsZero: false) != 0 { throw ohttpDecryptionFailed() }
            }
            // Do not report the final bytes before the end has authenticated.
            try await finish()
        }
        return piece
    }

    private func finish() async throws {
        done = true
        if expected >= 0 && received != expected { throw ohttpDecryptionFailed() }
        _ = try await readFields()
        while let b = try await plain.readByte() {
            if b != 0 { throw ohttpDecryptionFailed() }
        }
    }
}
