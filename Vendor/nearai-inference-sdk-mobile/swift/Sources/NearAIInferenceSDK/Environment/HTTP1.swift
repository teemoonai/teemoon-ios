import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// HTTP/1.1 framing for one pinned request on its own connection.
enum HTTP1 {
    struct Head: Sendable, Equatable {
        let status: Int
        let headers: HTTPHeaders
    }

    enum Event: Sendable, Equatable {
        case head(Head)
        case body(Data)
        case end
    }

    static let framingHeaders: Set<String> = ["host", "content-length", "transfer-encoding", "connection"]

    static func requestBytes(_ request: TransportRequest, fixedHeaders: [(String, String)]) throws -> Data {
        guard isToken(request.method) else { throw NearAIError.detail(.apiInvalidInput, "field", "method") }
        guard let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false),
            var host = components.host, !host.isEmpty
        else {
            throw NearAIError.detail(.apiInvalidInput, "field", "url")
        }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        // A control byte or a non-ASCII host must not reach the request head.
        guard isVisibleASCII(host) else { throw NearAIError.detail(.apiInvalidInput, "field", "url") }
        if host.contains(":") { host = "[\(host)]" }
        let defaultPort = request.url.scheme?.lowercased() == "http" ? 80 : 443
        if let port = components.port, port != defaultPort { host += ":\(port)" }
        var target = components.percentEncodedPath
        if target.isEmpty { target = "/" }
        if let query = components.percentEncodedQuery { target += "?" + query }
        guard isVisibleASCII(target) else { throw NearAIError.detail(.apiInvalidInput, "field", "url") }

