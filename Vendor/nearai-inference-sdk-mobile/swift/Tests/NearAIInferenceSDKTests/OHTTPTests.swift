import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

final class TestRelay: HTTPTransport, @unchecked Sendable {
    struct Seen {
        let outer: TransportRequest
        let method: String
        let scheme: String
        let authority: String
        let path: String
        let fields: [(String, String)]
        let body: [UInt8]
        let chunkCount: Int
        let wire: [UInt8]
    }

    struct Reply {
        var status = 200
        var contentType: String? = "message/ohttp-chunked-res"
        var headers: [(String, String)] = []
        var body: [UInt8] = []
        var peer: [UInt8]?
    }

    struct Broken: Error { let reason: String }
    let secret: [UInt8] = (0..<32).map { UInt8(0x40 + $0) }
    let publicKey: [UInt8]
    let config: [UInt8]
    private let respond: (TestRelay, Seen) throws -> Reply
    var requests: [Seen] = []
    var pieceSize = Int.max
    var closed = 0
    var piecesDelivered = 0
    private var enc: [UInt8] = []
    private var exporterSecret: [UInt8] = []

    init(_ respond: @escaping (TestRelay, Seen) throws -> Reply) {
        self.respond = respond
        publicKey = X25519.publicKey(secret: secret)!
        config = [1, 0, 32] + publicKey + [0, 4, 0, 1, 0, 1]
    }

    private func labeledExtract(_ suite: [UInt8], _ salt: [UInt8]?, _ label: String, _ ikm: [UInt8]) -> [UInt8] {
        Hkdf.extract(salt: salt, ikm: utf8("HPKE-v1") + suite + utf8(label) + ikm)
    }

    private func labeledExpand(_ suite: [UInt8], _ prk: [UInt8], _ label: String, _ info: [UInt8], _ length: Int) -> [UInt8] {
        Hkdf.expand(prk: prk, info: [0, UInt8(length)] + utf8("HPKE-v1") + suite + utf8(label) + info, length: length)
    }

    static func int(_ n: Int) -> [UInt8] {
        if n < 64 { return [UInt8(n)] }
        if n < 16384 { return [UInt8(n >> 8) | 64, UInt8(n & 255)] }
        return [UInt8(n >> 24) | 0x80, UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)]
    }

    static func vector(_ b: [UInt8]) -> [UInt8] { int(b.count) + b }
    static func vector(_ s: String) -> [UInt8] { vector(Array(s.utf8)) }

    private struct Cursor {
        let b: [UInt8]
        var at = 0
        mutating func int() -> Int {
            let first = b[at]
            at += 1
            var n = Int(first & 63)
            for _ in 1..<(1 << Int(first >> 6)) {
                n = n << 8 | Int(b[at])
                at += 1
            }
            return n
        }
        mutating func bytes(_ n: Int) -> [UInt8] {
            at += n
            return Array(b[(at - n)..<at])
        }
        mutating func vector() -> [UInt8] { bytes(int()) }
        var left: Int { b.count - at }
    }

    private func receive(_ outer: TransportRequest) throws -> Seen {
        let wire = [UInt8](outer.body!)
        let header = Array(wire[0..<7])
        enc = Array(wire[7..<39])
        let kem = utf8("KEM") + [0, 0x20]
        let hpke = utf8("HPKE") + [0, 0x20, 0, 1, 0, 1]
        guard let dh = X25519.agree(secret: secret, peerPublic: enc) else { throw Broken(reason: "no shared secret") }
        let shared = labeledExpand(kem, labeledExtract(kem, nil, "eae_prk", dh), "shared_secret", enc + publicKey, 32)
        let info = utf8("message/bhttp chunked request") + [0] + header
        let context = [0] + labeledExtract(hpke, nil, "psk_id_hash", []) + labeledExtract(hpke, nil, "info_hash", info)
        let schedule = labeledExtract(hpke, shared, "secret", [])
        let key = labeledExpand(hpke, schedule, "key", context, 16)
        let baseNonce = labeledExpand(hpke, schedule, "base_nonce", context, 12)
        exporterSecret = labeledExpand(hpke, schedule, "exp", context, 32)
        let aead = try AESGCM(key: key)
        var cursor = Cursor(b: Array(wire[39...]))
        var plain: [UInt8] = []
        var sequence = 0
        while true {
            var size = cursor.int()
            let final = size == 0
            if final { size = cursor.left }
            var nonce = baseNonce
            nonce[11] ^= UInt8(sequence)
            guard let opened = aead.open(nonce: nonce, ciphertext: cursor.bytes(size), aad: final ? utf8("final") : nil) else {
                throw Broken(reason: "the request did not open")
            }
            plain += opened
            sequence += 1
            if final { break }
            if size != 16384 + 16 { throw Broken(reason: "a non-final request chunk must be full") }
        }
        if plain.count % 16384 != 0 { throw Broken(reason: "the request is not padded to the chunk size") }
        var bhttp = Cursor(b: plain)
        if bhttp.int() != 0 { throw Broken(reason: "request framing") }
        let method = text(bhttp.vector())
        let scheme = text(bhttp.vector())
        let authority = text(bhttp.vector())
        let path = text(bhttp.vector())
        var fieldBytes = Cursor(b: bhttp.vector())
        var fields: [(String, String)] = []
        while fieldBytes.left > 0 {
            let name = text(fieldBytes.vector())
            fields.append((name, text(fieldBytes.vector())))
        }
        let body = bhttp.vector()
        if bhttp.int() != 0 { throw Broken(reason: "trailers") }
        if bhttp.bytes(bhttp.left).contains(where: { $0 != 0 }) { throw Broken(reason: "padding") }
        return Seen(outer: outer, method: method, scheme: scheme, authority: authority, path: path, fields: fields, body: body, chunkCount: sequence, wire: wire)
    }

    func responseAEAD(_ responseNonce: [UInt8]) -> (AESGCM, [UInt8]) {
        let hpke = utf8("HPKE") + [0, 0x20, 0, 1, 0, 1]
        let exported = labeledExpand(hpke, exporterSecret, "sec", utf8("message/bhttp chunked response"), 16)
        let prk = Hkdf.extract(salt: enc + responseNonce, ikm: exported)
        return (try! AESGCM(key: Hkdf.expand(prk: prk, info: utf8("key"), length: 16)), Hkdf.expand(prk: prk, info: utf8("nonce"), length: 12))
    }

    func seal(_ chunks: [[UInt8]], omitFinal: Bool = false, corruptFinal: Bool = false, sealedAsFinal: [Bool]? = nil, framedAsFinal: [Bool]? = nil) -> [UInt8] {
        let responseNonce = (0..<16).map { UInt8(0xa0 + $0) }
        let (aead, nonce) = responseAEAD(responseNonce)
        var out = responseNonce
        for (i, chunk) in chunks.enumerated() {
            var n = nonce
            n[11] ^= UInt8(i)
            let final = i == chunks.count - 1
            if final && omitFinal { continue }
            var sealed = try! aead.seal(nonce: n, plaintext: chunk, aad: (sealedAsFinal?[i] ?? final) ? utf8("final") : nil)
            if final && corruptFinal { sealed[0] ^= 1 }
            out += (framedAsFinal?[i] ?? final) ? [0] : Self.int(sealed.count)
            out += sealed
        }
        return out
    }

    func send(_ request: TransportRequest) async throws -> TransportResponse { throw Broken(reason: "the OHTTP transport streams") }

    private final class Pieces: @unchecked Sendable {
        let body: [UInt8]
        let size: Int
        let relay: TestRelay
        var at = 0
        init(body: [UInt8], size: Int, relay: TestRelay) {
            self.body = body
            self.size = size
            self.relay = relay
        }
        func next() -> Data? {
            if at >= body.count { return nil }
            let end = size >= body.count - at ? body.count : at + size
            defer { at = end }
            relay.piecesDelivered += 1
            return Data(body[at..<end])
        }
    }

    func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let seen = try receive(request)
        requests.append(seen)
        let reply = try respond(self, seen)
        let headers = HTTPHeaders((reply.contentType.map { [("Content-Type", $0)] } ?? []) + reply.headers)
        let pieces = Pieces(body: reply.body, size: pieceSize, relay: self)
        return TransportStreamingResponse(
            status: reply.status, headers: headers, body: AsyncThrowingStream(unfolding: { pieces.next() }), peerSPKISHA256: (reply.peer).map { Data($0) },
            onClose: { self.closed += 1 })
    }
}

