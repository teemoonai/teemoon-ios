//
//  E2EEV4ConformanceTests.swift
//  teemoonTests
//
//  conformance/e2ee-v4.sdk.json: near.ai's v4 vectors, byte-identical to inference-proxy tests/fixtures/e2ee-v4.json
//  (provenance in conformance/e2ee-v4.sdk.source.json). Both suites' request AADs, request frames, response keys,
//  JSON reply, SSE events, end and abort must reproduce; the rejection cases are the proxy's and the SDK's.
//  The ECDSA request is opened with the vector's shared secret: the app has no secp256k1 and seals only Ed25519.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("E2EE v4 conformance (near.ai vectors)")
struct E2EEV4ConformanceTests {

    static func load(_ name: String, file: String = #filePath) throws -> Data? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/\(name)")
        return try Data(contentsOf: url)
    }

    static func fixture() throws -> [String: Any]? {
        guard let data = try load("e2ee-v4.sdk.json") else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func suite(_ name: String) throws -> [String: Any]? {
        guard let f = try fixture() else { return nil }
        return try #require((f["suites"] as? [String: Any])?[name] as? [String: Any])
    }

    static func hex(_ any: Any?) throws -> Data { try Data(hexString: try #require(any as? String)) }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a = a as? NSObject, let b = b as? NSObject else { return a == nil && b == nil }
        return a.isEqual(b)
    }

    static func keyBytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

    static func session(_ s: [String: Any], suite: E2EESuite, request: String, stream: Bool) throws -> E2EEV4Session {
        let reply = try E2EEV4.canonicalReplyKey(try hex(s["client_public_key_header_hex"]), suite: suite)
        let req = try #require(s[request] as? [String: Any])
        return E2EEV4Session(suite: suite, replyKey: reply, sharedSecret: try hex(req["shared_secret_hex"]),
                             requestNonce: try hex(s["request_nonce_hex"]), path: try #require(s["endpoint_path"] as? String),
                             stream: stream)
    }

    /// Model side of a request: HKDF(shared, suite label) then the suite's AEAD under the request AAD.
    static func openRequest(_ blob: Data, suite: E2EESuite, sharedSecret: Data, aad: Data) throws -> Data {
        let info = suite == .ed25519 ? "ed25519_encryption" : "ecdsa_encryption"
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: sharedSecret), salt: Data(),
                                         info: Data(info.utf8), outputByteCount: 32)
        switch suite {
        case .ed25519:
            return try XChaChaPoly.open(XChaChaPoly.SealedBox(combined: blob.dropFirst(32)), using: key, authenticating: aad)
        case .ecdsa:
            return try AES.GCM.open(AES.GCM.SealedBox(combined: blob.dropFirst(65)), using: key, authenticating: aad)
        }
    }

    /// The proxy's `unpad_request_frame`: version, time, nonce, inner JSON; canonical length and zero padding.
    static func parseRequestFrame(_ frame: Data) throws -> (secs: UInt64, nonce: Data, inner: Data) {
        let b = [UInt8](frame)
        try #require(b.count >= 29 && b[0] == 4)
        let secs = b[1..<9].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let length = b[25..<29].reduce(0) { $0 << 8 | Int($1) }
        try #require(b.count == E2EEV4.paddedLength(29 + length, block: 256))
        try #require(b[(29 + length)...].allSatisfy { $0 == 0 })
        return (secs, Data(b[9..<25]), Data(b[29..<(29 + length)]))
    }