        var lines = ["\(request.method) \(target) HTTP/1.1", "Host: \(host)"]
        for field in request.headers {
            guard isToken(field.name), field.value.unicodeScalars.allSatisfy({ $0 != "\r" && $0 != "\n" && $0 != "\0" }) else {
                throw NearAIError.detail(.apiInvalidInput, "field", "headers")
            }
            if framingHeaders.contains(field.name.lowercased()) { continue }
            lines.append("\(field.name): \(field.value)")
        }
        for (name, value) in fixedHeaders where request.headers[name] == nil {
            lines.append("\(name): \(value)")
        }
        if let body = request.body {
            lines.append("Content-Length: \(body.count)")
        } else if ["POST", "PUT", "PATCH"].contains(request.method.uppercased()) {
            lines.append("Content-Length: 0")
        }
        lines.append("Connection: close")
        var bytes = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body = request.body { bytes.append(body) }
        return bytes
    }

    static func isVisibleASCII(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7f }
    }

    static func isToken(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { c in
            switch c {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
            default: Array("!#$%&'*+-.^_`|~".utf8).contains(c)
            }
        }
    }

    struct ResponseParser {
        static let maxHeadBytes = 64 * 1024
        static let maxLineBytes = 8 * 1024
        static let maxInterimResponses = 8

        private enum State {
            case head
            case fixed(remaining: Int)
            case chunkSize
            case chunkData(remaining: Int)
            case chunkDataEnd
            case trailers(bytes: Int)
            case done
        }

        private let isHead: Bool
        private let limit: Int
        private var state = State.head
        private var buffer: [UInt8] = []
        private var start = 0
        private var searched = 0
        private var bodyBytes = 0
        private var interim = 0
        private var pendingBody = Data()
        private(set) var scannedBytes = 0

        init(method: String, limit: Int) {
            self.isHead = method.uppercased() == "HEAD"
            self.limit = limit
        }

        var isComplete: Bool {
            if case .done = state { return true }
            return false
        }

        static func malformed() -> URLError { URLError(.badServerResponse) }
        static func truncated() -> URLError { URLError(.networkConnectionLost) }
        static func closeDelimited() -> NearAIError { NearAIError(.apiTransportFailed, details: ["reason": "close_delimited_body"]) }

        mutating func feed<D: DataProtocol>(_ data: D) throws -> [Event] {
            if isComplete { return [] }
            buffer.append(contentsOf: data)
            var events: [Event] = []
            while try step(&events) {}
            flushBody(&events)
            if start > 0 {
                buffer.removeFirst(start)
                searched -= start
                start = 0
            }
            return events
        }

        mutating func finish() throws -> [Event] {
            if isComplete { return [] }
            throw Self.truncated()
        }

        private var available: Int { buffer.count - start }

        private mutating func consume(_ n: Int) {
            start += n
            if searched < start { searched = start }
        }

        private mutating func step(_ events: inout [Event]) throws -> Bool {
            switch state {
            case .done:
                return false
            case .head:
                guard let end = try search(head: true) else {
                    if searched - start > Self.maxHeadBytes { throw Self.malformed() }
                    return false
                }
                guard end - start <= Self.maxHeadBytes else { throw Self.malformed() }
                let head = try parseHead(buffer[start..<end])
                consume(end - start + 4)
                if (100..<200).contains(head.status) {
                    if head.status == 101 { throw Self.malformed() }
                    interim += 1
                    if interim > Self.maxInterimResponses { throw Self.malformed() }
                    return true
                }
                try startBody(head, &events)
                return true
            case .fixed(let remaining):
                guard available > 0 else { return false }
                let n = min(remaining, available)
                try emit(n)
                if remaining - n == 0 {
                    finishBody(&events)
                } else {
                    state = .fixed(remaining: remaining - n)
                }
                return true
            case .chunkSize:
                guard let line = try takeLine() else { return false }
                let sizeText = line.prefix { $0 != UInt8(ascii: ";") }.drop { $0 == 0x20 || $0 == 0x09 }
                let digits = sizeText.prefix { $0 != 0x20 && $0 != 0x09 }
                guard sizeText.dropFirst(digits.count).allSatisfy({ $0 == 0x20 || $0 == 0x09 }), !digits.isEmpty, digits.count <= 15 else {
                    throw Self.malformed()
                }
                var size = 0
                for c in digits {
                    let value: Int
                    switch c {
                    case UInt8(ascii: "0")...UInt8(ascii: "9"): value = Int(c - UInt8(ascii: "0"))
                    case UInt8(ascii: "a")...UInt8(ascii: "f"): value = Int(c - UInt8(ascii: "a")) + 10
                    case UInt8(ascii: "A")...UInt8(ascii: "F"): value = Int(c - UInt8(ascii: "A")) + 10
                    default: throw Self.malformed()
                    }
                    size = size << 4 | value
                }
                state = size == 0 ? .trailers(bytes: 0) : .chunkData(remaining: size)
                return true
            case .chunkData(let remaining):
                guard available > 0 else { return false }
                let n = min(remaining, available)
                try emit(n)
                state = remaining - n == 0 ? .chunkDataEnd : .chunkData(remaining: remaining - n)
                return true
            case .chunkDataEnd:
                guard available >= 2 else { return false }
                guard buffer[start] == 13, buffer[start + 1] == 10 else { throw Self.malformed() }
                consume(2)
                state = .chunkSize
                return true
            case .trailers(let bytes):
                guard let line = try takeLine() else { return false }
                if line.isEmpty {
                    finishBody(&events)
                } else {
                    guard bytes + line.count <= Self.maxHeadBytes, line.allSatisfy({ $0 == 0x09 || ($0 >= 0x20 && $0 != 0x7f) }) else {
                        throw Self.malformed()
                    }
                    state = .trailers(bytes: bytes + line.count)
                }
                return true
            }
        }

        private mutating func startBody(_ head: Head, _ events: inout [Event]) throws {
            events.append(.head(head))
            if isHead || head.status == 204 || head.status == 304 {
                finishBody(&events)
                return
            }
            let transferEncodings = head.headers.values("Transfer-Encoding")
            let contentLengths = head.headers.values("Content-Length")
            if !transferEncodings.isEmpty {
                // Two framings at once are how messages are smuggled (RFC 9112, section 6.3).
                guard contentLengths.isEmpty else { throw Self.malformed() }
                let codings = transferEncodings
                    .flatMap { $0.split(separator: ",") }
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    .filter { !$0.isEmpty }
                guard codings == ["chunked"] else { throw Self.malformed() }
                state = .chunkSize
                return
            }
            let lengths = contentLengths
                .flatMap { $0.split(separator: ",", omittingEmptySubsequences: false) }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard !lengths.isEmpty else {
                // A body framed only by the close could be cut short unnoticed.
                throw Self.closeDelimited()
            }
            guard lengths.allSatisfy({ !$0.isEmpty && $0.count <= 18 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
                Set(lengths).count == 1, let length = Int(lengths[0])
            else {
                throw Self.malformed()
            }
            if length == 0 {
                finishBody(&events)
            } else {
                state = .fixed(remaining: length)
            }
        }

        private mutating func flushBody(_ events: inout [Event]) {
            guard !pendingBody.isEmpty else { return }
            events.append(.body(pendingBody))
            pendingBody = Data()
        }

        private mutating func finishBody(_ events: inout [Event]) {
            flushBody(&events)
            state = .done
            buffer.removeAll()
            start = 0
            searched = 0
            events.append(.end)
        }

        private mutating func emit(_ n: Int) throws {
            bodyBytes += n
            if bodyBytes > limit { throw NearAIError(.apiBodyTooLarge, details: ["limit": .int(limit)]) }
            pendingBody.append(contentsOf: buffer[start..<start + n])
            consume(n)
        }

        private mutating func takeLine() throws -> ArraySlice<UInt8>? {
            guard let end = try search(head: false) else {
                if searched - start > Self.maxLineBytes { throw Self.malformed() }
                return nil
            }
            guard end - start <= Self.maxLineBytes else { throw Self.malformed() }
            let line = buffer[start..<end]
            consume(end - start + 2)
            return line
        }

        private mutating func search(head: Bool) throws -> Int? {
            var i = searched
            defer { searched = i }
            while i < buffer.count {
                scannedBytes += 1
                if buffer[i] == 10 {
                    guard i > start, buffer[i - 1] == 13 else { throw Self.malformed() }
                    if !head {
                        i += 1
                        return i - 2
                    }
                    if i - start >= 3, buffer[i - 2] == 10, buffer[i - 3] == 13 {
                        i += 1
                        return i - 4
                    }
                }
                i += 1
            }
            return nil
        }

        private func parseHead(_ bytes: ArraySlice<UInt8>) throws -> Head {
            var previous: UInt8 = 0
            for (offset, c) in zip(bytes.indices, bytes) {
                switch c {
                case 13:
                    guard offset + 1 < bytes.endIndex, bytes[offset + 1] == 10 else { throw Self.malformed() }
                case 10:
                    guard previous == 13 else { throw Self.malformed() }
                case 0x09, 0x20..<0x7f, 0x80...0xff:
                    break
                default:
                    throw Self.malformed()
                }
                previous = c
            }
            let text = String(decoding: bytes, as: UTF8.self)
            let lines = text.components(separatedBy: "\r\n")
            let statusLine = lines[0]
            let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2, parts[0] == "HTTP/1.1" || parts[0] == "HTTP/1.0", parts[1].count == 3,
                parts[1].allSatisfy({ $0.isASCII && $0.isNumber }), let status = Int(parts[1])
            else {
                throw Self.malformed()
            }
            var fields: [(String, String)] = []
            for line in lines.dropFirst() {
                // Refuse obsolete line folding (RFC 9112, section 5.2).
                guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("\t") else { throw Self.malformed() }
                let name = String(line[..<colon])
                guard HTTP1.isToken(name) else { throw Self.malformed() }
                fields.append((name, line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))))
            }
            return Head(status: status, headers: HTTPHeaders(fields))
        }
    }
}