@Suite struct OHTTPTransportTests {
    func request(
        _ url: String, method: String = "POST", body: [UInt8]? = utf8("sensitive"), headers: HTTPHeaders = [:], maxResponseBytes: Int = 16 << 20,
        pin: [UInt8]? = nil
    ) -> TransportRequest {
        try! TransportRequest(
            method: method, url: URL(string: url)!, headers: headers, body: body.map { Data($0) }, maxResponseBytes: maxResponseBytes,
            pinnedSPKISHA256: (pin).map { Data($0) }, purpose: .inference)
    }

    func transport(_ relay: TestRelay, forwarded: [String] = []) -> OHTTPTransport {
        try! OHTTPTransport(keyConfig: VerifiedOHTTPKeyConfig(bytes: Data(relay.config)), baseURL: URL(string: "http://gateway.test/v1")!, base: relay, forwardedHeaders: forwarded)
    }

    func upstreamReply(_ relay: TestRelay, framing: Int, status: Int, reply: [UInt8], length: String?, informational: Int, variant: String) -> [UInt8] {
        var fields = TestRelay.vector("content-type") + TestRelay.vector("text/event-stream")
        if let length { fields += TestRelay.vector("content-length") + TestRelay.vector(length) }
        if variant == "wrong length" { fields += TestRelay.vector("content-length") + TestRelay.vector("999") }
        var plain: [UInt8] = [UInt8(framing)]
        for _ in 0..<informational { plain += TestRelay.int(103) + [0] }
        plain += TestRelay.int(status)
        plain += framing == 1 ? TestRelay.vector(fields) : fields + [0]
        plain += TestRelay.vector(reply)
        if framing == 3 && !reply.isEmpty { plain.append(0) }
        plain.append(0)
        if variant == "bad padding" { plain.append(1) }
        var sealed = relay.seal([plain, []], omitFinal: variant == "omit final", corruptFinal: variant == "corrupt final")
        if variant == "truncate" { sealed.removeLast() }
        return sealed
    }

    struct Scenario {
        let name: String
        let method: String
        let status: Int
        var path = "/v1/chat/completions"
        var fixture: String?
        var length: String?
        var empty = false
        var informational = 0
        var faults: [String] = []
    }

    func bhttp(
        _ framing: Int, _ fields: [(String, [UInt8])], _ body: [UInt8], padding: [UInt8] = [], afterBody: [UInt8]? = nil, status: Int = 200,
        informational: [(String, [UInt8])]? = nil
    ) -> [UInt8] {
        func section(_ fields: [(String, [UInt8])]) -> [UInt8] {
            let bytes = fields.flatMap { TestRelay.vector($0.0) + TestRelay.vector($0.1) }
            return framing == 1 ? TestRelay.vector(bytes) : bytes + [0]
        }
        var plain: [UInt8] = [UInt8(framing)]
        if let informational { plain += TestRelay.int(103) + section(informational) }
        plain += TestRelay.int(status) + section(fields) + TestRelay.vector(body)
        if framing == 3 && !body.isEmpty { plain += afterBody ?? [0] }
        plain.append(0)
        return plain + padding
    }

