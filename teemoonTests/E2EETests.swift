import Foundation
import Testing
import CryptoKit
@testable import teemoon

// MARK: - Hex Encoding/Decoding

@Suite("Hex helpers")
struct HexTests {

    @Test func roundTrip() throws {
        let original = Data([0xde, 0xad, 0xbe, 0xef, 0x00, 0xff])
        let hex = original.hexString
        #expect(hex == "deadbeef00ff")
        let decoded = try Data(hexString: hex)
        #expect(decoded == original)
    }

    @Test func emptyData() throws {
        #expect(Data().hexString == "")
        let decoded = try Data(hexString: "")
        #expect(decoded.isEmpty)
    }

    @Test func oddLengthHex_parsesTrailingSingleChar() throws {
        // "abc" is 3 chars: parses "ab" (0xab), then "c" alone → UInt8("c", radix:16) = 12.
        let data = try Data(hexString: "abc")
        #expect(data == Data([0xab, 0x0c]))
    }

    @Test func invalidCharacters_throws() {
        #expect(throws: E2EEError.invalidHex) {
            _ = try Data(hexString: "zzzz")
        }
    }
}

// MARK: - XChaChaPoly known-answer tests (draft-irtf-cfrg-xchacha-03)

@Suite("XChaChaPoly known answers")
struct XChaChaPolyKnownAnswerTests {

    /// §2.2.1 "Test Vector for the HChaCha20 Block Function".
    @Test func hchacha20_draftVector() {
        let key = Array(0x00...0x1f) as [UInt8]  // 000102...1f
        let input: [UInt8] = [
            0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x4a,
            0x00, 0x00, 0x00, 0x00, 0x31, 0x41, 0x59, 0x27,
        ]
        let expected: [UInt8] = [
            0x82, 0x41, 0x3b, 0x42, 0x27, 0xb2, 0x7b, 0xfe,
            0xd3, 0x0e, 0x42, 0x50, 0x8a, 0x87, 0x7d, 0x73,
            0xa0, 0xf9, 0xe4, 0xd5, 0x8a, 0x74, 0xa8, 0x53,
            0xc1, 0x2e, 0xc4, 0x13, 0x26, 0xd3, 0xec, 0xdc,
        ]
        #expect(XChaChaPoly.hchacha20(key: key, input: input) == expected)
    }

    /// §A.3.1 AEAD_XChaCha20_Poly1305 test vector (with AAD).
    @Test func aead_draftVector() throws {
        let plaintext = try Data(hexString:
            "4c616469657320616e642047656e746c656d656e206f662074686520636c6173" +
            "73206f66202739393a204966204920636f756c64206f6666657220796f75206f" +
            "6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73" +
            "637265656e20776f756c642062652069742e")
        let aad = try Data(hexString: "50515253c0c1c2c3c4c5c6c7")
        let key = SymmetricKey(data: try Data(hexString:
            "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"))
        let nonce = try XChaChaPoly.Nonce(data: try Data(hexString:
            "404142434445464748494a4b4c4d4e4f5051525354555657"))
        let expectedCiphertext = try Data(hexString:
            "bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb" +
            "731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452" +
            "2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9" +
            "21f9664c97637da9768812f615c68b13b52e")
        let expectedTag = try Data(hexString: "c0875924c1c7987947deafd8780acf49")

        let box = try XChaChaPoly.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        #expect(box.ciphertext == expectedCiphertext)
        #expect(box.tag == expectedTag)

        let opened = try XChaChaPoly.open(box, using: key, authenticating: aad)
        #expect(opened == plaintext)
    }
}

// MARK: - XChaChaPoly seal/open

@Suite("XChaChaPoly")
struct XChaChaPolyTests {

    @Test func roundTrip() throws {
        let key = SymmetricKey(size: .bits256)
        let plaintext = Data("Hello, TEE world!".utf8)
        let box = try XChaChaPoly.seal(plaintext, using: key)
        let reconstructed = try XChaChaPoly.SealedBox(combined: box.combined)
        let recovered = try XChaChaPoly.open(reconstructed, using: key)
        #expect(recovered == plaintext)
    }

