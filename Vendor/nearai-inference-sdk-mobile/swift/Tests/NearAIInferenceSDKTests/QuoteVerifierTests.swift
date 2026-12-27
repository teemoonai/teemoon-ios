import Foundation
import NearAIInferenceSDKTestSupport
import NearAIVerifier
import Synchronization
import Testing

@testable import NearAIInferenceSDK

enum IntelFixture {
    static let folder = "verifier-fixtures/derived/intel-pcs/"
    static let quote = Repo.bytes("verifier-fixtures/go/internal/dcap/testdata/tdx_quote")
    static let now = Date(timeIntervalSince1970: 1_751_328_000)
    static let pccs = "https://pccs.example"
    static let pckCRL = pccs + "/sgx/certification/v4/pckcrl?ca=platform&encoding=der"
    static let tcb = pccs + "/tdx/certification/v4/tcb?fmspc=B0C06F000000"
    static let qeIdentity = pccs + "/tdx/certification/v4/qe/identity?update=standard"
    static let rootCRL = pccs + "/sgx/certification/v4/rootcacrl"
    static let oneSet = [pckCRL, tcb, qeIdentity, rootCRL].sorted()

    static func machine(_ n: Int) -> [UInt8] {
        var bytes = quote
        if n == 0 { return bytes }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        let signed = 632
        let outer = signed + 4 + 64 + 64
        precondition(u16(outer) == 6, "certification data of another type")
        let qeAuth = outer + 6 + 384 + 64
        let inner = qeAuth + 2 + u16(qeAuth)
        precondition(u16(inner) == 5, "the quote does not carry its PCK chain")
        let end = inner + 6 + u32(inner + 2)
        for length in [signed, outer + 2, inner + 2] {
            let size = u32(length) + n
            for i in 0..<4 { bytes[length + i] = UInt8(truncatingIfNeeded: size >> (8 * i)) }
        }
        bytes.insert(contentsOf: [UInt8](repeating: UInt8(ascii: "\n"), count: n), at: bytes[end - 1] == 0 ? end - 1 : end)
        return bytes
    }

    private static let parsed = Result { try DCAPVerifier(limits: Turin.limits).parseQuote(Data(quote)) }

    static func parsedMachine(_ n: Int) throws -> Quote {
        var members = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try parsed.get())) as! [String: Any]
        members["cert_chain_pem"] = (members["cert_chain_pem"] as! String) + String(repeating: "\n", count: n)
        return try JSONDecoder().decode(Quote.self, from: JSONSerialization.data(withJSONObject: members))
    }

    static func file(_ name: String) -> Data { Data(Repo.bytes(folder + name)) }
    static func text(_ name: String) -> String { String(decoding: Repo.bytes(folder + name), as: UTF8.self) }

    static func reply(_ body: String, _ header: String? = nil, _ chain: String? = nil) -> FixtureTransport.Reply {
        .response(status: 200, headers: header.map { [$0: text(chain!)] } ?? [:], body: file(body))
    }

    static func pccs(times: Int = 1, _ changes: [String: [FixtureTransport.Reply]] = [:]) -> FixtureTransport {
        let good: [(String, FixtureTransport.Reply)] = [
            (pckCRL, reply("pck_crl.der", "SGX-PCK-CRL-Issuer-Chain", "pck_crl_issuer_chain.txt")),
            (tcb, reply("tcb.json", "SGX-TCB-Info-Issuer-Chain", "tcb_info_issuer_chain.txt")),
            (qeIdentity, reply("qe_identity.json", "SGX-Enclave-Identity-Issuer-Chain", "qe_identity_issuer_chain.txt")),
            (rootCRL, reply("root_ca_crl.hex")),
        ]
        var exchanges = good.map { url, reply in
            FixtureTransport.Exchange("GET", URL(string: url)!, changes[url] ?? Array(repeating: reply, count: times))
        }
        for (url, replies) in changes where !good.contains(where: { $0.0 == url }) {
            exchanges.append(.init("GET", URL(string: url)!, replies))
        }
        return FixtureTransport(exchanges)
    }
}

extension KDSWorld {
    func intel(_ transport: any HTTPTransport, pccs: String? = IntelFixture.pccs) -> IntelCPUVerifier {
        IntelCPUVerifier.default(pccsURL: pccs.flatMap { URL(string: $0) }, environment: environment(transport))
    }
}

