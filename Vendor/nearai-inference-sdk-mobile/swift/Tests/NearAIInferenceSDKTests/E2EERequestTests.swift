import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct E2EEHardeningTests {
    let fx = fixture("test-fixtures/e2ee-v4.json") as! [String: Any]

    private func modelKey(_ algo: SigningAlgorithm) -> E2EEModelKey {
        E2EEModelKey(signingAlgorithm: algo, publicKey: fx.obj("suites").obj(algo.rawValue).str("model_public_key_hex"))
    }

    @Test func loggingAPreparedRequestOrItsKeyShowsNoKeyMaterial() throws {
        for algo in SigningAlgorithm.allCases {
            let key = try E2EEKey.generate(algo, entropy: SystemEntropy())
            var dumpedKey = ""
            dump(key, to: &dumpedKey)
            for shown in ["\(key)", String(describing: key), String(reflecting: key), dumpedKey, "\([key])", "\(Optional(key) as Any)"] {
                #expect(!shown.contains("secret"), "\(shown)")
                #expect(!shown.contains("\(key.secret)"), "\(shown)")
                #expect(!shown.contains("\(key.secret[0]), \(key.secret[1]), \(key.secret[2]), \(key.secret[3])"), "\(shown)")
            }
            #expect("\(key)" == "E2EEKey(\(algo.rawValue))")
            for version in E2EEVersion.allCases {
                let prepared = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[{"role":"user","content":"hi"}]}"#), key: modelKey(algo), version: version)
                var dumped = ""
                dump(prepared, to: &dumped)
                var dumpedInside = ""
                dump(["prepared": prepared], to: &dumpedInside)
                for shown in ["\(prepared)", String(describing: prepared), String(reflecting: prepared), dumped, dumpedInside, "\([prepared])"] {
                    for name in ["secret", "v4Shared", "v4Nonce", "E2EEKey"] {
                        #expect(!shown.contains(name), "\(name) in \(shown.prefix(300))")
                    }
                    #expect(shown.range(of: #"\d+, \d+, \d+, \d+"#, options: .regularExpression) == nil, "\(shown.prefix(300))")
                }
                #expect("\(prepared)" == "PreparedE2EEChatRequest(v\(version.rawValue), \(algo.rawValue))")
                #expect(Mirror(reflecting: prepared).children.isEmpty)
            }
        }
    }

    @Test func aCancelledConsumerIsToldSoAndNeverSeesACleanEnd() async throws {
        let v3 = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v3)
        let source = bodyStream([utf8(": one\n\n"), utf8(": two\n\n"), utf8(": three\n\n")])
        let outcome = await Task { () -> String in
            var seen = 0
            do {
                for try await _ in v3.decryptSSE(source) {
                    seen += 1
                    if seen == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                }
                return "ended cleanly after \(seen)"
            } catch is CancellationError {
                return "cancelled after \(seen)"
            } catch {
                return "failed after \(seen): \(error)"
            }
        }.value
        #expect(outcome == "cancelled after 1")
        for version in E2EEVersion.allCases {
            let prepared = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: version)
            let early = Task { () -> String in
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    for try await _ in prepared.decryptSSE(bodyStream([utf8(": one\n\n")])) {}
                    return "ended cleanly"
                } catch is CancellationError {
                    return "cancelled"
                } catch {
                    return "failed: \(error)"
                }
            }
            #expect(await early.value == "cancelled", "v\(version.rawValue)")
        }
    }

    @Test func afterTheSourceFailedEveryLaterReadFails() async throws {
        struct Broken: Error {}
        struct BreaksOnce: AsyncSequence, AsyncIteratorProtocol {
            var left: [Data]
            var broke = false
            func makeAsyncIterator() -> BreaksOnce { self }
            mutating func next() async throws -> Data? {
                if !left.isEmpty { return left.removeFirst() }
                if !broke {
                    broke = true
                    throw Broken()
                }
                return nil
            }
        }
        let v3 = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v3)
        var reader = v3.decryptSSE(BreaksOnce(left: [Data(": one\n\n: tw".utf8)])).makeAsyncIterator()
        #expect(try await reader.next().map { String(decoding: $0, as: UTF8.self) } == ": one\n\n")
        await #expect(throws: Broken.self) { _ = try await reader.next() }
        await #expect(throws: Broken.self) { _ = try await reader.next() }
        await #expect(throws: Broken.self) { _ = try await reader.next() }
    }

    @Test func anySequenceOfDataIsReadAndACancelledOneNeverEndsCleanly() async throws {
        struct Broken: Error {}
        struct Pieces: AsyncSequence, AsyncIteratorProtocol {
            var left: [Data]
            var breaks = false
            func makeAsyncIterator() -> Pieces { self }
            mutating func next() async throws -> Data? {
                if left.isEmpty && breaks { throw Broken() }
                if Task.isCancelled || left.isEmpty { return nil }
                return left.removeFirst()
            }
        }
        let v3 = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v3)
        let pieces = [": o", "ne\n\n: two\n", "\n"].map { Data($0.utf8) }
        let received = Mutex(Data())
        let recorded = bodyStream(pieces.map { [UInt8]($0) }).map { chunk in
            received.withLock { $0.append(chunk) }
            return chunk
        }
        var seen: [String] = []
        for try await record in v3.decryptSSE(recorded) { seen.append(String(decoding: record, as: UTF8.self)) }
        #expect(seen == [": one\n\n", ": two\n\n"])
        #expect(received.withLock { $0 } == Data(pieces.joined()))
        seen = []
        await #expect(throws: Broken.self) {
            for try await record in v3.decryptSSE(Pieces(left: pieces, breaks: true)) { seen.append(String(decoding: record, as: UTF8.self)) }
        }
        #expect(seen == [": one\n\n", ": two\n\n"])
        let outcome = await Task { () -> String in
            let cancelling = Pieces(left: [Data()] + pieces).map { chunk in
                withUnsafeCurrentTask { $0?.cancel() }
                return chunk
            }
            do {
                for try await _ in v3.decryptSSE(cancelling) {}
                return "ended cleanly"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "failed: \(error)"
            }
        }.value
        #expect(outcome == "cancelled")
    }

    @Test func aSecondReaderIsRefusedWhileTheFirstWaits() async throws {
        let v3 = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v3)
        let reads = Mutex(0)
        let (gate, open) = AsyncStream<Void>.makeStream()
        let source = HTTPBodyStream(unfolding: {
            let read = reads.withLock { n -> Int in n += 1; return n }
            if read == 1 {
                for await _ in gate { break }
                return Data(": one\n\n".utf8)
            }
            return nil
        })
        let stream = v3.decryptSSE(source)
        let first = Task { () -> [String] in
            var seen: [String] = []
            for try await record in stream { seen.append(String(decoding: record, as: UTF8.self)) }
            return seen
        }
        while reads.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(1)) }
        let second = await Task { () -> String in
            do {
                for try await _ in stream {}
                return "read"
            } catch let error as NearAIError {
                return error.code == .apiInvalidInput && error.details["reason"] == "concurrent_iteration" ? "refused" : "failed: \(error)"
            } catch {
                return "failed: \(error)"
            }
        }.value
        #expect(second == "refused")
        #expect(reads.withLock { $0 } == 1, "the second reader reached the source while the first was reading it")
        open.yield()
        #expect(try await first.value == [": one\n\n"], "the first reader is not disturbed")
    }

    @Test func aClockThatAnswersNoTimeIsAnInvalidInputNotATrap() throws {
        struct OddClock: SDKClock {
            let seconds: Double
            func now() -> Date { Date(timeIntervalSince1970: seconds) }
            func monotonic() -> ContinuousClock.Instant { ContinuousClock.now }
            func sleep(for duration: Duration) async throws {}
        }
        for seconds in [Double.nan, .infinity, -.infinity, 1e19, -1e19, 9_223_372_036_854_775_808.0] {
            expectCode(.apiInvalidInput, "\(seconds)") {
                _ = try PreparedE2EEChatRequest(
                    request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v4, clock: OddClock(seconds: seconds))
            }
            _ = try PreparedE2EEChatRequest(
                request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v3, clock: OddClock(seconds: seconds))
            let headers: HTTPHeaders = ["Retry-After": "Wed, 21 Oct 2037 07:28:00 GMT"]
            #expect(responseRetryDelay(status: 503, headers: headers, now: Date(timeIntervalSince1970: seconds)) == .no, "\(seconds)")
            _ = backoffDelay(attempt: 3, random: seconds)
        }
        #expect(backoffDelay(attempt: 0, random: .nan) == .zero)
        #expect(backoffDelay(attempt: 0, random: 0) == .milliseconds(500))
    }

    @Test func aChunkOfManyRecordsIsHandedOnInProportion() async throws {
        for count in [0, 1, 1000, 1_000_000] {
            var ready = ReadyRecords()
            ready.load([[UInt8]](repeating: [0x3a], count: count))
            var handed = 0
            while ready.next() != nil { handed += 1 }
            #expect(handed == count && ready.touches == 2 * count && ready.next() == nil, "\(count)")
            ready.load([[1], [2]])
            #expect(ready.next() == [1] && ready.next() == [2] && ready.next() == nil && ready.touches == 2 * count + 4)
        }
        let prepared = try PreparedE2EEChatRequest(request: chatRequest(#"{"model":"m","messages":[]}"#), key: modelKey(.ed25519), version: .v3)
        for count in [100_000, 400_000] {
            var wire: [UInt8] = []
            wire.reserveCapacity(count * 8)
            for index in 0..<count { wire += utf8(":\(index % 10)\n\n") }
            let pulls = Mutex(0)
            let chunks = Mutex([Data(wire)])
            let source = HTTPBodyStream(unfolding: {
                pulls.withLock { $0 += 1 }
                return chunks.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            })
            var records = 0
            var bytes = 0
            var inOrder = true
            for try await piece in prepared.decryptSSE(source) {
                inOrder = inOrder && piece.elementsEqual(utf8(":\(records % 10)\n\n"))
                records += 1
                bytes += piece.count
            }
            #expect(records == count && bytes == wire.count && inOrder)
            #expect(pulls.withLock { $0 } == 2, "\(count) records are one chunk: \(pulls.withLock { $0 }) pulls")
        }
        let source = Repo.text("swift/Sources/NearAIInferenceSDK/E2EE/PreparedE2EEChatRequest.swift")
        let pump = try #require(source.range(of: "fileprivate final class SSEPump").map { String(source[$0.lowerBound...]) })
        #expect(pump.contains("ready.next()") && pump.contains("private var ready = ReadyRecords()"))
        #expect(!pump.contains("removeFirst") && !pump.contains("remove(at:") && !pump.contains("dropFirst"))
    }
}

let plainRequest = #"{"model":"canonical/model","messages":[{"role":"user","content":"review"}]}"#

let streamRequest = #"{"model":"canonical/model","stream":true,"messages":[{"role":"user","content":"review"}]}"#

@Suite struct InferenceEngineE2EETests {
    func expectSealed(_ seen: TestCloud.Seen, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!text(seen.body).contains("review"), "the plaintext left the device", sourceLocation: sourceLocation)
    }

    @Test func v4SealsTheWholeRequestToTheVerifiedKeyAndOpensTheReply() async throws {
        let world = ClientWorld(.init(tee: true))
        let model = E2EEModel(signer: world.cloud.options.signer)
        let asked = Mutex<[String]>([])
        world.cloud.respond("chat/completions") { seen in
            let opened = try model.openV4(seen)
            asked.withLock { $0.append(opened.inner) }
            let payload = #"{"id":"chat-1","choices":[{"message":{"content":"answer"}}]}"#
            return opened.stream
                ? model.streamV4([#"{"id":"chat-1","choices":[{"delta":{"content":"ans"}}]}"#, #"{"id":"chat-1","choices":[{"delta":{"content":"wer"}}]}"#], to: opened, id: "chat-1")
                : model.replyV4(payload, to: opened, id: "chat-1")
        }
        let client = try world.client { $0.e2ee = true }
        let reply = try await client.send(inferenceRequest("chat/completions", plainRequest))
        #expect(reply.text == #"{"choices":[{"message":{"content":"answer"}}],"id":"chat-1"}"#)
        let seen = world.cloud.requests(to: "/chat/completions")[0]
        expectSealed(seen)
        #expect(seen.headers["X-Encryption-Version"] == "4" && seen.headers["X-Signing-Algo"] == "ed25519")
        #expect(seen.headers["X-Model-Pub-Key"] == world.cloud.options.signer.address && seen.headers["X-Key-Mode"] == nil)
        #expect(asked.withLock { $0 } == [plainRequest])
        #expect(try await client.verifyResponse(id: "chat-1").signatureKind == .providerTEE)
        client.clearResponseCache()
        let (events, error) = try await InferenceEngineTests.readAll(client, inferenceRequest("chat/completions", streamRequest))
        #expect(error == nil)
        #expect(events == "data: {\"choices\":[{\"delta\":{\"content\":\"ans\"}}],\"id\":\"chat-1\"}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"wer\"}}],\"id\":\"chat-1\"}\n\ndata: [DONE]\n\n")
        expectSealed(world.cloud.requests(to: "/chat/completions")[1])
        #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
        await closed(client)
    }

    @Test func aV4StreamWithoutItsEndFrameFailsIsNotReplayedAndHasNoReceipt() async throws {
        let world = ClientWorld(.init(tee: true))
        let model = E2EEModel(signer: world.cloud.options.signer)
        world.cloud.respond("chat/completions") { seen in
            model.streamV4([#"{"id":"chat-1","choices":[]}"#], to: try model.openV4(seen), id: "chat-1", truncated: true)
        }
        let client = try world.client {
            $0.e2ee = true
            $0.maxRetries = 3
        }
        let (events, error) = try await InferenceEngineTests.readAll(client, inferenceRequest("chat/completions", streamRequest))
        #expect(events.contains("chat-1") && !events.contains("[DONE]"))
        #expect((error as? NearAIError)?.code == .e2eeDecryptionFailed)
        #expect(world.cloud.requests(to: "/chat/completions").count == 1)
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
    }

    @Test func aV4ReplyInAnotherFormOrInTheClearIsRefusedAndNotReplayed() async throws {
        let cases: [(String, TestCloud.Reply)] = [
            (plainRequest, .events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\ndata: [DONE]\n\n")),
            (streamRequest, .json(#"{"id":"chat-1","choices":[]}"#)),
            (plainRequest, TestCloud.Reply(headers: [("Content-Type", "text/plain")], body: Array(#"{"id":"chat-1"}"#.utf8))),
            (plainRequest, .json(#"{"id":"chat-1","choices":[{"message":{"content":"answer"}}]}"#)),
        ]
        for (request, reply) in cases {
            let world = ClientWorld(.init(tee: true))
            world.cloud.script("chat/completions", [reply])
            let client = try world.client {
                $0.e2ee = true
                $0.maxRetries = 2
            }
            await expectCodeAsync(.e2eeDecryptionFailed) { _ = try await client.send(inferenceRequest("chat/completions", request)) }
            #expect(world.cloud.requests(to: "/chat/completions").count == 1)
            expectSealed(world.cloud.requests(to: "/chat/completions")[0])
            #expect(client.engine.snapshot.responses.isEmpty)
            await closed(client)
        }
    }

    @Test func v3EncryptsTheFieldsAndOpensTheReply() async throws {
        let world = ClientWorld(.init(tee: true))
        let model = E2EEModel(signer: world.cloud.options.signer)
        world.cloud.respond("chat/completions") { seen in
            #expect(try model.openV3(seen) == "review")
            let sealed = try model.sealV3("answer", for: seen)
            if text(seen.body).contains(#""stream":true"#) {
                return .events("data: {\"id\":\"chat-1\",\"choices\":[{\"delta\":{\"content\":\"\(sealed)\"}}]}\r\n\r\ndata: [DONE]\r\n\r\n")
            }
            return .json(#"{"id":"chat-1","choices":[{"message":{"content":"\#(sealed)"}}]}"#)
        }
        let client = try world.client {
            $0.e2ee = true
            $0.e2eeVersion = .v3
        }
        let reply = try await client.send(inferenceRequest("chat/completions", plainRequest))
        #expect(reply.text == #"{"choices":[{"message":{"content":"answer"}}],"id":"chat-1"}"#)
        let seen = world.cloud.requests(to: "/chat/completions")[0]
        expectSealed(seen)
        #expect(seen.headers["X-Signing-Algo"] == "ed25519" && seen.headers["X-Model-Pub-Key"] == world.cloud.options.signer.address)
        #expect(seen.headers["X-Client-Pub-Key"]?.count == 64)
        #expect(try await client.verifyResponse(id: "chat-1").signatureKind == .providerTEE)
        client.clearResponseCache()
        let (events, error) = try await InferenceEngineTests.readAll(client, inferenceRequest("chat/completions", streamRequest))
        #expect(error == nil && events.contains(#""content":"answer""#) && events.hasSuffix("data: [DONE]\r\n\r\n"))
        #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
        await closed(client)
    }

    @Test func chatStreamsUnderV3EndAsUpstreamsFixtureSays() async throws {
        let cases = (fixture("test-fixtures/stream-receipts.json") as! [String: Any]).list("chat")
        for tc in cases {
            let world = ClientWorld(.init(tee: true))
            world.cloud.script("chat/completions", [.events("data: {\"id\":\"chat-1\",\"choices\":[]}\n\n" + tc.str("ending"))])
            let client = try world.client {
                $0.e2ee = true
                $0.e2eeVersion = .v3
                $0.maxRetries = 1
            }
            let (_, readError) = try await InferenceEngineTests.readAll(client, inferenceRequest("chat/completions", streamRequest))
            #expect(world.cloud.requests(to: "/chat/completions").count == 1)
            if let code = tc["error"] as? String {
                #expect((readError as? NearAIError)?.code.rawValue == code, "\(tc.str("name")): \(String(describing: readError))")
                await expectCodeAsync(ErrorCode(code)) { _ = try await client.verifyResponse(id: "chat-1") }
                #expect(world.cloud.signatureCalls == 0)
            } else {
                #expect(readError == nil, "\(tc.str("name")): \(String(describing: readError))")
                #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
            }
            await closed(client)
        }
    }

    @Test func aReplyThatDoesNotDecryptIsNeverSentAgain() async throws {
        let world = ClientWorld(.init(tee: true))
        world.cloud.script("chat/completions", [.json(#"{"id":"chat-1","choices":[{"message":{"content":"00ff"}}]}"#)])
        let client = try world.client {
            $0.e2ee = true
            $0.e2eeVersion = .v3
            $0.maxRetries = 3
        }
        await expectCodeAsync(.e2eeDecryptionFailed) { _ = try await client.send(inferenceRequest("chat/completions", plainRequest)) }
        #expect(world.cloud.requests(to: "/chat/completions").count == 1)
        await closed(client)
    }
}
