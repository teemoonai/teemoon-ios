

#if canImport(Network) && (os(macOS) || os(iOS))
import Foundation
import Network
import NearAIInferenceSDKTestSupport
import Security
import Synchronization
import Testing
@_spi(BeforeFirstByte) @testable import NearAIInferenceSDK
extension RealNetworkTests {
@Suite struct PinnedConnectionTests {
    static func transport(_ keys: [ConformanceKey]) -> URLSessionTransport { URLSessionTransportTests.transport(keys) }
    private func get(_ url: URL, pin: Data?, max: Int = 1 << 20) throws -> TransportRequest {
        try TransportRequest(method: "GET", url: url, timeout: .seconds(10), maxResponseBytes: max, pinnedSPKISHA256: pin, purpose: .inference)
    }
    private func anchors(_ keys: [ConformanceKey]) -> [Data] { keys.map(\.certificateDER) }
    @Test func theControlResumesAndTheShippedConfigurationDoesNot() async throws {
        var resumedBy: [String] = []
        var failedChecks: [String] = []
        for version in NetworkConformanceServer.SessionVersion.allCases {
            for shared in [false, true] {
                let label = "\(version.rawValue), \(shared ? "one options instance" : "options per connection")"
                let run = try await resumptionRun(version: version, shared: shared, label: label)
                for line in run.diagnostics { print("resumption-diagnostics [\(label)]: \(line)") }
                if run.resumed { resumedBy.append(label) }
                if run.failed { failedChecks.append(label) }
            }
        }
        print("resumption-summary: the control was resumed after the switch under \(resumedBy.isEmpty ? "no variant" : "\(resumedBy)")")
        if resumedBy.isEmpty && !failedChecks.isEmpty {
            Issue.record("no control was resumed, and the test is not skipped because checks failed under \(failedChecks)")
        } else if resumedBy.isEmpty {
            try Test.cancel("""
                resumption not observable on this OS (\(ProcessInfo.processInfo.operatingSystemVersionString)): no control was resumed \
                after the key switch, TLS 1.3 or 1.2, options per connection or shared. The shipped request's full handshake with key B \
                was checked in every run; that the session flags are what keeps a resumed session out is not shown here.
                """)
        }
    }
    private func resumptionRun(
        version: NetworkConformanceServer.SessionVersion, shared: Bool, label: String
    ) async throws -> (resumed: Bool, failed: Bool, diagnostics: [String]) {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA, nextKey: server.keyB, keepSessionTicketsAcrossKeySwitch: true, sessionVersion: version)
        defer { Task { await s.close() } }
        let a = server.keyA.spkiSHA256, b = server.keyB.spkiSHA256
        let trusted = anchors([server.keyA, server.keyB])
        func name(_ key: Data?) -> String { key == a ? "A" : key == b ? "B" : key == nil ? "untrusted" : "other" }
        let options = shared ? SharedTLSOptions(host: "127.0.0.1", timeout: 10) : nil
        var failed = false
        func check(_ ok: Bool, _ message: @autoclosure () -> String, sourceLocation: SourceLocation = #_sourceLocation) {
            if !ok { failed = true }
            #expect(ok, Comment(rawValue: message()), sourceLocation: sourceLocation)
        }
        let ok = try get(s.url("/ok"), pin: a)
        let switchKey = try get(s.url("/switch-key-and-close"), pin: a)
        let first = await PinnedExchange.run(ok, anchors: trusted, sessions: .offerResumption, sharedOptions: options)
        check(first.status == 200 && first.verified == [a], "[\(label)] the control's first request: \(first)")
        let switched = await PinnedExchange.run(switchKey, anchors: trusted, sessions: .fullHandshake)
        check(switched.status == 200, "[\(label)] the server did not switch keys: \(switched)")
        let shipped = await PinnedExchange.run(ok, anchors: trusted, sessions: .fullHandshake)
        try await Task.sleep(for: .milliseconds(150))
        let shippedRecord = await s.connectionRecords().last
        let shippedHandshake = await server.handshakes(s)?.last
        check(shippedHandshake?.afterSwitch == true && shippedHandshake?.offeredSession == false && shippedHandshake?.presented == b,
              "[\(label)] the shipped request was not a full handshake with key B: \(shippedHandshake.map { "\($0)" } ?? "no handshake")")
        check((shipped.error as? NearAIError)?.code == .bindingSPKIFingerprintMismatch, "[\(label)] shipped: \(shipped)")
        check(shipped.verified == [b], "[\(label)] the shipped configuration's verify block saw \(shipped.verifiedNames(name)), not one full handshake with key B")
        check(shippedRecord?.spkiSHA256 == b && shippedRecord?.applicationBytes == 0,
              "[\(label)] the shipped request reached key \(name(shippedRecord?.spkiSHA256)) with \(shippedRecord?.applicationBytes ?? -1) bytes")
        let before = await s.connectionRecords().count
        let handshakesBefore = await server.handshakes(s)?.count ?? 0
        let control = await PinnedExchange.run(ok, anchors: trusted, sessions: .offerResumption, sharedOptions: options)
        try await Task.sleep(for: .milliseconds(150))
        let controlRecords = Array(await s.connectionRecords().dropFirst(before))
        let handshakes = await server.handshakes(s) ?? []
        let controlReachedTheFront = handshakes.count == handshakesBefore + 1
        check(controlReachedTheFront, "[\(label)] the control added \(handshakes.count - handshakesBefore) handshakes, not one")
        let controlHandshake = controlReachedTheFront ? handshakes.last : nil
        let resumed = controlHandshake?.afterSwitch == true && controlHandshake?.offeredSession == true && controlHandshake?.resumed == true
        if resumed {
            check(!control.verified.contains(b), "[\(label)] the resumed control's verify block saw key B: \(control.verifiedNames(name))")
            let answered = control.status == 200 && control.verified == [a]
            let refusedBeforeWriting = (control.error as? NearAIError)?.code == .bindingSPKIFingerprintMismatch && control.verifyCalls == 0
                && controlRecords.allSatisfy { $0.applicationBytes == 0 }
            check(answered || refusedBeforeWriting, "[\(label)] the control: \(control), bytes \(controlRecords.map(\.applicationBytes))")
        }
        let problems = await server.keySwitchProblems(s)
        let controlIndex = controlHandshake?.index ?? -1
        let relevant = (problems ?? ["not measured"]).filter {
            resumed || !($0.hasPrefix("connection \(controlIndex):") || $0.hasPrefix("connection \(controlIndex) "))
        }
        check(relevant.isEmpty, "[\(label)] \(relevant)")
        var lines = handshakes.map(\.diagnostics)
        lines.append("""
            first control: \(first.outcomeDescription), verify \(first.verifiedNames(name)); shipped: \(shipped.outcomeDescription), verify \
            \(shipped.verifiedNames(name)); second control: \(control.outcomeDescription), verify calls \(control.verifyCalls) \
            \(control.verifiedNames(name)), bytes the server read \(controlRecords.map(\.applicationBytes)); resumed \(resumed)
            """)
        if let problems, !problems.isEmpty { lines.append("keySwitchProblems: \(problems)") }
        return (resumed, failed, lines)
    }
    @Test func aPinnedRequestNeverRidesASessionMadeUnderAnotherKey() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA, nextKey: server.keyB, keepSessionTicketsAcrossKeySwitch: true)
        defer { Task { await s.close() } }
        let t = Self.transport([server.keyA, server.keyB])
        _ = try await t.send(try get(s.url("/ok"), pin: nil))
        let pinnedOK = try get(s.url("/ok"), pin: server.keyA.spkiSHA256)
        let control = await PinnedExchange.run(pinnedOK, anchors: anchors([server.keyA, server.keyB]), sessions: .offerResumption)
        print("pinned-connection control after an unpinned request: \(control)")
        #expect(try await t.send(try get(s.url("/ok"), pin: server.keyA.spkiSHA256)).peerSPKISHA256 == server.keyA.spkiSHA256)
        let switched = try await t.send(try get(s.url("/switch-key-and-close"), pin: server.keyA.spkiSHA256))
        #expect(switched.status == 200)
        do {
            _ = try await t.send(try get(s.url("/ok"), pin: server.keyA.spkiSHA256))
            Issue.record("a request pinned to key A was answered after the switch")
        } catch let e as NearAIError {
            #expect(e.code == .bindingSPKIFingerprintMismatch)
        }
        try await Task.sleep(for: .milliseconds(150))
        let afterSwitch = await s.connectionRecords().filter { $0.spkiSHA256 == server.keyB.spkiSHA256 }
        #expect(!afterSwitch.isEmpty, "no connection presented key B, so this test proves nothing")
        #expect(afterSwitch.allSatisfy { $0.applicationBytes == 0 }, "key B received \(afterSwitch.map(\.applicationBytes)) bytes")
        let paths = await s.requests().map(\.path)
        #expect(paths.last == "/switch-key-and-close" && paths.dropLast().allSatisfy { $0 == "/ok" } && (2...3).contains(paths.count - 1), "\(paths)")
        let handshakes = await server.handshakes(s) ?? []
        for h in handshakes { print("pinned-connection handshake: \(h.diagnostics)") }
        #expect(handshakes.last?.afterSwitch == true && handshakes.last?.presented == server.keyB.spkiSHA256,
                "the last request was not a full handshake with key B: \(handshakes)")
        let problems = await server.keySwitchProblems(s)
        #expect(problems == [], "\(problems.map { "\($0)" } ?? "not measured")")
    }
    @Test func aPinMismatchFoundAfterTheTimeoutIsStillAPinMismatch() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let request = try TransportRequest(method: "GET", url: s.url("/ok"), timeout: .milliseconds(300), pinnedSPKISHA256: server.keyB.spkiSHA256,
                                      purpose: .inference)
        let slow = await PinnedExchange.run(request, anchors: anchors([server.keyA, server.keyB]), sessions: .fullHandshake,
                                      beforeVerify: { Thread.sleep(forTimeInterval: 1.0) })
        #expect((slow.error as? NearAIError)?.code == .bindingSPKIFingerprintMismatch, "\(slow)")
        #expect(slow.verifyCalls == 1)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await s.applicationBytes() == 0)
    }
    @Test func aBodyCutOffWithoutCloseNotifyIsAConnectionLost() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let proxy = try await CuttingProxy.start(upstream: UInt16(s.url("/").port ?? 0), cutAfter: 60_000)
        defer { proxy.close() }
        let url = URL(string: "https://127.0.0.1:\(proxy.port)/big?n=200000")!
        do {
            let r = try await Self.transport([server.keyA]).send(try get(url, pin: server.keyA.spkiSHA256))
            Issue.record("a cut-off body was read as \(r.body.count) bytes")
        } catch let e as URLError {
            #expect(e.code == .networkConnectionLost, "\(e)")
        } catch {
            Issue.record("expected URLError(.networkConnectionLost), got \(error)")
        }
        #expect(proxy.forwardedToClient() >= 60_000, "the proxy forwarded \(proxy.forwardedToClient()) bytes: the cut was not mid-body")
    }
    @Test func aPinnedResponseWithoutFramingIsRefused() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let identity = try #require(server.identity(server.keyA))
        let scripted = try await ScriptedTLSServer.start(identity: identity) { connection, _ in
            connection.send(content: Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nbody".utf8), contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
        }
        defer { scripted.close() }
        do {
            _ = try await Self.transport([server.keyA]).send(try get(scripted.url("/x"), pin: server.keyA.spkiSHA256))
            Issue.record("a body without framing was accepted")
        } catch let e as NearAIError {
            #expect(e.code == .apiTransportFailed && e.details["reason"] == "close_delimited_body", "\(e)")
        }
    }
    @Test func theHeadMustBeWholeWithinItsDeadline() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let identity = try #require(server.identity(server.keyA))
        let firstWrite = Data("HTTP/1.1 200 OK\r\nX-Drip: ".utf8)
        let scripted = try await ScriptedTLSServer.start(identity: identity) { connection, queue in
            connection.send(content: firstWrite, completion: .contentProcessed { _ in })
            @Sendable func drip() {
                queue.asyncAfter(deadline: .now() + 0.05) {
                    connection.send(content: Data("a".utf8), completion: .contentProcessed { error in if error == nil { drip() } })
                }
            }
            drip()
        }
        defer { scripted.close() }
        let timeout = Duration.seconds(30), headDeadline = 1.0
        let request = try TransportRequest(method: "GET", url: scripted.url("/x"), timeout: timeout, pinnedSPKISHA256: server.keyA.spkiSHA256,
                                      purpose: .inference)
        let started = ContinuousClock.now
        let dripped = await PinnedExchange.run(request, anchors: anchors([server.keyA]), sessions: .fullHandshake, headDeadline: headDeadline)
        let elapsed = ContinuousClock.now - started
        let timedOut = dripped.error as? URLError
        #expect(timedOut?.code == .timedOut, "\(dripped)")
        #expect(timedOut?.userInfo[PinnedConnection.timerKey] as? String == "head_deadline", "\(dripped)")
        let received = timedOut?.userInfo[PinnedConnection.receivedBytesKey] as? Int ?? 0
        #expect(received > firstWrite.count, "only \(received) bytes arrived: no dripped byte reached the client")
        #expect(elapsed >= .seconds(headDeadline), "took \(elapsed)")
        #expect(PinnedConnection.minimumHeadDeadline == 30)
    }
    @Test func aHandshakeThatNeverEndsRunsOutTheConnectLimitNotTheRequestsTimeout() async throws {
        #expect(PinnedConnection.connectLimit == 15)
        for drip in [false, true] {
            let stalled = try await StalledServer.start(drip: drip)
            defer { stalled.close() }
            let request = try TransportRequest(method: "POST", url: stalled.url, headers: ["Authorization": "Bearer sk-secret"], body: Data("the prompt".utf8),
                timeout: .seconds(120), pinnedSPKISHA256: Data(count: 32), purpose: .inference)
            let started = ContinuousClock.now
            let ended = await PinnedExchange.run(request, anchors: [], sessions: .fullHandshake, connectLimit: 1)
            #expect(ContinuousClock.now - started < .seconds(100), "drip \(drip)")
            let error = ended.error as? NearAIError
            #expect(error?.code == .apiTransportFailed && error?.details["reason"] == "connect_timeout" && error?.isRetryable == true, "drip \(drip): \(ended)")
            #expect(((error?.cause as? URLError)?.userInfo[PinnedConnection.timerKey] as? String) == "connect", "drip \(drip): \(ended)")
            let types = stalled.recordTypes()
            #expect(!types.isEmpty && !types.contains(23), "drip \(drip): records \(types)")
        }
    }
    @Test func anUnpinnedHandshakeThatNeverEndsRunsOutTheConnectLimitToo() async throws {
        let stalled = try await StalledServer.start(drip: false)
        defer { stalled.close() }
        do {
            _ = try await Self.transport([]).send(TransportRequest(method: "GET", url: stalled.url, timeout: .seconds(120), purpose: .attestation))
            Issue.record("answered")
        } catch {
            #expect((error as? NearAIError)?.details["reason"] == "connect_timeout", "\(error)")
        }
    }
    @Test func theLastLookComesBeforeTheFirstByteOfEachWrite() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let bytes = Mutex<[Int]>([])
        let key = server.keyA.spkiSHA256
        let transport = Self.transport([server.keyA]).lookingBeforeFirstByte { request in
            #expect(request.purpose == .inference && request.pinnedSPKISHA256 == key)
            try await Task.sleep(for: .milliseconds(300))
            let read = await s.applicationBytes()
            bytes.withLock { $0.append(read) }
        }
        _ = try await transport.send(try get(s.url("/ok"), pin: server.keyA.spkiSHA256))
        let first = await s.applicationBytes()
        _ = try await transport.send(try get(s.url("/ok"), pin: server.keyA.spkiSHA256))
        #expect(bytes.withLock { $0 } == [0, first] && first > 0)
        let other = await #expect(throws: NearAIError.self) { try await transport.send(try get(s.url("/ok"), pin: server.keyB.spkiSHA256)) }
        #expect(other?.code == .bindingSPKIFingerprintMismatch)
        #expect(bytes.withLock { $0.count } == 2)
    }
    @Test func aRequestTheLastLookRefusesIsNeverWritten() async throws {
        struct PlaceChanged: Error {}
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let base = Self.transport([server.keyA])
        let request = try get(s.url("/ok"), pin: server.keyA.spkiSHA256)
        await #expect(throws: PlaceChanged.self) { try await base.lookingBeforeFirstByte { _ in throw PlaceChanged() }.send(request) }
        await #expect(throws: CancellationError.self) { try await base.lookingBeforeFirstByte { _ in throw CancellationError() }.send(request) }
        let ended = Mutex(0)
        let endless = base.lookingBeforeFirstByte { _ in
            defer { ended.withLock { $0 += 1 } }
            try await Task.sleep(for: .seconds(600))
        }
        var short = request
        short.timeout = .seconds(2)
        do {
            _ = try await endless.send(short)
            Issue.record("answered")
        } catch {
            #expect(((error as? URLError)?.userInfo[PinnedConnection.timerKey] as? String) == "before_first_byte", "\(error)")
        }
        let call = Task { try await endless.send(request) }
        try await Task.sleep(for: .seconds(1))
        call.cancel()
        let result = await call.result
        #expect(throws: CancellationError.self) { try result.get() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(ended.withLock { $0 } == 2, "a look went on after its request had ended")
        #expect(await s.applicationBytes() == 0)
        #expect(await s.requests().isEmpty)
    }
    @Test func eachPinnedRequestHasAConnectionOfItsOwn() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let t = Self.transport([server.keyA])
        for _ in 0..<3 { _ = try await t.send(try get(s.url("/ok"), pin: server.keyA.spkiSHA256)) }
        #expect(await s.connections() == 3)
        #expect(await s.requests().map(\.connection) == [1, 2, 3])
    }
    @Test func aPinnedPostCarriesItsBodyAndNoHeadersOfItsOwn() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let given: HTTPHeaders = ["Content-Type": "application/json", "X-Request-Purpose": "conformance"]
        let r = try await Self.transport([server.keyA]).send(try TransportRequest(
            method: "POST", url: s.url("/echo-headers"), headers: given, body: Data("{\"a\":1}".utf8),
            pinnedSPKISHA256: server.keyA.spkiSHA256, purpose: .inference))
        #expect(r.status == 200)
        guard let seen = await s.requests().last else { throw NearAIError(.apiTransportFailed) }
        #expect(seen.method == "POST")
        #expect(seen.headers["Content-Length"] == "7")
        #expect(TransportConformance.addedHeaders(seen, given: given).isEmpty, "\(seen.headers)")
    }
    @Test func aPinnedBodyPastTheLimitIsBodyTooLarge() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        defer { Task { await s.close() } }
        let t = Self.transport([server.keyA])
        do {
            _ = try await t.send(try get(s.url("/big?n=4096"), pin: server.keyA.spkiSHA256, max: 1024))
            Issue.record("read past the limit")
        } catch let e as NearAIError {
            #expect(e.code == .apiBodyTooLarge)
        }
        #expect(try await t.send(try get(s.url("/big?n=1024"), pin: server.keyA.spkiSHA256, max: 1024)).body.count == 1024)
    }
    @Test func closingOrCancellingAPinnedRequestClosesItsConnection() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = Self.transport([server.keyA])
        let streamed = try await server.start(key: server.keyA)
        let response = try await t.stream(try get(streamed.url("/head-then-hang"), pin: server.keyA.spkiSHA256))
        #expect(response.status == 200 && response.peerSPKISHA256 == server.keyA.spkiSHA256)
        response.close()
        #expect(await streamed.awaitHangClosed(seconds: 5), "the connection stayed open after close()")
        await streamed.close()
        let hanging = try await server.start(key: server.keyA)
        let call = Task { _ = try await t.send(try get(hanging.url("/hang"), pin: server.keyA.spkiSHA256)) }
        while await !hanging.requests().contains(where: { $0.path == "/hang" }) { try await Task.sleep(for: .milliseconds(10)) }
        call.cancel()
        let result = await call.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(await hanging.awaitHangClosed(seconds: 5), "the connection stayed open after cancellation")
        await hanging.close()
    }
    @Test func aRefusedPinnedConnectionIsATransientError() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try await server.start(key: server.keyA)
        let url = s.url("/ok")
        await s.close()
        try await Task.sleep(for: .milliseconds(100))
        do {
            _ = try await Self.transport([server.keyA]).send(try get(url, pin: server.keyA.spkiSHA256))
            Issue.record("a closed port answered")
        } catch {
            #expect(!(error is NearAIError), "\(error)")
            #expect(isTransientSendError(error), "\(error)")
        }
    }
    @Test func aPinnedTrustFailureIsTransportFailedTLS() async throws {
        let (server, dir) = try URLSessionTransportTests.server()
        defer { try? FileManager.default.removeItem(at: dir) }
        for key in [server.keyA, server.wrongName] {
            let s = try await server.start(key: key)
            let t = key == server.keyA ? Self.transport([server.keyB]) : Self.transport([server.keyA, server.keyB, server.wrongName])
            do {
                _ = try await t.send(try get(s.url("/ok"), pin: key.spkiSHA256))
                Issue.record("accepted \(key.name)")
            } catch let e as NearAIError {
                #expect(e.code == .apiTransportFailed && e.details["reason"] == "tls", "\(key.name): \(e)")
            }
            #expect(await s.applicationBytes() == 0)
            await s.close()
        }
    }
}
}
struct PinnedExchange: CustomStringConvertible {
    var status: Int?
    var error: (any Error)?
    var verified: [Data]
    var verifyCalls: Int
    var outcomeDescription: String { error.map { "\($0)" } ?? "status \(status ?? -1)" }
    func verifiedNames(_ name: (Data?) -> String) -> [String] { verified.map { name($0) } }
    var description: String { "\(outcomeDescription), verify calls \(verifyCalls)" }
    static func run(
        _ request: TransportRequest, anchors: [Data], sessions: PinnedConnection.Sessions, headDeadline: Double? = nil,
        connectLimit: Double = PinnedConnection.connectLimit, beforeVerify: (@Sendable () -> Void)? = nil, sharedOptions: SharedTLSOptions? = nil
    ) async -> PinnedExchange {
        let seen = VerifyCallLog()
        var result = PinnedExchange(status: nil, error: nil, verified: [], verifyCalls: 0)
        do {
            let exchange = try PinnedConnection(
                request: request, pin: request.pinnedSPKISHA256.map { [UInt8]($0) } ?? [], trustAnchorsDER: anchors, sessions: sessions, headDeadline: headDeadline,
                connectLimit: connectLimit,
                onVerify: { key in seen.append(key) }, beforeVerify: beforeVerify, sharedOptions: sharedOptions)
            let response = try await PinnedConnection.stream(exchange)
            result.status = response.status
            for try await _ in response.body {}
        } catch {
            result.error = error
        }
        let calls = seen.calls()
        result.verifyCalls = calls.count
        result.verified = calls.compactMap { $0.map { Data($0) } }
        return result
    }
}
private final class VerifyCallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [[UInt8]?] = []
    func append(_ key: [UInt8]?) { lock.withLock { seen.append(key) } }
    func calls() -> [[UInt8]?] { lock.withLock { seen } }
}
final class StalledServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "stalled-server")
    private let drip: Bool
    private var listener: NWListener?
    private var open: [NWConnection] = []
    private var received = Data()
    private var port: UInt16 = 0
    private init(drip: Bool) { self.drip = drip }
    static func start(drip: Bool) async throws -> StalledServer {
        let server = StalledServer(drip: drip)
        let parameters = NWParameters.tcp
        let (listener, port) = try await LoopbackListener.start(parameters, queue: server.queue) { server.accept($0) }
        server.queue.sync {
            server.listener = listener
            server.port = port.rawValue
        }
        return server
    }
    var url: URL { URL(string: "https://127.0.0.1:\(queue.sync { port })/ok")! }
    func recordTypes() -> [Int] {
        let bytes = [UInt8](queue.sync { received })
        var types: [Int] = [], at = 0
        while at + 5 <= bytes.count {
            types.append(Int(bytes[at]))
            at += 5 + Int(bytes[at + 3]) << 8 + Int(bytes[at + 4])
        }
        return types
    }
    func close() {
        queue.sync {
            listener?.cancel()
            for connection in open { connection.cancel() }
            open.removeAll()
        }
    }
    private func accept(_ client: NWConnection) {
        open.append(client)
        client.start(queue: queue)
        read(client)
        if drip { client.send(content: Data([0x16, 3, 3, 0x40, 0]), completion: .contentProcessed { [self] _ in dripOn(client) }) }
    }
    private func read(_ client: NWConnection) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, done, error in
            if let data { received.append(data) }
            if !done && error == nil { read(client) }
        }
    }
    private func dripOn(_ client: NWConnection) {
        queue.asyncAfter(deadline: .now() + 0.05) { [self] in
            client.send(content: Data([2]), completion: .contentProcessed { [self] error in if error == nil { dripOn(client) } })
        }
    }
}
final class ScriptedTLSServer: @unchecked Sendable {
    let queue = DispatchQueue(label: "scripted-tls-server")
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var port: UInt16 = 0
    private let script: @Sendable (NWConnection, DispatchQueue) -> Void
    private init(script: @escaping @Sendable (NWConnection, DispatchQueue) -> Void) {
        self.script = script
    }
    static func start(identity: SecIdentity, script: @escaping @Sendable (NWConnection, DispatchQueue) -> Void) async throws -> ScriptedTLSServer {
        let server = ScriptedTLSServer(script: script)
        let tls = NWProtocolTLS.Options()
        guard let secIdentity = sec_identity_create(identity) else { throw NearAIError(.apiTransportFailed) }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let (listener, port) = try await LoopbackListener.start(parameters, queue: server.queue) { connection in
            server.connections.append(connection)
            connection.start(queue: server.queue)
            server.readHead(connection, Data())
        }
        server.queue.sync {
            server.listener = listener
            server.port = port.rawValue
        }
        return server
    }
    func url(_ path: String) -> URL { URL(string: "https://127.0.0.1:\(queue.sync { port })\(path)")! }
    func close() {
        queue.sync {
            listener?.cancel()
            for c in connections { c.cancel() }
            connections.removeAll()
        }
    }
    private func readHead(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                script(connection, queue)
            } else if !isComplete && error == nil {
                readHead(connection, buffer)
            }
        }
    }
}
final class CuttingProxy: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cutting-proxy")
    private let upstream: UInt16
    private let cutAfter: Int
    private var listener: NWListener?
    private var open: [NWConnection] = []
    private var forwarded = 0
    private(set) var port: UInt16 = 0
    private init(upstream: UInt16, cutAfter: Int) {
        self.upstream = upstream
        self.cutAfter = cutAfter
    }
    static func start(upstream: UInt16, cutAfter: Int) async throws -> CuttingProxy {
        let proxy = CuttingProxy(upstream: upstream, cutAfter: cutAfter)
        let parameters = NWParameters.tcp
        let (listener, port) = try await LoopbackListener.start(parameters, queue: proxy.queue) { proxy.accept($0) }
        proxy.queue.sync {
            proxy.listener = listener
            proxy.port = port.rawValue
        }
        return proxy
    }
    func forwardedToClient() -> Int { queue.sync { forwarded } }
    func close() {
        queue.sync {
            listener?.cancel()
            for c in open { c.cancel() }
            open.removeAll()
        }
    }
    private func accept(_ client: NWConnection) {
        let server = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: upstream)!, using: .tcp)
        open += [client, server]
        client.start(queue: queue)
        server.start(queue: queue)
        pumpToServer(client, server)
        pumpToClient(server, client)
    }
    private func pumpToServer(_ client: NWConnection, _ server: NWConnection) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty { server.send(content: data, completion: .contentProcessed { _ in }) }
            if isComplete || error != nil { return }
            pumpToServer(client, server)
        }
    }
    private func pumpToClient(_ server: NWConnection, _ client: NWConnection) {
        server.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            guard let data, !data.isEmpty else {
                if isComplete || error != nil { client.cancel() } else { pumpToClient(server, client) }
                return
            }
            let room = cutAfter - forwarded
            let part = data.prefix(room)
            forwarded += part.count
            if forwarded >= cutAfter {
                client.send(content: part, completion: .contentProcessed { _ in
                    client.cancel()
                    server.cancel()
                })
                return
            }
            client.send(content: part, completion: .contentProcessed { _ in })
            if isComplete || error != nil { client.cancel() } else { pumpToClient(server, client) }
        }
    }
}
#endif