@Suite struct IntelCPUVerifierTests {
    @Test func crossCheckCasesGiveTheExpectedResults() async throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/intel-cpu-verifier.json"))) as! [String: Any]
        func file(_ reference: String) -> [UInt8] { Repo.bytes(String(reference.dropFirst())) }
        var results: [[String: Any]] = []
        for c in doc["cases"] as! [[String: Any]] {
            let id = c["id"] as! String
            let quoteHex: String
            if let reference = c["quote"] as? String {
                quoteHex = hex(file(reference))
            } else {
                let text = c["quote_hex"] as! String
                quoteHex = text.hasPrefix("0x@") ? "0x" + hex(file(String(text.dropFirst(2)))) : text
            }
            let exchanges = (c["http"] as! [String: [[String: Any]]]).map { url, replies in
                FixtureTransport.Exchange("GET", URL(string: url)!, replies.map { reply in
                    let headers = (reply["headers"] as? [String: String] ?? [:]).map { name, value in
                        (name, value.hasPrefix("@") ? String(decoding: file(value), as: UTF8.self) : value)
                    }
                    return .response(status: reply["status"] as! Int, headers: HTTPHeaders(headers), body: (reply["body"] as? String).map { Data(file($0)) } ?? Data())
                })
            }
            let steps = c["steps"] as! [[String: Any]]
            let world = KDSWorld(at: Date(timeIntervalSince1970: TimeInterval(steps[0]["now"] as! Int)))
            let transport = FixtureTransport(exchanges)
            let verifier = IntelCPUVerifier.default(pccsURL: (c["pccs_url"] as? String).flatMap { URL(string: $0) }, environment: world.environment(transport))
            var outcomes: [[String: Any]] = []
            var seen = 0
            var at = steps[0]["now"] as! Int
            for step in steps {
                let now = step["now"] as! Int
                world.clock.advance(by: .seconds(now - at))
                at = now
                var outcome: [String: Any] = [:]
                do {
                    let claims = try await verifier.verify(quoteHex: quoteHex, policy: TCBPolicy())
                    outcome["ok"] = true
                    outcome["report_data"] = claims.reportData
                    outcome["mr_config_id"] = claims.mrConfigID ?? ""
                    outcome["rtmr3"] = claims.rtmr3 ?? ""
                    outcome["mr_td"] = claims.bootMeasurements?.mrTD ?? ""
                    outcome["rtmr0"] = claims.bootMeasurements?.rtmr0 ?? ""
                    outcome["rtmr1"] = claims.bootMeasurements?.rtmr1 ?? ""
                    outcome["rtmr2"] = claims.bootMeasurements?.rtmr2 ?? ""
                } catch let error as NearAIError {
                    outcome["ok"] = false
                    outcome["code"] = error.code.rawValue
                    outcome["retryable"] = error.isRetryable
                }
                let requests = transport.requests
                outcome["requests"] = requests[seen...].map { "\($0.method) \($0.url.absoluteString)" }
                seen = requests.count
                outcomes.append(outcome)
            }
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let expectedSteps = expected["steps"] as! [[String: Any]]
            for index in outcomes.indices where index < expectedSteps.count {
                let theirs = expectedSteps[index]["requests"] as? [String] ?? []
                outcomes[index]["requests"] = withoutDeclaredExtras(id, ours: outcomes[index]["requests"] as! [String], expected: theirs, mayAlsoAsk: mayAlsoAsk(c))
            }
            let strangers = undeclared(id, unscripted: transport.unexpected, mayAlsoAsk: mayAlsoAsk(c))
            #expect(strangers.isEmpty, "\(id): \(strangers)")
            let result: [String: Any] = ["id": id, "steps": outcomes]
            let got = try canonicalJSON(result)
            #expect(try got == canonicalJSON(expected), "\(id): \(got)")
            results.append(result)
        }
        try writeCrossCheck("intel-cpu-verifier", results)
    }

    static func expectFixtureClaims(_ claims: HardwareClaims, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(claims.kind == "tdx" && claims.reportData.count == 128 && claims.rtmr3?.count == 96, sourceLocation: sourceLocation)
        #expect(claims.bootMeasurements?.mrTD.hasPrefix("91eb2b44") == true, sourceLocation: sourceLocation)
    }

    @Test func verifiedCollateralIsRememberedWithoutTheQuotesOwnChain() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs()
        Self.expectFixtureClaims(try await world.intel(transport).verify(quote: Data(IntelFixture.quote)))
        #expect(transport.requests.count == 4)
        #expect(transport.requests.allSatisfy { $0.method == "GET" && $0.purpose == .intelPCS && $0.pinnedSPKISHA256 == nil && $0.timeout == .seconds(15) })
        let key = try IntelFixture.cacheKey(world)
        var kept = try IntelPCSClient.decode(try #require(await world.caches.intelCollateral.peek(key)).value)
        #expect(kept.pckCertificateChain == nil, "the quote's own chain was kept as collateral")
        #expect(kept.tcbInfo.hasPrefix(#"{"id":"TDX""#) && kept.rootCACRL.count == 584)
        kept.pckCertificateChain = IntelPCSClient.pathUnescape(IntelFixture.text("tcb_info_issuer_chain.txt"))
        #expect(kept.pckCertificateChain != nil)
        let another = KDSWorld(at: IntelFixture.now)
        let cache = another.caches.intelCollateral
        await cache.remember(await cache.entry(key, try IntelPCSClient.encode(kept)))
        let blocked = BlockingTransport()
        Self.expectFixtureClaims(try await another.intel(blocked).verify(quote: Data(IntelFixture.quote)))
        #expect(blocked.attempts.isEmpty)
    }

    @Test func aQuoteRefusedForItselfKeepsMemoryAndAsksNothing() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        _ = try await world.intel(IntelFixture.pccs()).verify(quote: Data(IntelFixture.quote))
        let blocked = BlockingTransport()
        for fixture in ["tdx_quote.tampered-report-data", "tdx_quote.tampered-signature"] {
            let error = await nearAIError { try await world.intel(blocked).verify(quote: Data(IntelFixture.file(fixture))) }
            #expect(error?.code == .quoteVerificationFailed && error?.couldNotCheck == false && error?.isRetryable == false, "\(fixture)")
            #expect(await world.caches.intelCollateral.peek(try IntelFixture.cacheKey(world)) != nil, "\(fixture): a refused quote emptied the memory")
        }
        Self.expectFixtureClaims(try await world.intel(blocked).verify(quote: Data(IntelFixture.quote)))
        #expect(blocked.attempts.isEmpty, "a refused quote had Intel asked")
    }

    @Test func theCacheKeyIsTheSameStringInBothBindings() throws {
        let world = KDSWorld(at: IntelFixture.now)
        let core = try DCAPVerifier(limits: Turin.limits)
        let parsed = try core.parseQuote(Data(IntelFixture.quote))
        let chain = try #require(parsed.certChainPEM)
        let client = IntelPCSClient(pccsURL: "https://pccs.example/", environment: world.environment(BlockingTransport()))
        #expect(client.cacheKey(quote: parsed, raw: IntelFixture.quote) == "intel-collateral-v1\nhttps://pccs.example/\n129\ntrue\n" + SDKDigest.hex(SDKDigest.sha256(Array(chain.utf8))))
        #expect(client.base == "https://pccs.example")
        let raw = Repo.bytes("test-fixtures/tdx-quote-encrypted-ppid")
        #expect(client.cacheKey(quote: try core.parseQuote(Data(raw)), raw: raw) == "intel-collateral-v1\nhttps://pccs.example/\n129\nfalse\n" + SDKDigest.hex(SDKDigest.sha256(raw)))
        #expect(IntelPCSClient(pccsURL: "https://pccs.example/x/tdx/certification/v4//", environment: world.environment(BlockingTransport())).base == "https://pccs.example/x")
    }

    @Test func aHeldURLStartsNoRequestAtAll() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        _ = world.caches.intelPCSHolds.strike(IntelFixture.tcb, ["Retry-After": "60"])
        let transport = IntelFixture.pccs()
        let error = await nearAIError { try await world.intel(transport).verify(quote: Data(IntelFixture.quote)) }
        #expect(error?.code == .quoteCollateralUnavailable && error?.isRetryable == true)
        #expect(error?.details["reason"] == "busy" && error?.details["collateral"] == "tcb_info" && error?.details["service"] == "intel_pcs")
        #expect(transport.requests.isEmpty)
        let other = KDSWorld(at: IntelFixture.now)
        let busy = IntelFixture.pccs([IntelFixture.tcb: [.response(status: 429, headers: ["Retry-After": "300"])]])
        let first = await nearAIError { try await other.intel(busy).verify(quote: Data(IntelFixture.quote)) }
        #expect(first?.details["reason"] == "busy" && first?.details["retryAfterMs"] == 300_000)
        let next = IntelFixture.pccs()
        let second = await nearAIError { try await other.intel(next).verify(quote: Data(IntelFixture.quote)) }
        #expect(second?.details["reason"] == "busy" && next.requests.isEmpty, "a request left while the URL was on hold")
        let asked = busy.requests.map(\.url.absoluteString)
        #expect(asked.count == Set(asked).count && asked.contains(IntelFixture.pckCRL) && asked.contains(IntelFixture.tcb), "\(asked)")
    }

    @Test func aHeldRootCRLEndpointFallsBackToIntels() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        _ = world.caches.intelPCSHolds.strike(IntelFixture.rootCRL, ["Retry-After": "600"])
        let intels = "https://certificates.trustedservices.intel.com/IntelSGXRootCA.der"
        let transport = IntelFixture.pccs([IntelFixture.rootCRL: [], intels: [.response(status: 200, body: IntelFixture.file("root_ca_crl.der"))]])
        Self.expectFixtureClaims(try await world.intel(transport).verify(quote: Data(IntelFixture.quote)))
        #expect(transport.requests.map(\.url.absoluteString).sorted() == [IntelFixture.pckCRL, IntelFixture.tcb, IntelFixture.qeIdentity, intels].sorted())
        #expect(transport.requests.last?.url.absoluteString == intels, "Intel's copy is asked for after the QE identity, whose chain names it")
    }

    private static func gather(
        _ world: KDSWorld, _ transport: any HTTPTransport, _ n: Int, answer: @escaping @Sendable () throws -> Void = {}
    ) async throws {
        let environment = world.environment(transport)
        let quote = try IntelFixture.parsedMachine(n)
        let request = IntelPCSClient(pccsURL: IntelFixture.pccs, environment: environment).request(quote: quote, raw: IntelFixture.machine(n)) { _ in
            throw NearAIError(.apiInvalidInput)
        }
        try await CollateralLoader(cache: environment.caches.intelCollateral).verifyWith([request], evictOn: { IntelRefusal.saysExpired($0) ? [0] : [] }) { entries in
            _ = try IntelPCSClient.decode(entries[0].value)
            try answer()
        }
    }

    @Test func eightMachinesOfOnePlatformCostOneSetOfRequestsOneAfterAnother() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs(times: 8)
        for n in 0..<8 { try await Self.gather(world, transport, n) }
        #expect(transport.requests.map(\.url.absoluteString).sorted() == IntelFixture.oneSet)
        #expect(await world.caches.intelCollateral.rememberedCount == 8)
    }

    @Test func aSecondMachineIsVerifiedInFullWithTheFirstsDocuments() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs(times: 2)
        for n in 0..<2 { Self.expectFixtureClaims(try await world.intel(transport).verify(quote: Data(IntelFixture.machine(n)))) }
        #expect(transport.requests.count == 4)
    }

    private struct HeldTransport: HTTPTransport {
        let inner: FixtureTransport
        let gate: TestGate
        func send(_ request: TransportRequest) async throws -> TransportResponse {
            try await gate.wait()
            return try await inner.send(request)
        }
        func stream(_ request: TransportRequest) async throws -> TransportStreamingResponse { throw NearAIError(.apiInvalidInput) }
    }

    @Test func eightMachinesOfOnePlatformCostOneSetOfRequestsSideBySide() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs(times: 8)
        let gate = TestGate()
        let held = HeldTransport(inner: transport, gate: gate)
        let limit = IntelPCSClient.maxCollateralBytes(world.environment(transport).verifierLimits)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<8 { group.addTask { try await Self.gather(world, held, n) } }
            func waiting() async -> [Int?] {
                var counts: [Int?] = []
                for url in IntelFixture.oneSet {
                    counts.append(await world.caches.intelDocuments.waiterCount("\(url == IntelFixture.pckCRL ? limit / 2 : limit)\n\(url)"))
                }
                return counts
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while await waiting() != [8, 8, 8, 8], ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(await waiting() == [8, 8, 8, 8], "every machine waits for the same four documents")
            gate.open()
            try await group.waitForAll()
        }
        #expect(transport.requests.map(\.url.absoluteString).sorted() == IntelFixture.oneSet)
    }

    @Test func aSharedDocumentLivesNoLongerThanItWould() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs(times: 3)
        try await Self.gather(world, transport, 0)
        world.clock.advance(by: .seconds(20))
        try await Self.gather(world, transport, 1)
        #expect(transport.requests.count == 4)
        world.clock.advance(by: .seconds(11))
        try await Self.gather(world, transport, 1)
        #expect(transport.requests.count == 8)
    }

    @Test func documentsNoQuoteVerifiedWithAreNotShared() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs(times: 2)
        await #expect(throws: CollateralLoader.VerifyFailure.self) {
            try await Self.gather(world, transport, 0) { throw VerifierError.rejected("Signature is invalid for tcb_info in quote_collateral") }
        }
        #expect(await world.caches.intelDocuments.rememberedCount == 0)
        try await Self.gather(world, transport, 1)
        #expect(transport.requests.count == 8)
        #expect(await world.caches.intelDocuments.rememberedCount == 4)
        let other = KDSWorld(at: IntelFixture.now)
        let intels = "https://certificates.trustedservices.intel.com/IntelSGXRootCA.der"
        let odd = IntelFixture.pccs([
            IntelFixture.rootCRL: [.response(status: 200, body: Data("not hex".utf8))],
            intels: [.response(status: 200, body: IntelFixture.file("root_ca_crl.der"))],
        ])
        try await Self.gather(other, odd, 0)
        #expect(await other.caches.intelDocuments.rememberedCount == 4)
        let limit = IntelPCSClient.maxCollateralBytes(other.environment(odd).verifierLimits)
        #expect(await other.caches.intelDocuments.peek("\(limit)\n\(IntelFixture.rootCRL)") == nil)
    }

    @Test func anExpiredRefusalForgetsTheSharedDocuments() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs(times: 2)
        try await Self.gather(world, transport, 0)
        #expect(await world.caches.intelDocuments.rememberedCount == 4)
        await #expect(throws: CollateralLoader.VerifyFailure.self) { try await Self.gather(world, transport, 1) { throw VerifierError.rejected("TCBInfo expired") } }
        #expect(await world.caches.intelDocuments.rememberedCount == 0)
    }

    @Test func aHeldURLWhoseDocumentIsInMemoryRefusesNothing() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs()
        try await Self.gather(world, transport, 0)
        _ = world.caches.intelPCSHolds.strike(IntelFixture.tcb, ["Retry-After": "600"])
        try await Self.gather(world, transport, 1)
        #expect(transport.requests.count == 4)
    }

    @Test func collateralPastTheTotalIsRefusedWhenItIsTaken() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let transport = IntelFixture.pccs()
        var environment = world.environment(transport)
        environment.verifierLimits = VerifierLimits(maxInputBytes: 12_000, deadline: .seconds(600))
        #expect(IntelPCSClient.maxCollateralBytes(environment.verifierLimits) == 12_000)
        #expect(IntelPCSClient.maxCollateralBytes(VerifierLimits(maxInputBytes: 64 << 20)) == 16 << 20)
        let verifier = IntelCPUVerifier.default(pccsURL: URL(string: IntelFixture.pccs), environment: environment)
        let error = await nearAIError { try await verifier.verify(quote: Data(IntelFixture.quote)) }
        #expect(error?.code == .quoteCollateralUnavailable && error?.details["reason"] == "body_too_large" && error?.details["collateral"] == "qe_identity")
        #expect(Set(transport.requests.map(\.url.absoluteString)).isSuperset(of: [IntelFixture.pckCRL, IntelFixture.tcb]))
        let limits = Dictionary(uniqueKeysWithValues: transport.requests.map { ($0.url.absoluteString, $0.maxResponseBytes) })
        #expect(limits[IntelFixture.pckCRL] == 6000 && limits.values.allSatisfy { $0 <= 12_000 })
        #expect(await world.caches.intelCollateral.rememberedCount == 0)
    }

    @Test func collateralThatFitsPieceByPieceAndNotAsAWholeIsRefused() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let parsed = try DCAPVerifier(limits: Turin.limits).parseQuote(Data(IntelFixture.quote))
        func client(_ transport: any HTTPTransport, maxInputBytes: Int) -> IntelPCSClient {
            var environment = world.environment(transport)
            environment.verifierLimits = VerifierLimits(maxInputBytes: maxInputBytes)
            return IntelPCSClient(pccsURL: IntelFixture.pccs, environment: environment)
        }
        let noCertificate: @Sendable (Data) async throws -> PCKExtension = { _ in throw CancellationError() }
        let whole = try await client(IntelFixture.pccs(), maxInputBytes: 1 << 20).getCollateral(quote: parsed, pckExtension: noCertificate).count
        let transport = IntelFixture.pccs()
        do {
            _ = try await client(transport, maxInputBytes: whole - 1).getCollateral(quote: parsed, pckExtension: noCertificate)
            Issue.record("collateral one byte over the whole was accepted")
        } catch let refused as CollateralUnavailable {
            #expect(refused.reason == .bodyTooLarge && refused.collateral == nil)
        }
        #expect(transport.requests.count == 4, "a piece was refused, not the whole")
        #expect(try await client(IntelFixture.pccs(), maxInputBytes: whole).getCollateral(quote: parsed, pckExtension: noCertificate).count == whole)
    }

    static func changed<T: Codable>(_ value: T, _ changes: [String: Any]) throws -> T {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        for (name, replacement) in changes { object[name] = replacement is NSNull ? nil : replacement }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func isInvalid(_ body: () async throws -> some Any) async -> Bool {
        do {
            _ = try await body()
            return false
        } catch let refused as CollateralUnavailable {
            return refused.reason == .invalid
        } catch {
            return false
        }
    }

    @Test func valuesFromAQuoteGoIntoAURLOnlyAsHexOrACAName() async throws {
        let core = try DCAPVerifier(limits: Turin.limits)
        let client = IntelPCSClient(pccsURL: IntelFixture.pccs, environment: KDSWorld(at: IntelFixture.now).environment(BlockingTransport()))
        let embedded = try core.parseQuote(Data(IntelFixture.quote))
        #expect(try client.plan(embedded).known.count == 4)
        let hostileEmbedded: [[String: Any]] = [
            ["fmspc": "B0C06F00000/"], ["fmspc": "B0C06F0000"], ["fmspc": "B0C06F000000&x=1"], ["fmspc": NSNull()],
            ["ca": "platform&encoding=pem"], ["ca": "Platform"], ["ca": ""], ["ca": NSNull()],
        ]
        for change in hostileEmbedded {
            let hostile = try Self.changed(embedded, change)
            #expect(await Self.isInvalid { try client.plan(hostile) }, "\(change)")
        }
        let encrypted = try core.parseQuote(Data(Repo.bytes("test-fixtures/tdx-quote-encrypted-ppid")))
        #expect(try client.plan(encrypted).pckCertificate?.absoluteString.contains("&pcesvn=1234&") == true)
        let hostileEncrypted: [[String: Any]] = [
            ["qe_id": "00/../00"], ["encrypted_ppid": "00&qeid=11"], ["cert_cpusvn": "0g"], ["cert_pceid": "000"], ["cert_pceid": "00 00"],
        ]
        for change in hostileEncrypted {
            let hostile = try Self.changed(encrypted, change)
            #expect(await Self.isInvalid { try client.plan(hostile) }, "\(change)")
        }
    }

    @Test func theFMSPCOfAFetchedCertificateGoesIntoAURLOnlyAsHex() async throws {
        let core = try DCAPVerifier(limits: Turin.limits)
        let encrypted = try core.parseQuote(Data(Repo.bytes("test-fixtures/tdx-quote-encrypted-ppid")))
        let world = KDSWorld(at: IntelFixture.now)
        let url = try #require(try IntelPCSClient(pccsURL: IntelFixture.pccs, environment: world.environment(BlockingTransport())).plan(encrypted).pckCertificate)
        let certificate = FixtureTransport.Reply.response(
            status: 200, headers: ["SGX-PCK-Certificate-Issuer-Chain": IntelFixture.text("pck_issuer_chain.txt")], body: IntelFixture.file("pck_leaf.pem"))
        let real = try core.parsePCKExtension(pem: IntelFixture.file("pck_leaf.pem"))
        for fmspc in ["B0C06F00000/", "B0C06F0000", "B0C06F000000&x=1", ""] {
            let forged = try Self.changed(real, ["fmspc": fmspc])
            let transport = FixtureTransport([.init("GET", url, [certificate])])
            let client = IntelPCSClient(pccsURL: IntelFixture.pccs, environment: world.environment(transport))
            do {
                _ = try await client.getCollateral(quote: encrypted) { _ in forged }
                Issue.record("\(fmspc): accepted")
            } catch let refused as CollateralUnavailable {
                #expect(refused.reason == .invalid && refused.collateral == "pck_certificate", "\(fmspc)")
            }
            #expect(transport.requests.map(\.url) == [url], "a request left for an FMSPC that is not one")
        }
    }

    @Test func theRootCRLIsFetchedOnlyFromIntelsCertificateService() {
        func url(_ named: String) -> String? { IntelPCSClient.trustedRootCRLURL(named)?.absoluteString }
        let host = "certificates.trustedservices.intel.com"
        #expect(url("https://\(host)/IntelSGXRootCA.der") == "https://\(host)/IntelSGXRootCA.der")
        #expect(url("http://\(host)/IntelSGXRootCA.der") == "https://\(host)/IntelSGXRootCA.der", "not fetched over https")
        #expect(url("https://\(host):443/a?b=c") == "https://\(host):443/a?b=c")
        #expect(url("http://\(host):80/a") == "https://\(host):80/a")
        #expect(url("https://\(host)") == "https://\(host)")
        for hostile in [
            "https://api.trustedservices.intel.com/sgx/certification/v4/pckcrl?ca=platform&encoding=der", "https://\(host).evil.example/x",
            "https://\(host)@evil.example/x", "https://user@\(host)/x", "https://evil.example/\(host)/x", "https://\(host):8080/x", "https://\(host):4430/x",
            "ftp://\(host)/x", "HTTPS://\(host)/x", "https://CERTIFICATES.trustedservices.intel.com/x", "//\(host)/x", "\(host)/x",
            "https://\(host)/x#frag", "https://\(host)/a\\b", "https://\(host)/a b", "https://\(host)/../x", "https://\(host)/a/%2e%2e/x", "https://\(host)//evil.example/x",
            "https://\(host)/\u{7f}", "", "https://",
        ] {
            #expect(url(hostile) == nil, "\(hostile)")
        }
        #expect(url("https://\(host):80") == "https://\(host):80")
    }

    @Test func certificateFieldsAreReadFromTheFixturesCertificates() throws {
        let leaf = try #require(CertificateFields.pemCertificates(IntelFixture.text("pck_leaf.pem")).first)
        #expect(CertificateFields.issuerNamesThePlatformCA(leaf) == true)
        #expect(CertificateFields.firstCRLDistributionPoint(leaf) == "https://api.trustedservices.intel.com/sgx/certification/v4/pckcrl?ca=platform&encoding=der")
        let chain = try #require(IntelPCSClient.pathUnescape(IntelFixture.text("qe_identity_issuer_chain.txt")))
        let certificates = CertificateFields.pemCertificates(chain)
        #expect(certificates.count == 2)
        let root = try #require(certificates.last)
        #expect(CertificateFields.firstCRLDistributionPoint(root) == "https://certificates.trustedservices.intel.com/IntelSGXRootCA.der")
        #expect(CertificateFields.issuerNamesThePlatformCA(root) == false)
        #expect(CertificateFields.pemCertificates("-----BEGIN CERTIFICATE-----\n!!!\n-----END CERTIFICATE-----").isEmpty)
        for cut in stride(from: 0, to: root.count, by: 7) {
            let piece = Array(root[..<cut])
            _ = CertificateFields.firstCRLDistributionPoint(piece)
            #expect(CertificateFields.issuerNamesThePlatformCA(piece) != true)
        }
        #expect(CertificateFields.firstCRLDistributionPoint([0x30, 0x84, 0xff, 0xff, 0xff, 0xff]) == nil)
        #expect(CertificateFields.issuerNamesThePlatformCA([]) == nil)
    }

    @Test func aSignedDocumentIsTheExactBytesOfItsMember() throws {
        func read(_ text: String) -> (document: String, signature: [UInt8])? { IntelPCSClient.signedDocument(Array(text.utf8), field: "tcbInfo") }
        let spaced = #"{ "tcbInfo" : { "b" : 1 ,  "a":[ 2 ] } , "signature":"0aFF" }"#
        #expect(read(spaced)?.document == #"{ "b" : 1 ,  "a":[ 2 ] }"#)
        #expect(read(spaced)?.signature == [0x0a, 0xff])
        #expect(read(#"{"TCBINFO":1,"tcbinfo":"second","Signature":"00"}"#)?.document == #""second""#, "a later member replaces an earlier one")
        #expect(read("{}")?.document == "" && read("{}")?.signature == [])
        #expect(read("null")?.document == "" && read(#"{"tcbInfo":null}"#)?.document == "null")
        #expect(read(#"{"enclaveIdentity":{}}"#)?.document == "")
        #expect(read(#"{"tcbInfo":{},"signature":"0x0a"}"#) == nil)
        #expect(read("{\"tcbInfo\":1,\"\u{17f}ignature\":\"zz\"}")?.signature == [])
        for bad in ["", "[]", "7", #"{"tcbInfo":{},"signature":"0"}"#, #"{"tcbInfo":{},"signature":"zz"}"#, #"{"tcbInfo":{},"signature":7}"#, #"{"tcbInfo":{}} x"#] {
            #expect(read(bad) == nil, "\(bad)")
        }
        let tcb = try #require(IntelPCSClient.signedDocument([UInt8](IntelFixture.file("tcb.json")), field: "tcbInfo"))
        #expect(tcb.document.utf8.count == 2934 && tcb.signature.count == 64)
    }

    @Test func issuerChainsAreDecodedAsUpstreamDecodesThem() throws {
        #expect(try IntelPCSClient.issuerChain(["sgx-pck-crl-issuer-chain": "a%20b%2Bc+d"], ["SGX-PCK-CRL-Issuer-Chain"]) == "a b+c+d")
        #expect(try IntelPCSClient.issuerChain(["A": "-----BEGIN+CERTIFICATE-----%0AMA+B%0A-----END+CERTIFICATE-----"], ["A"]) == "-----BEGIN CERTIFICATE-----\nMA+B\n-----END CERTIFICATE-----")
        #expect(try IntelPCSClient.issuerChain(["First": "", "Second": "x"], ["First", "Second"]) == "x")
        #expect(try IntelPCSClient.issuerChain(["Other": "x"], ["First"]) == nil)
        #expect(throws: CollateralUnavailable.self) { try IntelPCSClient.issuerChain(["A": "%zz"], ["A"]) }
        #expect(throws: CollateralUnavailable.self) { try IntelPCSClient.issuerChain(["A": "%4"], ["A"]) }
        #expect(IntelPCSClient.pathUnescape("%ff") == nil, "bytes that are not text were carried into the module's JSON")
    }

    @Test func aRefusalThatSaysExpiredIsRead() {
        #expect(IntelRefusal.saysExpired(VerifierError.rejected("TCBInfo expired")) && IntelRefusal.saysExpired(VerifierError.rejected("x: CrlExpired { .. }")))
        #expect(!IntelRefusal.saysExpired(VerifierError.rejected("Fmspc mismatch")) && !IntelRefusal.saysExpired(VerifierError.deadlineExceeded))
    }

    @Test func theQuotesHexPrefixIsReadOnce() {
        #expect(IntelCPUVerifier.unhex("0xab") == [0xab] && IntelCPUVerifier.unhex("0Xab") == [0xab] && IntelCPUVerifier.unhex("ab") == [0xab])
        #expect(IntelCPUVerifier.unhex("0x0xab") == nil && IntelCPUVerifier.unhex("0x") == nil && IntelCPUVerifier.unhex("") == nil)
        #expect(Hex.decodePlain("") == [] && Hex.decodePlain("0A") == [0x0a] && Hex.decodePlain("0x0a") == nil && Hex.decodePlain("a") == nil)
    }

    @Test func refusalsBeforeAnythingIsFetched() async throws {
        let world = KDSWorld(at: IntelFixture.now)
        let blocked = BlockingTransport()
        for url in ["https://pccs.example/p?x=1", "https://pccs.example/p#f"] {
            let error = await nearAIError { try await world.intel(blocked, pccs: url).verify(quote: Data(IntelFixture.quote)) }
            #expect(error?.code == .inputInvalid && error?.details["field"] == "pccsURL" && error?.details["reason"] == "invalid_url")
        }
        let error = await nearAIError { try await world.intel(blocked).verify(quote: Data([0xff, 0xff])) }
        #expect(error?.code == .quoteVerificationFailed && error?.couldNotCheck == false)
        #expect(blocked.attempts.isEmpty)
    }
}

