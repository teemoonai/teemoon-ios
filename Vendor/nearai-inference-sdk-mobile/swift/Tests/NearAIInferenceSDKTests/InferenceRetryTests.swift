import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct RetryPolicyTests {
    let now = Date(timeIntervalSince1970: 1_797_724_800)

    static func json(_ path: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(Repo.bytes(path))) as! [String: Any]
    }

    static func headers(_ map: [String: String]) -> HTTPHeaders { HTTPHeaders(map.map { ($0.key, $0.value) }) }

    static func decisionJSON(_ d: RetryDecision) -> [String: Int64] {
        switch d {
        case .no: return ["no": 0]
        case .backoff: return ["backoff": 0]
        case .after(let delay):
            let c = delay.components
            return ["after": c.seconds * 1_000_000_000 + c.attoseconds / 1_000_000_000]
        }
    }

    static func expected(_ e: [String: Any]) -> [String: Int64] {
        let decision = e["decision"] as! String
        return [decision: (e["delay_ns"] as? NSNumber)?.int64Value ?? 0]
    }

    @Test func crossCheckCasesGiveTheExpectedDecision() throws {
        let cases = Self.json("verifier-fixtures/high-level/cases/retry-decisions.json")["cases"] as! [[String: Any]]
        #expect(cases.count >= 100)
        var results: [[String: Any]] = []
        for c in cases {
            let id = c["id"] as! String
            let d = responseRetryDelay(status: c["status"] as! Int, headers: Self.headers(c["headers"] as! [String: String]), now: now)
            #expect(Self.decisionJSON(d) == Self.expected(c["expect"] as! [String: Any]), "\(id)")
            var r: [String: Any] = ["id": id]
            switch d {
            case .no: r["decision"] = "no"
            case .backoff: r["decision"] = "backoff"
            case .after: r["decision"] = "after"; r["delay_ns"] = Self.decisionJSON(d)["after"]!
            }
            results.append(r)
        }
        if let out = ProcessInfo.processInfo.environment["CROSS_CHECK_HIGH_LEVEL_OUT"] {
            let dir = URL(fileURLWithPath: out).appendingPathComponent("swift")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: ["name": "retry-decisions", "results": results], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: dir.appendingPathComponent("retry-decisions.json"))
        }
    }

    @Test func numbersAreDigitsWithAtMostOneDot() {
        for raw in ["NaN", "nan", "Inf", "+Inf", "-Inf", "Infinity", "1e3", "1E3", "1e-3", "+5", "-5", "-0", "5d", "5s", "0x10", "0x1p3", "1_000", " 5", "5 ", ".", "", "1.2.3", "١"] {
            #expect(parseRetryNumber(raw) == nil, "\(raw)")
        }
        #expect(parseRetryNumber("5") == 5)
        #expect(parseRetryNumber(".5") == 0.5)
        #expect(parseRetryNumber("5.") == 5)
        #expect(parseRetryNumber(String(repeating: "9", count: 400)) == .infinity)
    }

    @Test func overflowMeansDoNotRetry() {
        for raw in [String(repeating: "9", count: 400), "18446744073709551616", "9223372036854775808", "121"] {
            #expect(responseRetryDelay(status: 429, headers: Self.headers(["retry-after": raw]), now: now) == .no)
            #expect(responseRetryDelay(status: 429, headers: Self.headers(["retry-after-ms": raw + "000"]), now: now) == .no)
        }
    }

    @Test func capIsInclusiveAtTwoMinutes() {
        #expect(responseRetryDelay(status: 429, headers: ["retry-after": "120"], now: now) == .after(.seconds(120)))
        #expect(responseRetryDelay(status: 429, headers: ["retry-after-ms": "120000"], now: now) == .after(.seconds(120)))
        #expect(responseRetryDelay(status: 429, headers: ["retry-after-ms": "120000.001"], now: now) == .no)
    }

    @Test func httpDatesInThePastAreZeroAndInTheFutureAreTheDistance() {
        func at(_ raw: String) -> RetryDecision { responseRetryDelay(status: 503, headers: ["retry-after": raw], now: now) }
        #expect(at("Sat, 19 Dec 2026 23:59:59 GMT") == .after(.zero))
        #expect(at("Sun, 20 Dec 2026 00:00:00 GMT") == .after(.zero))
        #expect(at("Sun, 20 Dec 2026 00:00:01 GMT") == .after(.seconds(1)))
        #expect(at("Sun, 20 Dec 2026 00:02:00 GMT") == .after(.seconds(120)))
        #expect(at("Sun, 20 Dec 2026 00:02:01 GMT") == .no)
        #expect(at("Sunday, 20-Dec-26 00:01:30 GMT") == .after(.seconds(90)))
        #expect(at("Sun Dec 20 00:01:30 2026") == .after(.seconds(90)))
        #expect(at("Sun, 20 Dec 2026 00:00:00.5 GMT") == .after(.milliseconds(500)))
        #expect(at("Fri, 31 Dec 9999 23:59:59 GMT") == .no)
    }

    @Test func httpDateParserMatchesGoOnKnownInstants() {
        func epoch(_ s: Int64) -> HTTPDate.Instant { HTTPDate.Instant(seconds: s, nanos: 0) }
        #expect(parseHTTPDate("Sun, 06 Nov 1994 08:49:37 GMT") == epoch(784_111_777))
        #expect(parseHTTPDate("Sunday, 06-Nov-94 08:49:37 GMT") == epoch(784_111_777))
        #expect(parseHTTPDate("Sun Nov  6 08:49:37 1994") == epoch(784_111_777))
        #expect(parseHTTPDate("Friday, 31-Dec-68 23:59:59 GMT") == epoch(3_124_223_999))
        #expect(parseHTTPDate("Friday, 31-Dec-69 23:59:59 GMT") == epoch(-1))
        #expect(parseHTTPDate("Tue, 29 Feb 2000 00:00:00 GMT") == epoch(951_782_400))
        #expect(parseHTTPDate("Sat, 01 Jan 0000 00:00:00 GMT") == epoch(-62_167_219_200))
        #expect(parseHTTPDate("Thu, 29 Feb 1900 00:00:00 GMT") == nil)
        #expect(parseHTTPDate("Sun, 06 Nov 1994 08:49:37 GMT ") == nil)
    }

    @Test func backoffIsUpstreamsFormula() {
        #expect(backoffDelay(attempt: 0, random: 0) == .milliseconds(500))
        #expect(backoffDelay(attempt: 1, random: 0) == .seconds(1))
        #expect(backoffDelay(attempt: 4, random: 0) == .seconds(8))
        #expect(backoffDelay(attempt: 9, random: 0) == .seconds(8))
        #expect(backoffDelay(attempt: 0, random: 1) == .milliseconds(375))
        let almostOne = 0.9999999999999999
        #expect(backoffDelay(attempt: 4, random: almostOne) >= .seconds(6) && backoffDelay(attempt: 4, random: almostOne) <= .seconds(8))
        #expect(backoffDelay(attempt: -1, random: 0) == .milliseconds(250))
    }

    @Test func aConnectTimeoutIsTransient() {
        let timedOut = connectTimeout(cause: URLError(.timedOut))
        #expect(timedOut.code == .apiTransportFailed && timedOut.details == ["reason": "connect_timeout"] && timedOut.isRetryable)
        #expect(isTransientSendError(timedOut))
        #expect((InferenceEngine.classifySendError(timedOut) as? TransientSend).map { isConnectTimeout($0.underlying) } == true)
        for other in [NearAIError(.apiTransportFailed, details: ["reason": "tls"]), NearAIError(.apiInvalidInput, details: ["reason": "connect_timeout"])] {
            #expect(!isTransientSendError(other))
            #expect(InferenceEngine.classifySendError(other) is NearAIError)
        }
    }

    @Test func transientSendErrorsAreUpstreamsList() {
        let transient: [any Error] = [
            URLError(.timedOut), URLError(.cannotFindHost), URLError(.dnsLookupFailed), URLError(.cannotConnectToHost),
            URLError(.networkConnectionLost), URLError(.notConnectedToInternet), POSIXError(.ECONNRESET), POSIXError(.ECONNREFUSED),
            POSIXError(.EPIPE), POSIXError(.ENETUNREACH), POSIXError(.EHOSTUNREACH),
        ]
        for e in transient { #expect(isTransientSendError(e), "\(e)") }
        let permanent: [any Error] = [
            URLError(.serverCertificateUntrusted), URLError(.secureConnectionFailed), URLError(.cancelled), URLError(.badURL),
            NearAIError(.apiTransportFailed, cause: URLError(.cannotConnectToHost)), CancellationError(), POSIXError(.EACCES),
        ]
        for e in permanent { #expect(!isTransientSendError(e), "\(e)") }
    }

    @Test func transientSendErrorsAreFoundInUnderlyingErrors() {
        func under(_ code: URLError.Code, _ underlying: any Error) -> URLError { URLError(code, userInfo: [NSUnderlyingErrorKey: underlying]) }
        let transient: [any Error] = [
            under(.secureConnectionFailed, POSIXError(.ECONNRESET)),
            under(.secureConnectionFailed, NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ETIMEDOUT.rawValue))),
            under(.secureConnectionFailed, URLError(.networkConnectionLost)),
            under(.unknown, under(.secureConnectionFailed, POSIXError(.EPIPE))),
            NSError(domain: "wrapped", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)]),
        ]
        for e in transient { #expect(isTransientSendError(e), "\(e)") }
        let permanent: [any Error] = [
            under(.serverCertificateUntrusted, POSIXError(.ECONNRESET)),
            under(.secureConnectionFailed, URLError(.serverCertificateHasBadDate)),
            under(.secureConnectionFailed, NSError(domain: "other", code: 9)),
            under(.cancelled, POSIXError(.ECONNRESET)),
        ]
        for e in permanent { #expect(!isTransientSendError(e), "\(e)") }
    }

    static func response(_ status: Int, _ headers: HTTPHeaders = [:]) -> TransportResponse { TransportResponse(status: status, headers: headers) }

    @Test func upstreamFixtureHTTPDecisions() async throws {
        let fixture = Self.json("test-fixtures/inference-retry.json")
        let url = "https://cloud-api.near.ai/v1/chat/completions"
        for c in fixture["http_decisions"] as! [[String: Any]] {
            let status = c["status"] as! Int
            let transport = FixtureTransport([.init("POST", url,
                .response(status: status, headers: Self.headers(c["headers"] as! [String: String])), .response(status: 200))])
            let request = try TransportRequest(method: "POST", url: URL(string: url)!, body: Data("{}".utf8), purpose: .inference)
            let result = try await retryInference(maxRetries: 1, clock: FixedClock()) { try await transport.send(request) }
            let sends = c["sends"] as! Int
            #expect(transport.count("POST", url) == sends, "\(c)")
            #expect(result.status == (sends == 1 ? status : 200), "\(c)")
        }
    }

    @Test func upstreamFixtureSendCounts() async throws {
        let fixture = Self.json("test-fixtures/inference-retry.json")
        for c in fixture["send_counts"] as! [[String: Any]] {
            let client = c["client"] as? Int
            let perCall = c["request"] as? Int
            let sends = Counter()
            let clock = FixedClock()
            let result = try await retryInference(maxRetries: perCall ?? client ?? 0, clock: clock) {
                sends.increment()
                return Self.response(503, ["Retry-After-Ms": "1"])
            }
            #expect(sends.value == c["sends"] as! Int, "\(c)")
            #expect(result.status == 503)
            #expect(clock.sleeps.allSatisfy { $0 == .milliseconds(1) })
        }
    }

    @Test func serverDelayThenExponentialBackoff() async throws {
        let clock = FixedClock()
        let times = Recorder<ContinuousClock.Instant>()
        let result = try await retryInference(maxRetries: 3, clock: clock, random: { 0.5 }) {
            let n = times.append(clock.monotonic())
            switch n {
            case 1: return Self.response(503, ["retry-after-ms": "25"])
            case 4: return Self.response(200)
            default: return Self.response(503)
            }
        }
        let t = times.values
        #expect(result.status == 200)
        #expect(t.count == 4)
        #expect(t[1] - t[0] == .milliseconds(25))
        for (i, base) in [Duration.seconds(1), .seconds(2)].enumerated() {
            let d = t[i + 2] - t[i + 1]
            #expect(d >= base * 3 / 4 && d <= base, "backoff \(d)")
        }
    }

    @Test func negativeRetriesAreInvalidInputBeforeAnySend() async {
        let sends = Counter()
        await #expect(throws: NearAIError.self) {
            _ = try await retryInference(maxRetries: -1, clock: FixedClock()) { sends.increment(); return Self.response(200) }
        }
        do {
            _ = try await retryInference(maxRetries: -1, clock: FixedClock()) { Self.response(200) }
        } catch let e as NearAIError {
            #expect(e.code == .apiInvalidInput)
            #expect(e.details == ["field": "MaxRetries"])
        } catch {
            Issue.record("unexpected \(error)")
        }
        #expect(sends.value == 0)
    }

    @Test func transientFailureIsRetriedAndOtherFailuresAreNot() async throws {
        let sends = Counter()
        let ok = try await retryInference(maxRetries: 1, clock: FixedClock()) {
            if sends.increment() == 1 { throw URLError(.cannotConnectToHost) }
            return Self.response(200)
        }
        #expect(ok.status == 200)
        #expect(sends.value == 2)
        let tls = Counter()
        await #expect(throws: URLError.self) {
            _ = try await retryInference(maxRetries: 3, clock: FixedClock()) { tls.increment(); throw URLError(.serverCertificateUntrusted) }
        }
        #expect(tls.value == 1)
        let refused = Counter()
        await #expect(throws: URLError.self) {
            _ = try await retryInference(maxRetries: 2, clock: FixedClock()) { refused.increment(); throw URLError(.cannotConnectToHost) }
        }
        #expect(refused.value == 3)
    }

    @Test func aDelayAboveTheCapReturnsTheResponseWithoutRetrying() async throws {
        let sends = Counter()
        let clock = FixedClock()
        let result = try await retryInference(maxRetries: 5, clock: clock) { sends.increment(); return Self.response(429, ["retry-after": "121"]) }
        #expect(sends.value == 1)
        #expect(result.status == 429)
        #expect(clock.sleeps.isEmpty)
    }

    @Test func cancellationDuringTheWaitStopsAtOnceAndIsNotWrapped() async throws {
        struct RealClock: SDKClock {
            func now() -> Date { Date(timeIntervalSince1970: 1_797_724_800) }
            func monotonic() -> ContinuousClock.Instant { ContinuousClock.now }
            func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
        }
        let sends = Counter()
        let call = Task {
            try await retryInference(maxRetries: 2, clock: RealClock()) { sends.increment(); return Self.response(429, ["Retry-After": "120"]) }
        }
        while sends.value == 0 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
        call.cancel()
        let outcome = await call.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        #expect(sends.value == 1)
    }
}

