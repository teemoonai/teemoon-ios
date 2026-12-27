// Ported from nearai/inference-sdk go/gpu.go (MIT, Copyright (c) 2026 NEAR AI). The token rules
// are those of github.com/golang-jwt/jwt/v5 at the version near.ai pins (MIT).
import Foundation

#if canImport(CryptoKit)
internal import CryptoKit
#else
internal import Crypto
#endif

/// Verifies NVIDIA evidence through NRAS.
public struct NVIDIAGPUVerifier: Sendable {
    public static let defaultNRASURL = URL(string: "https://nras.attestation.nvidia.com/v3/attest/gpu")!
    public static let defaultJWKSURL = URL(string: "https://nras.attestation.nvidia.com/.well-known/jwks.json")!
    static let maxBodyBytes = 8 << 20
    static let service = "nvidia_nras"
    static let issuer = "https://nras.attestation.nvidia.com"

    let own: DefaultNVIDIAGPUVerifier?
    private let function: @Sendable (String) async throws -> Void

    public init(_ verify: @escaping @Sendable (_ payload: String) async throws -> Void) {
        own = nil
        function = verify
    }

    init(own: DefaultNVIDIAGPUVerifier) {
        self.own = own
        function = { payload in try await own.verify(payload: payload) }
    }

    /// Omit the URLs to use NVIDIA's own service and keys.
    public static func `default`(
        nrasURL: URL? = nil, jwksURL: URL? = nil, environment: SDKEnvironment = .default, clockLeeway: Duration = .zero
    ) -> NVIDIAGPUVerifier {
        let nras = (nrasURL ?? defaultNRASURL).absoluteString
        let jwks = (jwksURL ?? defaultJWKSURL).absoluteString
        var invalid: NearAIError?
        for (field, url) in [("NRASURL", nras), ("JWKSURL", jwks)] where invalid == nil {
            if url.contains("#") || URL(string: url)?.host == nil {
                invalid = NearAIError(.inputInvalid, details: ["field": .string(field), "reason": "invalid_url"])
            }
        }
        if invalid == nil, clockLeeway < .zero || clockLeeway > maxClockLeeway {
            invalid = NearAIError(.inputInvalid, details: ["field": "clockLeeway", "reason": "out_of_range"])
        }
        // An out-of-range leeway is refused later. Zero keeps it from widening anything here.
        let parts = clockLeeway.components
        let leeway = invalid == nil ? Double(parts.seconds) + Double(parts.attoseconds) / 1e18 : 0
        // Keys from a custom transport stay private to this verifier.
        let shared = (environment.transport as? URLSessionTransport)?.trustsTheSystemsRoots == true
        let keys = shared ? environment.caches.nvidiaJWKS : VerifiedCache<String, [UInt8]>(clock: environment.clock)
        return NVIDIAGPUVerifier(own: DefaultNVIDIAGPUVerifier(
            nrasURL: nras, jwksURL: jwks, invalid: invalid, leewaySeconds: leeway, environment: environment, keys: keys))
    }

    public func verify(payload: String) async throws {
        try await function(payload)
    }

    static func requestFailed(_ error: any Error) -> any Error {
        if let failure = error as? CollateralUnavailable {
            if failure.reason == .bodyTooLarge { return NearAIError(.apiBodyTooLarge, cause: failure) }
            let retryable = failure.status.map { $0 == 408 || $0 == 429 || $0 >= 500 } ?? true
            return NearAIError(.gpuNRASRequestFailed, details: failure.details, isRetryable: retryable, cause: failure.cause ?? failure)
        }
        if let known = error as? NearAIError {
            return known.code == .quoteCollateralUnavailable ? NearAIError(.gpuNRASRequestFailed, isRetryable: true, cause: known) : known
        }
        if error is CancellationError { return error }
        return NearAIError(.gpuNRASRequestFailed, isRetryable: true, cause: error)
    }

    static func nonce(payload: [UInt8]) -> String? {
        guard let json = GoJSON.read(payload) else { return nil }
        if json.isNull { return "" }
        guard let members = json.members() else { return nil }
        var nonce = ""
        for (name, value) in members where Hex.foldASCII(name) == "nonce" {
            if let text = value.string { nonce = text } else if !value.isNull { return nil }
        }
        return nonce
    }

    static func token(reply: [UInt8]) -> String? {
        guard case .array(let outer)? = GoJSON.parse(reply, coerceInvalidUTF8: true), let first = outer.items.first,
            case .array(let entry) = first, entry.items.count >= 2, case .string(let label) = entry.items[0], sameBytes(label, "JWT"),
            case .string(let token) = entry.items[1], !token.isEmpty
        else { return nil }
        return token
    }