extension IntelFixture {
    static func cacheKey(_ world: KDSWorld) throws -> String {
        let parsed = try DCAPVerifier(limits: Turin.limits).parseQuote(Data(quote))
        let client = IntelPCSClient(pccsURL: pccs, environment: world.environment(BlockingTransport()))
        return client.cacheKey(quote: parsed, raw: quote)
    }
}

@Suite struct CollateralLoaderTests {
    struct Rejected: Error {}
    static let good: [UInt8] = Array("good collateral".utf8)
    static let bad: [UInt8] = Array("tampered".utf8)
    let clock = FixedClock()
    let cache: VerifiedCache<String, [UInt8]>
    let loader: CollateralLoader
    let crlURL = "https://kdsintf.amd.com/vcek/v1/Turin/crl"
    let vcekURL = "https://kdsintf.amd.com/vcek/v1/Turin/vcek"
    let downloads = Counter()
    let verifies = Counter()

    init() {
        cache = VerifiedCache(clock: clock)
        loader = CollateralLoader(cache: cache)
    }

    func request(_ url: String? = nil, bytes: [UInt8] = good) -> CollateralRequest {
        let downloads = self.downloads
        return CollateralRequest(key: url ?? crlURL) { downloads.increment(); return bytes }
    }

    var accept: @Sendable ([Download<String, [UInt8]>]) async throws -> String {
        let verifies = self.verifies
        return { entries in
            verifies.increment()
            guard entries.allSatisfy({ $0.value == Self.good }) else { throw Rejected() }
            return "verified"
        }
    }

