//
//  PlainPageCopyTests.swift
//  teemoonTests
//
//  protects: "who can read this?" says only what is true of the setup it is about (2026-12-26). It said near.ai offers no hardware
//  proof, that HTTPS protects a plain http address, and that anyone on a tailnet could read the messages.
//

import Foundation
import Testing
@testable import teemoon

@Suite("The page with nothing to attest")
struct PlainPageCopyTests {
    private let near = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1/chat/completions", model: "anthropic/claude-opus-5-5")
    private let messages = Provider(name: "near.ai claude", endpoint: "https://cloud-api.near.ai/v1/messages", model: "z-ai/glm-5.3-flash")
    private func server(_ endpoint: String) -> Provider { Provider(name: "acme", endpoint: endpoint, model: "m") }

    @Test func theLeadIsTheSetupsOwnReason() {
        func lead(_ p: Provider?, told: Bool = true) -> String { PlainPageCopy.lead(provider: p, providerName: p?.name ?? "the provider", modelName: "claude", listHasSaid: told) }
        #expect(lead(server("https://api.acme.example/v1")) == "acme doesn't offer hardware proof, so teemoon can't lock this chat to a secure enclave.")
        #expect(lead(nil).hasPrefix("the provider doesn't offer hardware proof"))
        #expect(lead(near) == "near.ai doesn't run claude in a secure enclave, so teemoon can't lock this chat to one.")
        // Known by the model's id alone, before near.ai's list has loaded.
        #expect(lead(near, told: false) == "near.ai's list doesn't say yet whether claude runs in a secure enclave, so teemoon can't lock this chat.")
        #expect(lead(server("https://api.acme.example/v1"), told: false).hasPrefix("acme doesn't offer hardware proof"))
        #expect(lead(messages, told: false) == "this setup uses near.ai's Messages API, which isn't end-to-end encrypted.")
    }

    @Test func theListHasSaidOnlyWhatItSaid() {
        let model = "anthropic/claude-\(UUID().uuidString)", p = Provider(name: "near.ai", endpoint: "https://cloud-api.near.ai/v1/chat/completions", model: model)
        #expect(NearAIModelCatalog.confidentiality(forID: model) == .proxied && !PlainPageCopy.listHasSaid(p), "the id's guess is not the list's word")
        NearAIModelCatalog.recordTiers([model: .proxied])
        #expect(PlainPageCopy.listHasSaid(p) && !PlainPageCopy.listHasSaid(nil))
    }

    @Test func yourOwnComputerSaysWhereASearchGoes() {
        #expect(PlainPageCopy.ownNetwork.hasSuffix(" no third party gets them. with web search on, search queries go to Brave."))
    }

    /// near.ai may run the model of a Messages API setup in an enclave: the note that it doesn't is never there.
    @Test func theNoteIsNeverOnTheMessagesAPI() {
        #expect(PlainPageCopy.note(provider: near, modelName: "claude", listHasSaid: true, noConfidentialEndpoint: true)
                == "near.ai runs many models in secure enclaves, but not claude. claude runs as an ordinary model, so near.ai can read your messages.")
        #expect(PlainPageCopy.note(provider: near, modelName: "claude", listHasSaid: true, noConfidentialEndpoint: false) == nil)
        #expect(PlainPageCopy.note(provider: near, modelName: "claude", listHasSaid: false, noConfidentialEndpoint: true) == nil)
        #expect(PlainPageCopy.note(provider: messages, modelName: "glm", listHasSaid: true, noConfidentialEndpoint: true) == nil)
    }

    @Test func plainHTTPToAPublicServerHasNoTick() {
        #expect(PlainPageCopy.onTheWay(provider: server("https://api.acme.example/v1"), providerName: "acme")
                == .init(holds: true, title: "encrypted on the way", detail: "HTTPS protects your messages on the way to acme, like any secure site."))
        #expect(PlainPageCopy.onTheWay(provider: server("http://models.acme.example:8000/v1"), providerName: "acme")
                == .init(holds: false, title: "not encrypted on the way",
                         detail: "this connection uses plain HTTP, so others along the way could read your messages."))
    }

    /// The expert row said "the connection is TLS" under a card that said the connection isn't encrypted (seen 2026-12-26).
    @Test func theExpertRowClaimsTLSOnlyWhereTheCardDoes() {
        let tls = "transport only — the connection is TLS to the gateway/proxy, not end-to-end encrypted to a model key."
        for p in [near, messages, server("https://api.acme.example/v1"), nil] { #expect(PlainPageCopy.transportOnly(provider: p) == tls) }
        for endpoint in ["http://models.acme.example:8000/v1", "HTTP://models.acme.example/v1"] {
            let p = server(endpoint)
            #expect(PlainPageCopy.transportOnly(provider: p) == PlainPageCopy.onTheWay(provider: p, providerName: "acme").detail)
            #expect(!PlainPageCopy.transportOnly(provider: p).contains("TLS"), "\(endpoint)")
        }
    }

    @Test(arguments: [("http://192.168.1.20:11434/v1", false), ("http://box.local:11434/v1", false), ("http://100.12.0.1:11434/v1", false),
                      ("http://100.101.2.3:11434/v1", true), ("http://box.tailnet-name.ts.net:11434/v1", true)])
    func plainHTTPAtHomeNamesTheVPN(endpoint: String, tailnet: Bool) {
        let row = PlainPageCopy.plainHTTPAtHome(provider: server(endpoint))
        #expect(row == .init(holds: false, title: tailnet ? "plain HTTP" : "not encrypted on the network",
                             detail: "this connection uses plain HTTP. unless a VPN such as Tailscale protects it, others on the network could read your messages."))
    }

    @Test func onlyATailnetAddressIsATailnet() {
        for host in ["100.64.0.1", "100.127.255.254", "box.tail.ts.net"] { #expect(Provider.isTailnetHost(host), "\(host)") }
        for host in ["100.128.0.1", "100.64.0.1.attacker.com", "100.box.local", "10.0.0.1", "ts.net.example.com"] { #expect(!Provider.isTailnetHost(host), "\(host)") }
    }
}
