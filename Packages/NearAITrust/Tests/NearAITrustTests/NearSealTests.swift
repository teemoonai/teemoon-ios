//  protects: a message is sealed only to a key the SDK took from a verified report, a reply opens only as the whole answer
//  to that request, a pin that doesn't hold gets no byte, and a receipt's signer is only ever a verified report's.

import Foundation
@testable import NearAIInferenceSDK
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing
@testable import NearAITrust

@Suite("Seal and open, over near.ai's v4 vectors")
struct NearSealTests {
    struct Kit: @unchecked Sendable {
        let suite: [String: Any]
        static let ed25519 = Kit(suite: ((try! JSONSerialization.jsonObject(with: Repo.data("conformance/e2ee-v4.sdk.json")) as! [String: Any])["suites"] as! [String: Any])["ed25519"] as! [String: Any])
        func text(_ key: String) -> String { suite[key] as! String }
        var key: E2EEModelKey { E2EEModelKey(signingAlgorithm: .ed25519, publicKey: text("model_public_key_hex")) }
    }

    /// Hands out the kit's client key, then its nonce, then bytes for the envelope.
    final class KitEntropy: Entropy {
        private let parts: Mutex<[[UInt8]]>
        init(_ parts: [[UInt8]]) { self.parts = Mutex(parts) }
        func bytes(_ count: Int) -> [UInt8] { parts.withLock { $0.isEmpty ? [UInt8](repeating: 7, count: count) : $0.removeFirst() } }
    }

    static let url = URL(string: "https://cloud-api.near.ai/v1/chat/completions")!

    private static func chat() throws -> NearSealedChat {
        let kit = Kit.ed25519, inner = (kit.suite["stream_request"] as! [String: Any])["inner_json"] as! [String: Any]
        let request = try TransportRequest(method: "POST", url: url, body: JSONSerialization.data(withJSONObject: inner), purpose: .inference)
        // The vector's replies are keyed from its own request's shared secret: the envelope's ephemeral key is the vector's.
        return try NearSealedChat(PreparedE2EEChatRequest(request: request, key: kit.key, version: .v4, keyMode: nil, clock: FixedClock(start: Date(timeIntervalSince1970: 1_796_050_000)),
                                                          entropy: KitEntropy([Array(unhex(kit.text("client_private_key_hex"))), Array(unhex(kit.text("request_nonce_hex")))])))
    }

    @Test func whatGoesOutNamesTheTwoKeysAndHidesTheMessage() throws {
        let key = try #require(NearModelKey(Kit.ed25519.key))
        let body = Data(#"{"model":"m","stream":true,"messages":[{"role":"user","content":"a secret line"}]}"#.utf8)
        let one = try key.seal(body, to: Self.url), two = try key.seal(body, to: Self.url)
        #expect(one.headers["X-Encryption-Version"] == "4" && one.headers["X-Model-Pub-Key"] == key.publicKeyHex && one.headers["X-No-Aliasing"] == "true")
        #expect(one.headers["X-Client-Pub-Key"] != two.headers["X-Client-Pub-Key"], "a fresh key for each request")
        let outer = try #require(try JSONSerialization.jsonObject(with: one.body) as? [String: Any])
        #expect(Set(outer.keys) == ["model", "encrypted_request", "stream"])
        #expect(!String(decoding: one.body, as: UTF8.self).contains("secret"))
        #expect(try Self.chat().headers["X-Client-Pub-Key"] == Kit.ed25519.text("client_public_key_header_hex"))
        #expect(throws: (any Error).self) { try key.seal(Data("not json".utf8), to: Self.url) }
    }

    @Test func aReplyThatIsNotTheWholeAnswerNeverEndsQuietly() async throws {
        for (name, wire) in [("nothing", ""), ("plaintext", "data: {\"id\":\"x\",\"choices\":[]}\n\n"), ("done alone", "data: [DONE]\n\n"), ("junk", "hello\n\n")] {
            let chat = try Self.chat()
            await #expect(throws: (any Error).self, "\(name)") {
                for try await _ in chat.open(AsyncStream { $0.yield(Data(wire.utf8)); $0.finish() }) {}
            }
        }
        #expect(throws: (any Error).self) { try Self.chat().openJSON(Data(#"{"id":"x","choices":[]}"#.utf8)) }
    }

