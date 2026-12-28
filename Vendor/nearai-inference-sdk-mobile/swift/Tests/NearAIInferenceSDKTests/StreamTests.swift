import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

@Suite struct SSETests {
    struct Case {
        let name: String
        let wire: [UInt8]
        let event: String?
        let data: String
    }

    let cases: [Case] = (fixture("test-fixtures/sse-records.json") as! [[String: Any]]).map {
        Case(name: $0.str("name"), wire: utf8($0.str("wire")), event: $0["event"] as? String, data: $0.str("data"))
    }

    func splitter(maxRecordBytes: Int = SSEDecryptCore.defaultMaxRecordBytes) -> SSEDecryptCore {
        SSEDecryptCore(decrypt: { $0 }, finish: nil, strictTail: false, maxRecordBytes: maxRecordBytes)
    }

    @Test func everyByteSplitPreservesSseRecordsAndUtf8() throws {
        #expect(cases.count == 6)
        let records = cases.filter { $0.name != "done" }
        let wire = records.flatMap(\.wire)
        for split in 0...wire.count {
            let core = splitter()
            let out = try core.feed(Array(wire[..<split])) + core.feed(Array(wire[split...])) + core.end()
            #expect(out == records.map(\.wire), "split \(split)")
        }
        let core = splitter()
        var out: [[UInt8]] = []
        for b in wire { out += try core.feed([b]) }
        out += try core.end()
        #expect(out == records.map(\.wire))
    }

    @Test func afterDoneAV3StreamPassesTheRestThrough() throws {
        let wire = cases.flatMap(\.wire)
        for split in 0...wire.count {
            let core = splitter()
            let out = try core.feed(Array(wire[..<split])) + core.feed(Array(wire[split...])) + core.end()
            #expect(Array(out.joined()) == wire, "split \(split)")
        }
    }

