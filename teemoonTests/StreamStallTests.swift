//
//  StreamStallTests.swift
//  teemoonTests
//
//  NVIDIA's free endpoint held glm-5.3-flash 253–282 s before headers
//  (2026-10-19, the maintainer's curl runs), so a 240 s request timeout failed requests
//  that were only queued. The wait for headers is long; a stream that stops
//  after headers still ends.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Stream stall", .serialized)
struct StreamStallTests {

    @Test func beforeTheFirstWordTheWatchdogCountsFromTheLastByte() {
        let clock = LockedBox(Date(timeIntervalSince1970: 0))
        let dog = StreamStallWatchdog(now: { clock.value })
        clock.value = Date(timeIntervalSince1970: 239)
        #expect(dog.check() == nil)
        dog.touch()
        clock.value = Date(timeIntervalSince1970: 239 + 239)
        #expect(dog.check() == nil)
        clock.value = Date(timeIntervalSince1970: 239 + 240)
        #expect(dog.check() == .beforeText && dog.didFire)
    }

    private struct Table: Decodable {
        struct Limits: Decodable { let beforeText: Double, afterText: Double, afterFinish: Double }
        struct Event: Decodable { let at: Int, kind: String, reason: String? }
        struct Expect: Decodable { let at: Int, `as`: String, over: Int, runsTool: Bool }
        struct Case: Decodable { let name: String, sealed: Bool, events: [Event], expect: Expect }
        struct Chip: Decodable { struct Case: Decodable { let wrote: [String], textDrawn: Bool, says: String }; let cases: [Case] }
        let limits: Limits, chip: Chip, cases: [Case]
    }
    private static func table() throws -> Table { try JSONDecoder().decode(Table.self, from: TestFixture.conformance("turnends.json")) }