    @Test func aCacheHitNeverSkipsVerification() async throws {
        for _ in 0..<5 {
            #expect(try await loader.run([request()], verify: accept) == "verified")
        }
        #expect(verifies.value == 5)
        #expect(downloads.value == 1)
    }

    @Test func nothingIsKeptWhenVerificationFails() async throws {
        await #expect(throws: Rejected.self) { _ = try await loader.run([request(bytes: Self.bad)], verify: accept) }
        #expect(await cache.peek(crlURL) == nil)
        #expect(downloads.value == 1)
    }

    @Test func networkOrMemoryFailuresAreNotRefetchedWithinTheCall() async throws {
        await #expect(throws: Rejected.self) { _ = try await loader.run([request(bytes: Self.bad)], verify: accept) }
        #expect(downloads.value == 1)
        #expect(verifies.value == 1)
        _ = try await loader.run([request()], verify: accept)
        let verifies = self.verifies
        await #expect(throws: Rejected.self) {
            _ = try await loader.run([request()]) { _ -> String in verifies.increment(); throw Rejected() }
        }
        #expect(downloads.value == 2)
        #expect(await cache.peek(crlURL) != nil, "a refusal that names no collateral evicts nothing (upstream)")
    }

    @Test func evictOnRemovesTheNamedEntryFromMemory() async throws {
        _ = try await loader.run([request()], verify: accept)
        #expect(await cache.peek(crlURL) != nil)
        await #expect(throws: Rejected.self) {
            _ = try await loader.run([request()], evictOn: { _ in [0] }) { _ -> String in throw Rejected() }
        }
        #expect(await cache.peek(crlURL) == nil)
    }

    @Test func downloadFailureKeepsNothing() async throws {
        struct TooMany: Error {}
        let failing = CollateralRequest(key: crlURL) { throw TooMany() }
        await #expect(throws: TooMany.self) { _ = try await loader.run([failing], verify: accept) }
        #expect(verifies.value == 0)
        #expect(await cache.peek(crlURL) == nil)
    }

    @Test func aPieceThatCannotBeDownloadedStartsNoSiblingDownload() async throws {
        struct Held: Error {}
        let downloads = self.downloads
        let held = CollateralRequest(key: vcekURL, preflight: { throw Held() }) { downloads.increment(); return Self.good }
        await #expect(throws: Held.self) { _ = try await loader.run([request(), held], verify: accept) }
        #expect(downloads.value == 0, "a sibling was downloaded though the call could not complete")
        #expect(verifies.value == 0)
        _ = try await loader.run([request(vcekURL)], verify: accept)
        _ = try await loader.run([request(), held], verify: accept)
        #expect(downloads.value == 2, "the piece in memory was not downloaded again")
    }

    @Test func anUnexpectedVerifyErrorIsNotCollateralUnavailable() async throws {
        struct Boom: Error {}
        var caught: (any Error)?
        do {
            _ = try await loader.verifyWith([request()], evictOn: { _ in [] }) { _ -> String in throw Boom() }
        } catch {
            caught = error
        }
        let thrown = try #require(caught)
        let verify = try #require(CollateralLoader.callerError(thrown) as? NearAIError)
        #expect(verify.code == .quoteVerificationFailed && !verify.isRetryable)
        #expect(verify.details[NearAIError.verifierDetailKey] == .string(VerifierFailure.unavailable.rawValue) && verify.couldNotCheck)
        #expect(verify.cause is Boom)
        let failing = CollateralRequest(key: vcekURL) { throw Boom() }
        do {
            _ = try await loader.verifyWith([failing], evictOn: { _ in [] }, verify: accept)
            caught = nil
        } catch {
            caught = error
        }
        let failed = try #require(caught)
        let download = try #require(CollateralLoader.callerError(failed) as? NearAIError)
        #expect(download.code == .quoteCollateralUnavailable && download.isRetryable)
        let refused = CollateralLoader.callerError(CollateralLoader.VerifyFailure(underlying: VerifierError.rejected("AMD report signature is invalid"))) as? NearAIError
        #expect(refused?.code == .quoteVerificationFailed && refused?.couldNotCheck == false)
        #expect(CollateralLoader.callerError(CancellationError()) is CancellationError)
    }
}

