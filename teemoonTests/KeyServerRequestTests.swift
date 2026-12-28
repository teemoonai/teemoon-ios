//
//  KeyServerRequestTests.swift
//  teemoonTests
//
//  A provider autodetect keys fills in (the maintainer's call, 2026-12-22), seen past the save: the transport's real
//  chat URL, and the edit form, which used to add /v1 to an address with no path and so move the key and the requests.
//

import Foundation
import Testing
@testable import teemoon

/// In the transport suite, which is serialized around MessagesWire.
extension AnthropicMessagesTransportTests {
    @Test func everyAutodetectedProvidersChatGoesToItsOwnAddress() async throws {
        for server in KeyProviderTable.servers {
            for address in server.addresses {
                MessagesWire.reset([.init(body: "")])
                var place = server.destination(address).provider
                place.model = "test-model"
                let transport = HTTPTransport(provider: place, apiKey: "TESTkey", teeContext: nil, tools: [],
                                              urlSession: MessagesWire.session())
                // The empty reply may throw; only what was sent is asked about.
                _ = try? await transport.runTurn(messages: [["role": "user", "content": "hi"]], includeTools: false,
                                                 onPartialContent: { _ in })
                let sent = try #require(MessagesWire.sent.value.first, "\(server.label)").request
                #expect(sent.url?.absoluteString == address.base + (server.messages ? "/messages" : "/chat/completions"))
                #expect(sent.value(forHTTPHeaderField: "Authorization") == (server.messages ? nil : "Bearer TESTkey"))
                #expect(sent.value(forHTTPHeaderField: "x-api-key") == (server.messages ? "TESTkey" : nil))
            }
        }
    }
}

@MainActor
@Suite("Autodetect keys — the edit form keeps a provider's address")
struct KeyServerEditFormTests {
    @Test func openingAndSavingASetupLeavesItsAddressAlone() {
        for server in KeyProviderTable.servers {
            for address in server.addresses {
                let place = server.destination(address).provider
                let form = AddEditProviderModel(mode: .edit(place))
                form.providerStore = ProviderStore(inMemory: true)
                form.loadInitialValues()
                #expect(form.savedEndpoint == place.endpoint, "\(server.label)")
                #expect(form.probeBaseURL?.absoluteString == address.base, "\(server.label)")
            }
        }
    }

    @Test func aBareHostThatIsNobodysStillGetsV1() {
        #expect(!KeyServer.isOwnAddress("https://llm.acme.example"))
        #expect(KeyServer.isOwnAddress("https://api.deepseek.com"))
    }
}
