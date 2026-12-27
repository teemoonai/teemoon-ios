import Foundation
import NearAIInferenceSDK
import Synchronization

/// A key a conformance server presents, and its self-signed certificate.
public struct ConformanceKey: Sendable, Equatable {
    public let name: String
    public let spkiSHA256: Data
    public let certificateDER: Data
    public init(name: String, spkiSHA256: Data, certificateDER: Data = Data()) {
        self.name = name
        self.spkiSHA256 = spkiSHA256
        self.certificateDER = certificateDER
    }
}

public struct ConformanceRequest: Sendable {
    public let connection: Int
    public let method: String
    public let path: String
    public let headers: HTTPHeaders
    public init(connection: Int, method: String, path: String, headers: HTTPHeaders) {
        self.connection = connection
        self.method = method
        self.path = path
        self.headers = headers
    }
}

/// The bytes a connection received after decryption, partial requests included.
public struct ConformanceConnection: Sendable {
    public let index: Int
    public let spkiSHA256: Data?
    public let applicationBytes: Int
    public init(index: Int, spkiSHA256: Data?, applicationBytes: Int) {
        self.index = index
        self.spkiSHA256 = spkiSHA256
        self.applicationBytes = applicationBytes
    }
}

/// `head-then-hang` sends 512 body bytes because URLSession holds the head back until then.
public enum ConformanceHead {
    public static let headThenHang =
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nX-Content-Type-Options: nosniff\r\nContent-Length: 1000000\r\n\r\n"

    public static let headThenHangFirstChunk = ":" + String(repeating: " ", count: 510) + "\n"
}

public enum ConformanceBodies {
    public static let gzipOk = Data([
        0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xff, 0xcb, 0xcf, 0x06, 0x00, 0x47, 0xdd, 0xdc, 0x79, 0x02, 0x00, 0x00, 0x00,
    ])
}

public protocol ConformanceEndpoint: Sendable {
    func url(_ path: String) -> URL
    func connections() async -> Int
    func connectionRecords() async -> [ConformanceConnection]
    func requests() async -> [ConformanceRequest]
    func awaitHangClosed(seconds: Double) async -> Bool
    func close() async
}

extension ConformanceEndpoint {
    public func applicationBytes() async -> Int { await connectionRecords().reduce(0) { $0 + $1.applicationBytes } }
}

/// Starts an endpoint that can switch to a second key.
public protocol ConformanceServer: Sendable {
    var keyA: ConformanceKey { get }
    var keyB: ConformanceKey { get }
    var wrongName: ConformanceKey { get }
    func start(key: ConformanceKey?, nextKey: ConformanceKey?, keepSessionTicketsAcrossKeySwitch: Bool) async throws -> any ConformanceEndpoint
    func keySwitchProblems(_ endpoint: any ConformanceEndpoint) async -> [String]?
}

extension ConformanceServer {
    public func keySwitchProblems(_ endpoint: any ConformanceEndpoint) async -> [String]? { nil }
    public func start(key: ConformanceKey?) async throws -> any ConformanceEndpoint {
        try await start(key: key, nextKey: nil, keepSessionTicketsAcrossKeySwitch: false)
    }
    public func start(key: ConformanceKey?, nextKey: ConformanceKey?) async throws -> any ConformanceEndpoint {
        try await start(key: key, nextKey: nextKey, keepSessionTicketsAcrossKeySwitch: false)
    }
}

/// Runs a transport against a test server: pins, redirects, limits, cancellation and headers.
public enum TransportConformance {
    public struct Result: Sendable, CustomStringConvertible {
        public let name: String
        public let passed: Bool
        public let detail: String
        public var description: String { "\(name): \(passed ? "passed" : "FAILED") \(detail)" }
    }

