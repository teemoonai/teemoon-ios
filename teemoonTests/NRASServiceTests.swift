//
//  NRASServiceTests.swift
//  teemoonTests
//
//  NVIDIA NRAS GPU attestation, exercised against a REAL captured round trip
//  (Fixtures/nras_gpu_attestation.json: a live near.ai nvidia_payload, the
//  nonce it was requested with, and NVIDIA's actual response — verdict PASS
//  for four attested GPUs).
//

import Foundation
import NearAITrust
import Testing
@testable import teemoon

@Suite("NRASService")
struct NRASServiceTests {

    struct Fixture: Decodable {
        let requestNonce: String
        let nvidiaPayload: String
        let nrasResponse: [AnyJSON]
        let jwks: AnyJSON
        let verifiedAt: Double

        enum CodingKeys: String, CodingKey {
            case requestNonce = "request_nonce"
            case nvidiaPayload = "nvidia_payload"
            case nrasResponse = "nras_response"
            case jwks
            case verifiedAt = "verified_at"
        }

        var jwksData: Data { (try? JSONEncoder().encode(jwks)) ?? Data() }

        /// The service at capture time, against the captured key set. `response` nil: NVIDIA out of reach.
        func service(response: Data?, jwks: Data? = nil, keysReachable: Bool = true, at: Double? = nil) -> NRASService {
            NRASService(services: .nvidia(response: response, jwks: keysReachable ? jwks ?? jwksData : nil,
                                          on: Date(timeIntervalSince1970: at ?? verifiedAt)))
        }

        /// Raw response bytes as NVIDIA sent them (re-encoded from the fixture).
        var responseData: Data {
            (try? JSONEncoder().encode(nrasResponse)) ?? Data()
        }
    }

    /// Minimal JSON passthrough so the fixture's heterogeneous NRAS response
    /// array ([["JWT", token], {per-GPU dict}]) survives decode/encode.
    enum AnyJSON: Codable {
        case string(String)
        case array([AnyJSON])
        case object([String: AnyJSON])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let s = try? container.decode(String.self) { self = .string(s) }
            else if let a = try? container.decode([AnyJSON].self) { self = .array(a) }
            else { self = .object(try container.decode([String: AnyJSON].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let s): try container.encode(s)
            case .array(let a): try container.encode(a)
            case .object(let o): try container.encode(o)
            }
        }
    }

    static func loadFixture(file: String = #filePath) throws -> Fixture {
        let data = try TestFixture.data("nras_gpu_attestation.json", file: file)
        return try JSONDecoder().decode(Fixture.self, from: data)
    }