    /// Seals a reply frame the way the proxy does, for rejection cases the fixture does not carry.
    static func sealReply(_ object: [String: Any], session: E2EEV4Session, salt: Data, kind: E2EEV4.FrameKind,
                          seq: UInt64, isFinal: Bool, frame override: Data? = nil) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: object)
        var frame = withUnsafeBytes(of: UInt32(json.count).bigEndian) { Data($0) } + json
        frame += Data(count: E2EEV4.paddedLength(frame.count, block: 64) - frame.count)
        let key = E2EEV4.responseKey(sharedSecret: session.sharedSecret, salt: salt, suite: session.suite,
                                     replyKey: session.replyKey, requestNonce: session.requestNonce)
        let aad = E2EEV4.responseAAD(suite: session.suite, replyKey: session.replyKey, requestNonce: session.requestNonce,
                                     salt: salt, path: session.path, stream: session.stream, kind: kind, seq: seq,
                                     isFinal: isFinal)
        let box = try XChaChaPoly.seal(override ?? frame, using: key, authenticating: aad)
        return (salt + box.combined).hexString
    }

    static func line(_ key: String, _ hex: String, extra: [String: Any] = [:]) throws -> String {
        var o = extra
        o[key] = hex
        return String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
    }

    // MARK: - The fixture itself

    @Test func theFixtureIsThePinnedFileByteForByte() throws {
        guard let raw = try Self.load("e2ee-v4.sdk.json"), let src = try Self.load("e2ee-v4.sdk.source.json") else { return }
        let source = try #require(try JSONSerialization.jsonObject(with: src) as? [String: Any])
        #expect(source["sha256"] as? String == "abaa9f06069c0cb9a79f7f9c7256b164d3f4bde18c14009205fe9ce541723210")
        #expect(Data(SHA256.hash(data: raw)).hexString == source["sha256"] as? String)
        #expect(try Self.fixture()?["version"] as? Int == 4)
    }

    @Test func padmeBucketsMatchEveryCase() throws {
        guard let f = try Self.fixture() else { return }
        let cases = try #require(f["padme_cases"] as? [[String: Int]])
        #expect(cases.count == 16)
        for c in cases {
            let n = try #require(c["input"])
            #expect(E2EEV4.padme(n) == c["padme"], "padme(\(n))")
            #expect(E2EEV4.paddedLength(n, block: 256) == c["req_padded"], "request bucket(\(n))")
            #expect(E2EEV4.paddedLength(n, block: 64) == c["resp_padded"], "response bucket(\(n))")
        }
    }

    // MARK: - Requests

    @Test(arguments: [("ecdsa", E2EESuite.ecdsa), ("ed25519", E2EESuite.ed25519)])
    func requestAADAndFrameReproduce(name: String, suite: E2EESuite) throws {
        guard let s = try Self.suite(name) else { return }
        #expect(s["suite_id"] as? Int == Int(suite.rawValue))
        let reply = try E2EEV4.canonicalReplyKey(try Self.hex(s["client_public_key_header_hex"]), suite: suite)
        #expect(reply == (try Self.hex(s["canonical_reply_public_key_hex"])))
        let model = try #require(s["model"] as? String)
        let path = try #require(s["endpoint_path"] as? String)
        #expect(path == E2EEV4.chatPath)
        for (key, stream) in [("request", false), ("stream_request", true)] {
            let req = try #require(s[key] as? [String: Any])
            #expect(req["stream"] as? Bool == stream)
            let aad = E2EEV4.requestAAD(suite: suite, replyKey: reply, path: path, model: model, stream: stream)
            #expect(aad == (try Self.hex(req["aad_hex"])), "\(name) \(key) AAD")
            let frame = try Self.openRequest(try Self.hex(req["ciphertext_hex"]), suite: suite,
                                             sharedSecret: try Self.hex(req["shared_secret_hex"]), aad: aad)
            let parsed = try Self.parseRequestFrame(frame)
            #expect(parsed.secs == UInt64(try #require(s["unix_secs"] as? Int)))
            #expect(parsed.nonce == (try Self.hex(s["request_nonce_hex"])))
            let inner = try JSONSerialization.jsonObject(with: parsed.inner)
            #expect(Self.same(inner, req["inner_json"]), "\(name) \(key) inner JSON")
            #expect(try E2EEV4.requestFrame(inner: parsed.inner, unixSecs: parsed.secs, nonce: parsed.nonce) == frame,
                    "\(name) \(key) frame rebuilt byte-exact")
        }
    }

    @Test func theEd25519SharedSecretIsTheModelSideECDH() throws {
        guard let s = try Self.suite("ed25519") else { return }
        let modelX = try Ed25519ToX25519.privateKey(seed: try Self.hex(s["model_private_key_hex"]))
        let modelEdPub = try Curve25519.Signing.PrivateKey(rawRepresentation: try Self.hex(s["model_private_key_hex"])).publicKey
        #expect(modelEdPub.rawRepresentation == (try Self.hex(s["model_public_key_hex"])))
        for key in ["request", "stream_request"] {
            let req = try #require(s[key] as? [String: Any])
            let blob = try Self.hex(req["ciphertext_hex"])
            let eph = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: blob.prefix(32))
            let shared = try modelX.sharedSecretFromKeyAgreement(with: eph).withUnsafeBytes { Data($0) }
            #expect(shared == (try Self.hex(req["shared_secret_hex"])), "\(key)")
        }
    }

    /// Our seal, opened model-side with the vector's model key: same AAD, same frame, the session keeps the secret.
    @Test(arguments: ["request", "stream_request"])
    func ourSealOpensModelSide(key: String) throws {
        guard let s = try Self.suite("ed25519") else { return }
        let client = try Curve25519.Signing.PrivateKey(rawRepresentation: try Self.hex(s["client_private_key_hex"]))
        #expect(client.publicKey.rawRepresentation == (try Self.hex(s["client_public_key_header_hex"])))
        let peer = try ReferencePeer(modelEd25519PubKey: try Self.hex(s["model_public_key_hex"]), clientSigningKey: client)
        let req = try #require(s[key] as? [String: Any])
        let inner = try #require(req["inner_json"] as? [String: Any])
        let secs = try #require(s["unix_secs"] as? Int)
        let nonce = try Self.hex(s["request_nonce_hex"])
        let sealed = try E2EEV4.sealChat(inner, peer: peer, now: Date(timeIntervalSince1970: TimeInterval(secs)), nonce: nonce)

        #expect(sealed.headers["X-Encryption-Version"] == "4")
        #expect(sealed.headers["X-Signing-Algo"] == "ed25519")
        #expect(sealed.headers["X-Client-Pub-Key"] == s["client_public_key_header_hex"] as? String)
        #expect(sealed.headers["X-Model-Pub-Key"] == s["model_public_key_hex"] as? String)
        let outer = try #require(try JSONSerialization.jsonObject(with: sealed.body) as? [String: Any])
        #expect(Set(outer.keys) == ["model", "stream", "encrypted_request"])
        #expect(outer["model"] as? String == s["model"] as? String)
        #expect(outer["stream"] as? Bool == req["stream"] as? Bool)

        let blob = try Self.hex(outer["encrypted_request"])
        let modelX = try Ed25519ToX25519.privateKey(seed: try Self.hex(s["model_private_key_hex"]))
        let eph = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: blob.prefix(32))
        let shared = try modelX.sharedSecretFromKeyAgreement(with: eph).withUnsafeBytes { Data($0) }
        #expect(shared == sealed.session.sharedSecret)
        let frame = try Self.openRequest(blob, suite: .ed25519, sharedSecret: shared, aad: try Self.hex(req["aad_hex"]))
        let parsed = try Self.parseRequestFrame(frame)
        #expect(parsed.secs == UInt64(secs))
        #expect(parsed.nonce == nonce)
        #expect(Self.same(try JSONSerialization.jsonObject(with: parsed.inner), inner))
        #expect(sealed.session.stream == (req["stream"] as? Bool ?? false))
        #expect(sealed.session.requestNonce == nonce)
    }

    @Test func aFreshSealDrawsAFreshNonceEachTime() throws {
        guard let s = try Self.suite("ed25519") else { return }
        let peer = try ReferencePeer(modelEd25519PubKey: try Self.hex(s["model_public_key_hex"]))
        let inner: [String: Any] = ["model": "m", "messages": [["role": "user", "content": "x"]]]
        let a = try E2EEV4.sealChat(inner, peer: peer), b = try E2EEV4.sealChat(inner, peer: peer)
        #expect(a.session.requestNonce.count == 16)
        #expect(a.session.requestNonce != b.session.requestNonce)
        #expect(a.session.sharedSecret != b.session.sharedSecret)
        let outer = try #require(try JSONSerialization.jsonObject(with: a.body) as? [String: Any])
        #expect(Set(outer.keys) == ["model", "encrypted_request"], "no inner stream → no outer stream")
    }

    @Test func aNonContributoryModelKeyNeverSeals() throws {
        guard let f = try Self.fixture() else { return }
        let zero = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: try Self.hex(f["non_contributory_x25519_pub_hex"]))
        let peer = try ReferencePeer(bypassingConversionWith: zero, modelPubKeyHex: String(repeating: "0", count: 64))
        #expect(throws: (any Error).self) {
            try E2EEV4.sealChat(["model": "m", "messages": []], peer: peer)
        }
    }

    @Test func aBodyWithoutAModelOrWithANonBoolStreamIsNotSealed() throws {
        guard let s = try Self.suite("ed25519") else { return }
        let peer = try ReferencePeer(modelEd25519PubKey: try Self.hex(s["model_public_key_hex"]))
        #expect(throws: ReferenceE2EEError.encryptionFailed) { try E2EEV4.sealChat(["messages": []], peer: peer) }
        #expect(throws: ReferenceE2EEError.encryptionFailed) { try E2EEV4.sealChat(["model": "m", "stream": "yes"], peer: peer) }
        #expect(throws: ReferenceE2EEError.encryptionFailed) { try E2EEV4.sealChat(["model": "m", "stream": 1], peer: peer) }
    }

    // MARK: - Replies

    @Test(arguments: [("ecdsa", E2EESuite.ecdsa), ("ed25519", E2EESuite.ed25519)])
    func theJSONReplyOpens(name: String, suite: E2EESuite) throws {
        guard let s = try Self.suite(name) else { return }
        let session = try Self.session(s, suite: suite, request: "request", stream: false)
        let resp = try #require(s["json_response"] as? [String: Any])
        let salt = try Self.hex(s["response_salt_hex"])
        let key = E2EEV4.responseKey(sharedSecret: session.sharedSecret, salt: salt, suite: suite,
                                     replyKey: session.replyKey, requestNonce: session.requestNonce)
        #expect(Self.keyBytes(key) == (try Self.hex(resp["response_key_hex"])))
        let aad = E2EEV4.responseAAD(suite: suite, replyKey: session.replyKey, requestNonce: session.requestNonce,
                                     salt: salt, path: session.path, stream: false, kind: .response, seq: 0, isFinal: true)
        #expect(aad == (try Self.hex(resp["aad_hex"])))
        let outer: [String: Any] = ["id": "chatcmpl-v4-vec", "object": "chat.completion", "model": "outer-model",
                                    "usage": ["total_tokens": 12], "encrypted_response": resp["ciphertext_hex"] as Any]
        let opened = try E2EEV4.openResponse(outer, session: session)
        #expect(Self.same(opened, resp["plaintext"]))
        #expect(opened["model"] as? String == s["model"] as? String, "the sealed model, never the outer one")
    }

    @Test(arguments: [("ecdsa", E2EESuite.ecdsa), ("ed25519", E2EESuite.ed25519)])
    func theStreamOpensInOrderAndEndsOnItsCount(name: String, suite: E2EESuite) throws {
        guard let s = try Self.suite(name) else { return }
        let session = try Self.session(s, suite: suite, request: "stream_request", stream: true)
        let sse = try #require(s["sse"] as? [String: Any])
        let salt = try Self.hex(s["response_salt_hex"])
        let key = E2EEV4.responseKey(sharedSecret: session.sharedSecret, salt: salt, suite: suite,
                                     replyKey: session.replyKey, requestNonce: session.requestNonce)
        #expect(Self.keyBytes(key) == (try Self.hex(sse["response_key_hex"])))
        let events = try #require(sse["events"] as? [[String: Any]])
        let opener = E2EEV4StreamOpener(session: session)
        for (i, ev) in events.enumerated() {
            #expect(ev["chunk_seq"] as? Int == i)
            let aad = E2EEV4.responseAAD(suite: suite, replyKey: session.replyKey, requestNonce: session.requestNonce,
                                         salt: salt, path: session.path, stream: true, kind: .streamEvent,
                                         seq: UInt64(i), isFinal: false)
            #expect(aad == (try Self.hex(ev["aad_hex"])))
            guard case .event(let chunk)? = try opener.open(data: try Self.line("encrypted_event", try #require(ev["ciphertext_hex"] as? String),
                                                                                 extra: ["id": "chatcmpl-v4-sse"]))
            else { Issue.record("event \(i) did not open as an event"); return }
            #expect(Self.same(chunk, ev["plaintext"]))
        }
        #expect(opener.pinnedSalt == salt)
        let end = try #require(sse["end"] as? [String: Any])
        let endAAD = E2EEV4.responseAAD(suite: suite, replyKey: session.replyKey, requestNonce: session.requestNonce,
                                        salt: salt, path: session.path, stream: true, kind: .streamEnd, seq: 2, isFinal: true)
        #expect(endAAD == (try Self.hex(end["aad_hex"])))
        guard case .end(let count)? = try opener.open(data: try Self.line("encrypted_end", try #require(end["ciphertext_hex"] as? String)))
        else { Issue.record("end did not open"); return }
        #expect(count == 2)
        #expect(try opener.open(data: "[DONE]") == nil)
        try opener.finish()
    }

    @Test(arguments: [("ecdsa", E2EESuite.ecdsa), ("ed25519", E2EESuite.ed25519)])
    func theAbortFrameOpensAsAnAbort(name: String, suite: E2EESuite) throws {
        guard let s = try Self.suite(name) else { return }
        let session = try Self.session(s, suite: suite, request: "stream_request", stream: true)
        let sse = try #require(s["sse"] as? [String: Any])
        let events = try #require(sse["events"] as? [[String: Any]])
        let abort = try #require(sse["abort"] as? [String: Any])
        let salt = try Self.hex(s["response_salt_hex"])
        let aad = E2EEV4.responseAAD(suite: suite, replyKey: session.replyKey, requestNonce: session.requestNonce,
                                     salt: salt, path: session.path, stream: true, kind: .streamAbort, seq: 1, isFinal: true)
        #expect(aad == (try Self.hex(abort["aad_hex"])))
        let opener = E2EEV4StreamOpener(session: session)
        _ = try opener.open(data: try Self.line("encrypted_event", try #require(events[0]["ciphertext_hex"] as? String)))
        #expect(throws: E2EEV4Error.aborted(type: "upstream_error", code: "502")) {
            try opener.open(data: try Self.line("encrypted_abort", try #require(abort["ciphertext_hex"] as? String)))
        }
    }

    // MARK: - Rejections

    @Test func aStreamThatSkipsReordersOrTruncatesIsRefused() throws {
        guard let s = try Self.suite("ed25519") else { return }
        let session = try Self.session(s, suite: .ed25519, request: "stream_request", stream: true)
        let sse = try #require(s["sse"] as? [String: Any])
        let ev = try #require(sse["events"] as? [[String: Any]]).map { try Self.line("encrypted_event", $0["ciphertext_hex"] as! String) }
        let end = try Self.line("encrypted_end", try #require((sse["end"] as? [String: Any])?["ciphertext_hex"] as? String))

        #expect(throws: E2EEV4Error.authenticationFailed, "frame 1 first") {
            try E2EEV4StreamOpener(session: session).open(data: ev[1])
        }
        let short = E2EEV4StreamOpener(session: session)
        _ = try short.open(data: ev[0])
        #expect(throws: E2EEV4Error.authenticationFailed, "end at seq 1 is not the vector's end") { try short.open(data: end) }

        let early = E2EEV4StreamOpener(session: session)
        _ = try early.open(data: ev[0]); _ = try early.open(data: ev[1])
        #expect(throws: E2EEV4Error.truncated) { try early.open(data: "[DONE]") }
        #expect(throws: E2EEV4Error.truncated) { try early.finish() }

        let after = E2EEV4StreamOpener(session: session)
        _ = try after.open(data: ev[0]); _ = try after.open(data: ev[1]); _ = try after.open(data: end)
        #expect(throws: E2EEV4Error.afterEnd) { try after.open(data: ev[0]) }

        #expect(throws: E2EEV4Error.authenticationFailed, "a stream event is not a JSON reply") {
            let plain = try Self.session(s, suite: .ed25519, request: "stream_request", stream: false)
            try E2EEV4StreamOpener(session: plain).open(data: ev[0])
        }
    }

    @Test func plaintextChunksErrorsAndExtraOuterKeysAreRefused() throws {
        guard let s = try Self.suite("ed25519") else { return }
        let session = try Self.session(s, suite: .ed25519, request: "stream_request", stream: true)
        let sse = try #require(s["sse"] as? [String: Any])
        let hex0 = try #require((sse["events"] as? [[String: Any]])?[0]["ciphertext_hex"] as? String)
        let o = { E2EEV4StreamOpener(session: session) }
        #expect(throws: E2EEV4Error.unexpectedOuter("choices")) {
            try o().open(data: #"{"choices":[{"delta":{"content":"hi"}}]}"#)
        }
        #expect(throws: E2EEV4Error.unexpectedOuter("error")) { try o().open(data: #"{"error":{"message":"x"}}"#) }
        #expect(throws: E2EEV4Error.unexpectedOuter("choices")) {
            try o().open(data: try Self.line("encrypted_event", hex0, extra: ["choices": []]))
        }
        #expect(throws: E2EEV4Error.unexpectedOuter("ciphertext")) {
            try o().open(data: try Self.line("encrypted_event", hex0, extra: ["encrypted_end": hex0]))
        }
        #expect(throws: E2EEV4Error.unexpectedOuter("ciphertext")) { try o().open(data: #"{"id":"x"}"#) }
        var tampered = Array(try Data(hexString: hex0)); tampered[tampered.count - 1] ^= 1
        #expect(throws: E2EEV4Error.authenticationFailed) {
            try o().open(data: try Self.line("encrypted_event", Data(tampered).hexString))
        }
        let json = try Self.session(s, suite: .ed25519, request: "request", stream: false)
        let resp = try #require((s["json_response"] as? [String: Any])?["ciphertext_hex"] as? String)
        #expect(throws: E2EEV4Error.unexpectedOuter("choices")) {
            try E2EEV4.openResponse(["encrypted_response": resp, "choices": []], session: json)
        }
        #expect(throws: E2EEV4Error.unexpectedOuter("id")) {
            try E2EEV4.openResponse(["encrypted_response": resp, "id": "someone-else"], session: json)
        }
    }

    @Test func aChangedSaltAndAWrongEndCountAreRefused() throws {
        guard let s = try Self.suite("ed25519") else { return }
        let session = try Self.session(s, suite: .ed25519, request: "stream_request", stream: true)
        let salt = try Self.hex(s["response_salt_hex"])
        let other = Data(repeating: 0x42, count: 16)
        let chunk: [String: Any] = ["choices": [["index": 0, "delta": ["content": "x"]]]]

        let swapped = E2EEV4StreamOpener(session: session)
        _ = try swapped.open(data: try Self.line("encrypted_event", try Self.sealReply(chunk, session: session, salt: salt,
                                                                                       kind: .streamEvent, seq: 0, isFinal: false)))
        #expect(throws: E2EEV4Error.saltChanged) {
            try swapped.open(data: try Self.line("encrypted_event", try Self.sealReply(chunk, session: session, salt: other,
                                                                                       kind: .streamEvent, seq: 1, isFinal: false)))
        }

        let counted = E2EEV4StreamOpener(session: session)
        _ = try counted.open(data: try Self.line("encrypted_event", try Self.sealReply(chunk, session: session, salt: salt,
                                                                                       kind: .streamEvent, seq: 0, isFinal: false)))
        #expect(throws: E2EEV4Error.chunkCountMismatch(expected: 1, got: 2)) {
            try counted.open(data: try Self.line("encrypted_end", try Self.sealReply(["chunk_count": 2], session: session,
                                                                                     salt: salt, kind: .streamEnd, seq: 1, isFinal: true)))
        }
        let extra = E2EEV4StreamOpener(session: session)
        #expect(throws: E2EEV4Error.chunkCountMismatch(expected: 0, got: 0)) {
            try extra.open(data: try Self.line("encrypted_end", try Self.sealReply(["chunk_count": 0, "more": 1], session: session,
                                                                                   salt: salt, kind: .streamEnd, seq: 0, isFinal: true)))
        }
    }

    @Test func nonZeroPaddingAndNonCanonicalLengthsAreRefused() throws {
        var frame = Data([0, 0, 0, 2]) + Data("{}".utf8) + Data(count: 58)
        #expect(try E2EEV4.unpadResponseFrame(frame) == Data("{}".utf8))
        frame[63] = 1
        #expect(throws: E2EEV4Error.badFrame) { try E2EEV4.unpadResponseFrame(frame) }
        #expect(throws: E2EEV4Error.badFrame) {
            try E2EEV4.unpadResponseFrame(Data([0, 0, 0, 2]) + Data("{}".utf8) + Data(count: 122))
        }
        #expect(throws: E2EEV4Error.badFrame) { try E2EEV4.unpadResponseFrame(Data([0, 0, 0, 99]) + Data(count: 60)) }
        #expect(throws: E2EEV4Error.badFrame) { try E2EEV4.unpadResponseFrame(Data([0, 0])) }
    }
}