@Suite struct CollateralParsersTests {
    @Test func crossCheckCasesGiveTheExpectedResults() throws {
        let doc = try JSONSerialization.jsonObject(with: Data(Repo.bytes("verifier-fixtures/high-level/cases/collateral-parsers.json"))) as! [String: Any]
        let cases = doc["cases"] as! [[String: Any]]
        #expect(cases.count >= 150)
        let strings = try JSONDecoder().decode(CaseStrings.self, from: Data(Repo.bytes("verifier-fixtures/high-level/cases/collateral-parsers.json"))).cases
        #expect(strings.count == cases.count)
        var results: [[String: Any]] = []
        for (c, s) in zip(cases, strings) {
            let id = c["id"] as! String
            #expect(s["id"]?.text == id)
            func string(_ field: String) -> String { s[field]!.text! }
            func text(_ field: String) -> [UInt8] {
                let value = string(field)
                return value.utf8.first == UInt8(ascii: "@") ? Repo.bytes(String(value.dropFirst())) : Array(value.utf8)
            }
            var result: [String: Any] = ["id": id, "ok": true]
            let no: [String: Any] = ["id": id, "ok": false]
            switch string("call") {
            case "signed_document":
                if let read = IntelPCSClient.signedDocument(text("body"), field: string("field")) {
                    result["document"] = read.document
                    result["signature"] = Hex.encode(read.signature)
                } else {
                    result = no
                }
            case "issuer_chain":
                let headers = HTTPHeaders((c["headers"] as! [String: String]).map { ($0.key, $0.value) })
                if let chain = try? IntelPCSClient.issuerChain(headers, c["names"] as! [String]) { result["chain"] = chain } else { result = no }
            case "root_crl_url":
                if let url = IntelPCSClient.trustedRootCRLURL(string("named")) { result["url"] = url.absoluteString } else { result = no }
            case "pem_certificates":
                result["sha256"] = CertificateFields.pemCertificates(String(decoding: text("pem"), as: UTF8.self)).map { SDKDigest.hex(SDKDigest.sha256($0)) }
            case "crl_distribution_point":
                if let last = CertificateFields.pemCertificates(String(decoding: text("pem"), as: UTF8.self)).last,
                    let url = CertificateFields.firstCRLDistributionPoint(last)
                {
                    result["url"] = url
                } else {
                    result = no
                }
            case "platform_ca":
                if let first = CertificateFields.pemCertificates(String(decoding: text("pem"), as: UTF8.self)).first,
                    let platform = CertificateFields.issuerNamesThePlatformCA(first)
                {
                    result["ca"] = platform ? "platform" : "processor"
                } else {
                    result = no
                }
            case "nvidia_nonce":
                if let nonce = NVIDIAGPUVerifier.nonce(payload: text("body")) { result["nonce"] = nonce } else { result = no }
            case "nvidia_token":
                if let token = NVIDIAGPUVerifier.token(reply: text("body")) { result["token"] = token } else { result = no }
            case "nvidia_jwks":
                if let keys = NVIDIAJWKS.parse(text("body")) {
                    result["keys"] = keys.map { ["kty": $0.kty, "crv": $0.crv, "x": $0.x, "y": $0.y, "kid": $0.kid, "alg": $0.alg, "use": $0.use] }
                } else {
                    result = no
                }
            case "base64url":
                if let bytes = Base64URL.decode(string("text"), ignoringLineBreaks: c["lines"] as! Bool) { result["hex"] = Hex.encode(bytes) } else { result = no }
            default:
                Issue.record("\(id): unknown call")
            }
            var expected = c["expect"] as! [String: Any]
            expected["id"] = id
            let got = try canonicalJSON(result)
            #expect(try got == canonicalJSON(expected), "\(id): \(got)")
            results.append(result)
        }
        try writeCrossCheck("collateral-parsers", results)
    }
}

private struct CaseStrings: Decodable {
    let cases: [[String: Field]]

    struct Field: Decodable {
        let text: String?
        init(from decoder: Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
    }
}