    @Test func wrongKey_fails() throws {
        let key1 = SymmetricKey(size: .bits256)
        let key2 = SymmetricKey(size: .bits256)
        let box = try XChaChaPoly.seal(Data("secret".utf8), using: key1)
        #expect(throws: (any Error).self) {
            _ = try XChaChaPoly.open(box, using: key2)
        }
    }

    /// A 32-BYTE plaintext, not "x". The one-byte version failed about once in
    /// 256 runs and looked like a nonce-reuse alarm: two different keystreams
    /// produce two different single bytes with probability 255/256, so the
    /// ciphertext comparison collided by chance. The NONCE assertion — the
    /// actual invariant — passed every time, including on the run that failed.
    ///
    /// Widening the plaintext takes the collision probability to 2^-256 and
    /// keeps the intent. Deleting the ciphertext check would also have removed
    /// the flake, but it is worth keeping: a stream cipher reusing a nonce shows
    /// up here as identical ciphertext even if the nonce field looks fresh.
    ///
    /// A security test that cries wolf 0.4% of the time is worse than no test —
    /// it teaches the reader to re-run rather than investigate.
    @Test func freshNonceEverySeal() throws {
        let key = SymmetricKey(size: .bits256)
        let plaintext = Data(repeating: 0xA5, count: 32)
        let box1 = try XChaChaPoly.seal(plaintext, using: key)
        let box2 = try XChaChaPoly.seal(plaintext, using: key)
        #expect(box1.nonce.bytes != box2.nonce.bytes)
        #expect(box1.ciphertext != box2.ciphertext)
    }

    @Test func combinedTooShort_throws() {
        #expect(throws: XChaChaPoly.Error.incorrectCombinedSize) {
            _ = try XChaChaPoly.SealedBox(combined: Data(count: 24 + 15))
        }
    }

    @Test func nonceWrongLength_throws() {
        #expect(throws: XChaChaPoly.Error.incorrectNonceSize) {
            _ = try XChaChaPoly.Nonce(data: Data(count: 12))
        }
    }
}

// MARK: - Ed25519 → X25519 Key Conversion

@Suite("Ed25519 to X25519 conversion")
struct KeyConversionTests {

    @Test func seedConversion_producesValidKey() throws {
        let edKey = Curve25519.Signing.PrivateKey()
        let xKey = try Ed25519ToX25519.privateKey(seed: edKey.rawRepresentation)
        // Should produce a valid 32-byte X25519 key that can do ECDH.
        let peer = Curve25519.KeyAgreement.PrivateKey()
        let shared = try xKey.sharedSecretFromKeyAgreement(with: peer.publicKey)
        // Shared secret should be non-empty.
        let desc = shared.description
        #expect(!desc.isEmpty)
    }

    @Test func pubKeyConversion_matchesCryptoKit() throws {
        // CryptoKit's Curve25519.Signing and KeyAgreement share the same underlying
        // curve, but use different raw representations. Our conversion must produce
        // a public key that agrees with the private key's X25519 form.
        let edPrivate = Curve25519.Signing.PrivateKey()
        let xPrivate = try Ed25519ToX25519.privateKey(seed: edPrivate.rawRepresentation)
        let xPubFromConversion = try Ed25519ToX25519.publicKey(edPub: edPrivate.publicKey.rawRepresentation)

        // Both should yield the same X25519 public key.
        #expect(xPrivate.publicKey.rawRepresentation == xPubFromConversion.rawRepresentation)
    }

    @Test func invalidLength_throws() {
        #expect(throws: ReferenceE2EEError.invalidKeyLength) {
            _ = try Ed25519ToX25519.publicKey(edPub: Data(count: 16))
        }
    }
}

// MARK: - isE2EEActive flag

@Suite("isE2EEActive propagation")
struct E2EEActiveFlagTests {

    @Test func requestResult_flagReflectsSessionPresence() {
        let resultWithE2EE = RequestResult(
            url: nil, requestHeaders: nil, requestBodyJSON: nil,
            responseBody: nil, toolCalls: [], outputTokens: nil,
            teeVerification: nil, isE2EEActive: true
        )
        #expect(resultWithE2EE.isE2EEActive == true)

        let resultWithoutE2EE = RequestResult(
            url: nil, requestHeaders: nil, requestBodyJSON: nil,
            responseBody: nil, toolCalls: [], outputTokens: nil,
            teeVerification: nil, isE2EEActive: false
        )
        #expect(resultWithoutE2EE.isE2EEActive == false)
    }

    @Test func debugInfo_preservesE2EEFlag() {
        let info = LastRequestDebugInfo(
            providerName: "near.ai", url: nil,
            requestHeaders: nil, requestBodyJSON: nil,
            responseBody: nil, toolCalls: [],
            threadID: UUID(), totalDuration: nil,
            timeToFirstToken: nil, outputTokens: nil,
            isE2EEActive: true, teeVerification: nil
        )
        #expect(info.isE2EEActive == true)

        let infoOff = LastRequestDebugInfo(
            providerName: "OpenAI", url: nil,
            requestHeaders: nil, requestBodyJSON: nil,
            responseBody: nil, toolCalls: [],
            threadID: UUID(), totalDuration: nil,
            timeToFirstToken: nil, outputTokens: nil,
            isE2EEActive: false, teeVerification: nil
        )
        #expect(infoOff.isE2EEActive == false)
    }
}