    /// protects: evidence that names two nonces, or another one, is never sent to NVIDIA.
    @Test(.enabled(if: TestFixture.sourceTreeAvailable())) func onlyEvidenceWithThisRequestsOneNonceIsSent() async throws {
        let data = try TestFixture.conformance("gpupayload.json")
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]), asked = try #require(root["asked"] as? String)
        for row in try #require(root["payloads"] as? [[String: Any]]) {
            let sent = LockedBox(0), takes = try #require(row["takes"] as? Bool)
            let service = NRASService(ask: { _ in sent.withValue { $0 += 1 }; return .verified })
            let verdict = await service.verify(payloadJSON: try #require(row["payload"] as? String), expectedNonceHex: asked)
            #expect(verdict.isVerified == takes && verdict.isHardFailure == !takes && sent.value == (takes ? 1 : 0), "\(row["name"] ?? "")")
        }
    }

    @Test func realEvidence_verifies() async throws {
        let fixture = try Self.loadFixture()
        let service = fixture.service(response: fixture.responseData)
        let result = await service.verify(
            payloadJSON: fixture.nvidiaPayload, expectedNonceHex: fixture.requestNonce)
        #expect(result == .verified)
    }

    @Test func nonceMismatch_failsBeforeContactingNRAS() async throws {
        let fixture = try Self.loadFixture()
        // Unreachable stub: a nonce mismatch must fail without any HTTP call.
        let service = fixture.service(response: nil)
        let result = await service.verify(
            payloadJSON: fixture.nvidiaPayload,
            expectedNonceHex: String(repeating: "00", count: 32))
        guard case .failed(let reason) = result else {
            Issue.record("expected .failed, got \(result)")
            return
        }
        #expect(reason.contains("nonce"))
    }

    @Test func missingRecordedNonce_failsClosed() async throws {
        let fixture = try Self.loadFixture()
        let service = fixture.service(response: fixture.responseData)
        let result = await service.verify(payloadJSON: fixture.nvidiaPayload, expectedNonceHex: nil)
        #expect(!result.isVerified)
    }

    @Test func unreachableNRAS_failsClosedButSoft() async throws {
        let fixture = try Self.loadFixture()
        let service = fixture.service(response: nil)
        let result = await service.verify(
            payloadJSON: fixture.nvidiaPayload, expectedNonceHex: fixture.requestNonce)
        // Unreachable NRAS fails CLOSED (degrades the session)…
        #expect(result.isUnverified)
        // …but is NOT a hard/adversarial failure — a network blip must never be
        // branded a GPU-attestation tamper with a no-bypass block.
        #expect(!result.isHardFailure)
        guard case .inconclusive(let reason) = result else {
            Issue.record("expected .inconclusive, got \(result)"); return
        }
        #expect(reason.contains("unreachable"))
    }

    /// The claim flip that used to read as NVIDIA's FAIL now breaks the ES384 signature first.
    @Test func failVerdict_rejected() async throws {
        let fixture = try Self.loadFixture()
        // Flip the overall verdict claim to false and re-encode the JWT payload segment.
        guard case .array(let pair) = fixture.nrasResponse[0],
              case .string(let jwt) = pair[1] else {
            Issue.record("unexpected fixture shape"); return
        }
        var claims = try #require(ReferenceNRAS.claims(jwt))
        claims["x-nvidia-overall-att-result"] = false
        let claimsData = try JSONSerialization.data(withJSONObject: claims)
        let claimsB64url = claimsData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let segments = jwt.split(separator: ".")
        let tampered = "\(segments[0]).\(claimsB64url).\(segments[2])"
        let response = Data(#"[["JWT","\#(tampered)"]]"#.utf8)
        let service = fixture.service(response: response)
        let result = await service.verify(
            payloadJSON: fixture.nvidiaPayload, expectedNonceHex: fixture.requestNonce)
        guard case .failed(let reason) = result else {
            Issue.record("expected .failed, got \(result)")
            return
        }
        #expect(reason.contains("signature"))
    }

    @Test func malformedResponse_rejected() async throws {
        let fixture = try Self.loadFixture()
        let service = fixture.service(response: Data("{}".utf8))
        let result = await service.verify(
            payloadJSON: fixture.nvidiaPayload, expectedNonceHex: fixture.requestNonce)
        #expect(!result.isVerified)
    }

    /// The token's own rules (issuer, nonce, algorithm, times) are the SDK's; what each answer becomes here is teemoon's.
    @Test func realToken_expiredAnHourLater() async throws {
        let f = try Self.loadFixture()
        let r = await f.service(response: f.responseData, at: f.verifiedAt + 2 * 3600)
            .verify(payloadJSON: f.nvidiaPayload, expectedNonceHex: f.requestNonce)
        #expect(r == .noSend(NVIDIADraftCopy.clock), "\(r)")
    }

    @Test func realToken_unknownKeyIsInconclusive() async throws {
        let f = try Self.loadFixture()
        let r = await f.service(response: f.responseData, jwks: Data(#"{"keys":[]}"#.utf8))
            .verify(payloadJSON: f.nvidiaPayload, expectedNonceHex: f.requestNonce)
        guard case .inconclusive = r else { Issue.record("expected inconclusive, got \(r)"); return }
    }

    @Test func realToken_keysUnreachableIsInconclusive() async throws {
        let f = try Self.loadFixture()
        let r = await f.service(response: f.responseData, keysReachable: false).verify(payloadJSON: f.nvidiaPayload, expectedNonceHex: f.requestNonce)
        guard case .inconclusive = r else { Issue.record("expected inconclusive, got \(r)"); return }
    }
}

/// teemoon's own reading of NVIDIA's answer, kept only for the shared vectors (conformance/nras.json). It checks no signature.
enum ReferenceNRAS {
    static func overallVerdict(_ response: Data) -> Bool? {
        guard let list = try? JSONSerialization.jsonObject(with: response) as? [Any],
              let pair = list.lazy.compactMap({ $0 as? [String] }).first(where: { $0.count == 2 && $0[0] == "JWT" }) else { return nil }
        return claims(pair[1])?["x-nvidia-overall-att-result"] as? Bool
    }

    static func claims(_ jwt: String) -> [String: Any]? {
        let segments = jwt.split(separator: ".")
        guard segments.count == 3 else { return nil }
        var base64 = segments[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
