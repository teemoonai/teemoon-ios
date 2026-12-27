//
//  NearKeyCheckTests.swift
//  teemoonTests
//
//  protects: a typed near.ai key is checked only through a gateway this phone has verified, and goes nowhere when none did
//  (the maintainer's call, 2026-12-22). The verified gateway itself: Packages/NearAITrust NearFetchTests.
//

import Foundation
import Synchronization
import Testing
@testable import teemoon

@Suite("Checking a near.ai key")
struct NearKeyCheckTests {
    private final class Plain: HTTPClient {
        let asked = Mutex<[URLRequest]>([])
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            asked.withLock { $0.append(request) }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func verdict(_ answer: (status: Int, body: Data)?) async throws -> (SaveKeyProbe.Verdict, plain: Int, seen: [String]) {
        let plain = Plain(), seen = Mutex<[String]>([])
        let http = KeyCheckHTTP(base: plain) { base, url, key in
            seen.withLock { $0 = [base.absoluteString, url.path, key] }
            return answer
        }
        let base = URL(string: "https://cloud-api.near.ai/v1")!
        let request = try #require(SaveKeyProbe.request(host: base.host, base: base, model: "z-ai/glm-5.3-flash", key: "sk-1", authHeaderName: nil))
        let said = await SaveKeyProbe.check(request, http: http)
        return (said, plain.asked.withLock { $0.count }, seen.withLock { $0 })
    }

    @Test func theKeyGoesThroughTheVerifiedGatewayOnly() async throws {
        for (status, said) in [(200, SaveKeyProbe.Verdict.accepted), (401, .rejected), (403, .rejected), (503, .unchecked)] {
            let got = try await verdict((status, Data()))
            #expect(got.0 == said && got.plain == 0, "\(status): \(got.0)")
            #expect(got.seen == ["https://cloud-api.near.ai/v1", "/v1/attestation/report", "sk-1"])
        }
        let none = try await verdict(nil)
        #expect(none.0 == .unchecked && none.plain == 0, "no gateway verified: the key went nowhere, and nothing says it works")
    }

    /// Another provider's check, and near.ai's Messages address (one of the three plain kinds), are plain requests as before.
    @Test func everyOtherCheckIsAPlainRequest() async throws {
        let plain = Plain(), http = KeyCheckHTTP(base: plain) { _, _, _ in Issue.record("not near.ai's report"); return nil }
        let fireworks = URL(string: "https://api.fireworks.ai/inference/v1")!, near = URL(string: "https://cloud-api.near.ai/v1")!
        for (base, wire) in [(fireworks, Provider.WireFormat.openAIChat), (near, .anthropicMessages)] {
            _ = await SaveKeyProbe.check(try #require(SaveKeyProbe.request(host: base.host, base: base, model: "m", key: "sk-1", authHeaderName: nil, wire: wire)), http: http)
        }
        #expect(plain.asked.withLock { $0.count } == 2)
    }
}