    @Test func theNetworksFailureIsNotTheReplysFault() async throws {
        let chat = try Self.chat()
        do {
            for try await _ in chat.open(AsyncThrowingStream<Data, any Error> { $0.finish(throwing: URLError(.networkConnectionLost)) }) {}
            Issue.record("ended")
        } catch { #expect(!NearSealedChat.didNotOpen(error) && (error as? URLError)?.code == .networkConnectionLost) }
    }

    @Test func onlyAVerifiedReportsKeySeals() async throws {
        let near = NearKit.Near(), reports = NearKit.reports()
        guard case .given(let list) = await reports.list(NearKit.base, model: NearKit.model, apiKey: "", over: near, verifiedGateway: { nil }) else { Issue.record("no list"); return }
        let check = try #require(await reports.checks(list).first)
        let key = unhex(NearKit.list.entries[0]["signing_public_key"] as! String)
        #expect(NearModelKey(check, sealedKey: key) != nil)
        #expect(NearModelKey(check, sealedKey: Data(count: 32)) == nil, "the record names another key")
        #expect(NearModelKey(NearReportCheck(verified: check.verified, outcome: .cant), sealedKey: key) == nil, "a failed check has no key")
        #expect(NearModelKey(NearReportCheck(outcome: .soft), sealedKey: key) == nil)
        let gateway = try #require(await reports.gateway(NearKit.base, over: near))
        #expect(NearModelKey(gateway.check, sealedKey: key) == nil, "a gateway seals nothing")
    }

    /// A low-order point would give a secret anyone knows.
    @Test(arguments: ["0100000000000000000000000000000000000000000000000000000000000000", String(repeating: "00", count: 32),
                      "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"])
    func aKeyThatGivesNoSecretIsNoPeer(_ hex: String) { #expect(NearModelKey(E2EEModelKey(signingAlgorithm: .ed25519, publicKey: hex)) == nil) }
}

@Suite("The way out")
struct NearWireTests {
    static let pin = String(repeating: "ab", count: 32)

    @Test func theRequestGoesOutOnceUnderThePin() async throws {
        let near = Scripted { request, _ in TransportResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data("x".utf8), peerSPKISHA256: request.pinnedSPKISHA256) }
        let reply = try await NearWire(near).post(NearSealTests.url, headers: ["Authorization": "Bearer sk"], body: Data("sealed".utf8), pin: Self.pin.uppercased(), wait: .seconds(600))
        #expect(reply.status == 200 && reply.header("content-type") == "text/event-stream")
        let sent = try #require(near.requests.first)
        #expect(near.requests.count == 1 && sent.pinnedSPKISHA256 == unhex(Self.pin) && sent.timeout == .seconds(600) && sent.purpose == .inference)
    }

    @Test func aRefusedPinIsItsOwnErrorAndAnAnswerFromAnyoneElseIsNotRead() async {
        let refusing = Scripted { _, _ in throw NearAIError(.bindingSPKIFingerprintMismatch) }
        await #expect(throws: NearWire.PinRefused()) { try await NearWire(refusing).post(NearSealTests.url, headers: [:], body: Data(), pin: Self.pin, wait: .seconds(1)) }
        for peer in [nil, Data(count: 32)] {
            let other = Scripted { _, _ in TransportResponse(status: 200, peerSPKISHA256: peer) }
            await #expect(throws: NearWire.PinRefused()) { try await NearWire(other).get(NearSealTests.url, headers: [:], pin: Self.pin) }
        }
        let untouched = Scripted { _, _ in TransportResponse(status: 200) }
        for bad in ["", "ab", "zz" + Self.pin.dropFirst(2)] {
            await #expect(throws: NearWire.PinRefused(), "a pin that is no key never becomes no pin") { try await NearWire(untouched).get(NearSealTests.url, headers: [:], pin: bad) }
        }
        #expect(untouched.requests.isEmpty)
    }

    /// A 3xx is the answer: nothing follows it, whatever it names.
    @Test(arguments: [301, 302, 303, 307, 308]) func noRedirectIsFollowed(_ status: Int) async throws {
        let near = Scripted { _, _ in TransportResponse(status: status, headers: ["Location": "https://elsewhere.invalid/"], peerSPKISHA256: unhex(Self.pin)) }
        #expect(try await NearWire(near).post(NearSealTests.url, headers: [:], body: Data(), pin: Self.pin, wait: .seconds(1)).status == status)
        #expect(near.requests.count == 1)
    }

    /// The SDK's door, stood in: the look is taken once the pin matched and before the request is written.
    private struct Door: NearAIInferenceSDK.HTTPTransport {
        let look: NearWire.LastLook, near: Scripted
        func send(_ request: TransportRequest) async throws -> TransportResponse { try await look(); return try await near.send(request) }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { try await look(); return try await near.stream(request) }
    }
    private struct Withdrawn: Error, Equatable {}

    /// protects: a gate that says no while the connection is made writes nothing, and its own error is what the turn hears.
    @Test func theLastLookIsTakenAtTheDoorAndItsNoWritesNothing() async throws {
        let near = Scripted { request, _ in TransportResponse(status: 200, peerSPKISHA256: request.pinnedSPKISHA256) }, before = Scripted { _, _ in throw URLError(.badURL) }
        let wire = NearWire(before) { Door(look: $0, near: near) }, looks = Mutex(0)
        let reply = try await wire.post(NearSealTests.url, headers: [:], body: Data(), pin: Self.pin, wait: .seconds(1)) { #expect(near.requests.isEmpty); looks.withLock { $0 += 1 } }
        #expect(reply.status == 200 && looks.withLock { $0 } == 1 && near.requests.count == 1)
        await #expect(throws: Withdrawn()) { try await wire.post(NearSealTests.url, headers: [:], body: Data(), pin: Self.pin, wait: .seconds(1)) { throw Withdrawn() } }
        #expect(near.requests.count == 1 && before.requests.isEmpty)
    }

    /// protects: a sealed message after "send anyway" with no gateway evidence still goes: it has no pin, and the SDK's door takes none.
    @Test func withNoPinThereIsNoDoor() async throws {
        let near = Scripted { _, _ in TransportResponse(status: 200) }
        let wire = NearWire(near) { _ in Door(look: { Issue.record("the door") }, near: Scripted { _, _ in throw URLError(.badURL) }) }
        #expect(try await wire.post(NearSealTests.url, headers: [:], body: Data(), pin: nil, wait: .seconds(1)) { Issue.record("the look") }.status == 200)
        // The app's own wire, to a port nobody listens on: it fails as the network does, never as a request the SDK won't take.
        do { _ = try await NearWire.live().post(URL(string: "https://127.0.0.1:9/")!, headers: [:], body: Data(), pin: nil, wait: .seconds(5)) {} } catch { #expect((error as? NearAIError)?.code != .apiInvalidInput, "\(error)") }
    }

    @Test func theNetworksOwnErrorComesThrough() async {
        let down = Scripted { _, _ in throw NearAIError(.apiTransportFailed, cause: URLError(.timedOut)) }
        await #expect(throws: URLError.self) { try await NearWire(down).get(NearSealTests.url, headers: [:], pin: nil) }
    }
}

@Suite("A reply's receipt")
struct NearReceiptTests {
    private struct Signed: @unchecked Sendable { let request: Data, response: Data, signature: [String: Any] }

    /// A signature under a key the test holds, by a "verified" report that binds it.
    private func signer(_ key: Curve25519Key, address: String? = nil) -> VerifiedAttestation {
        VerifiedAttestation(bootMeasurements: nil, report: AttestationReport(), signer: SigningIdentity(signingAlgorithm: .ed25519, signingAddress: address ?? key.publicHex), tcbStatus: .upToDate,
                            advisoryIDs: [], deployment: NearKit.nothingDeployed, deploymentProvenance: .notChecked, gpuEvidence: nil, signingPublicKey: key.publicHex, spkiFingerprint: nil,
                            modelName: "m", instanceID: "", isGateway: false)
    }

    @Test func onlyAVerifiedReportsIdentitySigns() throws {
        let key = Curve25519Key(), other = Curve25519Key(), request = sha256(Data("request".utf8)), response = sha256(Data("response".utf8))
        let text = "m:\(lowerHex(request)):\(lowerHex(response))"
        func check(_ text: String, _ signature: String, signers: [VerifiedAttestation], kind: NearReceipt.Kind = .model, algorithm: String = "ed25519") -> NearReceipt.Verdict {
            NearReceipt.check(kind: kind, text: text, signature: signature, signingAddress: key.publicHex, algorithm: algorithm, model: "m", requestSHA256: request, responseSHA256: response, signers: .init(signers))
        }
        let good = try key.sign(text)
        #expect(check(text, good, signers: [signer(key)]) == .signed)
        #expect(check(text, good, signers: [signer(other), signer(key)]) == .signed)
        #expect(check(text, good, signers: [signer(other)]) == .otherSigner)
        #expect(check(text, good, signers: []) == .otherSigner, "no verified report is no signer")
        #expect(check(text, try other.sign(text), signers: [signer(key)]) != .signed)
        #expect(check(text, good, signers: [signer(key)], kind: .gateway) != .signed)
        #expect(check(String(text.dropFirst(2)), try key.sign(String(text.dropFirst(2))), signers: [signer(key)]) != .signed)
        #expect(check(text, good, signers: [signer(key)], algorithm: "rsa") != .signed)
    }
}
