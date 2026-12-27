import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@_spi(BeforeFirstByte) @testable import NearAIInferenceSDK

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@Suite struct HTTPTransportTypesTests {
    @Test func headersKeepOrderAndMatchNamesCaseInsensitively() {
        let h = HTTPHeaders([("Retry-After", "1"), ("X-A", "1"), ("x-a", "2")])
        #expect(h["retry-after"] == "1")
        #expect(h["X-A"] == "1")
        #expect(h.values("X-a") == ["1", "2"])
        #expect(h["missing"] == nil)
        #expect(h.with("X-A", "3").fields.map { [$0.name, $0.value] } == [["Retry-After", "1"], ["X-A", "3"]])
        #expect(h.without("x-A").fields.map(\.name) == ["Retry-After"])
        #expect(h.adding("X-A", "4").count == 4)
        #expect(HTTPHeaders([("A", "1")]) == ["A": "1"])
    }

    @Test func requestValidatesThePinAndLimit() throws {
        let url = URL(string: "https://x")!
        #expect(throws: NearAIError.self) { _ = try TransportRequest(method: "GET", url: url, pinnedSPKISHA256: Data([UInt8](repeating: 0, count: 31)), purpose: .attestation) }
        #expect(throws: NearAIError.self) { _ = try TransportRequest(method: "GET", url: url, maxResponseBytes: -1, purpose: .attestation) }
        let r = try TransportRequest(method: "GET", url: url, purpose: .amdKDS)
        #expect(r.timeout == .seconds(30))
        #expect(r.maxResponseBytes == 16 << 20)
        #expect(r.pinnedSPKISHA256 == nil)
        #expect(r.body == nil)
    }

    @Test func purposesHaveTheDesignsNames() {
        #expect(RequestPurpose.allCases.map(\.rawValue) == ["attestation", "signature", "inference", "ohttpRelay", "intelPCS", "amdKDS", "nvidiaNRAS", "goldenMeasurements", "provenance"])
    }
}

@Suite struct SDKEnvironmentTests {
    @Test func defaultIsBuiltOnEachAccessFromTheDesignsParts() {
        let a = SDKEnvironment.default
        #expect(a.transport is URLSessionTransport)
        #expect(a.clock is SystemClock)
        #expect(a.caches === VerifiedCaches.shared)
    }

    @Test func timeoutsAreTheDesignsTable() {
        let t = SDKTimeouts()
        #expect(t.attestation == .seconds(30))
        #expect(t.session == .seconds(60))
        #expect(t.amdKDS == .seconds(15))
        #expect(t.intelPCS == .seconds(15))
        #expect(t.nvidia == .seconds(20))
        #expect(t.goldenMeasurements == .seconds(20))
        #expect(t.provenance == .seconds(30))
    }

    @Test func hostListIsTheDesignsAndTheReadmesList() {
        #expect(NearAIHosts.hostNames == ["cloud-api.near.ai", "kdsintf.amd.com", "api.trustedservices.intel.com",
                                          "certificates.trustedservices.intel.com", "nras.attestation.nvidia.com", "github.com",
                                          "raw.githubusercontent.com", "api.github.com"])
        let guide = Repo.text("swift/docs/verification-guide.md")
        for host in NearAIHosts.hostNames { #expect(guide.contains("`\(host)`"), "the guide does not list \(host)") }
    }

    @Test func systemClockMonotonicNeverGoesBack() {
        let c = SystemClock()
        let a = c.monotonic()
        #expect(c.monotonic() >= a)
        #expect(abs(c.now().timeIntervalSinceNow) < 5)
    }
}

extension RealNetworkTests {
@Suite struct URLSessionTransportTests {
    @Test func refusesOtherSchemesAndPinsOnPlainHTTP() async throws {
        let t = URLSessionTransport()
        for url in ["ftp://example.com/x", "file:///etc/passwd"] {
            do {
                _ = try await t.send(try TransportRequest(method: "GET", url: URL(string: url)!, purpose: .attestation))
                Issue.record("accepted \(url)")
            } catch let e as NearAIError {
                #expect(e.code == .apiInvalidInput)
            }
        }
        do {
            _ = try await t.send(try TransportRequest(method: "GET", url: URL(string: "http://127.0.0.1:1/")!,
                                                 pinnedSPKISHA256: Data([UInt8](repeating: 1, count: 32)), purpose: .attestation))
            Issue.record("accepted a pin on plain http")
        } catch let e as NearAIError {
            #expect(e.code == .apiInvalidInput)
        }
    }

    #if !canImport(Security)
    @Test func pinnedRequestsAreRefusedWherePinsCannotBeEnforced() async throws {
        do {
            _ = try await URLSessionTransport().send(try TransportRequest(method: "GET", url: URL(string: "https://127.0.0.1:1/")!,
                                                                    pinnedSPKISHA256: Data([UInt8](repeating: 1, count: 32)), purpose: .attestation))
            Issue.record("accepted")
        } catch let e as NearAIError {
            #expect(e.code == .apiInvalidInput)
            #expect(e.details["reason"] == "spki_pinning_unsupported")
        }
    }
    #endif