    func whole(_ relay: TestRelay, _ plain: [UInt8]) -> [UInt8] { relay.seal(chunks(plain, 16384) + [[]]) }

    func send(_ relay: TestRelay, method: String = "POST", forwarded: [String] = [], headers: HTTPHeaders = [:]) async -> Result<TransportResponse, any Error> {
        do {
            return .success(try await transport(relay, forwarded: forwarded).send(request("http://gateway.test/v1/x", method: method, body: method == "POST" ? utf8("sensitive") : nil, headers: headers)))
        } catch {
            return .failure(error)
        }
    }

    func code(_ result: Result<TransportResponse, any Error>) -> ErrorCode? {
        if case .failure(let error) = result { return (error as? NearAIError)?.code }
        return nil
    }

    @Test func paddingBeforeTheFinalChunkDoesNotEndTheBody() async throws {
        for framing in [1, 3] {
            for body in ["hello", ""] {
                for variant in ["ok", "omit final", "corrupt final", "final not zero"] {
                    let relay = TestRelay { relay, _ in
                        let message = self.bhttp(framing, [], utf8(body), padding: [UInt8](repeating: 0, count: 8))
                        let last: [UInt8] = variant == "final not zero" ? [0, 1] : [0, 0]
                        return TestRelay.Reply(body: relay.seal([message, last], omitFinal: variant == "omit final", corruptFinal: variant == "corrupt final"))
                    }
                    let result = await send(relay)
                    let label = "\(framing)/'\(body)'/\(variant)"
                    if variant == "ok" {
                        #expect(try result.get().body == Data(utf8(body)), "\(label)")
                    } else {
                        #expect(code(result) == .ohttpDecryptionFailed, "\(label)")
                    }
                    #expect(relay.closed == 1, "\(label)")
                }
            }
        }
    }

    @Test func aPromisedLengthIsNeitherExceededNorFollowedByMore() async throws {
        let five = [("content-length", utf8("5"))]
        let ok = TestRelay { relay, _ in TestRelay.Reply(body: self.whole(relay, self.bhttp(3, five, utf8("hello")))) }
        #expect(try await send(ok).get().body == Data(utf8("hello")))
        let more = TestRelay { relay, _ in TestRelay.Reply(body: self.whole(relay, self.bhttp(3, five, utf8("hello"), afterBody: [2]))) }
        #expect(code(await send(more)) == .ohttpDecryptionFailed)
        let three = TestRelay { relay, _ in TestRelay.Reply(body: self.whole(relay, self.bhttp(3, [("content-length", utf8("3"))], utf8("hello")))) }
        var received = 0
        await expectCodeAsync(.ohttpDecryptionFailed) {
            let response = try await transport(three).stream(request("http://gateway.test/v1/x"))
            for try await piece in response.body { received += piece.count }
        }
        #expect(received == 0, "bytes past the promised length were handed on")
    }

    @Test func headerFieldsOfAnIndeterminateLengthResponseAreBoundedInTotal() async throws {
        func reply(_ count: Int) -> TestRelay {
            TestRelay { relay, _ in
                TestRelay.Reply(body: self.whole(relay, self.bhttp(3, (0..<count).map { ("x-f\($0)", [UInt8](repeating: UInt8(ascii: "a"), count: 400_000)) }, utf8("ok"))))
            }
        }
        #expect(try await send(reply(2)).get().body == Data(utf8("ok")))
        #expect(code(await send(reply(3))) == .ohttpDecryptionFailed)
    }

    @Test func contentLengthFieldsMustAgreeAndFitTheStatus() async throws {
        func length(_ values: String...) -> [(String, [UInt8])] { values.map { ("content-length", utf8($0)) } }
        func get(_ plain: [UInt8]) async -> Result<TransportResponse, any Error> {
            await send(TestRelay { relay, _ in TestRelay.Reply(body: self.whole(relay, plain)) }, method: "GET")
        }
        for framing in [1, 3] {
            let six = utf8("sixsix")
            #expect(try await get(bhttp(framing, length("6", "6 , 6"), six)).get().body == Data(six))
            for bad in [length("5", "6"), length("6", "5"), length("6,7"), length("6", ""), length("+6"), length("6.0"), length("0x6")] {
                #expect(code(await get(bhttp(framing, bad, six))) == .ohttpDecryptionFailed, "\(framing)/\(bad.map { text($0.1) })")
            }
            #expect(try await get(bhttp(framing, [], [], status: 204)).get().status == 204)
            #expect(code(await get(bhttp(framing, length("0"), [], status: 204))) == .ohttpDecryptionFailed)
            #expect(try await get(bhttp(framing, [], [], informational: [])).get().status == 200)
            #expect(code(await get(bhttp(framing, [], [], informational: length("0")))) == .ohttpDecryptionFailed)
            #expect(try await get(bhttp(framing, length("0"), [], status: 205)).get().status == 205)
            #expect(code(await get(bhttp(framing, length("5"), [], status: 205))) == .ohttpDecryptionFailed)
        }
        #expect(code(await get(bhttp(1, [("", utf8("v"))], utf8("ok")))) == .ohttpDecryptionFailed)
        #expect(code(await get(bhttp(1, [("x-a", utf8("1")), ("", [])], utf8("ok")))) == .ohttpDecryptionFailed)
    }

