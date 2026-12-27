//
//  SetupCopy.swift
//  teemoon
//
//  The words of the three add forms (a provider's key, a computer, a custom server) and of the send with nothing set
//  up. Approved 2026-12-26: the key's answers, the address note, `httpWarning`, `noModelsYet`, `saveNeedsModel`, `customCaption`
//  and the send with nothing set up. The rest is DRAFT (docs/design/194-first-run/DRAFT_STRINGS.md): the maintainer sets it.
//

import Foundation

enum SetupCopy {
    // The key
    static let keyPlaceholder = "paste your key"
    static func getKey(_ provider: String) -> String { "get \(article(provider)) \(provider) key" }
    static func rejected(_ provider: String) -> String { "\(named(provider)) rejected this key" }
    static func rejectedTips(_ provider: String) -> [String] {
        ["check that you copied the full \(named(provider)) key and that it's still active."]
    }
    static let rejectedTipAnyServer = "check that you copied all of it."
    static let needsKey = "it asks for an api key."
    static func nothingSaved(host: String) -> String {
        "nothing was saved." + (host.isEmpty ? "" : " this key was sent only to \(host).")
    }
    static func couldNotCheck(_ provider: String) -> String { "couldn't reach \(named(provider))" }
    static let couldNotCheckBody = "your key is still here. try again, or save it unchecked."
    /// The key form's alert, the key card at send and autodetect: the keychain refused. Never the system's own words beside it.
    static let keyNotStored = "couldn't save the api key"
    static let tryAgain = "try again"
    static let saveUnchecked = "save without checking"
    static let nvidiaNotChecked = "not checked. teemoon can only check this NVIDIA key when you send."
    static let braveNotChecked = "not checked: brave answers can only be checked with a paid search. it takes a different key from brave web search."

    // The starting model
    static let startingModel = "the model you'll start with. switch any time."
    static let newestModel = "the newest model"
    static let modelsNeedKey = "add your key to see every model."

    // Advanced
    static let advanced = "advanced"
    // A custom server's api, under "advanced" (DRAFT, 2026-12-22)
    static let apiRow = "api"
    static let apiChatCompletions = "chat completions"
    static let apiMessages = "messages"
    static func apiAutomatic(found: ServerAPI.Choice?) -> String {
        switch found {
        case .chatCompletions?: "automatic · chat completions"
        case .messages?: "automatic · messages"
        case nil: "automatic"
        }
    }
    static let label = "label"
    static let address = "address"
    static let useHTTPS = "use https"
    static let useHTTP = "use http"
    static let apiKey = "api key"
    static let optional = "optional"
    static func addressNote(_ provider: String) -> String { "change the address only if \(provider) gave you another one." }

    // A computer
    static let connect = "connect"
    static let httpWarning = "HTTP isn't encrypted. use it only on a trusted network."
    static func connected(_ kind: LocalServerKind) -> String {
        switch kind {
        case .ollama: "connected to ollama."
        case .lmStudio: "connected to lm studio."
        case .unknown: "connected."
        }
    }
    static let noModelsYet = "no models found yet."
    static let saveNeedsModel = "add a model first, then save."
    static let downloadToComputer = "download a model to this computer"

    // A custom server
    static let customPlaceholder = "api.example.com/v1"
    static let customKeyNote = "if it needs one"
    static let customCaption = "any server with an OpenAI-style or Anthropic-style API"
    static let customNote = customCaption + "."
    static let modelName = "model name"
    static let typeModel = "this server doesn't list its models. type the name of the one to use."

    // Send with nothing set up
    static let chooseTitle = "pick where models run"
    static let chooseBody = "pick your phone, computer, or a cloud key. your message stays here."
    static let chooseWhere = "choose where"

    static func article(_ word: String) -> String {
        // "an openai key", "an nvidia key" (en-vidia); every other provider here takes "a".
        word.lowercased() == "nvidia" || "aeio".contains(word.lowercased().prefix(1)) ? "an" : "a"
    }

    /// Approved 2026-12-26: a send whose setup has no model, in Shortcuts and on the turn's card.
    static func chooseModelInApp(_ provider: String) -> String { "choose a model for \(named(provider)) in teemoon first." }

    /// A provider's name inside an approved line (2026-12-26): the app's lower case, except NVIDIA's own spelling.
    static func named(_ provider: String) -> String {
        let name = provider.lowercased()
        return name == "nvidia" ? "NVIDIA" : name
    }
}
