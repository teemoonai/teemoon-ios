//
//  StaleBootLogTests.swift
//  teemoonTests
//
//  near.ai sends a report's boot log more than once, and a copy can be behind the quote. Live capture: five listed
//  glm-5.3-flash enclaves, the first one's info.tcb_info.event_log an event short, which blocked every send. The rows
//  Android reads too are conformance/bootlog.json `reports` (ActionLogBindingTests).
//

import Foundation
import Testing
@testable import teemoon

@Suite("A captured boot log behind its quote")
struct StaleBootLogTests {
    struct Capture {
        let body: Data
        let nonce: String
        let list: [[String: Any]]
        let gateway: [String: Any]
        var key: Data { try! Data(hexString: list[0]["signing_public_key"] as! String) }
    }

    static func load() throws -> Capture {
        let body = try TestFixture.data("nearai_live_glm53flash_stale_event_log_20261228.json")
        let root = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let list = try #require(root["model_attestations"] as? [[String: Any]])
        return Capture(body: body, nonce: try #require(list[0]["request_nonce"] as? String), list: list,
                       gateway: try #require(root["gateway_attestation"] as? [String: Any]))
    }

    static func tcbList(_ entry: [String: Any]) -> [[String: Any]] {
        ModelCandidates.tcbInfo(entry["info"] as? [String: Any])?["event_log"] as? [[String: Any]] ?? []
    }

    /// protects: the capture's first enclave read as broken, for a list one event short, with its other list and its quote agreeing.
    @Test func theCapturedEnclavesAreAllRead() async throws {
        let c = try Self.load()
        let quote = try #require(TDReport(quote: try Data(hexString: c.list[0]["intel_quote"] as! String)))
        #expect(BootLogReplay.read(entries: BootLogReplay.entries(from: Self.tcbList(c.list[0])), nodeRTMR3: quote.rtmr3) == .mismatch(.rtmr3),
                "control: the capture still holds the short list")
        let listed = try #require(ModelCandidates.enclaves(body: c.body, nonce: c.nonce, sealedKey: c.key))
        #expect(listed.enclaves.map(\.result) == Array(repeating: ModelCandidates.Result.clean, count: c.list.count))
        #expect(listed.enclaves[0].instanceID == listed.enclaves[1].instanceID && !listed.enclaves[0].instanceID.isEmpty)
        #expect(listed.enclaves[0].keyProviderID != nil && listed.enclaves[0].mrKMS == listed.enclaves[1].mrKMS)
        // Broken variants on the real bytes: another machine's list, one with an event edited, and one out of order.
        func result(_ edit: (inout [[String: Any]]) -> Void) -> ModelCandidates.Result {
            let entry = LiveCandidates.editTcb(c.list[0]) { tcb in
                var events = tcb["event_log"] as! [[String: Any]]
                edit(&events)
                tcb["event_log"] = events
            }
            // `editTcb` drops the other copies; here they stay beside the planted one.
            var served = entry
            served["event_log"] = c.list[0]["event_log"]
            return ModelCandidates.check(served, sealedKey: c.key, nonceHex: c.nonce)
        }
        let theirs = Self.tcbList(c.list[2])
        #expect(result { _ in } == .clean, "control")
        #expect(result { $0 = theirs } == .mismatch(.bootLog))
        #expect(result { $0[$0.count - 1]["event_payload"] = "00"; $0[$0.count - 1]["digest"] = "" } == .mismatch(.bootLog))
        #expect(result { $0.swapAt($0.count - 1, $0.count - 2) } == .mismatch(.bootLog))
        // A copy read a moment after the quote goes on beyond it; one that names an identity there is another guest's claim.
        let ahead = Self.tcbList(c.list[1])
        #expect(result { $0 = ahead + [ahead[ahead.count - 1]] } == .clean)
        #expect(result { list in list = ahead + ahead.filter { $0["event"] as? String == "instance-id" } } == .mismatch(.bootLog))
        let scopes = await ModelCandidates.trustScopes(listed) { _, _ in nil }
        #expect(scopes.map(\.boot) == Array(repeating: BootLogReplay.Result.matches, count: c.list.count))
        #expect(GatewayBootLog.check(leg: c.gateway) == .matches)
    }
}
