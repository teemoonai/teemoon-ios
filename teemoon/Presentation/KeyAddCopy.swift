//
//  KeyAddCopy.swift
//  teemoon
//
//   key, provider and model screens. Approved 2026-12-26: `whichService`, the paste card and its
//  "no keys found", the hint and account questions, the admin key, `keyOfAnother`, `checkedOnSave` and the key
//  cards at send. The rest is DRAFT (docs/design/65-onboarding-ios/DRAFT_STRINGS.md). "End-to-end encrypted" is said of near.ai only.
//

import Foundation

enum KeyAddCopy {
    /// Why a field took nothing of its text. nil: no approved words fit, so the field only shakes.
    static func refused(_ why: KeyEntry.Refusal, for place: KeyEntry.Place) -> String? {
        switch why {
        case .noKey: noKeysFoundBody
        case .several: place.name.map(pickOne)
        case .another: nil
        case .notAChatKey(let never): notAChatKey(never)
        }
    }
    static func rejectedTitle(_ provider: String) -> String { SetupCopy.rejected(provider) }
    // The provider picker
    static let autodetectTitle = "autodetect keys"
    static let orPick = "or pick a provider"
    static let customTitle = "custom server"

    // A key more than one service gives out
    static let whichService = "which provider is this for?"
    static let otherCompatible = "another server"
    static let whichBrave = "which brave key is this?"
    static let braveSearchChoice = "brave search, for web search"
    /// One key for both of Brave's services: saved in both places.
    static let braveBoth = "both"
    static let webSearchName = "web search"

    // Autodetect
    /// The card's words, approved 2026-12-26 with their picture.
    static let autodetectBody = "paste a key, or any text containing keys, like a .env file. teemoon detects each provider from the key's name or prefix."
    static var autodetectNote: String { "teemoon checks keys with their provider. nothing else leaves \(DeviceNoun.boundary)." }
    static let pickInstead = "pick a provider instead"
    static let pickInsteadCaption = "then type or paste its key"
    static let nothingArrived = "nothing arrived"
    static var nothingArrivedBody: String { "copy the text again, then \(PointerVerb.act) paste. from another device it can take a moment." }
    static let noKeysFound = "no keys found"
    static let noKeysFoundBody = "nothing here looks like an API key. copy the full key and paste again."
    static let notRecognised = "not recognised"