    public static let cases: [String] = [
        "no_redirects",
        "no_redirects_with_body_or_key",
        "reports_peer",
        "pin_match",
        "pin_mismatch_writes_nothing",
        "pin_mismatch_writes_nothing_post",
        "pin_on_reused_connection",
        "pin_survives_reconnect_to_another_key",
        "pin_survives_reconnect_to_another_key_post",
        "pin_survives_session_resumption",
        "pin_on_plain_http_is_invalid_input",
        "normal_tls_verification",
        "hostname_verification",
        "bounded_reads",
        "no_replay_on_dead_reused_connection",
        "no_cookies",
        "accept_encoding_as_given",
        "content_encoding_describes_the_body",
        "no_headers_of_its_own",
        "cancellation_closes_connection",
    ]

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs all cases, or those named. A case that hangs fails after `caseTimeout`.
    public static func run(
        server: any ConformanceServer,
        only: [String]? = nil,
        caseTimeout: Duration = .seconds(30),
        transportFor: @escaping @Sendable ([ConformanceKey]) -> any HTTPTransport
    ) async -> [Result] {
        var results: [Result] = []
        for name in only ?? cases {
            do {
                try await withTimeout(caseTimeout) { try await runCase(name, server, transportFor) }
                results.append(Result(name: name, passed: true, detail: ""))
            } catch {
                results.append(Result(name: name, passed: false, detail: "\(error)"))
            }
        }
        return results
    }

    private final class Race: Sendable {
        private struct State {
            var waiter: CheckedContinuation<Void, any Error>?
            var work: Task<Void, Never>?
            var timer: Task<Void, Never>?
        }
        private let state: Mutex<State>

        init(_ waiter: CheckedContinuation<Void, any Error>) { state = Mutex(State(waiter: waiter)) }

        func finish(_ outcome: Swift.Result<Void, any Error>) {
            let (waiter, other) = state.withLock { s in
                defer { s.waiter = nil }
                return (s.waiter, s.waiter == nil ? [] : [s.work, s.timer])
            }
            waiter?.resume(with: outcome)
            for task in other { task?.cancel() }
        }

        func set(work: Task<Void, Never>, timer: Task<Void, Never>) {
            let over = state.withLock { s in
                (s.work, s.timer) = (work, timer)
                return s.waiter == nil
            }
            if over { work.cancel(); timer.cancel() }
        }
    }

