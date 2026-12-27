//
//  AutodetectParseReviewTests.swift
//  teemoonTests
//
//   on iOS, the security review of 2026-12-23: what a paste made to hurt can cost in time. Parser only, so it
//  also runs where there is no simulator. Each test names its promise.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Autodetect keys — a hostile paste is read in bounded time")
struct AutodetectParseReviewTests {

    /// protects: 9b. One line with no space in it (a hex dump, a minified blob) is read in bounded time: 83,000
    /// characters took 50 s, because the search for a dotted word started again at every character.
    @Test func oneUnbrokenLineIsNotQuadratic() {
        let run = String(repeating: "TESTtest0123456789abcdefXY", count: 3_200)
        let clock = ContinuousClock()
        let took = clock.measure { _ = KeyPaste.redact(run) }
        print("timing: 216 unbroken-line parse \(took)")
        #expect(took < .seconds(3), "took \(took)")
    }

    static let key = "TESTtest0123456789abcdefXY"

    private func seconds(_ text: String) -> Duration {
        let clock = ContinuousClock()
        return clock.measure { _ = KeyPaste.redact(text) }
    }

    /// protects: 9g. Thousands of keys of a provider with two regions: each looked through every line of the paste
    /// for that provider's addresses again (8,000 took 97 s).
    @Test(arguments: ["MOONSHOT_API_KEY=", "智谱 密钥：", "sk-"])
    func manyKeysOfATwoRegionProviderAreNotQuadratic(before: String) {
        let text = "# 豆包 kimi\n" + (0..<4_000).map { "\(before)\(Self.key)\($0)" }.joined(separator: "\n")
        let took = seconds(text)
        print("timing: 216 two-region parse \(took)")
        #expect(took < .seconds(3), "took \(took)")
    }

    /// protects: 9b. Thousands of keys, or of addresses, on ONE line: each read the whole line again for the
    /// provider it names, or for a comment mark before it (4,000 took over 20 s).
    @Test(arguments: [0, 1, 2, 3])
    func manyKeysOnOneLineAreNotQuadratic(shape: Int) {
        let items = (0..<4_000).map { i -> String in
            switch shape {
            case 0: "K\(i)_API_KEY=\(Self.key)\(i)"
            case 1: "sk-\(Self.key)\(i)"
            case 2: "K\(i)_BASE_URL=https://h\(i).example.com"
            default: "a\u{FF0C}"
            }
        }
        let text = shape == 3 ? "FOO_API_KEY=\(Self.key)\nFOO_BASE_URL=https://" + items.joined() + items.joined() + items.joined()
                              : items.joined(separator: " ") + "\nK1_API_KEY=\(Self.key)"
        let took = seconds(text)
        print("timing: 216 one-line parse, shape \(shape) \(took)")
        #expect(took < .seconds(3), "took \(took)")
    }

    /// protects: item 4. A pasted address is read strictly and never repaired: an empty part in its host, a port
    /// that is no port, and a host that only starts like a provider's are each unreadable or a stranger, never the provider.
    @Test func anOddAddressIsNeverRepairedIntoAProviders() {
        #expect(PastedAddress("https://api..openai.com/v1") == .bad(.unreadable))
        #expect(PastedAddress("https://api.openai.com:99999/v1") == .bad(.unreadable))
        #expect(PastedAddress("https://api.openai.com.") == .bad(.unreadable))
        #expect(PastedAddress("https://api.openai.com.edge.example/v1") == .url(scheme: "https", authority: "api.openai.com.edge.example", path: "/v1"))
        #expect(PastedAddress("https://API.OpenAI.com:443/v1/") == .url(scheme: "https", authority: "api.openai.com", path: "/v1"))
    }
}