    #if canImport(Network) && (os(macOS) || os(iOS))
    static func server() throws -> (NetworkConformanceServer, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conformance-\(UUID().uuidString)")
        #if os(iOS)
            let premade: URL? = Repo.root.appendingPathComponent(".build/apple-conformance-keys")
        #else
            let premade: URL? = nil
        #endif
        return (try NetworkConformanceServer(workDirectory: dir, premadeKeys: premade), dir)
    }
    static func transport(_ keys: [ConformanceKey]) -> URLSessionTransport {
        keys.isEmpty ? URLSessionTransport() : URLSessionTransport(trustAnchors: keys.compactMap(NetworkConformanceServer.certificate))
    }
    @Test func passesTransportConformance() async throws {
        let (server, dir) = try Self.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let results = await TransportConformance.run(server: server) { keys in Self.transport(keys) }
        for result in results { print("conformance: \(result)") }
        #expect(results.map(\.name) == TransportConformance.cases)
        #expect(results.allSatisfy { $0.passed }, "\(results.filter { !$0.passed })")
    }
    @Test func reportsTheObservedPeer() async throws {
        let (server, dir) = try Self.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyB)
        defer { Task { await s.close() } }
        let t = Self.transport([server.keyA, server.keyB])
        let unpinned = try await t.send(try TransportRequest(method: "GET", url: s.url("/ok"), purpose: .attestation))
        #expect(unpinned.peerSPKISHA256 == server.keyB.spkiSHA256)
        let pinned = try await t.send(try TransportRequest(method: "GET", url: s.url("/ok"), pinnedSPKISHA256: server.keyB.spkiSHA256, purpose: .attestation))
        #expect(pinned.peerSPKISHA256 == server.keyB.spkiSHA256)
        #expect(await s.connections() == 2, "each request has a session, and so a handshake, of its own")
    }
    @Test func aTrustFailureIsTransportFailedTLS() async throws {
        let (server, dir) = try Self.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        for t in [URLSessionTransport(), Self.transport([server.keyB])] {
            do {
                _ = try await t.send(try TransportRequest(method: "GET", url: s.url("/ok"), purpose: .attestation))
                Issue.record("an untrusted certificate was accepted")
            } catch let e as NearAIError {
                #expect(e.code == .apiTransportFailed)
                #expect(e.details["reason"] == "tls")
            }
        }
        #expect(await s.applicationBytes() == 0)
    }
    @Test func aPinnedRequestReachingAnotherKeyWritesNothing() async throws {
        let (server, dir) = try Self.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA, nextKey: server.keyB)
        defer { Task { await s.close() } }
        let t = Self.transport([server.keyA, server.keyB])
        func get(_ path: String) throws -> TransportRequest {
            try TransportRequest(method: "GET", url: s.url(path), headers: ["Authorization": "Bearer test-only"],
                            pinnedSPKISHA256: server.keyA.spkiSHA256, purpose: .inference)
        }
        let switched = try await t.send(try get("/switch-key"))
        #expect(switched.status == 200, "the server could not switch keys: \(String(decoding: switched.body, as: UTF8.self))")
        do {
            _ = try await t.send(try get("/die-on-reuse"))
            Issue.record("a request pinned to key A succeeded after the switch to key B")
        } catch let e as NearAIError {
            #expect(e.code == .bindingSPKIFingerprintMismatch)
        }
        try await Task.sleep(for: .milliseconds(150))
        let toB = await s.connectionRecords().filter { $0.spkiSHA256 == server.keyB.spkiSHA256 }
        #expect(!toB.isEmpty, "no connection presented key B, so this test proves nothing")
        #expect(toB.allSatisfy { $0.applicationBytes == 0 }, "key B received \(toB.map(\.applicationBytes)) bytes")
        #expect(await s.requests().map(\.path) == ["/switch-key"])
    }
    @Test func closingAnUnreadStreamClosesTheConnection() async throws {
        let (server, dir) = try Self.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let timeout = Duration.seconds(30)
        let started = ContinuousClock.now
        let response: TransportStreamingResponse
        do {
            response = try await Self.transport([server.keyA]).stream(
                try TransportRequest(method: "GET", url: s.url("/head-then-hang"), timeout: timeout, purpose: .inference))
        } catch {
            Issue.record("stream() did not return the head before the request's own timeout (\(timeout)) fired: \(error)")
            return
        }
        print("closingAnUnreadStreamClosesTheConnection: stream() returned the head after \(ContinuousClock.now - started)")
        #expect(response.status == 200)
        response.close()
        response.close()
        #expect(await s.awaitHangClosed(seconds: 30), "the connection stayed open after close()")
    }
    #endif

    @Test func fixedHeadersAreVersionFree() {
        #expect(URLSessionTransport.userAgent == "inference-sdk-mobile")
        for (name, value) in URLSessionTransport.fixedHeaders {
            #expect(TransportConformance.ownHeaderProblem(name, value) == nil, "\(name)")
        }
    }
}
}