    private static func failed(_ reason: NVIDIAVerdictFailure, _ why: String, _ more: [String: DetailValue] = [:]) -> NearAIError {
        NearAIError(.gpuJWTVerificationFailed, details: more.merging(["reason": .string(reason.rawValue)]) { $1 }, cause: TokenRefused(description: why))
    }

    struct TokenRefused: Error, CustomStringConvertible, Equatable {
        let description: String
    }

    static func verifyVerdict(
        token: String, nonce: String, now: Date, leewaySeconds: Double = 0, startLeewaySeconds: Double = 0, resolve: (String) async throws -> [NVIDIAJWKS.Key]
    ) async throws {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw failed(.signature, "the token does not have three segments") }
        guard let headerBytes = Base64URL.decode(String(parts[0])), let header = GoJSON.parse(headerBytes, coerceInvalidUTF8: true)?.objectOrNil else {
            throw failed(.signature, "the header is not a JSON object")
        }
        guard let claimBytes = Base64URL.decode(String(parts[1])), let parsedClaims = GoJSON.parse(claimBytes, coerceInvalidUTF8: true) else {
            throw failed(.claims, "the claims are not JSON")
        }
        let claims: JSONObject
        switch parsedClaims {
        case .object(let object): claims = object
        case .null: claims = JSONObject()
        default: throw failed(.claims, "the claims are not a JSON object")
        }
        guard case .string(let alg)? = header.nonNull("alg"), knownAlgorithms.contains(where: { sameBytes($0, alg) }) else {
            throw failed(.unsupportedAlgorithm, "no signing method the token library knows")
        }
        guard let signature = Base64URL.decode(String(parts[2])) else { throw failed(.signature, "the signature is not base64url") }
        guard sameBytes(alg, "ES384") else { throw failed(.unsupportedAlgorithm, "the signing method is not ES384") }

        guard case .string(let kid)? = header.nonNull("kid"), !kid.isEmpty else { throw failed(.keyNotFound, "no kid", ["kid": "absent"]) }
        // Refuse header members that could make two token readers disagree.
        guard let names = GoJSON.rawMembers(headerBytes)?.map({ Array($0.name.utf8) }), Set(names).count == names.count,
            ["typ", "cty", "jku", "x5u", "x5t", "x5t#S256"].allSatisfy({ header.nonNull($0) == nil || header[$0]?.stringOrNil != nil }),
            ["b64", "crit", "jwk", "enc"].allSatisfy({ header[$0] == nil })
        else { throw failed(.signature, "the header names a member twice, or has one that is refused") }
        let keys = try await resolve(kid)
        var selected: P384.Signing.PublicKey?
        for key in keys {
            guard sameBytes(key.kid, kid), sameBytes(key.kty, "EC"), sameBytes(key.crv, "P-384"), key.alg.isEmpty || sameBytes(key.alg, "ES384"),
                key.use.isEmpty || sameBytes(key.use, "sig")
            else { continue }
            guard let x = Base64URL.decode(key.x, ignoringLineBreaks: true), let y = Base64URL.decode(key.y, ignoringLineBreaks: true) else {
                throw failed(.signature, "a key coordinate is not base64url")
            }
            guard x.count == 48, y.count == 48, selected == nil, let point = try? P384.Signing.PublicKey(rawRepresentation: x + y) else {
                throw failed(.signature, "the key is not one P-384 point, or two keys share the kid")
            }
            selected = point
        }
        guard let selected else { throw failed(.keyNotFound, "no key for the kid", ["kid": "unknown"]) }
        guard signature.count == 96, let ecdsa = try? P384.Signing.ECDSASignature(rawRepresentation: signature),
            selected.isValidSignature(ecdsa, for: Data((parts[0] + "." + parts[1]).utf8))
        else { throw failed(.signature, "the signature does not verify") }

