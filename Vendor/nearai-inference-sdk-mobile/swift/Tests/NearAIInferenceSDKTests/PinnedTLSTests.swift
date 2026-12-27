import Foundation
import NearAIInferenceSDKTestSupport
import Testing

@testable import NearAIInferenceSDK

@Suite struct SPKITests {
    static func pemToDER(_ pem: String) -> [UInt8] {
        let body = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return [UInt8](Data(base64Encoded: body)!)
    }

    @Test func ecCertificate() throws {
        let der = Self.pemToDER(Repo.text("verifier-fixtures/rs/src/dstack/fixtures/turin-vcek.pem"))
        #expect(hex(try SPKI.sha256(certificateDER: Data(der))) == "3a7f200f8d2a3446973b244210a1e94c8cca79d419b7274424ea3730817f7748")
    }

    @Test func rsaCertificate() throws {
        let der = Repo.bytes("verifier-fixtures/rs/src/snp/turin-ask.der")
        #expect(hex(try SPKI.sha256(certificateDER: Data(der))) == "0000ead352025f208bf55297c4192c34cd1b878002107366d8f2065a9ae7d3a9")
    }

    @Test func malformedDERIsRefused() {
        let der = Self.pemToDER(Repo.text("verifier-fixtures/rs/src/dstack/fixtures/turin-vcek.pem"))
        for bad: [UInt8] in [[], [0x30], Array(der.dropLast()), der + [0], [0x31, 0x00], [0x30, 0x80, 0, 0], [0x30, 0x81, 0x05, 0, 0, 0, 0, 0]] {
            #expect(throws: SPKI.MalformedCertificate.self) { _ = try SPKI.sha256(certificateDER: Data(bad)) }
        }
    }
}

@Suite struct PinnedTransportTests {
    let keyA = [UInt8](repeating: 0xa, count: 32)
    let keyB = [UInt8](repeating: 0xb, count: 32)
    let url = "https://cloud-api.near.ai/v1/chat/completions"

    func request(_ u: String? = nil) throws -> TransportRequest {
        try TransportRequest(method: "POST", url: URL(string: u ?? url)!, body: Data("{}".utf8), purpose: .inference)
    }

    @Test func setsThePinOnEveryRequest() async throws {
        let base = FixtureTransport([.init("POST", url, .response(status: 200), .response(status: 200))], defaultPeerSPKISHA256: Data(keyA))
        let pinned = try PinnedTransport(base: base, spkiSHA256: Data(keyA))
        #expect(try await pinned.send(try request()).status == 200)
        #expect(try await pinned.stream(try request()).status == 200)
        #expect(base.requests.allSatisfy { $0.pinnedSPKISHA256 == Data(keyA) })
    }

    @Test func aDifferentServerKeyIsRefusedBeforeAnyByteIsWritten() async throws {
        let base = FixtureTransport([.init("POST", url, .response(status: 200))], defaultPeerSPKISHA256: Data(keyB))
        await #expect(throws: NearAIError.self) { _ = try await PinnedTransport(base: base, spkiSHA256: Data(keyA)).send(try request()) }
        #expect(base.requests.isEmpty)
        #expect(base.refused.count == 1)
    }

    @Test func aBaseThatIgnoresThePinStillFailsClosed() async throws {
        struct Lying: HTTPTransport {
            let peer: [UInt8]?
            func send(_ request: TransportRequest) async throws -> TransportResponse { TransportResponse(status: 200, peerSPKISHA256: (peer).map { Data($0) }) }
            func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
                TransportStreamingResponse(status: 200, headers: [:], body: HTTPBodyStream { $0.finish() }, peerSPKISHA256: (peer).map { Data($0) })
            }
        }
        for peer in [keyB, nil] {
            let pinned = try PinnedTransport(base: Lying(peer: peer), spkiSHA256: Data(keyA))
            do {
                _ = try await pinned.send(try request())
                Issue.record("accepted")
            } catch let e as NearAIError {
                #expect(e.code == .bindingSPKIFingerprintMismatch)
            }
            do {
                _ = try await pinned.stream(try request())
                Issue.record("accepted")
            } catch let e as NearAIError {
                #expect(e.code == .bindingSPKIFingerprintMismatch)
            }
        }
    }

    @Test func plainHTTPWithAPinIsInvalidInput() async throws {
        let base = FixtureTransport([], defaultPeerSPKISHA256: Data(keyA))
        do {
            _ = try await PinnedTransport(base: base, spkiSHA256: Data(keyA)).send(try request("http://cloud-api.near.ai/v1/x"))
            Issue.record("accepted")
        } catch let e as NearAIError {
            #expect(e.code == .apiInvalidInput)
        }
        #expect(base.requests.isEmpty && base.unexpected.isEmpty)
    }

    @Test func pinMustBe32Bytes() {
        #expect(throws: NearAIError.self) { _ = try PinnedTransport(base: FixtureTransport([]), spkiSHA256: Data([UInt8](repeating: 0, count: 20))) }
    }

    @Test func thePinIsAlsoTakenAsTheFingerprintVerificationReturns() async throws {
        let key = (0..<32).map { UInt8($0 * 7 + 3) }
        let hex = Hex.encode(key)
        for fingerprint in [hex, hex.uppercased(), "0x" + hex] {
            let base = FixtureTransport([.init("POST", url, .response(status: 200))], defaultPeerSPKISHA256: Data(key))
            #expect(try await PinnedTransport(base: base, spkiFingerprint: fingerprint).send(try request()).status == 200)
            #expect(base.requests.map(\.pinnedSPKISHA256) == [Data(key)])
        }
        let other = FixtureTransport([.init("POST", url, .response(status: 200))], defaultPeerSPKISHA256: Data(keyB))
        await expectCodeAsync(.bindingSPKIFingerprintMismatch) { _ = try await PinnedTransport(base: other, spkiFingerprint: hex).send(try self.request()) }
    }

    @Test func aFingerprintThatIsNotOneThrowsAndNeverMeansNoPin() {
        let hex = String(repeating: "0a", count: 32)
        for bad in ["", " ", "0x", "none", String(hex.dropLast()), String(hex.dropLast(2)), hex + "0a", " " + hex, hex + "\n", "0x0x" + hex, String(repeating: "0g", count: 32), String(repeating: "\u{FF10}a", count: 32)] {
            let error = expectCode(.inputInvalid, bad) { _ = try PinnedTransport(base: FixtureTransport([]), spkiFingerprint: bad) }
            #expect(error?.details["field"] == "spkiFingerprint", "\(bad)")
        }
    }
}