extension RealNetworkTests {
@Suite struct URLSessionTransportStateTests {
    @Test func sendCancelledDuringTheBodyThrowsInsteadOfReturningPartOfIt() async throws {
        let server = try PlainHTTPServer()
        defer { server.close() }
        let request = try TransportRequest(method: "GET", url: server.url("/head-then-trickle"), timeout: .seconds(600), purpose: .inference)
        let call = Task { try await URLSessionTransport().send(request) }
        #expect(await server.awaitBodySent(seconds: 120), "the server never sent the first part of the body")
        try await Task.sleep(for: .milliseconds(300))
        call.cancel()
        switch await call.result {
        case .success(let response):
            Issue.record("returned \(response.body.count) bytes of a 1000000-byte body as a success")
        case .failure(let error):
            #expect(error is CancellationError, "\(error)")
        }
    }

    @Test func aCallFromAnAlreadyCancelledTaskThrowsCancellationAndConnectsNowhere() async throws {
        let server = try PlainHTTPServer()
        defer { server.close() }
        let unpinned = try TransportRequest(method: "GET", url: server.url("/head-then-trickle"), purpose: .inference)
        let pinned = try TransportRequest(method: "GET", url: URL(string: "https://127.0.0.1:\(server.port)/")!,
                                     pinnedSPKISHA256: Data([UInt8](repeating: 1, count: 32)), purpose: .attestation)
        for request in [unpinned, pinned] {
            for streaming in [false, true] {
                let call = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    if streaming { _ = try await URLSessionTransport().stream(request) } else { _ = try await URLSessionTransport().send(request) }
                }
                let result = await call.result
                #expect(throws: CancellationError.self, "pinned: \(request.pinnedSPKISHA256 != nil), streaming: \(streaming)") { try result.get() }
            }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.accepted == 0, "a cancelled call connected")
    }

    @Test func aHeaderFieldThatIsNoTokenNeverLeaves() async throws {
        let server = try PlainHTTPServer()
        defer { server.close() }
        let bad: [(String, String)] = [("Authorization ", "Bearer s"), ("X-Api-Key\r\nFoo", "v"), ("", "v"), ("X-Ok", "a\r\nInjected: b"), ("X-Ok", "a\u{0}b"), ("X:Y", "v")]
        for (name, value) in bad {
            let request = try TransportRequest(method: "GET", url: server.url("/head-then-trickle"), headers: HTTPHeaders([(name, value)]), purpose: .inference)
            for streaming in [false, true] {
                var thrown: NearAIError?
                do {
                    if streaming { _ = try await URLSessionTransport().stream(request) } else { _ = try await URLSessionTransport().send(request) }
                } catch let error as NearAIError {
                    thrown = error
                }
                #expect(thrown?.code == .apiInvalidInput && thrown?.details["field"] == "headers", "\(name.debugDescription): \(String(describing: thrown))")
            }
        }
        #expect(server.accepted == 0, "a request with such a field connected")
    }

    @Test func waitingForTheHeadAfterTheTaskFinishedEndsAtOnce() async throws {
        let cancelled = TaskState(pin: nil, limit: 10)
        cancelled.completed(error: URLError(.cancelled))
        let first = await headWait(cancelled)
        #expect(first.map { (try? $0.get()) == nil } == true, "the wait for the head never ended")
        #expect(throws: CancellationError.self) { try first?.get() }
        let ended = TaskState(pin: nil, limit: 10)
        ended.completed(error: nil)
        let second = await headWait(ended)
        #expect(second != nil, "the wait for the head never ended")
        #expect(throws: NearAIError.self) { try second?.get() }
    }

