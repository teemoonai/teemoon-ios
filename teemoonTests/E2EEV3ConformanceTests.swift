//
//  E2EEV3ConformanceTests.swift
//  teemoonTests
//
//  conformance/e2ee-v3.json (docs/E2EE_V3.md): near.ai's own v3 vectors (conformance/e2ee-v3.sdk.json, inference-sdk
//  v0.3.0 ff591054, byte-identical) and teemoon's request, reply and negative vectors, generated independently by
//  tools/conformance/gen_e2ee_v3.py.
//

import CryptoKit
import Foundation
import Testing
@testable import teemoon

@Suite("E2EE v3 conformance kit")
struct E2EEV3ConformanceTests {

    static func load(_ name: String, file: String = #filePath) throws -> Data? {
        guard TestFixture.sourceTreeAvailable() else { return nil }
        let url = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/\(name)")
        return try Data(contentsOf: url)
    }

    static func kit() throws -> [String: Any]? {
        guard let data = try load("e2ee-v3.json") else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func hex(_ any: Any?) throws -> Data {
        let text = try #require(any as? String)
        return try Data(hexString: text)
    }

    static func label(_ any: Any?) throws -> E2EEFieldLabel {
        let raw = try #require(any as? String)
        return try #require(E2EEFieldLabel(rawValue: raw), "\(raw)")
    }

    static func value(at pointer: String, in doc: Any) -> Any? {
        var current: Any? = doc
        for part in pointer.split(separator: "/").map(String.init) {
            if let array = current as? [Any], let i = Int(part) { current = i < array.count ? array[i] : nil }
            else { current = (current as? [String: Any])?[part] }
        }
        return current
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a as NSObject, b as NSObject): a.isEqual(b)
        default: false
        }
    }

    // MARK: - near.ai's fixture

    @Test func theSDKFixtureIsThePinnedFileByteForByte() throws {
        guard let raw = try Self.load("e2ee-v3.sdk.json"), let kit = try Self.kit() else { return }
        let pinned = try #require((kit["sdkFixture"] as? [String: Any])?["sha256"] as? String)
        #expect(pinned == "b7b85d93fbd2a7b33ddbb49ecc6f79c41f1ec3790ab334683d860ac111e72ef8")
        #expect(Data(SHA256.hash(data: raw)).hexString == pinned)
    }

    /// Suite 2 (teemoon's): the AAD, the open and the seal are byte-exact with near.ai's vector.
    @Test func theSDKEd25519VectorOpensAndSealsByteExact() throws {
        guard let raw = try Self.load("e2ee-v3.sdk.json") else { return }
        let fixture = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let vector = try #require((fixture["vectors"] as? [[String: Any]])?.first { $0["signing_algo"] as? String == "ed25519" })
        #expect(vector["suite_id"] as? Int == 2)
        let reply = try Curve25519.Signing.PrivateKey(rawRepresentation: try Self.hex(vector["reply_secret"]))
        #expect(reply.publicKey.rawRepresentation == (try Self.hex(vector["reply_public"])))
        let modelPublic = try Self.hex(vector["model_public"])
        let label = try Self.label(vector["field"])

        let aad = try E2EERequestAAD(suite: .ed25519, replyPublicKey: try Self.hex(vector["reply_public"])).field(label)
        #expect(aad == (try Self.hex(vector["aad"])))
        let peer = try ReferencePeer(modelEd25519PubKey: modelPublic, clientSigningKey: reply)
        #expect(peer.requestAAD.field(label) == aad, "the peer binds its own reply key")

        let ciphertext = try Self.hex(vector["ciphertext"])
        let modelSecret = try Ed25519ToX25519.privateKey(seed: try Self.hex(vector["model_secret"]))
        let opened = try E2EEEnvelope.open(wireFormat: ciphertext, privateKey: modelSecret, authenticating: aad)
        #expect(String(decoding: opened, as: UTF8.self) == vector["plaintext"] as? String)

        let sealed = try E2EEEnvelope.sealRequestField(
            Data(try #require(vector["plaintext"] as? String).utf8),
            to: try Ed25519ToX25519.publicKey(edPub: modelPublic), aad: aad,
            ephemeral: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: try Self.hex(vector["ephemeral_secret"])),
            nonce: try XChaChaPoly.Nonce(data: try Self.hex(vector["nonce"])))
        #expect(sealed == ciphertext, "byte-exact with near.ai's vector")
        #expect(throws: (any Error).self, "the v2 no-AAD open must not accept a v3 field") {
            _ = try E2EEEnvelope.open(wireFormat: ciphertext, privateKey: modelSecret)
        }
    }

    /// Suite 1: teemoon has no secp256k1 ECDH and never sends it; the AAD bytes, the envelope layout and AES-256-GCM
    /// with the AAD are checked with the key the generator derived (kit `sdkFixture.derived`).
    @Test func theSDKEcdsaVectorsAADAndCipherMatch() throws {
        guard let raw = try Self.load("e2ee-v3.sdk.json"), let kit = try Self.kit() else { return }
        let fixture = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let vector = try #require((fixture["vectors"] as? [[String: Any]])?.first { $0["signing_algo"] as? String == "ecdsa" })
        #expect(vector["suite_id"] as? Int == 1)
        let replyPublic = try Self.hex(vector["reply_public"])
        let label = try Self.label(vector["field"])
        let aad = try E2EERequestAAD(suite: .ecdsa, replyPublicKey: replyPublic).field(label)
        #expect(aad == (try Self.hex(vector["aad"])))
        #expect(try E2EERequestAAD(suite: .ecdsa, replyPublicKey: replyPublic.dropFirst()).field(label) == aad,
                "the 64-byte header form gets its 04 back")

        let derived = try #require((kit["sdkFixture"] as? [String: Any])?["derived"] as? [[String: Any]])
        let key = SymmetricKey(data: try Self.hex(derived.first { $0["signing_algo"] as? String == "ecdsa" }?["aes256gcm_key"]))
        let ct = try Self.hex(vector["ciphertext"])
        let nonce = try Self.hex(vector["nonce"])
        #expect(ct.first == 0x04 && ct.dropFirst(65).prefix(12) == nonce)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: ct.dropFirst(65).prefix(12)),
                                        ciphertext: ct.dropFirst(77).dropLast(16), tag: ct.suffix(16))
        #expect(String(decoding: try AES.GCM.open(box, using: key, authenticating: aad), as: UTF8.self)
                == vector["plaintext"] as? String)
        #expect(throws: (any Error).self) { _ = try AES.GCM.open(box, using: key, authenticating: Data()) }
    }

    @Test func theAADRefusesAReplyKeyOfTheWrongShape() {
        #expect(throws: (any Error).self) { _ = try E2EERequestAAD(suite: .ed25519, replyPublicKey: Data(count: 31)) }
        #expect(throws: (any Error).self) { _ = try E2EERequestAAD(suite: .ed25519, replyPublicKey: Data(count: 65)) }
        #expect(throws: (any Error).self) { _ = try E2EERequestAAD(suite: .ecdsa, replyPublicKey: Data(count: 32)) }
        #expect(throws: (any Error).self) {
            _ = try E2EERequestAAD(suite: .ecdsa, replyPublicKey: Data([0x02]) + Data(count: 64))
        }
    }

    // MARK: - Headers and labels

    @Test func theKitsHeadersAndLabelsAreTheCodes() throws {
        guard let kit = try Self.kit() else { return }
        let peer = try ReferencePeer(modelEd25519PubKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let headers = try #require(kit["headers"] as? [String: String])
        for (name, value) in headers { #expect(peer.headers[name] == value, "\(name)") }
        let names = try #require(kit["headerNames"] as? [String])
        #expect(Set(peer.headers.keys) == Set(names))
        #expect(peer.headers["X-Client-Pub-Key"] == peer.clientPubKeyHex)
        #expect(E2EEFieldLabel.allCases.map(\.rawValue) == (kit["fieldLabels"] as? [String]))
        #expect(peer.requestAAD.prefix.count == 22 + 1 + 32)
        #expect(peer.requestAAD.prefix.prefix(22) == Data("nearai-e2ee-request-v3".utf8))
        #expect(peer.requestAAD.prefix.dropFirst(22).first == 2)
        #expect(peer.requestAAD.prefix.suffix(32) == peer.signingKey.publicKey.rawRepresentation)
    }

    // MARK: - Request transform

    @Test func theRequestVectorSealsExactlyTheKitsFieldsByteExact() throws {
        guard let kit = try Self.kit() else { return }
        let vector = try #require((kit["requestTransform"] as? [[String: Any]])?.first)
        let reply = try Curve25519.Signing.PrivateKey(rawRepresentation: try Self.hex(vector["replySeed"]))
        #expect(reply.publicKey.rawRepresentation == (try Self.hex(vector["replyPublic"])))
        let peer = try ReferencePeer(modelEd25519PubKey: try Self.hex(vector["modelPublic"]), clientSigningKey: reply)
        #expect(peer.requestAAD.prefix == (try Self.hex(vector["requestAADPrefix"])))

        let fields = try #require(vector["fields"] as? [[String: Any]])
        var seals: [String: (Curve25519.KeyAgreement.PrivateKey, XChaChaPoly.Nonce)] = [:]
        for field in fields {
            seals[try #require(field["pointer"] as? String)] = (
                try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: try Self.hex(field["ephemeralSecret"])),
                try XChaChaPoly.Nonce(data: try Self.hex(field["nonce"])))
        }
        let asked = LockedBox<[String]>([])
        let body = try JSONSerialization.data(withJSONObject: try #require(vector["body"]))
        let sealedData = try peer.encryptRequestBody(body, sealing: { pointer in
            asked.value.append(pointer)
            return seals[pointer]
        })
        let sealed = try JSONSerialization.jsonObject(with: sealedData)

        #expect(Set(asked.value) == Set(seals.keys), "sealed exactly the kit's fields: \(Set(asked.value).symmetricDifference(seals.keys))")
        #expect(asked.value.count == seals.count, "each field once")
        let modelSecret = try Ed25519ToX25519.privateKey(seed: try Self.hex(vector["modelSeed"]))
        for field in fields {
            let pointer = try #require(field["pointer"] as? String)
            #expect(Self.value(at: pointer, in: sealed) as? String == field["ciphertext"] as? String, "\(pointer)")
            let label = try Self.label(field["label"])
            #expect(peer.requestAAD.field(label) == (try Self.hex(field["aad"])), "\(pointer)")
            let opened = try E2EEEnvelope.open(wireFormat: try Self.hex(field["ciphertext"]), privateKey: modelSecret,
                                               authenticating: try Self.hex(field["aad"]))
            #expect(String(decoding: opened, as: UTF8.self) == field["plaintext"] as? String, "\(pointer)")
        }
        let original = try #require(vector["body"])
        for pointer in try #require(vector["visiblePointers"] as? [String]) {
            #expect(Self.same(Self.value(at: pointer, in: sealed), Self.value(at: pointer, in: original)), "\(pointer) stays visible")
        }
        #expect(Self.same(sealed, vector["sealedBody"]), "the whole sealed body is the kit's")
    }

    /// Without the test seam every field still opens under its own label's AAD and no other.
    @Test func everyFieldIsBoundToItsLabelAndTheReplyKey() throws {
        guard let kit = try Self.kit() else { return }
        let vector = try #require((kit["requestTransform"] as? [[String: Any]])?.first)
        let model = Curve25519.Signing.PrivateKey()
        let peer = try ReferencePeer(modelEd25519PubKey: model.publicKey.rawRepresentation)
        let modelSecret = try Ed25519ToX25519.privateKey(seed: model.rawRepresentation)
        let sealed = try JSONSerialization.jsonObject(
            with: try peer.encryptRequestBody(try JSONSerialization.data(withJSONObject: try #require(vector["body"]))))
        let other = try ReferencePeer(modelEd25519PubKey: model.publicKey.rawRepresentation)
        for field in try #require(vector["fields"] as? [[String: Any]]) {
            let pointer = try #require(field["pointer"] as? String)
            let label = try Self.label(field["label"])
            let wire = try Data(hexString: try #require(Self.value(at: pointer, in: sealed) as? String, "\(pointer)"))
            let opened = try E2EEEnvelope.open(wireFormat: wire, privateKey: modelSecret, authenticating: peer.requestAAD.field(label))
            #expect(String(decoding: opened, as: UTF8.self) == field["plaintext"] as? String, "\(pointer)")
            #expect(throws: (any Error).self, "\(pointer): no AAD") {
                _ = try E2EEEnvelope.open(wireFormat: wire, privateKey: modelSecret)
            }
            #expect(throws: (any Error).self, "\(pointer): another reply key") {
                _ = try E2EEEnvelope.open(wireFormat: wire, privateKey: modelSecret, authenticating: other.requestAAD.field(label))
            }
            for wrong in E2EEFieldLabel.allCases where wrong != label {
                #expect(throws: (any Error).self, "\(pointer) under \(wrong.rawValue)") {
                    _ = try E2EEEnvelope.open(wireFormat: wire, privateKey: modelSecret, authenticating: peer.requestAAD.field(wrong))
                }
            }
        }
    }

    /// A protected field that holds a type with no sealed form is refused, never sent in the clear.
    @Test func aProtectedFieldOfTheWrongTypeIsRefused() throws {
        let peer = try ReferencePeer(modelEd25519PubKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let bodies: [[String: Any]] = [
            ["messages": [["role": "user", "content": "hi", "name": 7]]],
            ["messages": [["role": "assistant", "reasoning_content": ["a"]]]],
            ["messages": [["role": "assistant", "tool_calls": [["function": ["name": "f", "arguments": ["q": 1]]]]]]],
            ["messages": [["role": "user", "audio": ["data": 1]]]],
            ["messages": [], "tools": [["type": "function", "function": ["name": true]]]],
            ["messages": [], "tool_choice": ["type": "function", "function": ["name": 3]]],
            ["messages": [], "function_call": ["name": ["x"]]],
        ]
        for body in bodies {
            #expect(throws: ReferenceE2EEError.self, "\(body)") { try peer.encryptRequestBody(try JSONSerialization.data(withJSONObject: body)) }
        }
    }

    // MARK: - Negative request cases

    @Test func everyNegativeRequestCaseFailsToOpen() throws {
        guard let kit = try Self.kit() else { return }
        let vector = try #require((kit["requestTransform"] as? [[String: Any]])?.first)
        let modelSecret = try Ed25519ToX25519.privateKey(seed: try Self.hex(vector["modelSeed"]))
        let cases = try #require(kit["negativeRequests"] as? [[String: Any]])
        #expect(cases.count == 5)
        for c in cases {
            #expect(throws: (any Error).self, "\(c["name"] ?? "")") {
                _ = try E2EEEnvelope.open(wireFormat: try Self.hex(c["ciphertext"]), privateKey: modelSecret,
                                          authenticating: try Self.hex(c["aad"]))
            }
        }
    }

    /// Audit (2): the reference keeps a no-AAD path for v2; a v3 request field can never be sealed through it.
    @Test func aRequestFieldIsNeverSealedWithoutTheV3AAD() throws {
        let model = Curve25519.KeyAgreement.PrivateKey().publicKey
        let peer = try ReferencePeer(modelEd25519PubKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        for aad in [Data(), Data("nearai-e2ee-request-v2".utf8) + Data([2]) + Data(count: 32) + Data([0]) + Data("x".utf8),
                    peer.requestAAD.prefix, Data("nearai-e2ee-request-v3".utf8)] {
            #expect(throws: ReferenceE2EEError.missingRequestAAD, "\(aad.hexString)") {
                _ = try E2EEEnvelope.sealRequestField(Data("hi".utf8), to: model, aad: aad)
            }
        }
        #expect(throws: Never.self) {
            _ = try E2EEEnvelope.sealRequestField(Data("hi".utf8), to: model, aad: peer.requestAAD.field(.messagesContent))
        }
    }

    // MARK: - Replies

    private static func replyPeer(_ kit: [String: Any]) throws -> ReferencePeer {
        let vector = try #require((kit["requestTransform"] as? [[String: Any]])?.first)
        let reply = try Curve25519.Signing.PrivateKey(rawRepresentation: try Self.hex(vector["replySeed"]))
        return try ReferencePeer(modelEd25519PubKey: try Self.hex(vector["modelPublic"]), clientSigningKey: reply)
    }

    @Test func theReplyVectorsOpenInJSONAndSSE() throws {
        guard let kit = try Self.kit() else { return }
        let opener = E2EEReplyOpener(peer: try Self.replyPeer(kit))
        let vectors = try #require(kit["responses"] as? [[String: Any]])
        #expect(vectors.count == 2)
        for vector in vectors {
            let name = vector["name"] as? String ?? ""
            if vector["streaming"] as? Bool == true {
                let wire = try #require(vector["wireLines"] as? [String]), expected = try #require(vector["expectedLines"] as? [String])
                #expect(wire.count == expected.count)
                for (line, want) in zip(wire, expected) {
                    let got = try opener.openSSELine(line)
                    if want.hasPrefix("data: {") {
                        let a = try JSONSerialization.jsonObject(with: Data(got.dropFirst(6).utf8))
                        let b = try JSONSerialization.jsonObject(with: Data(want.dropFirst(6).utf8))
                        #expect(Self.same(a, b), "\(name): \(want)")
                    } else {
                        #expect(got == want, "\(name)")
                    }
                }
            } else {
                let wire = try #require(vector["wire"] as? [String: Any])
                #expect(Self.same(try opener.openChat(wire, streaming: false), vector["expected"]), "\(name)")
            }
        }
    }

    @Test func everyNegativeReplyCaseIsRefused() throws {
        guard let kit = try Self.kit() else { return }
        let opener = E2EEReplyOpener(peer: try Self.replyPeer(kit))
        let cases = try #require(kit["negativeResponses"] as? [[String: Any]])
        #expect(cases.count == 30)
        for c in cases {
            let name = c["name"] as? String ?? ""
            if c["streaming"] as? Bool == true {
                let line = try #require(c["line"] as? String)
                #expect(throws: ReferenceE2EEError.self, "\(name)") { _ = try opener.openSSELine(line) }
            } else {
                let body = try #require(c["body"] as? [String: Any])
                #expect(throws: ReferenceE2EEError.self, "\(name)") { _ = try opener.openChat(body, streaming: false) }
                let line = "data: " + String(decoding: try JSONSerialization.data(withJSONObject: Self.asChunk(body)), as: UTF8.self)
                #expect(throws: ReferenceE2EEError.self, "\(name) (as a stream chunk)") { _ = try opener.openSSELine(line) }
            }
        }
    }

    /// The same body as a stream chunk: `message` becomes `delta`.
    private static func asChunk(_ body: [String: Any]) -> [String: Any] {
        guard let choices = body["choices"] as? [Any] else { return body }
        var copy = body
        copy["choices"] = choices.map { choice -> Any in
            guard var c = choice as? [String: Any] else { return choice }
            if let m = c.removeValue(forKey: "message") { c["delta"] = m }
            return c
        }
        return copy
    }

    // MARK: - The sealed-body allow-list

    /// Every top-level key a sealed body may carry is either visible by design or a container whose protected fields
    /// the v3 table names; the protected roots it refuses (`function_call`, an object `tool_choice`) stay refused.
    @Test func theAllowListIsConsistentWithV3sFieldSet() throws {
        let containers: Set<String> = ["messages", "tools"]
        let visible: Set<String> = ["model", "stream", "stream_options", "reasoning_effort", "max_tokens"]
        #expect(HTTPTransport.sealedRequestKeys == containers.union(visible))
        let roots = Set(E2EEFieldLabel.allCases.map { String($0.rawValue.prefix { $0 != "[" && $0 != "." }) })
        #expect(roots == ["messages", "tools", "tool_choice", "function_call"])
        #expect(!HTTPTransport.sealedRequestKeys.contains("function_call"))
        #expect(!HTTPTransport.isSealable(["model": "m", "messages": [], "function_call": ["name": "f"]]))
        #expect(!HTTPTransport.isSealable(["model": "m", "messages": [], "tool_choice": ["type": "function", "function": ["name": "f"]]]))
        #expect(HTTPTransport.isSealable(["model": "m", "messages": [], "tool_choice": "auto"]))
    }
}