    @Test func aForwardedHeaderIsSentOnce() async throws {
        let relay = TestRelay { relay, _ in TestRelay.Reply(body: self.whole(relay, self.bhttp(1, [], utf8("ok")))) }
        let fields = [
            ("Incremental", "?0"), ("incremental", "?0"), ("Content-Type", "text/plain"), ("Accept-Encoding", "gzip, br"), ("X-Trace", "a"), ("X-Trace", "b"),
        ]
        _ = try await send(
            relay, forwarded: ["incremental", "Content-Type", "x-trace", "X-TRACE", "Authorization", "accept-encoding"], headers: HTTPHeaders(fields)
        ).get()
        let seen = try #require(relay.requests.first)
        #expect(seen.outer.headers.values("Incremental") == ["?1"])
        #expect(seen.outer.headers.values("Content-Type") == ["message/ohttp-chunked-req"])
        #expect(seen.outer.headers.values("X-Trace") == ["a", "b"])
        #expect(seen.outer.headers.values("Accept-Encoding") == ["identity"])
        #expect(seen.outer.headers.count == 5)
        #expect(seen.fields.filter { $0.0 == "accept-encoding" }.map { $0.1 } == ["gzip, br"])
    }

    @Test func aLargeRequestCostsOneSealedCopy() async throws {
        final class Capture: HTTPTransport, @unchecked Sendable {
            var sent = -1
            var peak = 0
            func send(_ request: TransportRequest) async throws -> TransportResponse { throw NearAIError(.apiInvalidInput) }
            func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
                sent = request.body?.count ?? 0
                peak = PeakMemory.peak()
                throw NearAIError(.apiInvalidInput)
            }
        }
        let size = 48 << 20
        let capture = Capture()
        let relay = TestRelay { _, _ in TestRelay.Reply() }
        let transport = try OHTTPTransport(keyConfig: VerifiedOHTTPKeyConfig(bytes: Data(relay.config)), baseURL: URL(string: "http://gateway.test/v1")!, base: capture)
        let request = try TransportRequest(method: "POST", url: URL(string: "http://gateway.test/v1/x")!, body: Data(count: size), purpose: .inference)
        PeakMemory.reset()
        let before = PeakMemory.peak()
        await expectCodeAsync(.apiInvalidInput) { _ = try await transport.send(request) }
        #expect(capture.sent > size && capture.sent < size + size / 512 + 40_000, "the sealed request is \(capture.sent) bytes for \(size)")
        print("memory cost: sealing a \(size >> 20) MiB OHTTP request: peak resident memory grew by \((capture.peak - before) >> 20) MiB")
        guard PeakMemory.measured else { return }
        #expect(capture.peak - before < size * 3 / 2, "sealing \(size) bytes raised the peak by \(capture.peak - before)")
    }

    @Test func forwardingNeverCarriesOutWhatMustStayInside() async throws {
        let relay = TestRelay { relay, _ in TestRelay.Reply(body: self.whole(relay, self.bhttp(1, [], utf8("ok")))) }
        let fields = [
            ("Host", "other.example"), ("Content-Language", "en"), ("Content-Type", "application/json"), ("Connection", "X-Hop, keep-alive"),
            ("X-Hop", "1"), ("Keep-Alive", "timeout=5"), ("TE", "trailers"), ("Upgrade", "h2c"), ("Proxy-Connection", "keep-alive"),
            ("X-Signing-Algo", "ed25519"), ("X-Client-Pub-Key", "00"), ("X-Model-Pub-Key", "00"), ("X-Encryption-Version", "4"),
            ("X-Key-Mode", "ephemeral"), ("X-Encrypt-All-Fields", "true"), ("X-Trace", "t-1"), ("Authorization", "Bearer relay"),
        ]
        _ = try await send(relay, forwarded: fields.map { $0.0.uppercased() }, headers: HTTPHeaders(fields)).get()
        let seen = try #require(relay.requests.first)
        #expect(
            Dictionary(uniqueKeysWithValues: seen.outer.headers.map { ($0.name.lowercased(), $0.value) })
                == [
                    "authorization": "Bearer relay", "x-trace": "t-1", "content-type": "message/ohttp-chunked-req", "incremental": "?1",
                    "accept-encoding": "identity",
                ])
        #expect(seen.outer.headers.map { $0.name }.count == 5)
        #expect(
            Set(seen.fields.map { $0.0 }) == [
                "content-language", "content-type", "x-signing-algo", "x-client-pub-key", "x-model-pub-key", "x-encryption-version", "x-key-mode",
                "x-encrypt-all-fields", "x-trace", "authorization",
            ])
    }

    @Test func wireRoundTripAndFinalAuthentication() async throws {
        let bodyFaults = ["corrupt final", "omit final", "truncate", "wrong length", "bad padding"]
        let emptyFaults = ["corrupt final", "omit final", "truncate", "bad padding"]
        let scenarios = [
            Scenario(name: "stream", method: "POST", status: 200, faults: bodyFaults),
            Scenario(name: "responses", method: "POST", status: 200, path: "/v1/responses", fixture: "test-fixtures/responses/response.sse"),
            Scenario(name: "messages", method: "POST", status: 200, path: "/v1/messages", fixture: "test-fixtures/messages/message.sse"),
            Scenario(name: "fixed-length", method: "POST", status: 200, length: "48", faults: bodyFaults),
            Scenario(name: "32 informational", method: "POST", status: 200, informational: 32),
            Scenario(name: "33 informational", method: "POST", status: 200, informational: 33),
            Scenario(name: "head", method: "HEAD", status: 200, length: "999", empty: true, faults: emptyFaults),
            Scenario(name: "204", method: "GET", status: 204, empty: true, faults: ["corrupt final"]),
            Scenario(name: "205", method: "GET", status: 205, empty: true, faults: ["corrupt final"]),
            Scenario(name: "304", method: "GET", status: 304, length: "999", empty: true, faults: ["corrupt final"]),
            Scenario(name: "content-length-zero", method: "GET", status: 200, length: "0", empty: true, faults: emptyFaults),
            Scenario(name: "empty-without-content-length", method: "GET", status: 200, empty: true, faults: emptyFaults),
        ]
        var runs = 0
        for framing in [1, 3] {
            for s in scenarios {
                for variant in ["ok"] + s.faults {
                    for pieceSize in [Int.max, 1] {
                        runs += 1
                        let label = "\(framing)/\(s.name)/\(variant)/\(pieceSize)"
                        var reply = utf8("data: {\"id\":\"test\",\"choices\":[]}\n\ndata: [DONE]\n\n")
                        if let f = s.fixture { reply = Repo.bytes(f) }
                        if s.empty { reply = [] }
                        let expected = reply
                        let relay = TestRelay { relay, _ in
                            TestRelay.Reply(body: upstreamReply(relay, framing: framing, status: s.status, reply: expected, length: s.length, informational: s.informational, variant: variant))
                        }
                        relay.pieceSize = pieceSize
                        let headers = HTTPHeaders([
                            ("Host", "other.example"), ("hOsT", "another.example"), ("Authorization", "Bearer relay"),
                            ("X-Client-Pub-Key", "private-header"), ("X-Key-Mode", "ephemeral"),
                        ])
                        var result: TransportResponse?
                        var failure: (any Error)?
                        do {
                            result = try await transport(relay, forwarded: ["X-Client-Pub-Key", "X-Key-Mode"])
                                .send(request("http://gateway.test\(s.path)", method: s.method, headers: headers))
                        } catch {
                            failure = error
                        }
                        #expect(relay.requests.count == 1, "\(label)")
                        guard let seen = relay.requests.first else { continue }
                        #expect(seen.outer.url.absoluteString == "http://gateway.test/ohttp", "\(label)")
                        #expect(seen.outer.method == "POST")
                        #expect(seen.outer.purpose == .ohttpRelay)
                        #expect(seen.outer.headers["Authorization"] == "Bearer relay")
                        #expect(seen.outer.headers["X-Client-Pub-Key"] == nil)
                        #expect(seen.outer.headers["X-Key-Mode"] == nil)
                        #expect(seen.outer.headers["Host"] == nil)
                        #expect(seen.outer.headers["Content-Type"] == "message/ohttp-chunked-req")
                        #expect(seen.outer.headers["Incremental"] == "?1")
                        #expect(seen.wire.firstRange(of: utf8("sensitive")) == nil, "plaintext leaked")
                        #expect([seen.method, seen.scheme, seen.authority, seen.path] == [s.method, "http", "gateway.test", s.path], "\(label)")
                        #expect(!seen.fields.contains { $0.0.lowercased() == "host" }, "a Host field was encoded")
                        #expect(seen.fields.contains { $0 == ("x-client-pub-key", "private-header") } && seen.fields.contains { $0 == ("x-key-mode", "ephemeral") })
                        #expect(seen.body == utf8("sensitive"))
                        #expect(relay.closed == 1, "\(label): the relay connection was not closed exactly once")
                        if variant != "ok" || s.informational > 32 {
                            #expect((failure as? NearAIError)?.code == .ohttpDecryptionFailed, "\(label)")
                            #expect(result == nil, "\(label)")
                            continue
                        }
                        #expect(failure == nil, "\(label): \(String(describing: failure))")
                        #expect(result?.status == s.status, "\(label)")
                        #expect(result.map { [UInt8]($0.body) } == expected, "\(label)")
                        #expect(result?.headers["content-type"] == "text/event-stream")
                    }
                }
            }
        }
        #expect(runs == 2 * (12 + 5 + 5 + 4 + 1 + 1 + 1 + 4 + 4) * 2)
    }

    @Test func largeBodiesTravelInFullChunksAndAStreamedBodyIsNotReportedFinishedEarly() async throws {
        let big = (0..<40_000).map { UInt8(truncatingIfNeeded: $0 * 7) }
        let replyBody = (0..<50_000).map { UInt8(truncatingIfNeeded: $0 * 13) }
        func split(_ bytes: [UInt8]) -> [[UInt8]] { chunks(bytes, 16384) + [[]] }
        for framing in [1, 3] {
            let relay = TestRelay { relay, seen in
                #expect(seen.body == big)
                #expect(seen.chunkCount == 3)
                var plain: [UInt8] = [UInt8(framing)] + TestRelay.int(200) + [0]
                if framing == 1 {
                    plain += TestRelay.vector(replyBody)
                } else {
                    plain += TestRelay.vector(Array(replyBody[0..<1]))
                    plain += TestRelay.vector(Array(replyBody[1..<20_000]))
                    plain += TestRelay.vector(Array(replyBody[20_000...]))
                    plain.append(0)
                }
                plain.append(0)
                return TestRelay.Reply(body: relay.seal(split(plain)), peer: [UInt8](repeating: 5, count: 32))
            }
            relay.pieceSize = 1000
            let ohttp = transport(relay)
            let response = try await ohttp.send(request("http://gateway.test/v1/embeddings?x=1&y=%20", body: big))
            #expect([UInt8](response.body) == replyBody)
            #expect(response.peerSPKISHA256 == Data(repeating: 5, count: 32))
            #expect(relay.requests.first?.path == "/v1/embeddings?x=1&y=%20")
            let r = try await ohttp.stream(request("http://gateway.test/v1/embeddings", body: big))
            #expect(r.status == 200)
            let delivered = relay.piecesDelivered
            var pieces: [[UInt8]] = []
            for try await piece in r.body { pieces.append([UInt8](piece)) }
            #expect(relay.piecesDelivered > delivered, "the body was read before it was asked for")
            #expect(pieces.count > 1)
            #expect(Array(pieces.joined()) == replyBody)
            let cut = TestRelay { relay, _ in
                let full: [UInt8] = [1] + TestRelay.int(200) + [0] + TestRelay.vector(replyBody) + [0]
                var sealed = relay.seal(split(full))
                sealed.removeLast()
                return TestRelay.Reply(body: sealed)
            }
            var received = 0
            let failure = await expectCodeAsync(.ohttpDecryptionFailed) {
                for try await piece in try await transport(cut).stream(request("http://gateway.test/v1/x", body: big)).body { received += piece.count }
            }
            #expect(failure != nil)
            #expect(received < replyBody.count, "the whole body was handed on before its end authenticated")
        }
    }

    @Test func onlyTheSameOriginIsAcceptedAndNothingIsSentOtherwise() async throws {
        let relay = TestRelay { _, _ in throw TestRelay.Broken(reason: "no request expected") }
        let ohttp = transport(relay)
        for url in ["https://gateway.test/v1/x", "http://other.test/v1/x", "http://gateway.test:8080/v1/x", "http://GATEWAY.test/v1/x", "/v1/x"] {
            await expectCodeAsync(.apiInvalidInput, url) { _ = try await ohttp.send(request(url)) }
        }
        #expect(relay.requests.isEmpty)
    }

    @Test func headersTheRelaySeesAndDoesNotSee() async throws {
        let relay = TestRelay { _, _ in TestRelay.Reply(status: 503) }
        let headers = HTTPHeaders([
            ("authorization", "Bearer k"), ("Idempotency-Key", "completion-key"), ("X-Not-Forwarded", "inner-only"),
            ("Content-Type", "application/json"), ("Content-Language", "en"), ("Connection", "Foo, Bar"), ("Foo", "first-hop-secret"),
            ("Bar", "second-hop-secret"), ("Keep-Alive", "1"), ("TE", "trailers"), ("X-Signing-Algo", "ed25519"),
            ("X-Model-Pub-Key", "k"), ("X-Encryption-Version", "4"), ("X-Encrypt-All-Fields", "true"), ("X-End-To-End", "retained"),
        ])
        let all = [
            "Idempotency-Key", "Content-Language", "Foo", "Keep-Alive", "Host", "X-Signing-Algo", "X-Model-Pub-Key", "X-Encryption-Version",
            "X-Encrypt-All-Fields", "X-Client-Pub-Key", "X-Key-Mode",
        ]
        let failure = await expectCodeAsync(.apiHTTPStatus) {
            _ = try await transport(relay, forwarded: all).send(request("http://gateway.test/v1/chat/completions", headers: headers))
        }
        #expect(failure?.details == ["status": 503])
        #expect(failure?.isRetryable == true)
        #expect((failure?.cause as? RelayStatus)?.status == 503)
        let seen = try #require(relay.requests.first)
        #expect(Set(seen.outer.headers.map { $0.name.lowercased() }) == ["authorization", "idempotency-key", "content-type", "incremental", "accept-encoding"])
        #expect(seen.outer.headers["Content-Type"] == "message/ohttp-chunked-req")
        #expect(seen.outer.headers["Idempotency-Key"] == "completion-key")
        #expect(
            seen.fields.map(\.0) == [
                "authorization", "idempotency-key", "x-not-forwarded", "content-type", "content-language", "x-signing-algo", "x-model-pub-key",
                "x-encryption-version", "x-encrypt-all-fields", "x-end-to-end",
            ])
        #expect(!seen.fields.contains { $0.1.contains("hop-secret") })
        #expect(relay.requests.count == 1)
        #expect(relay.closed == 1)
        for (status, retryable) in [(429, true), (500, true), (400, false), (401, false), (199, false), (300, false), (302, false)] {
            let r = TestRelay { _, _ in TestRelay.Reply(status: status) }
            let e = await expectCodeAsync(.apiHTTPStatus) { _ = try await transport(r).send(request("http://gateway.test/v1/x")) }
            #expect(e?.isRetryable == retryable, "\(status)")
        }
    }

    @Test func responsesThatAreNotChunkedOhttpAreRefused() async throws {
        let ok: [UInt8] = [1] + TestRelay.int(200) + [0, 2, UInt8(ascii: "o"), UInt8(ascii: "k"), 0]
        func plain(_ relay: TestRelay) -> [UInt8] { relay.seal([ok, []]) }
        func head(_ status: Int, _ rest: [UInt8]) -> [UInt8] { [1] + TestRelay.int(status) + rest }
        func field(_ name: String, _ value: String) -> [UInt8] { TestRelay.vector(TestRelay.vector(name) + TestRelay.vector(value)) }
        let good = TestRelay { relay, _ in TestRelay.Reply(contentType: "Message/OHTTP-Chunked-Res ; q=1", body: plain(relay)) }
        #expect([UInt8](try await transport(good).send(request("http://gateway.test/v1/x")).body) == utf8("ok"))
        let okBody: [UInt8] = [2, UInt8(ascii: "o"), UInt8(ascii: "k"), 0]
        let replies: [(TestRelay) -> TestRelay.Reply] = [
            { TestRelay.Reply(contentType: "application/json", body: plain($0)) },
            { TestRelay.Reply(contentType: nil, body: plain($0)) },
            { TestRelay.Reply(contentType: "message/ohttp-res", body: plain($0)) },
            { _ in TestRelay.Reply(body: utf8("{\"choices\":[]}")) },
            { _ in TestRelay.Reply(body: []) },
            { _ in TestRelay.Reply(body: [UInt8](repeating: 0, count: 15)) },
            { _ in TestRelay.Reply(body: [UInt8](repeating: 0, count: 16)) },
            { TestRelay.Reply(headers: [("Content-Encoding", "gzip")], body: plain($0)) },
            { TestRelay.Reply(headers: [("Content-Encoding", "br")], body: plain($0)) },
            {
                var body = plain($0)
                body[0] ^= 1
                return TestRelay.Reply(body: body)
            },
            { _ in TestRelay.Reply(body: [UInt8](repeating: 0, count: 16) + TestRelay.int(16384 + 17) + [UInt8](repeating: 0, count: 16384 + 17)) },
            { _ in TestRelay.Reply(body: [UInt8](repeating: 0, count: 16) + TestRelay.int(16) + [UInt8](repeating: 0, count: 16)) },
            { TestRelay.Reply(body: $0.seal([[0] + TestRelay.int(200) + [0, 0, 0], []])) },
            { TestRelay.Reply(body: $0.seal([[2] + TestRelay.int(200) + [0, 0, 0], []])) },
            { TestRelay.Reply(body: $0.seal([head(99, [0, 0, 0]), []])) },
            { TestRelay.Reply(body: $0.seal([head(600, [0, 0, 0]), []])) },
            { TestRelay.Reply(body: $0.seal([head(200, field("a b", "v") + [0, 0]), []])) },
            { TestRelay.Reply(body: $0.seal([head(200, field("a", "v\r\nx: y") + [0, 0]), []])) },
            { TestRelay.Reply(body: $0.seal([head(200, field("content-length", "2, 3") + okBody), []])) },
            { TestRelay.Reply(body: $0.seal([head(200, field("content-length", "+2") + okBody), []])) },
            { TestRelay.Reply(body: $0.seal([head(204, [0] + okBody), []])) },
            { TestRelay.Reply(body: $0.seal([ok, []], sealedAsFinal: [true, true])) },
            { TestRelay.Reply(body: $0.seal([ok], sealedAsFinal: [false], framedAsFinal: [true])) },
            { TestRelay.Reply(body: plain($0) + plain($0)[16...]) },
        ]
        for (i, reply) in replies.enumerated() {
            let relay = TestRelay { relay, _ in reply(relay) }
            await expectCodeAsync(.ohttpDecryptionFailed, "reply \(i)") { _ = try await transport(relay).send(request("http://gateway.test/v1/x")) }
            #expect(relay.closed == 1, "reply \(i)")
        }
    }

    @Test func theResponseSizeLimitIsEnforcedOnTheDecryptedBody() async throws {
        let relay = TestRelay { relay, _ in
            TestRelay.Reply(body: relay.seal([[1] + TestRelay.int(200) + [0] + TestRelay.vector([UInt8](repeating: 0, count: 100)) + [0], []]))
        }
        #expect(try await transport(relay).send(request("http://gateway.test/v1/x", maxResponseBytes: 100)).body.count == 100)
        await expectCodeAsync(.apiBodyTooLarge) { _ = try await transport(relay).send(request("http://gateway.test/v1/x", maxResponseBytes: 99)) }
    }

    @Test func aKeyThatGivesNoSharedSecretIsRefusedBeforeAnythingIsSent() async throws {
        let relay = TestRelay { _, _ in throw TestRelay.Broken(reason: "no request expected") }
        let lowOrder: [UInt8] = [1, 0, 32] + [UInt8](repeating: 0, count: 32) + [0, 4, 0, 1, 0, 1]
        let ohttp = try OHTTPTransport(keyConfig: VerifiedOHTTPKeyConfig(bytes: Data(lowOrder)), baseURL: URL(string: "http://gateway.test")!, base: relay)
        await expectCodeAsync(.ohttpEncryptionFailed) { _ = try await ohttp.send(request("http://gateway.test/v1/x")) }
        #expect(relay.requests.isEmpty)
    }

    @Test func thePinAndTheTimeoutApplyToTheRelayRequest() async throws {
        let relay = TestRelay { _, _ in TestRelay.Reply(status: 500) }
        let pin = [UInt8](repeating: 3, count: 32)
        await expectCodeAsync(.apiHTTPStatus) { _ = try await transport(relay).send(request("http://gateway.test/v1/x", pin: pin)) }
        #expect(relay.requests.first?.outer.pinnedSPKISHA256 == Data(pin))
        #expect(relay.requests.first?.outer.timeout == .seconds(30))
    }

    @Test func eachRequestUsesAFreshEncapsulatedKey() async throws {
        let relay = TestRelay { _, _ in TestRelay.Reply(status: 500) }
        let ohttp = transport(relay)
        for _ in 0..<2 { await expectCodeAsync(.apiHTTPStatus) { _ = try await ohttp.send(request("http://gateway.test/v1/x")) } }
        let encs = relay.requests.map { Array($0.wire[7..<39]) }
        #expect(encs.count == 2 && encs[0] != encs[1])
    }

    @Test func varintBoundariesAndConnectionFields() throws {
        let expected: [(UInt64, String)] = [
            (0, "00"), (63, "3f"), (64, "4040"), (16383, "7fff"), (16384, "80004000"), ((1 << 30) - 1, "bfffffff"), (1 << 30, "c000000040000000"),
            (1 << 40, "c000010000000000"),
        ]
        for (n, hex) in expected { #expect(Hex.encode(BinaryHTTP.varint(n)) == hex, "\(n)") }
        let headers = HTTPHeaders([("Connection", "Foo"), ("connection", "Bar"), ("Foo", "first-hop-secret"), ("Bar", "second-hop-secret"), ("X-End-To-End", "retained")])
        let encoded = try BinaryHTTP.encodeRequest(method: "POST", scheme: "https", authority: "example.com", requestURI: "/chat/completions", headers: headers, body: Data()).bytes
        #expect(encoded.firstRange(of: utf8("hop-secret")) == nil)
        #expect(encoded.firstRange(of: utf8("retained")) != nil)
        #expect(encoded.count == 16384)
    }

    @Test func urlsAreReadAsWritten() {
        func parts(_ s: String) -> [String]? { URLOrigin.parse(URL(string: s)!).map { [$0.scheme, $0.authority, $0.requestURI] } }
        #expect(parts("HTTPS://Gateway.Test:8443/v1/x?a=%20b#frag") == ["https", "Gateway.Test:8443", "/v1/x?a=%20b"])
        #expect(parts("http://gateway.test") == ["http", "gateway.test", "/"])
        #expect(parts("http://gateway.test?q=1") == ["http", "gateway.test", "/?q=1"])
        #expect(parts("http://u:p@gateway.test/x") == ["http", "gateway.test", "/x"])
        #expect(URLOrigin.parse(URL(string: "http://u:p@gateway.test/x")!)?.hasUserInfo == true)
        #expect(parts("ftp://gateway.test/") == nil)
        #expect(parts("/v1") == nil)
        #expect(parts("https:///v1") == nil)
    }
}