    private func headWait(_ state: TaskState) async -> Result<HTTPURLResponse, any Error>? {
        let outcome = Mutex<Result<HTTPURLResponse, any Error>?>(nil)
        Task {
            let result = await Task {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HTTPURLResponse, any Error>) in
                    state.setHead(continuation)
                }
            }.result
            outcome.withLock { $0 = result }
        }
        for _ in 0..<12_000 {
            if let result = outcome.withLock({ $0 }) { return result }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    #if canImport(FoundationNetworking)
    private static func head(_ status: Int, _ fields: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://example.invalid/")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
    }
    private func exchange(_ state: TaskState, _ events: @escaping @Sendable (TaskState) -> Void) async -> Result<HTTPURLResponse, any Error> {
        await Task {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HTTPURLResponse, any Error>) in
                state.setHead(continuation)
                events(state)
            }
        }.result
    }
    @Test func behindAProxyTheHeadHandedOnIsTheServersNotTheProxys() async throws {
        let proxied = TaskState(pin: nil, limit: 100)
        let refused = await exchange(proxied) { s in
            #expect(s.received(response: Self.head(200)))
            #expect(s.received(response: Self.head(404, ["Content-Type": "application/json"])))
            #expect(s.received(data: Data("{}".utf8)))
            s.completed(error: nil)
        }
        #expect(try refused.get().statusCode == 404)
        #expect(try refused.get().allHeaderFields.count == 1)
        let bare = TaskState(pin: nil, limit: 100)
        let withBody = await exchange(bare) { s in
            #expect(s.received(response: Self.head(200)))
            #expect(s.received(data: Data("ok".utf8)))
            s.completed(error: nil)
        }
        #expect(try withBody.get().statusCode == 200)
        let empty = TaskState(pin: nil, limit: 100)
        let withoutBody = await exchange(empty) { s in
            #expect(s.received(response: Self.head(200)))
            s.completed(error: nil)
        }
        #expect(try withoutBody.get().statusCode == 200)
        let broken = TaskState(pin: nil, limit: 100)
        let failed = await exchange(broken) { s in
            #expect(s.received(response: Self.head(200)))
            s.completed(error: URLError(.networkConnectionLost))
        }
        #expect(throws: URLError.self) { try failed.get() }
    }
    @Test func aSecondHeadAfterOneWasHandedOnFailsTheExchange() async throws {
        let state = TaskState(pin: nil, limit: 100)
        let allowed = Mutex<[Bool]>([])
        let first = await exchange(state) { s in
            let a = s.received(response: Self.head(200, ["Proxy-Agent": "x"]))
            let b = s.received(response: Self.head(404, ["Content-Type": "application/json"]))
            allowed.withLock { $0 = [a, b] }
        }
        #expect(try first.get().statusCode == 200)
        #expect(allowed.withLock { $0 } == [true, false], "the second head must cancel the task")
        state.completed(error: URLError(.cancelled))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var thrown: (any Error)?
        do {
            for try await _ in state.body(session.dataTask(with: URL(string: "https://127.0.0.1:1/")!)) {}
        } catch {
            thrown = error
        }
        let error = thrown as? NearAIError
        #expect(error?.code == .apiTransportFailed && error?.details["reason"] == "proxy_reply_head", "\(String(describing: thrown))")
    }
    #endif

    @Test func twoDifferentObservedKeysReportNoPeer() {
        let a = [UInt8](repeating: 0xa, count: 32), b = [UInt8](repeating: 0xb, count: 32)
        let same = TaskState(pin: nil, limit: 10)
        same.observe(a)
        same.observe(a)
        #expect(same.observed == a)
        let different = TaskState(pin: nil, limit: 10)
        different.observe(a)
        different.observe(b)
        #expect(different.observed == nil)
        different.observe(a)
        #expect(different.observed == nil, "a conflict is not undone by a later handshake")
    }

    @Test func theConnectLimitEndsATaskThatNeverGotAConnectionAndNoOther() async throws {
        #expect(URLSessionTransport.connectLimit == 15)
        func failure(_ state: TaskState) async -> (any Error)? {
            do {
                _ = try await withCheckedThrowingContinuation { (c: CheckedContinuation<HTTPURLResponse, any Error>) in state.setHead(c) }
                return nil
            } catch { return error }
        }
        let expired = Mutex(0)
        let stalled = TaskState(pin: nil, limit: 10)
        stalled.limitConnecting(to: 0.05) {
            expired.withLock { $0 += 1 }
            stalled.completed(error: URLError(.cancelled))
        }
        let error = await failure(stalled) as? NearAIError
        #expect(error?.code == .apiTransportFailed && error?.details["reason"] == "connect_timeout" && error?.isRetryable == true, "\(String(describing: error))")
        #expect(!stalled.connected(), "a certificate that comes after the limit is not accepted")
        let begun = TaskState(pin: nil, limit: 10)
        begun.limitConnecting(to: 0.05) {
            begun.markRequestStarted()
            begun.completed(error: URLError(.cancelled))
        }
        #expect((await failure(begun) as? URLError)?.code == .timedOut)
        let ready = TaskState(pin: nil, limit: 10)
        ready.limitConnecting(to: 0.05) { expired.withLock { $0 += 1 } }
        #expect(ready.connected())
        try await Task.sleep(for: .milliseconds(300))
        #expect(expired.withLock { $0 } == 1, "the limit ran out on a connection that was ready")
        ready.completed(error: URLError(.cancelled))
        #expect(await failure(ready) is CancellationError)
    }

    @Test func anUnpinnedRequestThatCannotBeLookedAtIsRefusedNotSent() async throws {
        let server = try PlainHTTPServer()
        defer { server.close() }
        let looks = Mutex(0)
        let transport = URLSessionTransport().lookingBeforeFirstByte { _ in looks.withLock { $0 += 1 } }
        for purpose in [RequestPurpose.inference, .ohttpRelay, .signature] {
            let request = try TransportRequest(method: "POST", url: server.url("/head-then-trickle"), body: Data("the prompt".utf8), purpose: purpose)
            do {
                _ = try await transport.stream(request)
                Issue.record("\(purpose) was sent")
            } catch let error as NearAIError {
                #expect(error.code == .apiInvalidInput && error.details["reason"] == "before_first_byte_unsupported", "\(error)")
            }
        }
        #expect(server.accepted == 0)
        let report = try await transport.stream(try TransportRequest(method: "GET", url: server.url("/head-then-trickle"), purpose: .attestation))
        #expect(report.status == 200 && server.accepted == 1 && looks.withLock { $0 } == 0)
        report.close()
    }

    #if canImport(Security)
    @Test func aTrustChallengeForAnUnknownTaskIsCancelled() async throws {
        let delegate = SessionDelegate(trustAnchorsDER: nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://127.0.0.1:1/")!)
        let space = URLProtectionSpace(host: "127.0.0.1", port: 1, protocol: "https", realm: nil,
                                       authenticationMethod: NSURLAuthenticationMethodServerTrust)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0,
                                                   failureResponse: nil, error: nil, sender: NoChallengeSender())
        let answer = Mutex<URLSession.AuthChallengeDisposition?>(nil)
        delegate.urlSession(session, task: task, didReceive: challenge) { disposition, _ in answer.withLock { $0 = disposition } }
        #expect(answer.withLock { $0 } == .cancelAuthenticationChallenge)
    }
    #endif
}
}