        let current = now.timeIntervalSince1970
        func time(_ name: String) throws -> Double? {
            guard let value = claims.fields[Array(name.utf8)] else { return nil }
            guard case .number(let text) = value, let seconds = Double(text), seconds.isFinite else { throw failed(.claims, "\(name) is not a number") }
            return seconds
        }
        guard let exp = try time("exp") else { throw failed(.claims, "exp is required") }
        let nbf = try time("nbf"), iat = try time("iat")
        func afterTheTimes() -> NearAIError? {
            guard case .string(let iss)? = claims.fields[Array("iss".utf8)], sameBytes(iss, issuer) else { return failed(.claims, "the issuer is not NVIDIA's") }
            for value in [iat, nbf, exp] {
                guard let value, value == value.rounded(.towardZero), abs(value) <= 9_007_199_254_740_992 else {
                    return failed(.claims, "iat, nbf and exp must be whole numbers")
                }
            }
            guard case .string(let claimed)? = claims.fields[Array("eat_nonce".utf8)], let a = IntelCPUVerifier.unhex(claimed), let b = IntelCPUVerifier.unhex(nonce), a == b
            else { return failed(.nonceMismatch, "the nonce is not this request's") }
            guard case .bool(true)? = claims.fields[Array("x-nvidia-overall-att-result".utf8)] else { return NearAIError(.gpuAttestationRejected) }
            return nil
        }
        // The leeway applies to these three comparisons only.
        let early = max(leewaySeconds, startLeewaySeconds)
        var late: (NVIDIAVerdictFailure, String)?
        if !(current < exp + leewaySeconds) {
            late = (.expired, "the token is expired")
        } else if let nbf, current < nbf - early {
            late = (.notYetValid, "the token is not valid yet")
        } else if let iat, current < iat - early {
            late = (.notYetValid, "the token was issued in the future")
        }
        if let late {
            var reason = late.0
            if let other = afterTheTimes() {
                if other.code == .gpuAttestationRejected {
                    reason = .claims
                } else if case .string(let named)? = other.details["reason"], let known = NVIDIAVerdictFailure(rawValue: named) {
                    reason = known
                } else {
                    reason = .claims
                }
            }
            throw failed(reason, late.1)
        }
        if let other = afterTheTimes() { throw other }
    }

    public static let maxClockLeeway: Duration = .seconds(120)

    public static let startLeeway: Duration = .seconds(5)
    static let startLeewaySeconds: Double = 5

    static let knownAlgorithms = [
        "ES256", "ES384", "ES512", "HS256", "HS384", "HS512", "RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "EdDSA", "none",
    ]
}

struct DefaultNVIDIAGPUVerifier: Sendable {
    let nrasURL: String
    let jwksURL: String
    let invalid: NearAIError?
    let leewaySeconds: Double
    var startLeewaySeconds: Double = NVIDIAGPUVerifier.startLeewaySeconds
    let environment: SDKEnvironment
    let keys: VerifiedCache<String, [UInt8]>

    func verify(payload: String, nonce: String? = nil) async throws {
        if let invalid { throw invalid }
        guard let nonce = nonce ?? NVIDIAGPUVerifier.nonce(payload: Array(payload.utf8)) else { throw NearAIError(.gpuNRASResponseInvalid) }
        guard let bytes = IntelCPUVerifier.unhex(nonce), bytes.count == 32 else { throw NearAIError(.inputInvalid) }
        guard let nras = URL(string: nrasURL), let jwks = URL(string: jwksURL) else { throw NearAIError(.inputInvalid) }
        let downloads = self.downloads

        var cached = await keys.peek(jwksURL)
        if let held = downloads.heldPastBudget(nrasURL, piece: "verdict") { throw NVIDIAGPUVerifier.requestFailed(held) }
        if cached == nil, let held = downloads.heldPastBudget(jwksURL, piece: "jwks") { throw NVIDIAGPUVerifier.requestFailed(held) }

        let loadKeys: @Sendable () async throws -> Download<String, [UInt8]> = { [keys, jwksURL] in
            do {
                return try await keys.get(jwksURL) {
                    let body = [UInt8](try await downloads.download(jwks, key: jwksURL, piece: "jwks", headers: ["Content-Type": "application/json"]).body)
                    guard NVIDIAJWKS.parse(body) != nil else { throw NearAIError(.gpuNRASResponseInvalid) }
                    return body
                }
            } catch {
                throw NVIDIAGPUVerifier.requestFailed(error)
            }
        }
        let needKeys = cached == nil
        let (token, loaded): (String, Download<String, [UInt8]>?) = try await withThrowingTaskGroup(of: (String?, Download<String, [UInt8]>?).self) { group in
            group.addTask {
                do {
                    let response = try await downloads.download(
                        method: "POST", nras, key: nrasURL, piece: "verdict", headers: ["Content-Type": "application/json"], body: Data(payload.utf8))
                    guard let token = NVIDIAGPUVerifier.token(reply: [UInt8](response.body)) else { throw NearAIError(.gpuNRASResponseInvalid) }
                    return (token, nil)
                } catch {
                    throw NVIDIAGPUVerifier.requestFailed(error)
                }
            }
            if needKeys { group.addTask { (nil, try await loadKeys()) } }
            var token: String?
            var loaded: Download<String, [UInt8]>?
            for try await (t, k) in group {
                token = t ?? token
                loaded = k ?? loaded
            }
            guard let token else { throw NearAIError(.gpuNRASResponseInvalid) }
            return (token, loaded)
        }
        try Task.checkCancellation()
        let known = cached
        cached = nil
        guard let first = known ?? loaded else { throw NearAIError(.gpuNRASResponseInvalid) }
        let state = KeyState(entry: first, fromMemory: known != nil)
        let clock = environment.clock
        try await NVIDIAGPUVerifier.verifyVerdict(token: token, nonce: nonce, now: clock.now(), leewaySeconds: leewaySeconds, startLeewaySeconds: startLeewaySeconds) { [keys] kid in
            // Reload an expired entry, or one without this key, once.
            let current = await state.entry
            if clock.monotonic() >= current.expires || !(NVIDIAJWKS.parse(current.value)?.contains { sameBytes($0.kid, kid) } ?? false) {
                await keys.evict(current)
                await state.replace(try await loadKeys())
            }
            return NVIDIAJWKS.parse(await state.entry.value) ?? []
        }
        if await !state.fromMemory { await keys.remember(await state.entry) }
    }

