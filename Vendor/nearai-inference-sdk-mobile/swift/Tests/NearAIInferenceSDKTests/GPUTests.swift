import Foundation
import NearAIInferenceSDKTestSupport
import Synchronization
import Testing

@testable import NearAIInferenceSDK

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

enum NRASFixture {
    static let folder = "verifier-fixtures/derived/nvidia-nras/"
    static let now = Date(timeIntervalSince1970: 1_797_724_800)
    static let nonce = String(repeating: "5a", count: 32)
    static let payload = #"{"nonce":""# + nonce + #"","evidence":"a"}"#
    static let nras = "https://nras.example/proxy/nras/v3/attest/gpu?route=gpu%2Fv3"
    static let jwks = "https://nras.example/keys?route=keys"
    static func verdict(_ name: String) -> Data { Data(Repo.bytes(folder + "verdict.\(name).json")) }
    static func keys(_ name: String) -> Data { Data(Repo.bytes(folder + "jwks.\(name).json")) }
    static func token(_ name: String) -> String { NVIDIAGPUVerifier.token(reply: [UInt8](verdict(name)))! }

    static func transport(verdicts: [FixtureTransport.Reply], keys: [FixtureTransport.Reply]) -> FixtureTransport {
        FixtureTransport([.init("POST", URL(string: nras)!, verdicts), .init("GET", URL(string: jwks)!, keys)])
    }

    static func ok(_ data: Data) -> FixtureTransport.Reply { .response(status: 200, body: data) }
}

@Suite struct NVIDIAGPUVerifierTests {
    func world() -> KDSWorld { KDSWorld(at: NRASFixture.now) }