#if canImport(Security)
private final class NoChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
#endif

final class PlainHTTPServer: Sendable {
    private let listener: Int32
    let port: UInt16
    private let bodySent = Mutex(false)
    private let acceptedCount = Mutex(0)
    var accepted: Int { acceptedCount.withLock { $0 } }

    init() throws {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { _ = Self.closeDescriptor(fd); throw POSIXError(.EADDRINUSE) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        listener = fd
        port = UInt16(bigEndian: address.sin_port)
        let thread = Thread { [self] in acceptLoop() }
        thread.start()
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    func awaitBodySent(seconds: Double) async -> Bool {
        for _ in 0..<Int(seconds * 100) {
            if bodySent.withLock({ $0 }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func close() {
        shutdown(listener, Int32(SHUT_RDWR))
        _ = Self.closeDescriptor(listener)
    }

    private static func closeDescriptor(_ fd: Int32) -> Int32 {
        #if canImport(Glibc)
        Glibc.close(fd)
        #else
        Darwin.close(fd)
        #endif
    }

    private func acceptLoop() {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { return }
            acceptedCount.withLock { $0 += 1 }
            Thread { [self] in serve(client) }.start()
        }
    }

    private func serve(_ client: Int32) {
        defer { _ = Self.closeDescriptor(client) }
        var head = [UInt8]()
        var byte: UInt8 = 0
        while !head.ends(with: Array("\r\n\r\n".utf8)) {
            guard read(client, &byte, 1) == 1 else { return }
            head.append(byte)
        }
        let reply = Array("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 1000000\r\n\r\n0123456789".utf8)
        guard reply.withUnsafeBytes({ write(client, $0.baseAddress, $0.count) }) == reply.count else { return }
        bodySent.withLock { $0 = true }
        while read(client, &byte, 1) > 0 {}
    }
}

private extension Array where Element == UInt8 {
    func ends(with suffix: [UInt8]) -> Bool { count >= suffix.count && Array(self[(count - suffix.count)...]) == suffix }
}

@Suite struct HTTP1Tests {
    private func request(
        _ method: String = "GET", _ url: String = "https://example.test/v1/x?a=1&b=%20", headers: HTTPHeaders = [:], body: Data? = nil,
        max: Int = 1 << 20
    ) throws -> TransportRequest {
        try TransportRequest(method: method, url: URL(string: url)!, headers: headers, body: body, maxResponseBytes: max, purpose: .inference)
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func aGetHasTheRequestLineHostFixedHeadersAndConnectionClose() throws {
        let bytes = try HTTP1.requestBytes(request(), fixedHeaders: URLSessionTransport.fixedHeaders)
        #expect(text(bytes) == """
            GET /v1/x?a=1&b=%20 HTTP/1.1\r
            Host: example.test\r
            User-Agent: inference-sdk-mobile\r
            Accept: */*\r
            Accept-Language: *\r
            Accept-Encoding: identity\r
            Connection: close\r
            \r

            """)
    }

    @Test func aPostCarriesItsHeadersInOrderThenContentLengthAndTheBody() throws {
        let r = try request("POST", "https://example.test:8443/chat", headers: ["Content-Type": "application/json", "Accept": "text/event-stream"],
                            body: Data("{}".utf8))
        let bytes = try HTTP1.requestBytes(r, fixedHeaders: URLSessionTransport.fixedHeaders)
        #expect(text(bytes) == """
            POST /chat HTTP/1.1\r
            Host: example.test:8443\r
            Content-Type: application/json\r
            Accept: text/event-stream\r
            User-Agent: inference-sdk-mobile\r
            Accept-Language: *\r
            Accept-Encoding: identity\r
            Content-Length: 2\r
            Connection: close\r
            \r
            {}
            """)
    }

    @Test func anEmptyPathIsSlashAndTheDefaultPortIsLeftOut() throws {
        let bytes = text(try HTTP1.requestBytes(request("GET", "https://example.test:443"), fixedHeaders: []))
        #expect(bytes.hasPrefix("GET / HTTP/1.1\r\nHost: example.test\r\n"))
        let ipv6 = text(try HTTP1.requestBytes(request("GET", "https://[::1]:8443/x"), fixedHeaders: []))
        #expect(ipv6.hasPrefix("GET /x HTTP/1.1\r\nHost: [::1]:8443\r\n"), "\(ipv6)")
    }

    @Test func aBodilessPostSaysContentLengthZero() throws {
        #expect(text(try HTTP1.requestBytes(request("POST"), fixedHeaders: [])).contains("\r\nContent-Length: 0\r\n"))
        #expect(!text(try HTTP1.requestBytes(request("GET"), fixedHeaders: [])).contains("Content-Length"))
    }

    @Test func theCallersFramingHeadersAreReplaced() throws {
        let r = try request("POST", headers: ["Host": "evil.test", "Content-Length": "99", "Transfer-Encoding": "chunked", "Connection": "keep-alive"],
                            body: Data("x".utf8))
        let bytes = text(try HTTP1.requestBytes(r, fixedHeaders: []))
        #expect(!bytes.contains("evil.test") && !bytes.contains("99") && !bytes.contains("chunked") && !bytes.contains("keep-alive"), "\(bytes)")
        #expect(bytes.contains("Content-Length: 1\r\n") && bytes.contains("Connection: close\r\n"))
    }

    @Test func headersThatWouldSplitTheRequestAreRefused() throws {
        for headers: HTTPHeaders in [["X-A": "1\r\nX-B: 2"], ["X-A": "1\nX"], ["X-A": "a\u{0}b"], ["X A": "1"], ["": "1"], ["X:A": "1"]] {
            #expect(throws: NearAIError.self) { _ = try HTTP1.requestBytes(request(headers: headers), fixedHeaders: []) }
        }
        #expect(throws: NearAIError.self) { _ = try HTTP1.requestBytes(request("GE T"), fixedHeaders: []) }
    }

    private func parse(_ chunks: [String], method: String = "GET", limit: Int = 1 << 20, close: Bool = false) throws -> (head: HTTP1.Head?, body: String, ended: Bool) {
        var parser = HTTP1.ResponseParser(method: method, limit: limit)
        var head: HTTP1.Head?
        var body = Data()
        var ended = false
        func take(_ events: [HTTP1.Event]) {
            for event in events {
                switch event {
                case .head(let h): head = h
                case .body(let d): body.append(d)
                case .end: ended = true
                }
            }
        }
        for chunk in chunks { take(try parser.feed(Data(chunk.utf8))) }
        if close { take(try parser.finish()) }
        return (head, text(body), ended)
    }

    @Test func aContentLengthBodyEndsAtItsLength() throws {
        let r = try parse(["HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhel", "lo"])
        #expect(r.head?.status == 200)
        #expect(r.head?.headers["content-type"] == "text/plain")
        #expect(r.body == "hello" && r.ended)
    }

    @Test func theHeadMayArriveOneByteAtATime() throws {
        let whole = "HTTP/1.1 201 Created\r\nX-A:  spaced  \r\nContent-Length: 2\r\n\r\nok"
        let r = try parse(whole.map { String($0) })
        #expect(r.head?.status == 201 && r.head?.headers["X-A"] == "spaced" && r.body == "ok" && r.ended)
    }

    @Test func aChunkedBodyIsDecodedWithExtensionsAndTrailers() throws {
        let r = try parse(["HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4;ext=1\r\nWiki\r\n5\r\npedia\r\n", "E\r\n in\r\n\r\nchunks.\r\n0\r\nX-Trailer: 1\r\n\r\n"])
        #expect(r.body == "Wikipedia in\r\n\r\nchunks." && r.ended)
    }

    @Test func aChunkedBodySplitAnywhereDecodesTheSame() throws {
        let whole = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n10\r\n0123456789abcdef\r\n0\r\n\r\n"
        let r = try parse(whole.map { String($0) })
        #expect(r.body == "abc0123456789abcdef" && r.ended)
    }

    @Test func transferEncodingWithContentLengthIsRefused() throws {
        for response in ["HTTP/1.1 200 OK\r\nContent-Length: 100\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n",
                         "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 2\r\n\r\n2\r\nok\r\n0\r\n\r\n"] {
            do {
                _ = try parse([response])
                Issue.record("accepted both framings: \(response.debugDescription)")
            } catch let e as URLError {
                #expect(e.code == .badServerResponse)
            }
        }
    }

    @Test func aBodyWithoutFramingIsRefused() throws {
        for response in ["HTTP/1.1 200 OK\r\n\r\nstream", "HTTP/1.0 200 OK\r\nConnection: close\r\n\r\nstream",
                         "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\n\r\n"] {
            var parser = HTTP1.ResponseParser(method: "GET", limit: 1 << 20)
            do {
                let events = try parser.feed(Data(response.utf8))
                Issue.record("accepted a body without framing: \(events)")
            } catch let e as NearAIError {
                #expect(e.code == .apiTransportFailed && e.details["reason"] == "close_delimited_body", "\(e)")
            }
        }
        #expect(try parse(["HTTP/1.1 204 No Content\r\n\r\n"]).ended)
        #expect(try parse(["HTTP/1.1 200 OK\r\n\r\n"], method: "HEAD").ended)
    }

    @Test func noBodyForHeadRequestsAnd204And304() throws {
        #expect(try parse(["HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n"], method: "HEAD").ended)
        #expect(try parse(["HTTP/1.1 204 No Content\r\n\r\n"]).ended)
        #expect(try parse(["HTTP/1.1 304 Not Modified\r\nContent-Length: 10\r\n\r\n"]).ended)
    }

    @Test func interimResponsesAreSkipped() throws {
        let r = try parse(["HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </a>\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"])
        #expect(r.head?.status == 200 && r.head?.headers["Link"] == nil && r.body == "ok")
    }

    @Test func atMostEightInterimResponses() throws {
        let interim = "HTTP/1.1 103 Early Hints\r\n\r\n"
        let final = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
        #expect(try parse([String(repeating: interim, count: 8) + final]).body == "ok")
        do {
            _ = try parse([String(repeating: interim, count: 9) + final])
            Issue.record("accepted nine interim responses")
        } catch let e as URLError {
            #expect(e.code == .badServerResponse)
        }
    }

    @Test func aRedirectIsAResponseLikeAnyOther() throws {
        let r = try parse(["HTTP/1.1 302 Found\r\nLocation: https://example.test/target\r\nContent-Length: 0\r\n\r\n"])
        #expect(r.head?.status == 302 && r.head?.headers["Location"] == "https://example.test/target" && r.ended)
    }

    @Test func theBodyIsBounded() throws {
        #expect(try parse(["HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd"], limit: 4).body == "abcd")
        for chunks in [["HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nabcde"], ["HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"]] {
            do {
                _ = try parse(chunks, limit: 4)
                Issue.record("read past the limit: \(chunks)")
            } catch let e as NearAIError {
                #expect(e.code == .apiBodyTooLarge)
                #expect(e.details["limit"] == 4)
            }
        }
    }

    @Test func aTruncatedResponseIsAConnectionLost() throws {
        for chunks in [["HTTP/1.1 200 OK\r\nContent-Le"], ["HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nabc"],
                       ["HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab"], []] {
            do {
                _ = try parse(chunks, close: true)
                Issue.record("accepted a truncated response: \(chunks)")
            } catch let e as URLError {
                #expect(e.code == .networkConnectionLost)
            }
        }
    }

    @Test func malformedResponsesAreBadServerResponses() throws {
        let malformed = [
            "HTTP/2 200 OK\r\n\r\n", "HTTP/1.1 2000 OK\r\n\r\n", "HTTP/1.1 abc OK\r\n\r\n", "SSH-2.0-x\r\n\r\n",
            "HTTP/1.1 200 OK\r\nNo colon here\r\n\r\n", "HTTP/1.1 200 OK\r\nX-A: 1\r\n folded\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 1, 2\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nokXX",
            "HTTP/1.1 101 Switching Protocols\r\n\r\n", "HTTP/1.1 200 OK\r\nBad Name: 1\r\n\r\n",
            "HTTP/1.1 200 OK\nContent-Length: 0\r\n\r\n", "HTTP/1.1 200 OK\n\n", "HTTP/1.1 200 OK\r\nX-A: 1\n\r\n",
            "HTTP/1.1 200 OK\r\nX-A: a\rb\r\nContent-Length: 0\r\n\r\n", "HTTP/1.1 200 OK\r\nX-A: a\u{1}b\r\nContent-Length: 0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nX-A: a\u{7f}b\r\nContent-Length: 0\r\n\r\n", "HTTP/1.1 200 O\u{0}K\r\nContent-Length: 0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 0\rX-A: 1\r\n\r\n",
        ]
        for response in malformed {
            do {
                _ = try parse([response])
                Issue.record("accepted \(response.debugDescription)")
            } catch let e as URLError {
                #expect(e.code == .badServerResponse, "\(response.debugDescription)")
            }
        }
        #expect(try parse(["HTTP/1.1 200 OK\r\nContent-Length: 2, 2\r\n\r\nok"]).body == "ok")
    }

    @Test func aHeadThatNeverEndsIsRefused() throws {
        do {
            _ = try parse(["HTTP/1.1 200 OK\r\n" + String(repeating: "X-A: 1\r\n", count: 20_000)])
            Issue.record("buffered an endless head")
        } catch let e as URLError {
            #expect(e.code == .badServerResponse)
        }
    }

    @Test func aTabInAFieldValueIsAllowed() throws {
        #expect(try parse(["HTTP/1.1 200 OK\r\nX-A: a\tb\r\nContent-Length: 0\r\n\r\n"]).head?.headers["X-A"] == "a\tb")
    }

    @Test func aBareLFFailsAtOnce() throws {
        var parser = HTTP1.ResponseParser(method: "GET", limit: 1 << 20)
        #expect(throws: URLError.self) { _ = try parser.feed(Data("HTTP/1.1 200 OK\n".utf8)) }
    }

    @Test func aLargeHeadFedOneByteAtATimeIsScannedOnce() throws {
        var head = "HTTP/1.1 200 OK\r\n"
        while head.utf8.count < 56 * 1024 { head += "X-Filler: " + String(repeating: "a", count: 100) + "\r\n" }
        head += "Content-Length: 2\r\n\r\nok"
        let bytes = Array(head.utf8)
        var parser = HTTP1.ResponseParser(method: "GET", limit: 1 << 20)
        var body = Data()
        var ended = false
        for byte in bytes {
            for event in try parser.feed(Data([byte])) {
                if case .body(let d) = event { body.append(d) }
                if case .end = event { ended = true }
            }
        }
        #expect(ended && body == Data("ok".utf8))
        #expect(parser.scannedBytes <= 4 * bytes.count, "scanned \(parser.scannedBytes) bytes for a head of \(bytes.count)")
    }

    @Test func aBodyOfOneByteChunksIsOneEventPerFeed() throws {
        let size = 1 << 20
        var wire = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        wire.reserveCapacity(size * 6 + 64)
        let chunk = Data("1\r\nx\r\n".utf8)
        for _ in 0..<size { wire.append(chunk) }
        wire.append(Data("0\r\n\r\n".utf8))
        var parser = HTTP1.ResponseParser(method: "GET", limit: size)
        var bodyBytes = 0
        var ended = false
        var feeds = 0
        let started = HTTP1Tests.threadCPUTime()
        var offset = wire.startIndex
        while offset < wire.endIndex {
            let end = min(offset + 64 * 1024, wire.endIndex)
            let events = try parser.feed(wire[offset..<end])
            feeds += 1
            let bodies = events.filter { if case .body = $0 { return true } else { return false } }
            #expect(bodies.count <= 1, "a feed gave \(bodies.count) body events")
            for event in events {
                if case .body(let d) = event { bodyBytes += d.count }
                if case .end = event { ended = true }
            }
            offset = end
        }
        let cpu = HTTP1Tests.threadCPUTime() - started
        #expect(ended && bodyBytes == size)
        #expect(cpu < .seconds(20), "took \(cpu) of CPU time for \(feeds) feeds")
    }

    static func threadCPUTime() -> Duration {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return .seconds(t.tv_sec) + .nanoseconds(t.tv_nsec)
    }

    @Test func theHostHeaderIsVisibleASCII() throws {
        #expect(HTTP1.isVisibleASCII("example.test") && HTTP1.isVisibleASCII("[::1]:8443"))
        for bad in ["ex\u{e4}mple.test", "a b", "a\rb", "a\nb", "", "a\u{7f}"] { #expect(!HTTP1.isVisibleASCII(bad), "\(bad.debugDescription)") }
        for text in ["https://ex%C3%A4mple.test/x", "https://ex%0Dample.test/x", "https://exämple.test/x", "https://ex%20ample.test/x"] {
            guard let url = URL(string: text) else { continue }
            guard let r = try? TransportRequest(method: "GET", url: url, purpose: .inference) else { continue }
            do {
                let bytes = try HTTP1.requestBytes(r, fixedHeaders: [])
                let hostLine = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")[1]
                #expect(hostLine.hasPrefix("Host: ") && HTTP1.isVisibleASCII(String(hostLine.dropFirst(6))), "\(text): \(hostLine.debugDescription)")
            } catch let e as NearAIError {
                #expect(e.code == .apiInvalidInput, "\(text): \(e)")
            }
        }
    }

    @Test func bytesAfterTheEndAreIgnored() throws {
        let r = try parse(["HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nokEXTRA"], close: true)
        #expect(r.body == "ok" && r.ended)
    }
}
