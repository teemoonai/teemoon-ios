// Ported from nearai/inference-sdk go/client.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation
import NearAIVerifier

/// Verified inference through NEAR AI's gateway. Close it when finished. `maxRetries` counts extra attempts, and a zero TTL disables
/// its cache.
public final class InferenceClient: HTTPTransport, Sendable {
    let engine: InferenceEngine

    public var chat: Chat { Chat(engine: engine) }
    public var responses: Responses { Responses(engine: engine) }
    public var messages: Messages { Messages(engine: engine) }

    public convenience init(
        apiKey: String? = nil,
        e2ee: Bool = false,
        baseURL: URL = AttestationClient.defaultBaseURL,
        headers: HTTPHeaders = [:],
        maxRetries: Int = 0,
        e2eeVersion: E2EEVersion = .v4,
        modelKeyMode: E2EEKeyMode? = nil,
        ohttp: Bool = false,
        signingAlgorithm: SigningAlgorithm = .ed25519,
        tlsBinding: Bool = true,
        attestationTTL: Duration = .seconds(3600),
        responseTTL: Duration = .seconds(3600),
        acceptedTCBStatuses: [TCBStatus]? = nil,
        gatewayAcceptedTCBStatuses: [TCBStatus]? = nil,
        requireGPUEvidence: Bool = false,
        deploymentPolicy: (@Sendable (_ model: String, _ deployment: MeasuredDeployment) async throws -> Void)? = nil,
        modelDeploymentVerifier: DeploymentVerifier? = nil,
        gatewayDeploymentVerifier: DeploymentVerifier? = nil,
        cpu: CPUVerifiers = CPUVerifiers(),
        gpu: GPUVerifiers = GPUVerifiers(),
        gatewayCPU: CPUVerifiers = CPUVerifiers(),
        environment: SDKEnvironment = .default
    ) throws {
        var config = InferenceConfig(apiKey: apiKey, baseURL: baseURL.absoluteString)
        config.headers = headers
        config.maxRetries = maxRetries
        config.signingAlgorithm = signingAlgorithm
        config.e2ee = e2ee
        config.e2eeVersion = e2eeVersion
        config.modelKeyMode = modelKeyMode
        config.ohttp = ohttp
        config.tlsBinding = tlsBinding
        config.attestationTTL = attestationTTL
        config.responseTTL = responseTTL
        config.gatewayAcceptedTCBStatuses = gatewayAcceptedTCBStatuses
        config.gatewayDeploymentVerifier = gatewayDeploymentVerifier
        config.gatewayCPU = gatewayCPU
        config.modelCPU = cpu
        config.modelGPU = gpu
        config.modelAcceptedTCBStatuses = acceptedTCBStatuses
        config.requireGPUEvidence = requireGPUEvidence
        config.modelDeploymentVerifier = modelDeploymentVerifier
        config.deploymentPolicy = deploymentPolicy
        try self.init(
            engine: InferenceEngine(
                config: config, environment: environment,
                verifier: AttestationVerifier(environment: environment)))
    }

    init(engine: InferenceEngine) {
        self.engine = engine
    }

    deinit {
        engine.shutDown()
    }

    public var baseURL: URL { URL(string: engine.baseURL)! }

    /// Verifies the gateway and the model now, or returns the live verification that requests already use.
    public func verify(model: String, forceRefresh: Bool = false) async throws -> AttestationVerificationResult {
        try await engine.verify(model: model, forceRefresh: forceRefresh)
    }

    /// Sends one POST to Chat Completions, Responses, Messages or System One and returns the whole reply.
    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        try await send(request, maxRetries: nil)
    }

    public func send(_ request: TransportRequest, maxRetries: Int?) async throws -> TransportResponse {
        let reply = try await engine.roundTrip(request, maxRetries: maxRetries)
        switch reply.body {
        case .complete(let body):
            return TransportResponse(status: reply.status, headers: reply.headers, body: body, peerSPKISHA256: reply.peerSPKISHA256)
        case .events(let reader):
            var body = Data()
            while let record = try await reader.next() { body.append(record) }
            return TransportResponse(status: reply.status, headers: reply.headers, body: body, peerSPKISHA256: reply.peerSPKISHA256)
        }
    }

    /// As `send`, with the body arriving record by record.
    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        try await stream(request, maxRetries: nil)
    }

    public func stream(_ request: TransportRequest, maxRetries: Int?) async throws -> TransportStreamingResponse {
        let reply = try await engine.roundTrip(request, maxRetries: maxRetries)
        switch reply.body {
        case .complete(let body):
            return TransportStreamingResponse(
                status: reply.status, headers: reply.headers,
                body: AsyncThrowingStream { continuation in
                    continuation.yield(body)
                    continuation.finish()
                }, peerSPKISHA256: reply.peerSPKISHA256)
        case .events(let reader):
            return TransportStreamingResponse(
                status: reply.status, headers: reply.headers, body: AsyncThrowingStream(unfolding: { try await reader.next() }),
                peerSPKISHA256: reply.peerSPKISHA256, onClose: { reader.close() })
        }
    }

    /// Verifies a finished reply's receipt. Read a stream to its end first.
    public func verifyResponse(id: String) async throws -> VerifiedCompletionResult {
        try await engine.verifyResponse(id: id)
    }

    public func verifyResponse(_ response: some ReceiptIdentifiable) async throws -> VerifiedCompletionResult {
        guard let id = response.receiptID, !id.isEmpty else { throw NearAIError(.apiCompletionNotFound) }
        return try await engine.verifyResponse(id: id)
    }

    /// Releases captured responses. The client stays usable.
    public func clearResponseCache() {
        engine.clearResponseCache()
    }

    /// Cancels the client's work and drops its keys and captured bodies.
    public func close() async {
        await engine.close()
    }
}