@Suite struct InferenceRetryTests {
    @Test func aRefusedRequestIsSentAsOftenAsUpstreamsFixtureSays() async throws {
        for route in InferenceEngineTests.retryFixture.list("routes") where route.str("endpoint") != "systemone" {
            for count in InferenceEngineTests.retryFixture.list("send_counts") {
                let world = ClientWorld()
                let endpoint = route.str("endpoint")
                world.cloud.script(endpoint, [.json("{}", status: 503, headers: [("Retry-After-Ms", "1")])])
                let client = try world.client { if let n = count["client"] as? Int { $0.maxRetries = n } }
                let reply = try await client.send(inferenceRequest(endpoint, InferenceEngineTests.body(endpoint, stream: route.bool("stream"))), maxRetries: count["request"] as? Int)
                #expect(reply.status == 503)
                #expect(world.cloud.requests(to: "/" + endpoint).count == count.int("sends"), "\(endpoint) \(count)")
                #expect(world.clock.sleeps == Array(repeating: .milliseconds(1), count: count.int("sends") - 1))
                await closed(client)
            }
        }
    }

    @Test func aResponseIsRetriedOnlyWhenUpstreamsFixtureSays() async throws {
        for decision in InferenceEngineTests.retryFixture.list("http_decisions") {
            let world = ClientWorld()
            let headers = (decision["headers"] as! [String: String]).map { ($0.key, $0.value) }
            world.cloud.script("chat/completions", [.json("{}", status: decision.int("status"), headers: headers), .json(chatJSON)])
            let client = try world.client { $0.maxRetries = 1 }
            let reply = try await client.send(inferenceRequest())
            #expect(world.cloud.requests(to: "/chat/completions").count == decision.int("sends"), "\(decision)")
            if decision.int("sends") == 1 {
                #expect(reply.status == decision.int("status"))
            } else {
                #expect(reply.status == 200)
                _ = try await client.verifyResponse(id: "chat-1")
            }
            await closed(client)
        }
    }