    // Autodetect keys, most providers (DRAFT, 2026-12-22; Android's words, docs/design/65-onboarding-ios/DRAFT_STRINGS.md)
    static func hintNote(_ provider: String) -> String { "your text says \(SetupCopy.named(provider)). teemoon can't tell from the key." }
    static func hintYes(_ provider: String) -> String { "yes, \(provider)" }
    static func whichRegion(_ provider: String) -> String { "which \(SetupCopy.named(provider)) account is this for?" }
    static let regionInternational = "international"
    static let regionChina = "china"
    static let regionNote = "this key works for one account. teemoon sends it only to that account."
    /// VoiceOver, on the answer the text suggests.
    static let suggested = "suggested, not chosen yet"
    static func notAChatKey(_ never: NeverChatKey) -> String {
        switch never.why {
        case .admin: "not saved. admin keys can't chat."
        case .noChatAPI: "not saved — \(never.label) has no chat teemoon can use"
        case .notAI: "not saved — not a key for an ai provider"
        case .account: "not saved — an account key can't chat"
        case .needsWorkspaceAddress: "not saved — it needs your workspace's address. add it as a custom server"
        case .organization: "not saved — an organization key can't chat"
        }
    }
    static func badAddress(_ problem: PastedAddress.Problem) -> String {
        switch problem {
        case .notHTTPS: "not saved — the address in your text isn't https"
        case .unreadable: "not saved — teemoon can't use the address in your text"
        case .several: "not saved — your text has two addresses for this key"
        }
    }
    static let addressFromText = "address from your text"
    /// A key whose start says a provider teemoon knows, at an address that is not its.
    static func keyOfAnother(_ provider: String, sentTo host: String) -> String {
        "this key looks like \(SetupCopy.article(provider)) \(SetupCopy.named(provider)) key, but your text points to \(host)."
    }
    static let checkedOnSave = "from your text. teemoon checks this key there when you tap save."
    static let newGoogleKeyRefused = "google didn't accept this key. it may not take its newer keys, which start with AQ., at this address"
    static func showKey(_ name: String) -> String { "show the \(name) key" }
    static func hideKey(_ name: String) -> String { "hide the \(name) key" }
    static let found = "found"
    static let pasteAgain = "paste other keys"
    static func ignoredLines(_ n: Int) -> String { n == 1 ? "ignored 1 other line" : "ignored \(n) other lines" }
    /// DRAFT (the review of 2026-12-23): a paste with more keys than the page takes.
    static func tooManyKeys(_ shown: Int) -> String { "only the first \(shown) keys are shown. paste the rest on their own." }
    /// VoiceOver's one sentence for a paste.
    static func foundKeys(_ names: [String]) -> String {
        switch names.count {
        case 0: "found no keys."
        case 1: "found 1 key: \(names[0])."
        default: "found \(names.count) keys: \(names.joined(separator: ", "))."
        }
    }
    static let braveWebSearchName = "brave web search"
    static let aBraveKey = "a brave key"
    static let anSKKey = "an sk- key"
    static let anUnrecognisedKey = "an unrecognised key"
    static let works = "key works"
    static func checking(_ provider: String) -> String { "checking with \(provider)…" }
    static let notCheckedNVIDIA = "not checked — nvidia accepts any key"
    static let notCheckedBraveAnswers = "not checked — brave answers can only be checked with a paid search"
    static let notCheckedWebSearch = "not checked — teemoon saves a web search key without testing it"
    /// Approved 2026-12-27.
    static func couldNotCheck(_ provider: String) -> String { "couldn't check this key with \(provider). you can still save it." }
    static let unknown = "teemoon can't tell who this is for. add it from its provider's row instead."
    static let mismatch = "doesn't match its name"
    static let alreadySaved = "already saved"
    static let otherCompatibleNotHere = "not saved here. add it as a custom server, with its address."
    static func pickOne(_ provider: String) -> String { "\(provider) takes one key — pick the one to save" }
    /// A key whose provider teemoon has no rule for: the user picks its first model (approved 2026-12-26).
    static let chooseModel = "choose a model"
    /// VoiceOver, on "save" while it is off. `names`: the providers still without one.
    static func chooseModelFirst(_ names: [String]) -> String {
        let named = names.map(SetupCopy.named)
        let list = named.count < 2 ? named.joined() : "\(named.dropLast().joined(separator: ", ")) and \(named[named.count - 1])"
        return "choose a model for \(list) before saving"
    }
    static func saveN(_ n: Int) -> String { n == 1 ? "save 1 key" : "save \(n) keys" }
    /// `old`, `new`: whole keys; what is shown of each is `KeyMask.ending`, letter for letter. Never draw this with a
    /// `.textCase`: "…a1Bc" would no longer match the key it stands for.
    static func replace(_ provider: String, old: String, new: String) -> String {
        let provider = provider.lowercased()
        return "replace your \(provider) key \(KeyMask.ending(old)) with \(KeyMask.ending(new))?"
    }
    static let replaceYes = "replace"
    static let keepSaved = "keep the saved one"

    // E2 — the model browser's star
    /// Approved 2026-12-27.
    static let starNote = "star the models you want to switch between."
    static let star = "star"
    static let unstar = "remove star"
    static let inUseStays = "the model in use stays starred"

    // F1 / F2 — a key at send time
    static func rejectedAtSend(_ provider: String) -> String { "\(SetupCopy.named(provider)) rejected your saved key" }
    static let notSent = "your message got no reply. paste a working key and teemoon sends it again."
    static let saveAndSendAgain = "save and send"
    static func missingAtSend(_ provider: String) -> String { "no key saved for \(SetupCopy.named(provider))" }
    static let missingBody = "your message is kept. add a key and teemoon sends it."
    /// Opens every place, a phone model and a computer too, so not "another provider".
    static let sendWithSomethingElse = "send with something else"
}
