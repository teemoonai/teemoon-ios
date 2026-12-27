import Foundation
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Testing

@testable import NearAIInferenceSDK

// Runs with NEARAI_LIVE and NEARAI_API_KEY set, and spends that key's quota.
@Suite struct LiveEphemeralKeyTests {
    static let variables = ProcessInfo.processInfo.environment.filter { !$0.value.isEmpty }

    struct Mode: Sendable, CustomTestStringConvertible {
        let id: String
        let algorithm: SigningAlgorithm
        let ohttp: Bool
        let verifyFirst: Bool
        var testDescription: String { id }
    }

    static let modes = [
        Mode(id: "e2ee_v4_ephemeral_ed25519", algorithm: .ed25519, ohttp: false, verifyFirst: true),
        Mode(id: "e2ee_v4_ephemeral_ecdsa", algorithm: .ecdsa, ohttp: false, verifyFirst: false),
        Mode(id: "e2ee_v4_ephemeral_ed25519_ohttp", algorithm: .ed25519, ohttp: true, verifyFirst: true),
    ]

    @Test(.enabled(if: variables["NEARAI_LIVE"] != nil && variables["NEARAI_API_KEY"] != nil), .serialized, arguments: modes)
    func anEphemeralKeyAnswersForACompleteAndAStreamedChat(_ mode: Mode) async throws {
        let model = Self.variables["NEARAI_EPHEMERAL_MODEL"] ?? "Qwen/Qwen3.8-27B"
        let base = try #require(URL(string: Self.variables["NEARAI_BASE_URL"] ?? "https://cloud-api.near.ai/v1"))
        let client = try InferenceClient(
            apiKey: Self.variables["NEARAI_API_KEY"], e2ee: true, baseURL: base, maxRetries: 2, e2eeVersion: .v4, modelKeyMode: .ephemeral, ohttp: mode.ohttp,
            signingAlgorithm: mode.algorithm)
        if mode.verifyFirst { _ = try await client.verify(model: model) }
        for streamed in [false, true] {
            let receipt: VerifiedCompletionResult
            if streamed {
                let stream = client.chat.completions.stream(model: model, messages: [.user("Reply with the word ok.")], maxCompletionTokens: 1024)
                for try await _ in stream {}
                receipt = try await Self.retried { try await client.verifyResponse(stream) }
            } else {
                let completion = try await client.chat.completions.create(model: model, messages: [.user("Reply with the word ok.")], maxCompletionTokens: 1024)
                receipt = try await Self.retried { try await client.verifyResponse(completion) }
            }
            let verified = try await client.verify(model: model)
            #expect(verified.gateway.spkiFingerprint?.isEmpty == false)
            #expect(!verified.models.isEmpty)
            for report in verified.models {
                #expect(report.gpuEvidence == .verified && report.report.keyMode == "ephemeral" && report.report.modelName == model)
                #expect(report.signingPublicKey?.isEmpty == false && report.signer.signingAlgorithm == mode.algorithm)
            }
            #expect(try await client.verify(model: model).verifiedAt == verified.verifiedAt)
            #expect(receipt.signatureKind == .providerTEE && receipt.signature.signer.signingAlgorithm == mode.algorithm)
            let group = verified.models.filter { Hex.same($0.signer.signingAddress, receipt.signature.signer.signingAddress) }
            #expect(!group.isEmpty && receipt.attestations.map(\.signer.signingAddress) == group.map(\.signer.signingAddress))
        }
        await client.close()
    }

    static func retried<T>(_ body: () async throws -> T) async throws -> T {
        for _ in 0..<4 {
            do { return try await body() } catch let error as NearAIError where error.isRetryable { try await Task.sleep(for: .seconds(2)) }
        }
        return try await body()
    }
}