    func verifier(_ world: KDSWorld, _ transport: any HTTPTransport) -> NVIDIAGPUVerifier {
        NVIDIAGPUVerifier.default(nrasURL: URL(string: NRASFixture.nras), jwksURL: URL(string: NRASFixture.jwks), environment: world.environment(transport))
    }

    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/nvidia-gpu-verifier.json"))) as! [String: Any]
        func file(_ reference: String) -> [UInt8] { Repo.bytes(String(reference.dropFirst())) }
        var results: [[String: Any]] = []
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let exchanges = (c["http"] as! [String: [[String: Any]]]).map { target, replies in
                let parts = target.split(separator: " ", maxSplits: 1)
                return FixtureTransport.Exchange(String(parts[0]), URL(string: String(parts[1]))!, replies.map { reply in
                    .response(
                        status: reply["status"] as! Int, headers: HTTPHeaders((reply["headers"] as? [String: String] ?? [:]).map { ($0.key, $0.value) }),
                        body: (reply["body"] as? String).map { Data(file($0)) } ?? Data())
                })
            }
            let steps = c["steps"] as! [[String: Any]]
            var at = steps[0]["now"] as! Int
            let world = KDSWorld(at: Date(timeIntervalSince1970: TimeInterval(at)))
            let transport = FixtureTransport(exchanges)
            let verifier = NVIDIAGPUVerifier.default(
                nrasURL: (c["nras_url"] as? String).flatMap { URL(string: $0) }, jwksURL: (c["jwks_url"] as? String).flatMap { URL(string: $0) },
                environment: world.environment(transport))
            let counted = c["count_requests"] as? Bool ?? true
            var outcomes: [[String: Any]] = []
            var seen = 0
            for step in steps {
                let now = step["now"] as! Int
                world.clock.advance(by: .seconds(now - at))
                at = now
                var outcome: [String: Any] = [:]
                do {
                    try await verifier.verify(payload: step["payload"] as? String ?? NRASFixture.payload)
                    outcome["ok"] = true
                } catch let error as NearAIError {
                    outcome["ok"] = false
                    outcome["code"] = error.code.rawValue
                    outcome["retryable"] = error.isRetryable
                }
                let requests = transport.requests
                if counted { outcome["requests"] = requests[seen...].map { "\($0.method) \($0.url.absoluteString)" }.sorted() }
                seen = requests.count
                outcomes.append(outcome)
            }
            if counted { #expect(transport.unexpected.isEmpty, "\(id): \(transport.unexpected.map(\.url))") }
            let result: [String: Any] = ["id": id, "steps": outcomes]
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let got = try canonicalJSON(result)
            #expect(try got == canonicalJSON(expected), "\(id): \(got)")
            results.append(result)
        }
        try writeCrossCheck("nvidia-gpu-verifier", results)
    }

    @Test func keysFetchedThroughACustomTransportArePrivateToTheVerifier() async throws {
        let world = world()
        let transport = NRASFixture.transport(
            verdicts: Array(repeating: NRASFixture.ok(NRASFixture.verdict("ok")), count: 3), keys: Array(repeating: NRASFixture.ok(NRASFixture.keys("test")), count: 2))
        let one = verifier(world, transport)
        try await one.verify(payload: NRASFixture.payload)
        try await one.verify(payload: NRASFixture.payload)
        #expect(transport.count("GET", NRASFixture.jwks) == 1)
        #expect(await world.caches.nvidiaJWKS.peek(NRASFixture.jwks) == nil, "keys from a custom transport reached the shared cache")
        try await verifier(world, transport).verify(payload: NRASFixture.payload)
        #expect(transport.count("GET", NRASFixture.jwks) == 2, "another verifier used keys it did not fetch")
        let own = NVIDIAGPUVerifier.default(environment: SDKEnvironment(caches: world.caches))
        #expect(own.own?.keys === world.caches.nvidiaJWKS)
    }

    @Test func aHeldKeyServiceStartsNoRequest() async throws {
        let world = world()
        _ = world.caches.nvidiaHolds.strike(NRASFixture.jwks, ["Retry-After": "600"])
        let transport = NRASFixture.transport(verdicts: [NRASFixture.ok(NRASFixture.verdict("ok"))], keys: [NRASFixture.ok(NRASFixture.keys("test"))])
        let held = await nearAIError { try await verifier(world, transport).verify(payload: NRASFixture.payload) }
        #expect(held?.code == .gpuNRASRequestFailed && held?.isRetryable == true && held?.details["reason"] == "busy" && held?.details["collateral"] == "jwks")
        #expect(transport.requests.isEmpty, "\(transport.requests.map(\.url))")
    }

    @Test func keysFetchedUnderOtherTrustRootsArePrivateToTheVerifier() {
        let caches = VerifiedCaches()
        let other = NVIDIAGPUVerifier.default(environment: SDKEnvironment(transport: URLSessionTransport(trustAnchorsDER: []), caches: caches))
        #expect(other.own?.keys !== caches.nvidiaJWKS, "keys fetched under other trust roots would be shared")
        let system = NVIDIAGPUVerifier.default(environment: SDKEnvironment(transport: URLSessionTransport(), caches: caches))
        #expect(system.own?.keys === caches.nvidiaJWKS)
    }

    @Test func aHeldNRASStartsNoRequest() async throws {
        let world = world()
        let refusal = FixtureTransport.Gate(), late = FixtureTransport.Gate()
        let transport = NRASFixture.transport(
            verdicts: [.wait(refusal, .response(status: 429, headers: ["Retry-After": "600"])), NRASFixture.ok(NRASFixture.verdict("ok"))],
            keys: [.wait(late, NRASFixture.ok(NRASFixture.keys("test"))), NRASFixture.ok(NRASFixture.keys("test"))])
        let entered = EnteredTransport(transport)
        let gpu = verifier(world, entered)
        let calling = Task { await nearAIError { try await gpu.verify(payload: NRASFixture.payload) } }
        try await until { entered.entered == 2 }
        refusal.open()
        let first = await calling.value
        #expect(first?.code == .gpuNRASRequestFailed && first?.isRetryable == true && first?.details["status"] == 429)
        #expect(first?.details["reason"] == "busy" && first?.details["retryAfterMs"] == 600_000 && first?.details["service"] == "nvidia_nras")
        late.open()
        try await until { transport.count("GET", NRASFixture.jwks) == 1 }
        let next = NRASFixture.transport(verdicts: [NRASFixture.ok(NRASFixture.verdict("ok"))], keys: [NRASFixture.ok(NRASFixture.keys("test"))])
        let held = await nearAIError { try await verifier(world, next).verify(payload: NRASFixture.payload) }
        #expect(held?.code == .gpuNRASRequestFailed && held?.details["reason"] == "busy" && held?.details["collateral"] == "verdict")
        #expect(next.requests.isEmpty, "a request left while NRAS was on hold: \(next.requests.map(\.url))")
        world.clock.advance(by: .seconds(600))
        let again = await nearAIError { try await gpu.verify(payload: NRASFixture.payload) }
        #expect(again?.code == .gpuJWTVerificationFailed && transport.count("POST", NRASFixture.nras) == 2)
    }

    @Test func aVerdictIsHeldToTheNonceItIsGiven() async throws {
        func own() throws -> DefaultNVIDIAGPUVerifier {
            try #require(verifier(world(), NRASFixture.transport(verdicts: [NRASFixture.ok(NRASFixture.verdict("ok"))], keys: [NRASFixture.ok(NRASFixture.keys("test"))])).own)
        }
        let other = String(repeating: "22", count: 32)
        try await own().verify(payload: #"{"nonce":"\#(other)"}"#, nonce: NRASFixture.nonce)
        let refused = await nearAIError { try await own().verify(payload: NRASFixture.payload, nonce: other) }
        #expect(refused?.code == .gpuJWTVerificationFailed && refused?.details["reason"] == "nonce_mismatch")
    }

    @Test func requestsCarryThePayloadAsItIsAndNothingElse() async throws {
        let world = world()
        let transport = NRASFixture.transport(verdicts: [NRASFixture.ok(NRASFixture.verdict("ok"))], keys: [NRASFixture.ok(NRASFixture.keys("test"))])
        let payload = "{ \"evidence\" : \"a\",\n \"nonce\":\"\(NRASFixture.nonce)\" }"
        try await verifier(world, transport).verify(payload: payload)
        let post = try #require(transport.requests.first { $0.method == "POST" })
        #expect(post.body == Data(payload.utf8), "the evidence was re-encoded")
        #expect(post.headers["content-type"] == "application/json" && post.purpose == .nvidiaNRAS && post.maxResponseBytes == 8 << 20)
        #expect(post.timeout == .seconds(20) && post.pinnedSPKISHA256 == nil)
        #expect(transport.requests.allSatisfy { $0.purpose == .nvidiaNRAS })
    }

    @Test func anOversizeReplyIsBodyTooLarge() async throws {
        let big = OversizeTransport(bytes: (8 << 20) + 1)
        let error = await nearAIError { try await verifier(world(), big).verify(payload: NRASFixture.payload) }
        #expect(error?.code == .apiBodyTooLarge)
    }

    @Test func noKeyIsLookedUpForATokenThatFailsBeforeItsKeyIsNeeded() async throws {
        for name in ["four-segments", "padded-segments", "alg-none", "alg-unknown", "hs384-keyed-with-the-public-key", "no-kid"] {
            let asked = Counter()
            let error = await nearAIError {
                try await NVIDIAGPUVerifier.verifyVerdict(token: NRASFixture.token(name), nonce: NRASFixture.nonce, now: NRASFixture.now) { _ in
                    asked.increment()
                    return []
                }
            }
            #expect(error?.code == .gpuJWTVerificationFailed, "\(name)")
            #expect(asked.value == 0, "\(name): the key set was asked for")
        }
        let asked = Counter()
        let keys = try #require(NVIDIAJWKS.parse([UInt8](NRASFixture.keys("test"))))
        try await NVIDIAGPUVerifier.verifyVerdict(token: NRASFixture.token("ok"), nonce: NRASFixture.nonce, now: NRASFixture.now) { kid in
            asked.increment()
            #expect(kid == "test")
            return keys
        }
        #expect(asked.value == 1)
        let failed = await nearAIError {
            try await NVIDIAGPUVerifier.verifyVerdict(token: NRASFixture.token("ok"), nonce: NRASFixture.nonce, now: NRASFixture.now) { _ in
                throw NearAIError(.gpuNRASRequestFailed, isRetryable: true)
            }
        }
        #expect(failed?.code == .gpuNRASRequestFailed && failed?.isRetryable == true)
        for (claims, reason) in [("bnVsbA", "unsupported_algorithm"), ("W10", "invalid_claims")] {
            let error = await nearAIError {
                try await NVIDIAGPUVerifier.verifyVerdict(token: "eyJhbGciOiJub25lIn0.\(claims).", nonce: NRASFixture.nonce, now: NRASFixture.now) { _ in keys }
            }
            #expect(error?.details["reason"] == .string(reason), "null claims are none; a list is not claims")
        }
    }

    @Test func whatAnAuthenticTokenSaysIsCheckedAfterItsSignature() async throws {
        let keys = try #require(NVIDIAJWKS.parse([UInt8](NRASFixture.keys("test"))))
        func code(_ name: String, at now: Date = NRASFixture.now, nonce: String = NRASFixture.nonce) async -> ErrorCode? {
            do {
                try await NVIDIAGPUVerifier.verifyVerdict(token: NRASFixture.token(name), nonce: nonce, now: now) { _ in keys }
                return nil
            } catch {
                return (error as? NearAIError)?.code
            }
        }
        #expect(await code("ok") == nil)
        #expect(await code("ok", at: NRASFixture.now.addingTimeInterval(59.999)) == nil)
        #expect(await code("ok", at: NRASFixture.now.addingTimeInterval(60)) == .gpuJWTVerificationFailed)
        #expect(await code("ok", at: NRASFixture.now.addingTimeInterval(-1.001)) == .gpuJWTVerificationFailed)
        #expect(await code("ok", nonce: String(repeating: "5A", count: 32)) == nil)
        #expect(await code("ok", nonce: "") == .gpuJWTVerificationFailed)
        #expect(await code("rejected") == .gpuAttestationRejected)
        #expect(await code("rejected", nonce: String(repeating: "22", count: 32)) == .gpuJWTVerificationFailed)
        #expect(await code("tampered-claims") == .gpuJWTVerificationFailed)
    }

    @Test func base64URLIsGosRawURLEncoding() {
        #expect(Base64URL.decode("") == [])
        #expect(Base64URL.decode("AQID") == [1, 2, 3])
        #expect(Base64URL.decode("AQI") == [1, 2])
        #expect(Base64URL.decode("AQ") == [1])
        #expect(Base64URL.decode("A") == nil)
        #expect(Base64URL.decode("AQ==") == nil, "padding is not part of the encoding")
        #expect(Base64URL.decode("-_8") == [0xfb, 0xff])
        #expect(Base64URL.decode("+/8") == nil, "the standard alphabet is not the URL one")
        #expect(Base64URL.decode("AR") == [1])
        #expect(Base64URL.decode("AQ\nID") == nil)
        #expect(Base64URL.decode("AQ\r\nID", ignoringLineBreaks: true) == [1, 2, 3])
    }

    @Test func aKeySetIsReadAsGoReadsIt() throws {
        func parse(_ text: String) -> [NVIDIAJWKS.Key]? { NVIDIAJWKS.parse(Array(text.utf8)) }
        #expect(parse("null") == [])
        #expect(parse("{}") == [])
        #expect(parse(#"{"keys":null}"#) == [])
        #expect(parse(#"{"keys":[null]}"#) == [NVIDIAJWKS.Key()])
        #expect(parse(#"{"keys":[{"kid":"a","KID":"b","x":null}]}"#)?.first?.kid == "b", "a later member replaces an earlier one")
        #expect(parse(#"{"keys":[{"kid":"a","alg":"RS256"}],"Keys":[{"kid":"b"},{"kid":"c"}]}"#) == nil)
        #expect(parse(#"{"keys":[{"kid":"a"}],"Keys":null}"#) == nil)
        #expect(parse(#"{"keys":null,"keys":[{"kid":"a"}]}"#) == nil)
        #expect(parse(#"{"keys":[{"kid":"a","other":{"deep":[1,2]}}]}"#)?.first?.kid == "a")
        for bad in ["", "[]", "7", #"{"keys":{}}"#, #"{"keys":[7]}"#, #"{"keys":[{"kid":7}]}"#, #"{"keys":[{"use":true}]}"#, #"{"keys":[]} x"#] {
            #expect(parse(bad) == nil, "\(bad)")
        }
    }

    @Test func thePayloadsNonceAndTheReplysTokenAreReadAsUpstreamReadsThem() {
        func nonce(_ text: String) -> String? { NVIDIAGPUVerifier.nonce(payload: Array(text.utf8)) }
        #expect(nonce(#"{"nonce":"ab"}"#) == "ab")
        #expect(nonce(#"{"NONCE":"ab","nonce":"cd"}"#) == "cd")
        #expect(nonce("{}") == "" && nonce("null") == "" && nonce(#"{"nonce":null}"#) == "")
        #expect(nonce("[]") == nil && nonce(#"{"nonce":5}"#) == nil && nonce("") == nil)
        func token(_ text: String) -> String? { NVIDIAGPUVerifier.token(reply: Array(text.utf8)) }
        #expect(token(#"[["JWT","t"]]"#) == "t" && token(#"[["JWT","t","more"],{}]"#) == "t")
        for bad in ["[]", "null", #"[["JWT"]]"#, #"[["JWT",""]]"#, #"[["jwt","t"]]"#, #"[{"JWT":"t"}]"#, #"[["JWT",5]]"#, #"{"JWT":"t"}"#] {
            #expect(token(bad) == nil, "\(bad)")
        }
    }
}

