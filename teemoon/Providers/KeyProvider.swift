//
//  KeyProvider.swift
//  teemoon
//
//  Where a pasted key can go beside the app's presets: a provider in KeyProviderTable, or an address pasted with it.
//  A key goes to one host only. Never add a fallback host, and never guess a region.
//

import Foundation

/// How a provider's keys start, and what must follow for it to be a key and not a word.
struct KeyStart: Equatable, Sendable {
    enum Body: Equatable, Sendable { case any, alnum, alnumWithDigit }
    let prefix: String
    let body: Body

    init(_ prefix: String, _ body: Body) { self.prefix = prefix; self.body = body }

    func matches(_ value: String) -> Bool {
        guard value.hasPrefix(prefix) else { return false }
        let rest = value.dropFirst(prefix.count)
        switch body {
        case .any: return true
        case .alnum: return rest.allSatisfy(\.isKeyAlnum)
        case .alnumWithDigit: return rest.allSatisfy(\.isKeyAlnum) && rest.contains(where: \.isNumber)
        }
    }
}

extension Character {
    var isKeyAlnum: Bool { isASCII && (isLetter || isNumber) }
}

/// A provider that is not a preset: its key is saved as a custom server.
struct KeyServer: Equatable, Sendable {
    struct Address: Equatable, Sendable {
        /// "international" / "china"; nil for a provider with one address.
        let region: String?
        let base: String
    }
    let label: String
    let names: [String]
    /// How people write it, lower case. For a hint only (KeyHint).
    let spoken: [String]
    var prefixes: [KeyStart] = []
    let addresses: [Address]
    /// Speaks Anthropic's Messages API.
    var messages = false
    /// Every key it gives out starts with one of `prefixes`: a bare sk- under its name is a mismatch, and no hint.
    var onlyItsPrefixes = false

    /// Two addresses: the user picks, and the key goes only there.
    var asksRegion: Bool { addresses.count > 1 }

    func destination(_ address: Address) -> KeyDestination {
        KeyDestination(label: label, base: address.base, messages: messages, fromPaste: false)
    }

    /// The table says which API this host speaks, and so which header it reads a key from.
    static func knows(host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return hosts.contains(host)
    }
    private static let hosts = Set(KeyProviderTable.servers.flatMap(\.addresses).compactMap { URL(string: $0.base)?.host?.lowercased() })

    static func isOwnAddress(_ base: String) -> Bool {
        KeyProviderTable.servers.contains { $0.addresses.contains { $0.base == base.lowercased() } }
    }

    /// Anthropic: a custom server at its own address since, never a preset.
    static let anthropic = KeyProviderTable.servers.first { $0.label == "anthropic" }!

    static func named(_ upperName: String) -> KeyServer? {
        KeyProviderTable.servers.first { $0.names.contains(upperName) }
    }
}

/// A key that can't chat: named, never sent, never saved.
struct NeverChatKey: Equatable, Sendable {
    enum Why: Equatable, Sendable { case admin, noChatAPI, notAI, account, needsWorkspaceAddress, organization }
    let prefix: KeyStart
    let label: String
    let why: Why
}

/// The one place a key that has no preset goes.
struct KeyDestination: Equatable, Sendable {
    let label: String
    /// No trailing slash, no /chat/completions.
    let base: String
    var messages: Bool
    /// The address came from the pasted text: show `host`, and send nothing there until the user taps save.
    let fromPaste: Bool
    /// The table or the address says which API it speaks; false leaves that to the server's own list.
    var saysAPI = true
    /// The header the server took the key in, when that is not Authorization: Bearer.
    var authHeaderName: String?

    /// What is saved: the wire is read back from this path (`Provider.wireFormat`).
    var endpoint: String { base + (messages ? "/messages" : "/chat/completions") }
    /// What a check may take for known.
    var wire: Provider.WireFormat? { saysAPI ? (messages ? .anthropicMessages : .openAIChat) : nil }

    /// This place, sent to as the server's own answer said.
    func learning(_ answer: SaveKeyProbe.ServerAnswer?) -> KeyDestination {
        guard let answer else { return self }
        var to = self
        to.authHeaderName = answer.authHeaderName
        if answer.speaksMessages { to.messages = true }
        return to
    }
    /// Host, and the port when one is written.
    var host: String {
        guard let url = URL(string: base), let host = url.host else { return base }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// A preset when this is a preset's own address, else a custom server. No model: the user picks one from its list.
    var provider: Provider {
        let key = Provider.presetMatchKey(endpoint)
        if let preset = Provider.presets.first(where: { $0.presetMatchKey == key }) { return preset }
        return Provider(name: label, endpoint: endpoint, model: "", authHeaderName: messages ? "x-api-key" : authHeaderName)
    }
}