    /// protects: a finished reply ends though the server only keeps the line alive (2026-12-27), and every other way a request
    /// ends, second by second. The same cases run on Android.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theSharedCases() throws {
        let table = try Self.table(), limits = StreamStallWatchdog.Limits.chat
        #expect(limits == .init(beforeText: table.limits.beforeText, afterText: table.limits.afterText, afterFinish: table.limits.afterFinish))
        #expect(table.cases.count >= 45)
        for c in table.cases {
            let clock = LockedBox(Date(timeIntervalSince1970: 0)), dog = StreamStallWatchdog(now: { clock.value })
            var hasText = false, isFinished = false, callDone = false, called = false, over: Int?
            var end: (at: Int, how: StreamEnding)?
            func close(_ at: Int, _ fired: StreamStallWatchdog.Fired?, opened: Bool = true, isNetworkError: Bool = false) {
                end = (at, StreamEnding.of(sealed: c.sealed, fired: fired, isFinished: isFinished, hasText: hasText, opened: opened, isNetworkError: isNetworkError))
            }
            var next = c.events[...]
            for second in 0...2000 where end == nil {
                clock.value = Date(timeIntervalSince1970: Double(second))
                if let fired = dog.check() { close(second, fired, isNetworkError: true); break }
                while end == nil, let event = next.first, event.at == second {
                    next.removeFirst()
                    dog.touch()
                    switch event.kind {
                    case "text": hasText = true; dog.progressed(hasText: true)
                    case "reasoning": dog.progressed(hasText: hasText)
                    case "call": called = true; dog.progressed(hasText: hasText)
                    case "finish" where event.reason == "tool_calls": isFinished = true; callDone = true; dog.finished()
                    case "finish" where event.reason == "":  break
                    case "finish":
                        isFinished = true
                        dog.finished()
                        if hasText, !called { over = over ?? second }
                    case "end": end = (second, .finished)   // SealedReplyWire, below
                    case "done": if c.sealed { close(second, nil) } else { end = (second, .finished) }
                    case "close": if c.sealed { close(second, nil) } else { end = (second, isFinished ? .finished : .cutShort) }
                    case "broken": close(second, nil, isNetworkError: true)
                    case "badChunk", "badEnd", "forgedEnd": close(second, nil, opened: false)
                    case "abort": close(second, nil)
                    case "comment", "empty", "usage": break
                    default: Issue.record("\(c.name): \(event.kind)")
                    }
                }
            }
            let got = try #require(end, "\(c.name): it never ended")
            // A broken plain connection is thrown on, and the chat keeps what it showed (ChatGeneration.keepsShownText).
            let how = switch got.how {
            case .finished: "finished"
            case .cutShort: "cutShort"
            case .undecryptable: "undecryptable"
            case .timedOut: "failed"
            case .failed: hasText ? "cutShort" : "failed"
            }
            #expect(got.at == c.expect.at && how == c.expect.`as`, "\(c.name): \(how) at \(got.at)")
            #expect(over ?? got.at == c.expect.over, "\(c.name): over at \(over ?? got.at)")
            #expect((callDone && how == "finished") == c.expect.runsTool, "\(c.name)")
        }
    }

    /// protects: the chip never says "thinking…" over text that stands still (2026-12-27).
    @MainActor @Test(.enabled(if: TestFixture.sourceTreeAvailable()))
    func theChipOverTextThatStandsStillWaits() throws {
        for c in try Self.table().chip.cases {
            let llm = ChatGeneration()
            llm.chipProvider = "near.ai"
            for kind in c.wrote {
                llm.wroteText = kind == "text"
                if llm.modelText != .reasoning { llm.modelText = kind == "text" ? .answer : .reasoning }
            }
            #expect(llm.livePhase(at: Date(), leading: !c.textDrawn) == (c.says == "waiting" ? .waitingForProvider("near.ai") : .thinking), "\(c)")
        }
        let told = LockedBox<[ModelText]>([]), teller = ModelText.Teller { text in told.withValue { $0.append(text) } }
        for (reasoning, content) in [("hm", ""), ("hm", "The"), ("hm", "The answer"), ("hm so", "The answer"), ("hm so", "The answer.")] {
            teller.heard(reasoning: reasoning, content: content)
        }
        #expect(told.value == [.reasoning, .answer, .reasoning, .answer])
        told.value = []
        let tags = ModelText.Teller { text in told.withValue { $0.append(text) } }
        for content in ["<think>", "<think>hm</thi", "<think>hm</think>\n", "<think>hm</think>\nThe"] { tags.heard(reasoning: "", content: content) }
        #expect(told.value == [.reasoning, .answer])
    }

    @Test func theWaitForHeadersOutlastsAQueuedFreeTierModel() async throws {
        #expect(StreamStallWatchdog.headerWait >= 600)
        #expect(URLSession.chat.configuration.timeoutIntervalForRequest >= 600)
        StallingSSEProtocol.reset(stallAfterFirstLine: false)
        _ = try await Self.transport(streamIdle: 5).runTurn(
            messages: [["role": "user", "content": "hi"]], includeTools: false, onPartialContent: { _ in })
        #expect(StallingSSEProtocol.seenTimeout.value >= 600)
    }

    private static let quick = StreamStallWatchdog.Limits(beforeText: 0.4, afterText: 0.8, afterFinish: 0.3)
    private static func run(_ first: String, then: String? = nil) async throws -> (turn: TurnOutput, shown: String, over: Int) {
        StallingSSEProtocol.reset(stallAfterFirstLine: true, first: first, repeats: then)
        var transport = Self.transport(streamIdle: 30)
        transport.limits = quick
        let shown = LockedBox(""), over = LockedBox(0)
        transport.onReplyOver = { over.withValue { $0 += 1 } }
        let turn = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                               onPartialContent: { shown.value = $0 })
        return (turn, shown.value, over.value)
    }
    private static func delta(_ delta: String, finish: String = "null") -> String {
        "data: {\"choices\":[{\"delta\":\(delta),\"finish_reason\":\(finish)}]}\n\n"
    }

    @Test(.timeLimit(.minutes(1))) func aStreamThatSaysNothingAfterHeadersTimesOut() async throws {
        await #expect { _ = try await Self.run(Self.delta(#"{"role":"assistant"}"#)) } throws: { ($0 as? URLError)?.code == .timedOut }
    }

    /// protects: after the first word a server that only keeps the line alive holds nothing open: the text stays, cut short.
    @Test(.timeLimit(.minutes(1)), arguments: [nil, ": keep-alive\n\n", "data: {\"choices\":[{\"delta\":{}}]}\n\n"] as [String?])
    func textThatStopsIsCutShort(_ then: String?) async throws {
        let (turn, shown, over) = try await Self.run(Self.delta(#"{"content":"Hel"}"#), then: then)
        #expect(turn.content == "Hel" && shown == "Hel" && turn.finish == .endedWithoutDone && turn.report.verify == nil && over == 0)
    }

    /// protects: a call that never completes after the answer's text runs nothing; one that did runs without [DONE].
    @Test(.timeLimit(.minutes(1))) func onlyACompletedCallRuns() async throws {
        let call = Self.delta(#"{"tool_calls":[{"index":0,"id":"c","function":{"name":"web_search","arguments":"{"}}]}"#)
        let cut = try await Self.run(Self.delta(#"{"content":"Hel"}"#) + call, then: ": keep-alive\n\n")
        #expect(cut.turn.toolCalls.isEmpty && cut.turn.content == "Hel" && cut.turn.finish == .endedWithoutDone && cut.over == 0)
        let whole = try await Self.run(Self.delta(#"{"content":"Hel"}"#) + call + Self.delta("{}", finish: "\"tool_calls\""), then: ": keep-alive\n\n")
        #expect(whole.turn.toolCalls.count == 1 && whole.over == 0)
    }

    /// protects: finish_reason ends a plain reply though [DONE] never comes, and the user hears of it at once.
    @Test(.timeLimit(.minutes(1))) func aFinishedReplyEndsWithoutDone() async throws {
        let (turn, shown, over) = try await Self.run(Self.delta(#"{"content":"Hello"}"#) + Self.delta("{}", finish: "\"stop\""), then: ": keep-alive\n\n")
        #expect(turn.content == "Hello" && shown == "Hello" && turn.finish == .stop && over == 1)
    }

    private static func wire(_ reads: [String], stop: Bool = true) -> (SealedReplyWire, SealedReplyBytes) {
        let bytes = SealedReplyBytes()
        let body = AsyncThrowingStream<Data, any Error> { stream in
            reads.forEach { stream.yield(Data($0.utf8)) }
            if stop { stream.finish() }   // else it stays open and silent
        }
        return (SealedReplyWire(body: body, bytes: bytes, onRead: {}), bytes)
    }
    private static func handedOn(_ reads: [String], stop: Bool = true) async throws -> (text: String, bytes: SealedReplyBytes) {
        let (wire, bytes) = Self.wire(reads, stop: stop)
        var all = Data()
        for try await piece in wire { all += piece }
        return (String(decoding: all, as: UTF8.self), bytes)
    }

    private static let event = "data: {\"encrypted_event\":\"aa\"}\n\n", end = "data: {\"encrypted_end\":\"bb\"}\n\n", done = "data: [DONE]\n\n"

    /// protects: a sealed reply is whole at its own end (2026-12-27: near.ai's [DONE] came seconds to minutes after it). The SDK gets a
    /// [DONE] right behind that event, and nothing of what follows; only the SDK says whether it was the end (E2EEV4SendTests).
    @Test(.timeLimit(.minutes(1))) func aSealedReplyIsWholeAtItsOwnEnd() async throws {
        let whole = Self.event + Self.end + Self.done, open = Self.event + Self.end
        for (name, reads, stop) in [("silence", [open], false), ("[DONE] in the same read", [whole], false), ("cut anywhere", open.map { String($0) }, false),
                                    ("closed", [Self.event, Self.end], true), ("closed without the blank line", [Self.event, String(Self.end.dropLast(1))], true),
                                    ("closed without a line end", [Self.event, String(Self.end.dropLast(2))], true),
                                    ("bytes after it", [open + Self.event + ": x\n\n"], false)] {
            let got = try await Self.handedOn(reads, stop: stop)
            #expect(got.text == whole && got.bytes.isDrained, "\(name): \(got.text)")
            #expect(got.bytes.signedText == (name.hasPrefix("[DONE]") ? whole : nil), "\(name): only the stream's own [DONE] is signed")
        }
        // Neither [DONE] nor the word alone is that event.
        let named = "data: {\"encrypted_event\":\"aa\",\"id\":\"encrypted_end\"}\n\n"
        for text in [Self.event + Self.done, named] { #expect(try await Self.handedOn([text]).text == text) }
    }

    /// protects: an event is complete, so it opened or failed, before the wire counts as drained, whatever its line ends are: one that
    /// does not open as the last thing said was read as a missing end (2026-12-27).
    @Test(.timeLimit(.minutes(1)), arguments: ["\n", "\r\n", "\r"])
    func theLastEventIsCompleteBeforeTheWireIsDrained(_ lineEnd: String) async throws {
        for last in [Self.event, Self.end] {
            for (cut, text) in [(false, last), (true, String(last.dropLast(1)))] {
                for reads in [[text], text.map { String($0) }] {
                    let (wire, bytes) = Self.wire(reads.map { $0.replacingOccurrences(of: "\n", with: lineEnd) })
                    var iterator = wire.makeAsyncIterator(), handed = Data()
                    while let piece = try await iterator.next() {
                        if String(decoding: piece, as: UTF8.self) == Self.done { break }
                        #expect(!bytes.isDrained, "drained with \(handed.count) bytes handed on")
                        handed += piece
                    }
                    // As the SDK reads it: a CR ends a line only with the byte after it.
                    let lines = String(decoding: handed, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    #expect(lines.hasSuffix("\n\n") && handed.last == 0x0A && bytes.isDrained, "\(lineEnd.debugDescription) cut \(cut): \(lines)")
                }
            }
        }
        // Cut in the middle of a line: no event, so nothing is completed.
        #expect(try await Self.handedOn([Self.event + "data: {\"encr"]).text == Self.event + "data: {\"encr")
        // [DONE] glued to an event is that event's: it fails before the wire is drained.
        let (wire, bytes) = Self.wire(["data: {\"encrypted_event\":\"00\"}\ndata: [DONE]\n\n"])
        var iterator = wire.makeAsyncIterator()
        for _ in 0..<3 { _ = try await iterator.next() }
        #expect(!bytes.isDrained)
    }

    private struct Signature: Decodable {
        struct Case: Decodable { let name: String, after: [Table.Event], askedAt: Int?, mismatchCounts: Bool? }
        struct Part: Decodable { let doneWait: Double, cases: [Case] }
        let signature: Part
    }

    /// protects: near.ai signs up to its [DONE], so the connection is read behind the turn for it: never for long, never as text, and a
    /// new send, another chat, a stop or the background ends it. Without it no signature is asked. The shared cases, 2 ms a second.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable()), .timeLimit(.minutes(1)))
    func theConnectionIsReadBehindTheTurnForDone() async throws {
        let shared = try JSONDecoder().decode(Signature.self, from: TestFixture.conformance("turnends.json")).signature
        #expect(shared.doneWait == HTTPTransport.doneWait && shared.cases.count >= 9)
        for c in shared.cases {
            let bytes = SealedReplyBytes(), tails = SealedTails(), closed = LockedBox(0), open = AsyncThrowingStream<Data, any Error>.makeStream()
            let head = Data((Self.event + Self.end).utf8)
            bytes.take(head)
            bytes.endOpened(at: head.count)
            let tail = bytes.awaitDone(from: open.stream, upTo: shared.doneWait * 0.002, tails: tails) {
                closed.withValue { $0 += 1 }
                open.continuation.finish()
            }
            let feed = Task {
                var at = 0
                for event in c.after {
                    try await Task.sleep(for: .milliseconds(2 * (event.at - at)))
                    at = event.at
                    switch event.kind {
                    case "done": open.continuation.yield(Data(Self.done.utf8))
                    case "comment": open.continuation.yield(Data(": keep-alive\n\n".utf8))
                    case "close": open.continuation.finish()
                    default: tails.end()
                    }
                }
            }
            #expect(await tail.value == (c.askedAt != nil), "\(c.name)")
            #expect(closed.value > 0 && (bytes.signedText != nil) == (c.askedAt != nil), "\(c.name)")
            #expect(bytes.hasPlainTail == (c.mismatchCounts == false), "\(c.name)")
            feed.cancel()
        }
    }

    /// protects: near.ai's SDK is handed a line at a time, so an event that does not open fails at once and is never taken for a missing end.
    @Test func aSealedReadIsHandedOnLineByLine() {
        func lines(_ text: String) -> [String] { SealedReplyWire.lines(Data(text.utf8)).map { String(decoding: $0, as: UTF8.self) } }
        #expect(lines("data: a\n\ndata: b\r\n\r\nda") == ["data: a\n", "\n", "data: b\r\n", "\r\n", "da"])
        #expect(lines("a\rb\r") == ["a\r", "b\r"] && lines("").isEmpty)
    }

    /// A stop keeps every line that arrived, even one the frame timer has not published yet; and a stall reads as
    /// an answer that started ("stalled", not "timed out") as soon as text arrives, published or not.
    @Test(.timeLimit(.minutes(1))) func aStopPublishesTheLineThatArrivedButWasNotShownYet() async throws {
        StallingSSEProtocol.reset(stallAfterFirstLine: true)
        let link = StreamGateLink()
        var transport = Self.transport(streamIdle: 30)
        transport.publishInterval = .seconds(60)
        transport.gateLink = link
        let configured = transport
        let partials = LockedBox<[String]>([])
        let turn = Task {
            try await configured.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                         onPartialContent: { text in partials.withValue { $0.append(text) } })
        }
        while !link.hasReceivedText { try await Task.sleep(for: .milliseconds(5)) }
        #expect(partials.value.isEmpty, "inside the frame: arrived, not yet shown")
        _ = link.flushForStop()
        #expect(partials.value == ["Hel"])
        turn.cancel()
        _ = await turn.result
        #expect(partials.value == ["Hel"], "nothing after the stop")
    }

    /// protects: a connection that breaks shows what had arrived inside the current frame, before the error is thrown on.
    @Test(.timeLimit(.minutes(1))) func aBrokenConnectionShowsWhatHadArrived() async throws {
        StallingSSEProtocol.reset(stallAfterFirstLine: true, thenFails: .networkConnectionLost)
        var transport = Self.transport(streamIdle: 30)
        transport.publishInterval = .seconds(60)
        let partials = LockedBox<[String]>([])
        var thrown: Error?
        do {
            _ = try await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                            onPartialContent: { text in partials.withValue { $0.append(text) } })
        } catch { thrown = error }
        #expect((thrown as? URLError)?.code == .networkConnectionLost)
        #expect(partials.value == ["Hel"])
    }

    static func transport(streamIdle: TimeInterval) -> HTTPTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StallingSSEProtocol.self]
        return HTTPTransport(
            provider: Provider(name: "Stall", endpoint: "https://stall.invalid/v1", model: "m"),
            apiKey: "k", teeContext: nil, tools: [],
            urlSession: URLSession(configuration: config), streamIdle: streamIdle)
    }
}

private final class StallingSSEProtocol: URLProtocol {
    nonisolated(unsafe) static var stallAfterFirstLine = false
    nonisolated(unsafe) static var thenFails: URLError.Code?
    static let seenTimeout = LockedBox<TimeInterval>(0)

    nonisolated(unsafe) static var first = ""
    /// Sent every 100 ms for as long as the app listens.
    nonisolated(unsafe) static var repeats: String?
    private let stopped = LockedBox(false)

    static func reset(stallAfterFirstLine: Bool, thenFails: URLError.Code? = nil,
                      first: String = #"data: {"choices":[{"delta":{"content":"Hel"}}]}"# + "\n\n", repeats: String? = nil) {
        self.first = first
        self.repeats = repeats
        self.thenFails = thenFails
        self.stallAfterFirstLine = stallAfterFirstLine
        seenTimeout.value = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.seenTimeout.value = request.timeoutInterval
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.first.utf8))
        if let line = Self.repeats { goOn(line) }
        if let code = Self.thenFails {
            // After the line is read: an error at once would drop it in the loading system.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                self.client?.urlProtocol(self, didFailWithError: URLError(code))
            }
        }
        guard !Self.stallAfterFirstLine else { return }
        client?.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func goOn(_ line: String) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, !self.stopped.value else { return }
            self.client?.urlProtocol(self, didLoad: Data(line.utf8))
            self.goOn(line)
        }
    }

    override func stopLoading() { stopped.value = true }
}
