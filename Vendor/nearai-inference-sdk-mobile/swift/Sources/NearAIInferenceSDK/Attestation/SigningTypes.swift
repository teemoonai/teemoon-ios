// Ported from nearai/inference-sdk go/types.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

public enum SigningAlgorithm: String, Sendable, CaseIterable {
    case ed25519
    case ecdsa
}

/// An algorithm with an Ed25519 public key or an Ethereum address, hex.
public struct SigningIdentity: Sendable, Equatable {
    public var signingAlgorithm: SigningAlgorithm
    public var signingAddress: String

    public init(signingAlgorithm: SigningAlgorithm, signingAddress: String) {
        self.signingAlgorithm = signingAlgorithm
        self.signingAddress = signingAddress
    }

    public static func == (a: SigningIdentity, b: SigningIdentity) -> Bool {
        a.signingAlgorithm == b.signingAlgorithm && a.signingAddress.utf8.elementsEqual(b.signingAddress.utf8)
    }
}

/// A receipt as the service returned it, unverified.
public struct CompletionSignature: Sendable {
    public struct Kind: RawRepresentable, Hashable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { self.rawValue = value }
        public var description: String { rawValue }

        public static let gateway = Kind(rawValue: "gateway")
        public static let providerTEE = Kind(rawValue: "provider_tee")
    }

    public var kind: Kind
    public var signedText: String
    /// Hex: 64 bytes for Ed25519, 65 for ECDSA.
    public var signature: String
    public var signer: SigningIdentity

    public init(kind: Kind, signedText: String, signature: String, signer: SigningIdentity) {
        self.kind = kind
        self.signedText = signedText
        self.signature = signature
        self.signer = signer
    }
}

/// An OHTTP key configuration and the gateway's signature over it, unverified.
public struct OHTTPAttestation: Sendable {
    public var signingAlgorithm: SigningAlgorithm?
    public var signingKey: String
    public var keyConfig: String
    public var signature: String

    public init(signingAlgorithm: SigningAlgorithm?, signingKey: String, keyConfig: String, signature: String) {
        self.signingAlgorithm = signingAlgorithm
        self.signingKey = signingKey
        self.keyConfig = keyConfig
        self.signature = signature
    }
}