@Suite struct InferenceOverOHTTPTests {
    func ohttpWorld(_ options: TestCloud.Options = .init(), reply: [UInt8] = Array(#"{"id":"chat-1","choices":[]}"#.utf8), status: Int = 200) -> (ClientWorld, TestRelay) {
        final class Late: @unchecked Sendable { var cloud: TestCloud? }
        let late = Late()
        let helper = OHTTPTransportTests()
        let relay = TestRelay { relay, seen in
            if status != 200 { return TestRelay.Reply(status: status, headers: [("Retry-After", "0")], peer: late.cloud?.options.spki) }
            late.cloud?.note(id: "chat-1", request: seen.body, response: reply)
            return TestRelay.Reply(body: helper.whole(relay, helper.bhttp(1, [("content-type", Array("application/json".utf8))], reply)), peer: late.cloud?.options.spki)
        }
        let world = ClientWorld(options) { cloud in Front(cloud: cloud, relay: relay) }
        late.cloud = world.cloud
        var with = world.cloud.options
        with.ohttp = OHTTPAttestation(
            signingAlgorithm: .ed25519, signingKey: with.signer.address, keyConfig: hex(relay.config), signature: with.signer.sign(bytes: relay.config))
        world.cloud.options = with
        return (world, relay)
    }

    struct Front: HTTPTransport {
        let cloud: TestCloud
        let relay: TestRelay
        func send(_ request: TransportRequest) async throws -> TransportResponse {
            if request.url.path == "/ohttp" { return try await relay.send(request) }
            return try await cloud.send(request)
        }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
            if request.url.path == "/ohttp" { return try await relay.stream(request) }
            return try await cloud.stream(request)
        }
    }