    @Test func aFailedSendIsRepeatedOnlyForATransientFailureAndOnlyWhenAsked() async throws {
        let cases: [(TestCloud.Failure, Int, Int)] = [
            (.reset, 0, 1), (.reset, 1, 2), (.timeout, 1, 2), (.certificate, 3, 1), (.other, 3, 1),
        ]
        for (failure, retries, sends) in cases {
            let world = ClientWorld()
            world.cloud.script("chat/completions", [.failure(failure), .json(chatJSON)])
            let client = try world.client { $0.maxRetries = retries }
            if sends == 2 {
                let reply = try await client.send(inferenceRequest())
                #expect(reply.status == 200)
                _ = try await client.verifyResponse(id: "chat-1")
                #expect(world.clock.sleeps == [.milliseconds(500)])
            } else {
                await expectCodeAsync(.apiTransportFailed) { _ = try await client.send(inferenceRequest()) }
            }
            #expect(world.cloud.requests(to: "/chat/completions").count == sends, "\(failure) with \(retries)")
            await closed(client)
        }
    }

    @Test func aReplyThatBreaksWhileItIsReadIsNeverSentAgain() async throws {
        for stream in [false, true] {
            let world = ClientWorld()
            var broken = stream ? TestCloud.Reply.events(chatEvents) : TestCloud.Reply.json(chatJSON)
            broken.chunk = 5
            broken.dropAfter = 10
            world.cloud.script("chat/completions", [broken, .json(chatJSON)])
            let client = try world.client { $0.maxRetries = 3 }
            await expectCodeAsync(.apiTransportFailed) { _ = try await client.send(inferenceRequest()) }
            #expect(world.cloud.requests(to: "/chat/completions").count == 1)
            await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
            #expect(client.engine.snapshot.responses.isEmpty)
            await closed(client)
        }
    }