    @Test func sseFields() {
        for c in cases {
            let f = SSE.fields(c.wire)
            #expect(f.data == utf8(c.data), "\(c.name)")
            #expect(f.hasEvent == (c.event != nil), "\(c.name)")
            if let event = c.event { #expect(f.event == utf8(event), "\(c.name)") }
        }
        #expect(SSE.hasDataLine(utf8("id: 1\ndata\n\n")))
        #expect(!SSE.hasDataLine(utf8(": data: x\n\n")))
        #expect(!SSE.hasDataLine(utf8("dataset: x\n\n")))
    }

    @Test func replaceDataKeepsControlsAndLineEndings() {
        func replace(_ record: String) -> String { text(SSE.replaceData(utf8(record), with: utf8("{}"))) }
        #expect(sameBytes(replace("id: 1\r\ndata: a\r\ndata: b\r\n\r\n"), "id: 1\r\ndata: {}\r\n\r\n"))
        #expect(sameBytes(replace("event: m\rdata\rdata: b\n\n"), "event: m\rdata: {}\n\n"))
        #expect(sameBytes(replace("data: tail"), "data: {}"))
        #expect(sameBytes(replace(": c\n\n"), ": c\n\n"))
    }

    enum Collected {
        static func lines(_ record: [UInt8]) -> [(text: [UInt8], ending: [UInt8])] {
            var out: [(text: [UInt8], ending: [UInt8])] = []
            var start = 0
            var i = 0
            while i < record.count {
                if record[i] == 13 || record[i] == 10 {
                    var end = i + 1
                    if record[i] == 13, end < record.count, record[end] == 10 { end += 1 }
                    out.append((Array(record[start..<i]), Array(record[i..<end])))
                    start = end
                    i = end
                } else {
                    i += 1
                }
            }
            out.append((Array(record[start...]), []))
            return out
        }
        static func isData(_ line: [UInt8]) -> Bool { line == utf8("data") || line.starts(with: utf8("data:")) }
        static func value(_ line: [UInt8], _ prefix: Int) -> [UInt8] {
            var rest = line.dropFirst(prefix)
            if rest.first == 32 { rest = rest.dropFirst() }
            return Array(rest)
        }
        static func fields(_ record: [UInt8]) -> (data: [UInt8], event: [UInt8], hasEvent: Bool) {
            var data: [[UInt8]] = []
            var event: [UInt8] = []
            var hasEvent = false
            for (line, _) in lines(record) {
                if line == utf8("data") {
                    data.append([])
                } else if line.starts(with: utf8("data:")) {
                    data.append(value(line, 5))
                } else if line == utf8("event") {
                    event = []
                    hasEvent = true
                } else if line.starts(with: utf8("event:")) {
                    event = value(line, 6)
                    hasEvent = true
                }
            }
            return (Array(data.joined(separator: [10])), event, hasEvent)
        }
        static func replaceData(_ record: [UInt8], with encoded: [UInt8]) -> [UInt8] {
            let all = lines(record)
            let last = all.lastIndex { isData($0.text) }
            var out: [UInt8] = []
            for (i, line) in all.enumerated() {
                if isData(line.text) {
                    if i == last { out += utf8("data: ") + encoded + line.ending }
                } else {
                    out += line.text + line.ending
                }
            }
            return out
        }
    }

    @Test func everyMixOfLinesAndEndingsReadsAsUpstreamReadsIt() {
        let pieces = ["data", "data:", "data: ", "data:  x", "data:{\"a\":1}", "event", "event:", "event: e", "event:  f", "id: 1", ": c", "dataset: 1", "", " data: x", "x"]
        let endings = ["\n", "\r", "\r\n", "\n\r", ""]
        var state: UInt64 = 0x9e37_79b9_7f4a_7c15
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        var wrong: [String] = []
        for _ in 0..<20_000 {
            var record = ""
            for _ in 0..<next(7) { record += pieces[next(pieces.count)] + endings[next(endings.count)] }
            let bytes = utf8(record)
            let got = SSE.fields(bytes)
            let want = Collected.fields(bytes)
            let same =
                got.data == want.data && got.event == want.event && got.hasEvent == want.hasEvent
                && SSE.hasDataLine(bytes) == Collected.lines(bytes).contains { Collected.isData($0.text) }
                && SSE.replaceData(bytes, with: utf8("{}")) == Collected.replaceData(bytes, with: utf8("{}"))
            if !same { wrong.append(record.debugDescription) }
        }
        #expect(wrong.isEmpty, "\(wrong.count) differ, first: \(wrong.first ?? "")")
    }

    @Test func aRecordOfTinyLinesCostsWhatItsBytesCost() async {
        let size = SSEDecryptCore.defaultMaxRecordBytes
        var record = utf8("data: {\"choices\":[]}\n")
        record.reserveCapacity(size + 1)
        while record.count + 2 <= size { record += [UInt8(ascii: ":"), 10] }
        let about = "a \(record.count >> 20) MiB record of \(record.count / 2) lines"
        var fields = 0
        var hasData = false
        var replaced = 0
        let costFields = await PeakMemory.growth("SSE.fields, \(about)") { fields = SSE.fields(record).data.count }
        let costHasData = await PeakMemory.growth("SSE.hasDataLine, \(about)") { hasData = SSE.hasDataLine(record) }
        let costReplace = await PeakMemory.growth("SSE.replaceData, \(about)") { replaced = SSE.replaceData(record, with: utf8("{}")).count }
        #expect(fields == 14 && hasData && replaced == record.count - 12)
        guard PeakMemory.measured else { return }
        #expect(costFields < size / 4, "fields: \(costFields)")
        #expect(costHasData < size / 4, "hasDataLine: \(costHasData)")
        #expect(costReplace < size * 3 / 2, "replaceData: \(costReplace)")
    }

    @Test func aLoneCarriageReturnAtAChunkEndWaitsForTheNextByte() throws {
        let core = splitter()
        #expect(try core.feed(utf8("data: a\r")).isEmpty)
        #expect(try core.feed(utf8("\n")).isEmpty)
        #expect(try core.feed(utf8("\rdata: b")) == [utf8("data: a\r\n\r")])
        #expect(try core.end() == [utf8("data: b")])
        let trailing = splitter()
        #expect(try trailing.feed(utf8("data: a\r\r")).isEmpty)
        #expect(try trailing.end() == [utf8("data: a\r\r")])
    }

    @Test func recordsMustBeUtf8AndBounded() throws {
        expectCode(.apiInvalidResponse) { _ = try splitter().feed([UInt8(ascii: "d"), 0xc3, 0x0a, 0x0a]) }
        let exact = splitter(maxRecordBytes: 9)
        #expect(try exact.feed(utf8("data: a\n\n")) == [utf8("data: a\n\n")])
        let over = splitter(maxRecordBytes: 8)
        expectCode(.apiBodyTooLarge) { _ = try over.feed(utf8("data: abc")) }
        expectCode(.apiBodyTooLarge) { _ = try over.feed(utf8("data: a\n\n")) }
        expectCode(.apiBodyTooLarge) { _ = try over.end() }
    }
}

@Suite struct StreamTests {
    @Test func chatStreamsEndAsUpstreamsFixtureSays() async throws {
        let start = "data: {\"id\":\"chat-1\",\"choices\":[]}\n\n"
        for tc in InferenceEngineTests.streamFixture.list("chat") {
            let world = ClientWorld(.init(tee: true))
            world.cloud.script("chat/completions", [.events(start + tc.str("ending"))])
            let client = try world.client { $0.maxRetries = 1 }
            let (visible, readError) = try await InferenceEngineTests.readAll(client, inferenceRequest("chat/completions", InferenceEngineTests.body("chat/completions", stream: true)))
            #expect(!visible.contains("data: not-json") || tc["error"] is String, "an event after the terminal marker: \(tc.str("name"))")
            #expect(world.cloud.requests(to: "/chat/completions").count == 1)
            if let code = tc["error"] as? String {
                #expect((readError as? NearAIError)?.code.rawValue == code, "\(tc.str("name")): \(String(describing: readError))")
                await expectCodeAsync(ErrorCode(code)) { _ = try await client.verifyResponse(id: "chat-1") }
                #expect(world.cloud.signatureCalls == 0, "an invalid stream fetched a signature")
            } else {
                #expect(readError == nil, "\(tc.str("name")): \(String(describing: readError))")
                #expect(try await client.verifyResponse(id: "chat-1").id == "chat-1")
                #expect(world.cloud.signatureCalls == 1)
            }
            await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "other") }
            await closed(client)
        }
    }

    @Test func aStreamThatWasNotReadToItsEndHasNoReceipt() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.events(chatEvents, chunk: 4)])
        let client = try world.client()
        let response = try await client.stream(inferenceRequest())
        var iterator = response.body.makeAsyncIterator()
        _ = try await iterator.next()
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        response.close()
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        #expect(client.engine.snapshot.responses.isEmpty && world.cloud.signatureCalls == 0)
        await eventually("the closed stream is forgotten") { client.engine.snapshot.streams == 0 }
        await closed(client)
    }

    @Test func doneBeforeAnyIdFailsBeforeItIsHandedOn() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.events("data: {\"choices\":[]}\n\ndata: [DONE]\n\n")])
        let client = try world.client()
        let (visible, error) = try await InferenceEngineTests.readAll(client, inferenceRequest())
        #expect(!visible.contains("[DONE]") && (error as? NearAIError)?.code == .apiInvalidResponse)
        await closed(client)
    }

    @Test func aCancelledReaderGetsCancellationNotAQuietEnd() async throws {
        let gate = TestGate()
        let world = ClientWorld()
        var stalled = TestCloud.Reply.events(chatEvents, chunk: 9)
        stalled.bodyGate = gate
        world.cloud.script("chat/completions", [stalled])
        let client = try world.client()
        let reply = try await client.engine.roundTrip(inferenceRequest())
        guard case .events(let reader) = reply.body else {
            Issue.record("not a stream")
            return
        }
        let reading = Task {
            var n = 0
            while try await reader.next() != nil { n += 1 }
            return n
        }
        await eventually("the reader waits for the second piece") { world.cloud.requests(to: "/chat/completions").count == 1 }
        reading.cancel()
        gate.open()
        await #expect(throws: CancellationError.self) { _ = try await within("reading ended") { try await reading.value } }
        await expectCodeAsync(.apiCompletionNotFound) { _ = try await client.verifyResponse(id: "chat-1") }
        await closed(client)
    }
}