    private actor KeyState {
        var entry: Download<String, [UInt8]>
        var fromMemory: Bool
        init(entry: Download<String, [UInt8]>, fromMemory: Bool) {
            self.entry = entry
            self.fromMemory = fromMemory
        }
        func replace(_ loaded: Download<String, [UInt8]>) {
            entry = loaded
            fromMemory = false
        }
    }

    var downloads: ServiceDownloads {
        ServiceDownloads(
            service: NVIDIAGPUVerifier.service, holds: environment.caches.nvidiaHolds, budget: environment.timeouts.nvidia,
            maxBodyBytes: NVIDIAGPUVerifier.maxBodyBytes, retry: .never, purpose: .nvidiaNRAS, accepts: { (200..<300).contains($0) },
            transport: environment.transport, clock: environment.clock)
    }
}

public enum NVIDIAVerdictFailure: String, Sendable, CaseIterable {
    case notYetValid = "not_yet_valid"
    case expired
    case signature = "invalid_signature"
    case claims = "invalid_claims"
    case nonceMismatch = "nonce_mismatch"
    case keyNotFound = "key_not_found"
    case unsupportedAlgorithm = "unsupported_algorithm"

    public static let issuedInFuture = NVIDIAVerdictFailure.notYetValid
    public static let shape = NVIDIAVerdictFailure.claims
}

enum NVIDIAJWKS {
    struct Key: Sendable, Equatable {
        var kty = "", crv = "", x = "", y = "", kid = "", alg = "", use = ""
    }

    static func parse(_ body: [UInt8]) -> [Key]? {
        if case .null? = GoJSON.parse(body, coerceInvalidUTF8: true) { return [] }
        guard let members = GoJSON.rawMembers(body) else { return nil }
        var keys: [Key] = []
        // Refuse a repeated name: readers disagree on what it means.
        if members.filter({ Hex.foldASCII($0.name) == "keys" }).count > 1 { return nil }
        for (name, value) in members where Hex.foldASCII(name) == "keys" {
            let raw = Array(value)
            if case .null? = GoJSON.parse(raw, coerceInvalidUTF8: true) { continue }
            guard let elements = GoJSON.rawElements(raw) else { return nil }
            var list: [Key] = []
            for element in elements {
                let text = Array(element)
                if case .null? = GoJSON.parse(text, coerceInvalidUTF8: true) {
                    list.append(Key())
                    continue
                }
                guard let fields = GoJSON.rawMembers(text) else { return nil }
                var key = Key()
                for (field, fieldValue) in fields {
                    let path: WritableKeyPath<Key, String>
                    switch Hex.foldASCII(field) {
                    case "kty": path = \.kty
                    case "crv": path = \.crv
                    case "x": path = \.x
                    case "y": path = \.y
                    case "kid": path = \.kid
                    case "alg": path = \.alg
                    case "use": path = \.use
                    default: continue
                    }
                    switch GoJSON.parse(Array(fieldValue), coerceInvalidUTF8: true) {
                    case .string(let string)?: key[keyPath: path] = string
                    case .null?: break
                    default: return nil
                    }
                }
                list.append(key)
            }
            keys = list
        }
        return keys
    }
}

enum Base64URL {
    static func decode(_ text: String, ignoringLineBreaks: Bool = false) -> [UInt8]? {
        var standard: [UInt8] = []
        for c in text.utf8 where !(ignoringLineBreaks && (c == 0x0a || c == 0x0d)) {
            switch c {
            case UInt8(ascii: "-"): standard.append(UInt8(ascii: "+"))
            case UInt8(ascii: "_"): standard.append(UInt8(ascii: "/"))
            case UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="): return nil
            default: standard.append(c)
            }
        }
        standard += Array(repeating: UInt8(ascii: "="), count: (4 - standard.count % 4) % 4)
        return Data(base64Encoded: Data(standard)).map { [UInt8]($0) }
    }
}