    @Test func backoffDoublesFromHalfASecondAndAServerDelayIsTaken() async throws {
        let world = ClientWorld()
        world.cloud.script(
            "chat/completions",
            [.json("{}", status: 503, headers: [("retry-after-ms", "25")]), .json("{}", status: 503), .json("{}", status: 503), .json(chatJSON)])
        let client = try world.client { $0.maxRetries = 3 }
        let reply = try await client.send(inferenceRequest())
        #expect(reply.status == 200)
        #expect(world.clock.sleeps == [.milliseconds(25), .seconds(1), .seconds(2)])
        await closed(client)
    }

    @Test func aRetryAsksForTheSessionAgainSoItNeverUsesAKeyTheCurrentVerificationDidNotAccept() async throws {
        let world = ClientWorld(.init(tee: true))
        let cloud = world.cloud
        var refusal = TestCloud.Reply.json("{}", status: 503, headers: [("Retry-After", "5")])
        refusal.then = {
            var options = cloud.options
            options.signer = TestCloud.Signer(seed: [UInt8](repeating: 9, count: 32))
            options.spki = [UInt8](repeating: 0xa5, count: 32)
            cloud.options = options
        }
        world.cloud.script("chat/completions", [refusal, .json(chatJSON)])
        let client = try world.client {
            $0.maxRetries = 1
            $0.attestationTTL = .seconds(3)
        }
        let oldKey = world.cloud.options.signer.address
        let reply = try await client.send(inferenceRequest())
        #expect(reply.status == 200)
        let attempts = world.cloud.requests(to: "/chat/completions")
        #expect(attempts.count == 2)
        #expect(attempts[0].pin == Data([UInt8](repeating: 0x5a, count: 32)) && attempts[0].headers["X-Model-Pub-Key"] == oldKey)
        #expect(attempts[1].pin == Data([UInt8](repeating: 0xa5, count: 32)))
        #expect(attempts[1].headers["X-Model-Pub-Key"] == world.cloud.options.signer.address && attempts[1].headers["X-Model-Pub-Key"] != oldKey)
        #expect(world.cloud.gatewayReports == 2)
        await closed(client)
    }
}