    @Test func withOHTTPTheRequestGoesThroughTheRelayUnderTheVerifiedKeyConfigurationAndThePin() async throws {
        let (world, relay) = ohttpWorld()
        let client = try world.client { $0.ohttp = true }
        let reply = try await client.send(inferenceRequest("chat/completions", plainRequest))
        #expect(reply.status == 200 && reply.text == #"{"id":"chat-1","choices":[]}"#)
        #expect(world.cloud.requests(to: "/chat/completions").isEmpty && relay.requests.count == 1)
        #expect(relay.requests[0].outer.pinnedSPKISHA256 == Data(world.cloud.options.spki!))
        #expect(relay.requests[0].outer.purpose == .ohttpRelay && relay.requests[0].path == "/v1/chat/completions")
        #expect(text(relay.requests[0].body) == plainRequest)
        #expect(relay.requests[0].outer.headers["Authorization"] == "Bearer test")
        #expect(try await client.verifyResponse(id: "chat-1").signatureKind == .gateway)
        await closed(client)
    }

    @Test func withOHTTPAskedForAndNoneAttestedNothingIsSent() async throws {
        let world = ClientWorld()
        world.cloud.script("chat/completions", [.json(#"{"id":"chat-1"}"#)])
        let client = try world.client { $0.ohttp = true }
        await expectCodeAsync(.ohttpAttestationRequired) { _ = try await client.send(inferenceRequest()) }
        #expect(world.cloud.requests.map(\.path) == ["/v1/attestation/report"])
        await closed(client)
        let (bad, relay) = ohttpWorld()
        var options = bad.cloud.options
        let stranger = TestCloud.Signer(seed: [UInt8](repeating: 8, count: 32))
        options.ohttp = OHTTPAttestation(
            signingAlgorithm: .ed25519, signingKey: options.signer.address, keyConfig: hex(relay.config), signature: stranger.sign(bytes: relay.config))
        bad.cloud.options = options
        let second = try bad.client { $0.ohttp = true }
        await expectCodeAsync(.ohttpSignatureInvalid) { _ = try await second.send(inferenceRequest()) }
        #expect(relay.requests.isEmpty && bad.cloud.requests.map(\.path) == ["/v1/attestation/report"])
        await closed(second)
    }

    @Test func aRelaysRefusalIsRetriedByUpstreamsRule() async throws {
        let (world, relay) = ohttpWorld(status: 503)
        let client = try world.client {
            $0.ohttp = true
            $0.maxRetries = 2
        }
        let error = await expectCodeAsync(.apiHTTPStatus) { _ = try await client.send(inferenceRequest()) }
        #expect(error?.details["status"] == .int(503) && relay.requests.count == 3)
        #expect(world.clock.sleeps == [.zero, .zero])
        await closed(client)
    }
}