    private static func withTimeout(_ timeout: Duration, _ body: @escaping @Sendable () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let race = Race(continuation)
            let work = Task {
                do { try await body(); race.finish(.success(())) } catch { race.finish(.failure(error)) }
            }
            let timer = Task {
                do { try await Task.sleep(for: timeout) } catch { return }
                race.finish(.failure(Failure(description: "timed out after \(timeout)")))
            }
            race.set(work: work, timer: timer)
        }
    }

    private static func get(_ url: URL, pin: Data? = nil, max: Int = 1 << 20, headers: HTTPHeaders = [:]) throws -> TransportRequest {
        try TransportRequest(method: "GET", url: url, headers: headers, timeout: .seconds(10), maxResponseBytes: max,
                        pinnedSPKISHA256: pin, purpose: .attestation)
    }

    private static func post(_ url: URL, pin: Data? = nil, headers: HTTPHeaders = ["Content-Type": "application/json"]) throws -> TransportRequest {
        try TransportRequest(method: "POST", url: url, headers: headers, body: Data("{}".utf8), timeout: .seconds(10),
                        pinnedSPKISHA256: pin, purpose: .inference)
    }

    public static func ownHeaderProblem(_ name: String, _ value: String) -> String? {
        switch name.lowercased() {
        case "host", "connection", "content-length":
            return nil
        case "priority":
            return nil
        case "user-agent":
            return !value.isEmpty && !value.contains(where: \.isNumber) && !value.contains("(") ? nil : "User-Agent: \(value)"
        case "accept":
            return value == "*/*" ? nil : "Accept: \(value)"
        case "accept-language":
            return value == "*" ? nil : "Accept-Language: \(value)"
        case "accept-encoding":
            return value == "identity" ? nil : "Accept-Encoding: \(value)"
        default:
            return "\(name): \(value)"
        }
    }

    public static func addedHeaders(_ seen: ConformanceRequest, given: HTTPHeaders) -> [String] {
        seen.headers.compactMap { field in
            let asGiven = given.values(field.name)
            if !asGiven.isEmpty { return asGiven.contains(field.value) ? nil : "\(field.name) changed to \(field.value)" }
            return ownHeaderProblem(field.name, field.value)
        }
    }

    private static func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Failure(description: message()) }
    }

    private static func expectCode(_ code: ErrorCode, _ block: () async throws -> Void) async throws {
        do {
            try await block()
        } catch let error as NearAIError {
            try expect(error.code == code, "expected \(code), got \(error.code)")
            return
        }
        throw Failure(description: "expected \(code), got success")
    }

    private static func fails(_ block: () async throws -> Void) async -> Bool {
        do {
            try await block()
            return false
        } catch {
            return true
        }
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    private static func runCase(
        _ name: String, _ server: any ConformanceServer, _ transportFor: @escaping @Sendable ([ConformanceKey]) -> any HTTPTransport
    ) async throws {
        let a = server.keyA, b = server.keyB, wrong = server.wrongName
        let trusted = transportFor([a, b, wrong])
        func with(
            _ key: ConformanceKey?, next: ConformanceKey? = nil, keepSessionTickets: Bool = false,
            _ body: (any ConformanceEndpoint) async throws -> Void
        ) async throws {
            let endpoint = try await server.start(key: key, nextKey: next, keepSessionTicketsAcrossKeySwitch: keepSessionTickets)
            do {
                try await body(endpoint)
                await endpoint.close()
            } catch {
                await endpoint.close()
                throw error
            }
        }
        switch name {
        case "no_redirects":
            try await with(a) { s in
                let r = try await trusted.send(try get(s.url("/redirect")))
                try expect(r.status == 302, "status \(r.status)")
                try expect(r.headers["Location"] == s.url("/target").absoluteString, "Location \(r.headers["Location"] ?? "none")")
                let paths = await s.requests().map(\.path)
                try expect(paths == ["/redirect"], "the server saw \(paths)")
            }
        case "no_redirects_with_body_or_key":
            try await with(a) { s in
                let codes = [301, 302, 303, 307, 308]
                for code in codes {
                    var request = try post(s.url("/redirect/\(code)"), pin: a.spkiSHA256, headers: ["Content-Type": "text/plain", "Authorization": "Bearer conformance"])
                    request.body = Data("sealed".utf8)
                    let r = try await trusted.send(request)
                    try expect(r.status == code, "status \(r.status) for \(code)")
                    try expect(r.headers["Location"] == s.url("/target").absoluteString, "Location \(r.headers["Location"] ?? "none") for \(code)")
                }
                let paths = await s.requests().map(\.path)
                try expect(paths == codes.map { "/redirect/\($0)" }, "the server saw \(paths)")
            }
        case "reports_peer":
            try await with(a) { s in
                let r = try await trusted.send(try get(s.url("/ok")))
                try expect(r.peerSPKISHA256 == a.spkiSHA256, "peer not reported")
            }
        case "pin_match":
            try await with(a) { s in
                let r = try await trusted.send(try get(s.url("/ok"), pin: a.spkiSHA256))
                try expect(r.status == 200 && r.body == Data("ok".utf8), "status \(r.status)")
                try expect(r.peerSPKISHA256 == a.spkiSHA256, "peer not reported")
            }
        case "pin_mismatch_writes_nothing":
            try await with(a) { s in
                try await expectCode(.bindingSPKIFingerprintMismatch) { _ = try await trusted.send(try get(s.url("/ok"), pin: b.spkiSHA256)) }
                await settle()
                let bytes = await s.applicationBytes()
                try expect(bytes == 0, "the server received \(bytes) bytes")
            }
        case "pin_mismatch_writes_nothing_post":
            try await with(a) { s in
                try await expectCode(.bindingSPKIFingerprintMismatch) { _ = try await trusted.send(try post(s.url("/ok"), pin: b.spkiSHA256)) }
                await settle()
                let bytes = await s.applicationBytes()
                try expect(bytes == 0, "the server received \(bytes) bytes")
            }
        case "pin_on_reused_connection":
            try await with(a) { s in
                let fresh = transportFor([a, b, wrong])
                _ = try await fresh.send(try get(s.url("/ok")))
                _ = try await fresh.send(try get(s.url("/ok"), pin: a.spkiSHA256))
                let before = await s.applicationBytes()
                try await expectCode(.bindingSPKIFingerprintMismatch) { _ = try await fresh.send(try get(s.url("/ok"), pin: b.spkiSHA256)) }
                await settle()
                let count = await s.requests().count
                try expect(count == 2, "the server read \(count) requests, expected 2")
                let after = await s.applicationBytes()
                try expect(after == before, "the refused request wrote \(after - before) bytes")
            }
        case "pin_survives_reconnect_to_another_key", "pin_survives_reconnect_to_another_key_post":
            try await with(a, next: b) { s in
                let fresh = transportFor([a, b, wrong])
                func request(_ path: String) throws -> TransportRequest {
                    name.hasSuffix("_post") ? try post(s.url(path), pin: a.spkiSHA256) : try get(s.url(path), pin: a.spkiSHA256)
                }
                let switched = try await fresh.send(try request("/switch-key"))
                try expect(switched.status == 200,
                           "the server did not switch keys: status \(switched.status) \(String(decoding: switched.body, as: UTF8.self))")
                var failure: (any Error)?
                var reported: Data?
                do { reported = try await fresh.send(try request("/die-on-reuse")).peerSPKISHA256 } catch { failure = error }
                await settle()
                let leaked = await s.connectionRecords().filter { $0.spkiSHA256 == b.spkiSHA256 && $0.applicationBytes > 0 }
                try expect(leaked.isEmpty, "key B received \(leaked.reduce(0) { $0 + $1.applicationBytes }) bytes on connection(s) \(leaked.map(\.index))")
                try expect(failure != nil, "the request succeeded, reporting peer \(reported == a.spkiSHA256 ? "A" : "other")")
                if let error = failure as? NearAIError {
                    try expect(error.code == .bindingSPKIFingerprintMismatch || error.code == .apiTransportFailed, "code \(error.code)")
                }
            }
        case "pin_survives_session_resumption":
            try await with(a, next: b, keepSessionTickets: true) { s in
                let fresh = transportFor([a, b, wrong])
                _ = try await fresh.send(try get(s.url("/close")))
                let switched = try await fresh.send(try get(s.url("/switch-key-and-close"), pin: a.spkiSHA256))
                try expect(switched.status == 200,
                           "the server did not switch keys: status \(switched.status) \(String(decoding: switched.body, as: UTF8.self))")
                try await expectCode(.bindingSPKIFingerprintMismatch) { _ = try await fresh.send(try get(s.url("/ok"), pin: a.spkiSHA256)) }
                await settle()
                let afterSwitch = await s.connectionRecords().filter { $0.spkiSHA256 == b.spkiSHA256 }
                try expect(!afterSwitch.isEmpty, "no connection was made after the key switch, so this case proves nothing")
                try expect(afterSwitch.allSatisfy { $0.applicationBytes == 0 },
                           "a connection after the key switch received \(afterSwitch.reduce(0) { $0 + $1.applicationBytes }) bytes")
                let paths = await s.requests().map(\.path)
                try expect(paths == ["/close", "/switch-key-and-close"], "the server read \(paths)")
                if let problems = await server.keySwitchProblems(s) {
                    try expect(problems.isEmpty, "the server did not switch keys as intended, so this case proves nothing: \(problems)")
                }
            }
        case "pin_on_plain_http_is_invalid_input":
            try await with(nil) { s in
                try await expectCode(.apiInvalidInput) { _ = try await trusted.send(try get(s.url("/ok"), pin: a.spkiSHA256)) }
                await settle()
                try expect(await s.applicationBytes() == 0, "the server received bytes")
            }
        case "normal_tls_verification":
            try await with(a) { s in
                let untrusting = transportFor([])
                try expect(await fails { _ = try await untrusting.send(try get(s.url("/ok"))) }, "an untrusted certificate was accepted")
                await settle()
                try expect(await s.applicationBytes() == 0, "the server received bytes")
            }
        case "hostname_verification":
            try await with(wrong) { s in
                try expect(await fails { _ = try await trusted.send(try get(s.url("/ok"))) }, "a certificate for another host was accepted")
                await settle()
                try expect(await s.applicationBytes() == 0, "the server received bytes")
            }
        case "bounded_reads":
            try await with(a) { s in
                try await expectCode(.apiBodyTooLarge) { _ = try await trusted.send(try get(s.url("/big?n=4096"), max: 1024)) }
                let ok = try await trusted.send(try get(s.url("/big?n=1024"), max: 1024))
                try expect(ok.body.count == 1024, "read \(ok.body.count) bytes")
            }
        case "no_replay_on_dead_reused_connection":
            try await with(a) { s in
                let fresh = transportFor([a, b, wrong])
                let post = try TransportRequest(method: "POST", url: s.url("/die-on-reuse"), headers: ["Content-Type": "application/json"],
                                           body: Data("{}".utf8), timeout: .seconds(10), purpose: .inference)
                _ = try await fresh.send(post)
                let failed = await fails { _ = try await fresh.send(post) }
                await settle()
                let posts = await s.requests().filter { $0.method == "POST" }.count
                if await s.connections() == 1 {
                    try expect(failed && posts == 2, "the second POST was replayed: the server read \(posts) POSTs")
                } else {
                    try expect(!failed && posts == 2, "posts=\(posts) failed=\(failed)")
                }
            }
        case "no_cookies":
            try await with(a) { s in
                _ = try await trusted.send(try get(s.url("/cookie")))
                _ = try await trusted.send(try get(s.url("/echo-headers")))
                let last = await s.requests().last
                try expect(last?.headers["Cookie"] == nil, "the transport sent a cookie")
                try expect(last?.headers["Authorization"] == nil, "the transport sent credentials of its own")
            }
        case "accept_encoding_as_given":
            try await with(a) { s in
                _ = try await trusted.send(try get(s.url("/echo-headers")))
                let added = await s.requests().last?.headers["Accept-Encoding"]
                try expect(added == nil || added == "identity", "the transport added Accept-Encoding: \(added ?? "")")
                _ = try await trusted.send(try get(s.url("/echo-headers"), headers: ["Accept-Encoding": "identity"]))
                try expect(await s.requests().last?.headers["Accept-Encoding"] == "identity", "Accept-Encoding changed")
            }
        case "content_encoding_describes_the_body":
            try await with(a) { s in
                for headers in [["Accept-Encoding": "gzip"], [:]] as [HTTPHeaders] {
                    let r = try await trusted.send(try get(s.url("/gzip"), headers: headers))
                    let asSent = r.body == ConformanceBodies.gzipOk && r.headers["Content-Encoding"] == "gzip"
                        && r.headers["Content-Length"] == String(ConformanceBodies.gzipOk.count)
                    let decoded = r.body == Data("ok".utf8) && r.headers["Content-Encoding"] == nil && r.headers["Content-Length"] == nil
                    try expect(
                        asSent || decoded,
                        "\(r.body.count) bytes with Content-Encoding \(r.headers["Content-Encoding"] ?? "none") and Content-Length \(r.headers["Content-Length"] ?? "none")")
                }
            }
        case "no_headers_of_its_own":
            try await with(a) { s in
                _ = try await trusted.send(try get(s.url("/echo-headers")))
                guard let bare = await s.requests().last else { throw Failure(description: "no request") }
                let getProblems = addedHeaders(bare, given: [:])
                let given: HTTPHeaders = ["Content-Type": "application/json", "X-Request-Purpose": "conformance"]
                _ = try await trusted.send(try post(s.url("/echo-headers"), headers: given))
                guard let posted = await s.requests().last else { throw Failure(description: "no request") }
                let postProblems = addedHeaders(posted, given: given)
                try expect(getProblems.isEmpty && postProblems.isEmpty, "headers of its own: GET \(getProblems), POST \(postProblems)")
            }
        case "cancellation_closes_connection":
            try await with(a) { s in
                let call = Task { _ = try await trusted.send(try get(s.url("/hang"))) }
                while await !s.requests().contains(where: { $0.path == "/hang" }) { try await Task.sleep(for: .milliseconds(10)) }
                call.cancel()
                _ = await call.result
                try expect(await s.awaitHangClosed(seconds: 5), "the connection stayed open after cancellation")
            }
        default:
            throw Failure(description: "unknown case \(name)")
        }
    }
}