@Suite struct NVIDIAVerdictTimeTests {
    @Test func nvidiaVerdictTimeTableGivesTheExpectedReasons() async throws {
        let table = AppSeamsTests.table("nvidia-verdict-time")
        let now = table["now"] as! Int
        let cases = table["cases"] as! [[String: Any]]
        #expect(cases.count == 73)
        for c in cases {
            let id = c["id"] as! String
            let expect = c["expect"] as! [String: Any]
            let world = KDSWorld(at: Date(timeIntervalSince1970: TimeInterval(now) + TimeInterval(c["at_ms"] as! Int) / 1000))
            let keys = NRASFixture.ok(NRASFixture.keys("test"))
            let transport = NRASFixture.transport(verdicts: [NRASFixture.ok(NRASFixture.verdict(c["verdict"] as! String))], keys: [keys, keys])
            let verifier = NVIDIAGPUVerifier.default(
                nrasURL: URL(string: NRASFixture.nras), jwksURL: URL(string: NRASFixture.jwks), environment: world.environment(transport),
                clockLeeway: .seconds(c["leeway_s"] as! Int))
            var error: NearAIError?
            do {
                try await verifier.verify(payload: NRASFixture.payload)
            } catch let thrown as NearAIError {
                error = thrown
            }
            #expect(expect["ok"] as! Bool == (error == nil), "\(id): \(String(describing: error))")
            #expect(expect["code"] as? String == error?.code.rawValue, "\(id)")
            #expect(expect["reason"] as? String == AppSeamsTests.reason(error), "\(id)")
            #expect((expect["kid"] as? String).map { .string($0) } == error?.details["kid"], "\(id)")
            if let error { #expect(!error.isRetryable && !error.couldNotCheck, "\(id)") }
            if let field = expect["field"] as? String { #expect(error?.details["field"] == .string(field), "\(id)") }
            if let requests = expect["requests"] as? Int {
                #expect(transport.requests.count == requests, "\(id): requests left for an option that is refused")
            }
        }
    }

    @Test func everyReasonHasItsCodeAndTheLeewayItsCap() {
        #expect(
            NVIDIAVerdictFailure.allCases.map(\.rawValue).sorted() == [
                "expired", "invalid_claims", "invalid_signature", "key_not_found", "nonce_mismatch", "not_yet_valid", "unsupported_algorithm",
            ])
        #expect(NVIDIAVerdictFailure.issuedInFuture == .notYetValid && NVIDIAVerdictFailure.shape == .claims)
        #expect(NVIDIAGPUVerifier.maxClockLeeway == .seconds(120))
    }

    @Test func theLeewayWidensTheThreeTimesAndNothingElse() async throws {
        let keys = try #require(NVIDIAJWKS.parse([UInt8](NRASFixture.keys("test"))))
        func refused(_ name: String, at: Date, leeway: Double, nonce: String = NRASFixture.nonce) async -> NearAIError? {
            do {
                try await NVIDIAGPUVerifier.verifyVerdict(token: NRASFixture.token(name), nonce: nonce, now: at, leewaySeconds: leeway) { _ in keys }
                return nil
            } catch {
                return error as? NearAIError
            }
        }
        #expect(await refused("ok", at: NRASFixture.now.addingTimeInterval(59.999), leeway: 0) == nil)
        #expect(AppSeamsTests.reason(await refused("ok", at: NRASFixture.now.addingTimeInterval(60), leeway: 0)) == "expired")
        #expect(await refused("ok", at: NRASFixture.now.addingTimeInterval(179.999), leeway: 120) == nil)
        #expect(AppSeamsTests.reason(await refused("ok", at: NRASFixture.now.addingTimeInterval(180), leeway: 120)) == "expired")
        for (name, reason) in [("wrong-signature", "invalid_signature"), ("tampered-claims", "invalid_signature"), ("wrong-issuer", "invalid_claims"), ("wrong-nonce", "nonce_mismatch"), ("no-iat", "invalid_claims")] {
            #expect(AppSeamsTests.reason(await refused(name, at: NRASFixture.now, leeway: 120)) == reason, "\(name)")
        }
        #expect(await refused("rejected", at: NRASFixture.now, leeway: 120)?.code == .gpuAttestationRejected)
        #expect(AppSeamsTests.reason(await refused("ok", at: NRASFixture.now, leeway: 120, nonce: String(repeating: "22", count: 32))) == "nonce_mismatch")
    }
}
