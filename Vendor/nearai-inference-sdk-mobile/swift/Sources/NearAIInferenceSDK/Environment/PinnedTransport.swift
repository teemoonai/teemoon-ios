// Ported from nearai/inference-sdk go/api.go NewPinnedTransport (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// Sets an SPKI pin on every request and checks the reported peer again.
public struct PinnedTransport: HTTPTransport {
    private let base: any HTTPTransport
    private let pin: [UInt8]

    public init(base: any HTTPTransport, spkiSHA256: Data) throws {
        guard spkiSHA256.count == 32 else { throw NearAIError.detail(.apiInvalidInput, "field", "spkiSHA256") }
        self.base = base
        self.pin = [UInt8](spkiSHA256)
    }

    public init(base: any HTTPTransport, spkiFingerprint: String) throws {
        guard let pin = AttestationDecoding.hexSize(spkiFingerprint, 32) else { throw NearAIError.detail(.inputInvalid, "field", "spkiFingerprint") }
        self.base = base
        self.pin = pin
    }

    public func send(_ request: TransportRequest) async throws -> TransportResponse {
        let response = try await base.send(try pinned(request))
        try check(response.peerSPKISHA256)
        return response
    }

    public func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse {
        let response = try await base.stream(try pinned(request))
        try check(response.peerSPKISHA256)
        return response
    }

    private func pinned(_ request: TransportRequest) throws -> TransportRequest {
        guard request.isHTTPS else { throw NearAIError.detail(.apiInvalidInput, "field", "pinnedSPKISHA256") }
        var copy = request
        copy.pinnedSPKISHA256 = Data(pin)
        return copy
    }

    private func check(_ peer: Data?) throws {
        guard let peer, constantTimeEqual([UInt8](peer), pin) else { throw NearAIError(.bindingSPKIFingerprintMismatch) }
    }
}

func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for i in a.indices { difference |= a[i] ^ b[i] }
    return difference == 0
}
