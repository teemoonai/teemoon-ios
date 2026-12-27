//
//  AddEditProviderModel.swift
//  teemoon
//
//  State and policy for the add/edit provider screen: the probe, preset
//  switching, the soft-gated save, and server-side model delete.
//  AddEditProviderView and its section views are layout over this type — new
//  branching belongs here, not in the views. No SwiftUI import: animation,
//  haptics, and focus dismissal are injected closures, the way ChatViewModel
//  does it.
//

import Foundation
import Observation

@Observable
@MainActor
final class AddEditProviderModel {

    /// The screen's configuration vocabulary lives on the MODEL — the policy
    /// type must not import the view's nested names (the view typealiases
    /// these, so call sites read the same either way).
    enum Mode {
        case add
        case edit(Provider)
    }

    /// How much of the setup this screen is for.
    ///
    /// `places & keys` manages PLACES: an endpoint and the credential that opens it.
    /// Opening the full screen there handed the user a model editor with a key field
    /// in it — fetch models, pick one, "use this provider" — which is the same
    /// conflation the row copy had. Feedback: "that page saves a model. what we want is
    /// just a page that saves server and api key."
    ///
    /// `.serverAndKey` drops the model half. It does NOT drop the model: `save()`
    /// writes back what `setupForEdit` loaded, so the equipped set and the active id
    /// survive untouched — the model is simply not this screen's business. Choosing
    /// one is the Where chip's job, which both footers here already say.
    enum Scope { case full, serverAndKey }

    /// What a custom start is FOR.
    ///
    /// Two rows use custom mode and they ask different questions: a machine on
    /// your own network, and a hosted endpoint teemoon ships no preset for. Same
    /// form either way — an address and maybe a key — so it was only a title
    /// string for a while. It is not: they want opposite default SCHEMES, and
    /// deciding that by comparing the title text would be the same magic-string
    /// coupling that had a view checking `vendor == "on this device"`.
    enum CustomStart {
        case computer, cloudKey

        var title: String {
            switch self {
            case .computer: return "connect a computer"
            case .cloudKey: return "custom server"
            }
        }

        /// A box on your own network is almost never behind TLS, so starting a
        /// computer on https means the first thing the user does is change it.
        /// A hosted endpoint is the exact opposite — https is what it will be,
        /// and http on a public host is a mistake worth not suggesting.
        var defaultScheme: EndpointScheme {
            switch self {
            case .computer: return .http
            case .cloudKey: return .https
            }
        }
    }

    /// Which form this is. The three add forms ask one thing each (AddSetupForm); a saved setup's shows every field.
    enum Layout { case key, computer, custom, edit }
    var layout: Layout {
        if isEditing { return .edit }
        guard startsCustom else { return .key }
        return customStart == .computer ? .computer : .custom
    }

    enum ConnState: Equatable {
        case idle
        case testing
        case connected
        case failed(EndpointModelCatalog.FailureKind)
    }

    // MARK: Configuration (fixed at creation by AddEditProviderView)

    let mode: Mode
    let scope: Scope
    let startsCustom: Bool
    let customStart: CustomStart
    let initialPreset: Provider?
    /// Preview/test seam — see `AddEditProviderView.keyOverride`, which passes it in.
    let keyOverride: String?

    /// Wired by the view before `loadInitialValues()` — nil only before first appear.
    @ObservationIgnored weak var providerStore: ProviderStore?

    init(
        mode: Mode,
        scope: Scope = .full,
        keyOverride: String? = nil,
        startsCustom: Bool = false,
        customStart: CustomStart = .computer,
        initialPreset: Provider? = nil
    ) {
        self.mode = mode
        self.scope = scope
        self.keyOverride = keyOverride
        self.startsCustom = startsCustom
        self.customStart = customStart
        self.initialPreset = initialPreset
    }

    // MARK: View wiring (injected — this type must not import SwiftUI)

    /// Soft tap. Wired by the view — this type must not import Haptics.
    @ObservationIgnored var onPlayHaptic: (() -> Void)?
    /// Wraps a state change so the view can animate it (`withAnimation`).
    /// Defaults to running the work immediately.
    @ObservationIgnored var onAnimatedChange: (() -> Void) -> Void = { $0() }
    /// Drops the endpoint field's focus — `@FocusState` lives on the view.
    @ObservationIgnored var onDismissEndpointFocus: (() -> Void)?

    // MARK: Network seams (production defaults; tests inject)

    @ObservationIgnored var probeCatalog: EndpointProbe.Catalog = .live
    /// The save's key check: the app's HTTP client, the same session and ATS rules as chat.
    @ObservationIgnored var keyCheckHTTP: any HTTPClient = KeyCheckHTTP()
    /// Server-side Ollama delete. A seam so `performDelete`'s failure path is
    /// testable offline — see AddEditProviderModelTests.
    @ObservationIgnored var deleteModelFromServer: (String, URL) async throws -> Void = {
        try await OllamaAdapter.deleteModel($0, baseURL: $1)
    }

    // MARK: Form fields

    var name = ""
    /// The last label `autofillLabel` generated. Used to distinguish an
    /// auto-generated label (safe to refresh when the model changes) from one the
    /// user typed (never overwrite).
    var autoLabel = ""
    var scheme: EndpointScheme = .https {
        // The edit form's chip sets it directly: another scheme is another server.
        didSet { if scheme != oldValue { addressChanged() } }
    }
    var endpointHost = ""
    var model = ""
    var apiKey = "" {
        // Typing is the fix, so the inline error goes the moment it starts.
        didSet {
            guard apiKey != oldValue else { return }
            if !apiKey.trimmingCharacters(in: .whitespaces).isEmpty { keyFieldError = nil }
            keyRejected = false
            keyUnchecked = false
            fillAnthropicAddressForKey()
        }
    }

    /// An Anthropic key in the custom server form while the address is empty brings Anthropic's address.
    private func fillAnthropicAddressForKey() {
        guard layout == .custom, endpointHost.trimmingCharacters(in: .whitespaces).isEmpty,
              KeyPrefix.guess(apiKey) == .server(.anthropic) else { return }
        fullAddress = Provider.anthropic.endpoint
        addressEditFinished()
    }
    /// A saved key the form filled in, and the one server it is saved for. The user didn't type it, and the computer form
    /// keeps it under "advanced", closed: an address edited to another server must never be asked with it.
    @ObservationIgnored private var broughtKey: (key: String, server: String)?
    /// The edited setup's own key while its address names a server it may not go to: back in the field when the address is back, and
    /// nothing is saved without a key until then.
    @ObservationIgnored private var keyLeftBehind: (key: String, server: String)?
    /// The key the form opened with. Only a user's hand empties it out of the field: that removes it.
    @ObservationIgnored private var loadedKey = ""
    /// Inline validation under the key field, set by a save attempt on a new
    /// cloud setup with the key blank. Cleared by typing.
    var keyFieldError: String?
    /// Bumped with `keyFieldError` so the view moves focus into the key field.
    var keyFocusRequest = 0
    var apiKeyCopied = false

    // Preset + hidden fields round-tripped through save/edit.
    var selectedPresetName = ""
    var authHeaderName = ""
    /// The custom server's API as picked under "advanced"; nil is automatic. Saved as `Provider.apiChoice`.
    var apiChoice: ServerAPI.Choice?
    /// What the server's model list said it speaks; nil until a probe of this address found out.
    private(set) var foundWire: Provider.WireFormat?
    var supportsModelBrowsing = false
    var extraParamsList: [(key: String, value: String)] = []
    var maxMessages: Int? = nil
    var hasBuiltInGrounding = false
    var omitSystemPrompt = false
    /// Set when the keychain write fails on save, so the failure is visible
    /// instead of dismissing the screen as though the key were stored.
    var keySaveError = false
    /// Set when a confirmed server-side model delete fails. The confirmation
    /// promised "this frees disk and can't be undone" — swallowing the failure
    /// left a reappearing row with no explanation. Same surfacing as
    /// `keySaveError`.
    var modelDeleteError: String?
    /// The save's check said no to this key. Cleared by editing it.
    private(set) var keyRejected = false
    /// The save's check got no answer about this key: nothing is saved until the user tries again or says to.
    private(set) var keyUnchecked = false
    /// "save without checking": the next save asks nobody.
    @ObservationIgnored var skipsKeyCheck = false
    /// Set when `saveChecked` saved a key whose account has no credit: the screen says so once, then dismisses.
    var keySaveNotice: KeySaveNotice?
    /// The save's key check is out: the save button waits.
    var checkingKeyForSave = false
    /// The save button is its own progress: save → checking → a drawn checkmark, then the screen dismisses.
    enum SaveButton: Equatable { case save, checking, saved }
    var saveButton: SaveButton { savedByCheck ? .saved : checkingKeyForSave ? .checking : .save }
    private(set) var savedByCheck = false
    /// Bumped once per refused save: one shake, one error haptic.
    private(set) var keyRejections = 0
    static let dismissAfterSaved = 0.6
    /// "cancel", back, or the sheet pulled down: a check still out must not save behind the user's back. A count,
    /// never a flag: a check belongs to the visit that asked it, and a form still on screen can save again.
    @ObservationIgnored private(set) var leaves = 0
    func abandon() { leaves += 1 }
    // MARK: Connection state (verify-first)

    var conn: ConnState = .idle
    /// Whether the latest probe was a tap (felt) or the form's own probe while typing settled (silent).
    private(set) var lastProbeWasAsked = false
    /// "what's running on it?" ( 2a). Ollama first: the common case, and its trap is said up front.
    var engine: ComputerEngine = .ollama
    var fetchedModels: [KnownModel] = []
    /// The where sheet's "show only" filters, carried into this form's model rows and browser (§4e).
    var browseFilters: ModelBrowserQuery.Filter = []
    /// Where a saved setup's list is recorded. Injected so a test can watch it.
    var catalogStore: LiveCatalogStore = .shared
    var showModelBrowser = false
    var showDeleteConfirm = false
    /// Set by `probe()`: enables native capability listing and the server-side "download a model" affordance.
    var localKind: LocalServerKind = .unknown
    /// Ollama-only affordances: the server-side pull button and swipe-to-delete.
    var isOllama: Bool { localKind == .ollama }
    var showDownloadSheet = false
    /// Ollama model queued for a confirmed server-side delete (swipe → confirm).
    var pendingDelete: KnownModel?
    /// Ollama models currently loaded in the server's memory (warm). From /api/ps.
    var loadedModelIDs: Set<String> = []
    /// The model id loaded in `.edit` mode, so `save()` can preserve the stored
    /// `modelCapabilities` when the model is unchanged and not re-fetched.
    var loadedModel = ""

    /// Whether the endpoint requires an api key. Only the *definitive* signal is
    /// trusted: a 401 from `/models` means a key is required. We do NOT infer
    /// "keyless" from a 200 — `/models` is often public even when `/chat` is gated.
    enum AuthRequirement { case unknown, needed }
    var authRequirement: AuthRequirement = .unknown

    /// A probe cannot succeed: this endpoint has already answered 401, and the
    /// key field is empty. Greys out the controls that would run one.
    ///
    /// LEARNED, not hardcoded. The silent automatic probe is what discovers
    /// `.needed` — no table of which vendors gate their model list, which would
    /// be wrong the first time one changes. Measured today: near.ai's
    /// /v1/models answers 200 unauthenticated while x.ai's and fireworks' both
    /// 401, so near.ai never reaches `.needed` and its buttons stay live, which
    /// is correct — its catalogue really is fetchable without a key.
    var probeBlockedOnMissingKey: Bool {
        guard apiKey.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        // Either LEARNED from a 401 this session, or KNOWN from the measured
        // table. The table exists so the very first probe is skipped too —
        // learning alone still costs one visible request per sheet, which is
        // the failure mode actually observed.
        if authRequirement == .needed { return true }
        guard let host = fullEndpointURL?.host()?.lowercased() else { return false }
        return Provider.modelListRequiresKeyHosts.contains(host)
    }

    /// A probe has run to completion at least once for this endpoint.
    ///
    /// Gates the manual model field. That field is a fallback for endpoints that
    /// serve no list — but shown before anything has been ASKED, it is an empty
    /// row inviting you to type a model id you have no way to know yet, on a
    /// screen where you have not finished entering the address. It only makes
    /// sense as an answer to "we looked, and there is nothing to pick from".
    var hasProbed = false

    // MARK: Computed

    var editingProvider: Provider? {
        if case .edit(let p) = mode { return p } else { return nil }
    }
    var editingProviderID: UUID? { editingProvider?.id }
    var isEditing: Bool { editingProviderID != nil }

    var fullEndpoint: String {
        let trimmed = endpointHost.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        return "\(scheme.prefix)\(impliedOrPathPort.map { ComputerEngine.adding(port: $0, to: trimmed) } ?? trimmed)"
    }
    /// The engine's port for a computer typed without one. Plain http only: an https address is a proxy's, on its own.
    private var impliedOrPathPort: Int? {
        guard layout == .computer, scheme == .http, let port = engine.port,
              ComputerEngine.port(in: endpointHost) == nil,
              endpointHost.trimmingCharacters(in: .whitespaces) != savedPortlessAddress else { return nil }
        return port
    }
    /// A saved address picked from the suggestions that has no port: it is asked and saved exactly as it was saved
    /// (port 80), so it stays the one setup it already is. Edited to anything else, the engine's port applies again.
    @ObservationIgnored private var savedPortlessAddress: String?
    /// That port, for the field to show in grey behind what is typed; nil while nothing is typed, or once a path is
    /// (there is no "behind" then: `connect` writes the port into the address).
    var impliedPort: Int? {
        let typed = endpointHost.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty || typed.contains("/") ? nil : impliedOrPathPort
    }
    /// "https://host/path" as one field, for a known provider's address.
    var fullAddress: String {
        get { fullEndpoint }
        set {
            var host = newValue
            if newValue.hasPrefix("https://") { scheme = .https; host = String(newValue.dropFirst(8)) }
            else if newValue.hasPrefix("http://") { scheme = .http; host = String(newValue.dropFirst(7)) }
            else if newValue.hasPrefix("http") { return }   // mid-edit of the scheme itself: the address stands
            endpointHost = host
            endpointEdited(host)
        }
    }
    var fullEndpointURL: URL? {
        fullEndpoint.isEmpty ? nil : URL(string: fullEndpoint)
    }
    /// Base URL for probing — the entered endpoint minus a trailing
    /// "/chat/completions" if the user pasted a full completions URL, plus
    /// "/v1" if they gave only a host and port.
    ///
    /// THE BARE HOST:PORT CASE IS THE COMMON ONE and it used to fail silently.
    /// A user entered `https://my-mac.tailnet-name.ts.net:11434` — the address you
    /// would naturally copy for an Ollama box — and the form sat on "waiting for
    /// the endpoint to answer". Measured against that host:
    ///
    ///     :11434/api/tags   200
    ///     :11434/v1/models  200
    ///     :11434/models     404   ← what the probe was asking for
    ///
    /// The server was answering perfectly; the app was asking one path up.
    /// OpenAI-compatible servers put the API under /v1, so an entered URL with
    /// no path at all is missing it rather than declaring a different one.
    ///
    /// Only when the path is EMPTY. A user who typed a path meant it — including
    /// the reverse proxies that mount the API somewhere else entirely — and
    /// second-guessing that would break the case this is trying to help.
    var probeBaseURL: URL? {
        normalisedBase.flatMap(URL.init(string:))
    }

    /// The entered address reduced to an OpenAI-compatible BASE — no
    /// "/chat/completions", no trailing slash, and "/v1" supplied when the user
    /// gave only a host and port.
    ///
    /// Shared by the probe and by `save()`, and that sharing is the point. The
    /// first version of this normalised only the probe, so the model list loaded
    /// and then inference 404'd — the app found the models at
    /// `:11434/v1/models` and posted the message to `:11434/chat/completions`,
    /// which does not exist. Two places deriving a URL from one field is how a
    /// screen ends up disagreeing with itself.
    var normalisedBase: String? {
        guard var s = fullEndpointURL?.absoluteString else { return nil }
        if s.hasSuffix("/chat/completions") { s = String(s.dropLast("/chat/completions".count)) }
        while s.hasSuffix("/") { s = String(s.dropLast()) }
        // A Messages endpoint's base is its /v1: the probe lists /v1/models, and `savedEndpoint` puts the path back.
        if Provider.messagesPath(s) { s = String(s.dropLast("/messages".count)) }
        // Only when the path is EMPTY. A typed path is a decision — reverse
        // proxies mount the API anywhere — and second-guessing it would break
        // the case this exists to help.
        // Nor for a provider whose own address has no path (deepseek): an edit would move its key and requests.
        if let u = URL(string: s), u.path.isEmpty, !KeyServer.isOwnAddress(s) { s += "/v1" }
        return s
    }

    /// What `save()` stores: the base plus the wire's own path. The path is the only record of the Messages format
    /// (`Provider.wireFormat`), so a typed `/v1/messages`, or Anthropic's host, never saves as `/chat/completions`.
    var savedEndpoint: String {
        guard let base = normalisedBase else { return fullEndpoint }
        return base + (apiWire == .anthropicMessages ? "/messages" : "/chat/completions")
    }

    /// The one answer the probe, the save check, the save and the send use (`ServerAPI.resolve`).
    var apiWire: Provider.WireFormat {
        ServerAPI.resolve(choice: apiChoice, endpoint: fullEndpointURL?.absoluteString ?? "", listShape: foundWire)
    }

    /// The "api" row: a custom server's only. near.ai and the listed providers keep their own API; a computer
    /// (`.computer`) speaks chat completions.
    var showsAPIChoice: Bool {
        guard layout == .custom || layout == .edit, matchedCloudPreset == nil, !isSelfHosted else { return false }
        return !Provider.isNearAIHost(fullEndpointURL?.host)
    }

    /// What "automatic" found, for the row's caption; nil before anything is known.
    var apiFound: ServerAPI.Choice? {
        let wire = ServerAPI.fromAddress(fullEndpointURL?.absoluteString ?? "") ?? foundWire
        return wire.map { $0 == .anthropicMessages ? .messages : .chatCompletions }
    }

    /// A new pick asks the server again, the new way.
    func pickAPI(_ choice: ServerAPI.Choice?) {
        guard choice != apiChoice else { return }
        apiChoice = choice
        foundWire = nil
        authHeaderName = ""
        let wasConnected = conn == .connected
        conn = .idle
        hasProbed = false
        if wasConnected { Task { await probe(userInitiated: true) } }
    }

    /// The probe asks a custom cloud server which API it speaks; a listed provider, a computer, or Anthropic's own
    /// host (its adapter lists it) is never asked that way.
    private var detectsAPI: Bool {
        showsAPIChoice && EndpointModelCatalog.Source.resolve(host: fullEndpointURL?.host) == .generic
    }
    /// A typed key is also asked about at the send address: a custom server or a home one may list its models to anyone.
    private var asksSendAddress: Bool { detectsAPI || isSelfHosted }
    /// Self-hosted detection on the *current* input (LAN / Tailscale / .local).
    var isSelfHosted: Bool {
        guard let host = fullEndpointURL?.host?.lowercased() else { return false }
        return Provider.isPrivateHost(host)
    }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !endpointHost.trimmingCharacters(in: .whitespaces).isEmpty &&
        fullEndpointURL != nil &&
        (!model.trimmingCharacters(in: .whitespaces).isEmpty || resolvesModelOnSave || hadNoModel)
    }
    /// A setup saved without a model: its key and address can still be changed. The first send asks for the model.
    private var hadNoModel: Bool { layout == .edit && loadedModel.trimmingCharacters(in: .whitespaces).isEmpty }
    /// A known provider with no shipped default (anthropic): its rule picks one from the list its key opens.
    private var resolvesModelOnSave: Bool { layout == .key && (browsablePreset ?? matchedRecognised)?.defaultModelRule != nil }

    /// Save is grey while the form's one question has no answer: a key, or a server with a model.
    var canSave: Bool { isValid && !(layout == .key && missingRequiredKey) }

    /// A setup that claims `requiresAPIKey` cannot be saved without one — new
    /// OR edited. A cloud preset fills name, endpoint and model, so save went
    /// through with the key field blank and the first message went out with no
    /// auth header; clearing the field on an existing setup recreated the same
    /// state from Settings. Save stays ENABLED — a disabled button explains
    /// nothing — and `save()` refuses with an inline error on the field.
    /// Revoking a key is "delete this setup", on the same screen.
    var missingRequiredKey: Bool {
        apiKey.trimmingCharacters(in: .whitespaces).isEmpty && (requiresAPIKey || keyLeftBehind != nil)
    }

    /// The preset whose endpoint matches what's currently entered, if any.
    var browsablePreset: Provider? {
        Provider.presets.first { $0.endpoint == scheme.prefix + endpointHost }
    }

    struct EndpointSuggestion: Identifiable {
        var id: String { hostPath }
        let scheme: EndpointScheme
        let hostPath: String
    }
    /// Saved endpoints whose host+path contains the typed text, so typing "ring"
    /// surfaces "my-mac…ts.net/v1". Excludes an exact match. Never for a setup being edited:
    /// every address there is another setup's, and saving on it writes that setup's key over.
    var endpointSuggestions: [EndpointSuggestion] {
        let typed = endpointHost.trimmingCharacters(in: .whitespaces).lowercased()
        guard !isEditing, !typed.isEmpty else { return [] }
        var seen = Set<String>()
        return (providerStore?.providers ?? []).compactMap { p -> EndpointSuggestion? in
            let (s, hp) = AddEditProviderView.splitEndpoint(p.endpoint)
            let key = hp.lowercased()
            guard key.contains(typed), key != typed, seen.insert(key).inserted else { return nil }
            return EndpointSuggestion(scheme: s, hostPath: hp)
        }.prefix(4).map { $0 }
    }

    /// Matching cloud preset for the current endpoint / selected tile, if any.
    /// A listed preset or Anthropic's address, for the rules that follow a known server (its default model).
    private var matchedRecognised: Provider? {
        Provider.recognised.first { Provider.presetMatchKey($0.endpoint) == Provider.presetMatchKey(savedEndpoint) }
    }

    var matchedCloudPreset: Provider? {
        Provider.presets.first { Provider.presetMatchKey($0.endpoint) == Provider.presetMatchKey(fullEndpoint) }
            ?? Provider.presets.first { $0.name == selectedPresetName }
    }

    /// Console / keys URL for a matching cloud preset. nil for custom / self-hosted.
    var providerConsoleURL: URL? {
        guard let signup = matchedCloudPreset?.signupURL else { return nil }
        return URL(string: signup)
    }

    /// Short vendor name for console CTAs ("near.ai"), not a free-form user label.
    var consoleDisplayName: String {
        matchedCloudPreset?.name
            ?? (name.isEmpty ? "provider" : name)
    }

    /// Whether the SAVED provider should claim it needs a key.
    ///
    /// This used to be hardcoded `true` at the save site, which was wrong for
    /// every keyless self-hosted box and not merely cosmetic: `machineIdentity`
    /// is nil whenever `requiresAPIKey` is true, so a Tailscale-served Ollama
    /// added twice could never be recognised as one machine, and the Where sheet
    /// rendered the whole server twice with identical rows.
    ///
    /// Same predicate the key field is shown by — a key is entered, the probe
    /// proved auth is required, or it is a cloud endpoint. The endpoint's
    /// validity is already guaranteed by `isValid` at the save site.
    var requiresAPIKey: Bool {
        if !apiKey.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        if authRequirement == .needed { return true }
        // A custom server's key is optional: only its own 401 says it needs one.
        if layout == .custom || layout == .computer { return false }
        return !isSelfHosted
    }

    /// Show the api-key field only when it's plausibly needed: a key is already
    /// entered, the probe proved auth is required, or it's a cloud endpoint we
    /// haven't probed yet. Hidden for self-hosted-until-proven and for
    /// confirmed-keyless endpoints.
    var showKeyField: Bool {
        // Show only when: a key is entered, the probe proved auth is required, or
        // it's a valid CLOUD endpoint. Empty & self-hosted → hidden, so no
        // SecureField sits in the view triggering iOS's password affordance, and
        // a 401 still reveals it. We never hide on a 200 (public /models ≠ keyless).
        if !apiKey.isEmpty || authRequirement == .needed || keyLeftBehind != nil { return true }
        return fullEndpointURL != nil && !isSelfHosted
    }

    /// The one host the key goes to, "" until the address names one.
    var keyDestinationHost: String { fullEndpointURL?.host?.lowercased() ?? "" }

    /// Where the key is kept and the one host it goes to. While a new key is refused or unchecked nothing is stored.
    var keyFooter: String {
        guard keyRejected || keyUnchecked, keyDiffersFromStored else { return KeyTrustLine.text(host: keyDestinationHost) }
        return SetupCopy.nothingSaved(host: keyDestinationHost)
    }

    /// The words for who the key belongs to: the provider, else the server's host.
    var providerName: String {
        if let preset = matchedCloudPreset { return preset.name.lowercased() }
        if layout == .computer { return "this computer" }
        return keyDestinationHost.isEmpty ? "this server" : keyDestinationHost
    }

    /// The model list's title: the provider this form is for, before it is saved. nil while there is no address.
    var modelListTitle: String? {
        guard fullEndpointURL?.host != nil else { return nil }
        return ModelListTitle.name(for: Provider(name: name, endpoint: savedEndpoint, model: ""))
    }

    var rejectedTips: [String] {
        matchedCloudPreset == nil ? [SetupCopy.rejectedTipAnyServer] : SetupCopy.rejectedTips(providerName)
    }

    /// Where no free check can prove a key, the form says so before the save.
    var notCheckedLine: String? {
        guard SaveKeyProbe.hasNoFreeCheck(endpoint: fullEndpoint) else { return nil }
        return matchedCloudPreset?.id == Provider.nvidia.id ? SetupCopy.nvidiaNotChecked : SetupCopy.braveNotChecked
    }

    /// The model id this endpoint is pinned to, when it exposes no model list at
    /// all (Brave Answers: one answers endpoint, `.fixed` rule, no `/models`).
    /// Such a provider gets a connection check instead of a model section —
    /// there is nothing to pick, fetch, or refresh.
    var fixedModelID: String? {
        guard let preset = Provider.presets.first(where: { Provider.presetMatchKey($0.endpoint) == Provider.presetMatchKey(fullEndpoint) }),
              case .fixed(let id) = preset.defaultModelRule ?? .first else { return nil }
        return id
    }

    /// Inline model list. For a cloud provider with a default RULE (near.ai) show only
    /// the rule-chosen default — the rest live behind "all N models". Otherwise show
    /// the first few (installed ollama models, etc.).
    var recommendedModels: [KnownModel] {
        if !browseFilters.isEmpty {
            let tiered = browsablePreset?.id == Provider.nearAI.id
            let matching = fetchedModels.filter {
                ModelBrowserListing.satisfies($0, filters: browseFilters,
                                              tier: { tiered ? NearAIModelCatalog.confidentiality(forID: $0.id) : nil })
            }
            if browsablePreset?.defaultModelRule != nil, let chosen = matching.first(where: { $0.id == model }) {
                return [chosen]
            }
            return Array(matching.prefix(3))
        }
        if browsablePreset?.defaultModelRule != nil {
            // Only the resolved default — no fallback, so a not-yet-resolved preset id
            // doesn't flash a different model before the rule sets it.
            return fetchedModels.first { $0.id == model }.map { [$0] } ?? []
        }
        return Array(fetchedModels.prefix(3))
    }

    /// The model this provider's rule would pick from the live catalogue — the
    /// actual recommendation, as opposed to `recommendedModels`, which is the
    /// currently-selected row. Nil for providers with no rule (ollama et al).
    var recommendedModelID: String? {
        guard let rule = browsablePreset?.defaultModelRule else { return nil }
        return rule.resolve(from: fetchedModels)
    }

    /// near.ai rows carry the confidentiality tier badge by the browser's rule: never over /v1/messages.
    var showsInlineTiers: Bool {
        guard let endpoint = fullEndpointURL?.absoluteString else { return false }
        return WhereProviderPresentation.showsConfidentialityTags(for: Provider(name: "", endpoint: endpoint, model: ""))
    }

    // MARK: - Connect a computer ( 2a, 2c)

    /// A port typed for one engine gives way to the next one's; a port of the user's own stays.
    func pickEngine(_ picked: ComputerEngine) {
        engine = picked
        if let typed = ComputerEngine.port(in: endpointHost), let port = picked.port, typed != port,
           ComputerEngine.allCases.contains(where: { $0.port == typed }) {
            endpointHost = ComputerEngine.adding(port: nil, to: endpointHost)
        }
        addressChanged()
        autofillPlaceLabel()
    }

    func pickScheme(_ picked: EndpointScheme) {
        scheme = picked
        addressChanged()
    }

    var endpointPlaceholder: String {
        layout == .computer ? ComputerSetupCopy.hostPlaceholder(port: engine.port ?? 8000) : SetupCopy.customPlaceholder
    }

    var addressIsInvalid: Bool {
        !endpointHost.trimmingCharacters(in: .whitespaces).isEmpty && fullEndpointURL?.host == nil
    }
    var canConnect: Bool { !endpointHost.trimmingCharacters(in: .whitespaces).isEmpty && !addressIsInvalid }

    /// "connect": the one request the computer and custom forms make before saving, only on a tap or Return.
    func connect() async {
        guard canConnect, conn != .testing else { return }
        // A path hides the grey port, so it is written where it can be read.
        if layout == .computer, endpointHost.contains("/"), let port = impliedOrPathPort {
            endpointHost = ComputerEngine.adding(port: port, to: endpointHost.trimmingCharacters(in: .whitespaces))
            await Task.yield()   // the field's own onChange lands before the ask, not on top of its answer
        }
        onDismissEndpointFocus?()
        await probe(userInitiated: true)
    }

    /// The computer or server answered 401 to no key.
    var computerNeedsKey: Bool { authRequirement == .needed }

    /// Why the address didn't connect, when something did answer.
    var connectionFailure: String? {
        guard case .failed(let kind) = conn, nothingAnswered == nil else { return nil }
        if kind == .unauthorized {
            // A refused key is said under the key.
            return apiKey.trimmingCharacters(in: .whitespaces).isEmpty ? SetupCopy.needsKey : nil
        }
        return failureMessage(kind)
    }

    /// What the address row, the connect row and their line draw: never "connected" over a key nobody could check. The
    /// model list keeps reading `conn`, so it stays while the user decides.
    var shownConn: ConnState { conn == .connected && keyUnchecked ? .idle : conn }

    /// "connected to ollama.", and what is missing when it has no models.
    var connectedLine: String? {
        guard shownConn == .connected else { return nil }
        let line = SetupCopy.connected(localKind)
        return fetchedModels.isEmpty ? "\(line) \(SetupCopy.noModelsYet)" : line
    }

    /// A server that answers but lists nothing: the one case where the model's name is typed.
    var typesModelName: Bool {
        guard layout != .edit, fetchedModels.isEmpty, case .failed(let kind) = conn else { return false }
        return kind == .noModelsEndpoint || kind == .badResponse
    }

    /// What to check when nothing answered at a computer's address; other failures keep their line.
    var nothingAnswered: NothingAnswered? {
        guard layout == .computer || isSelfHosted,
              case .failed(let kind) = conn, kind == .nothingListening || kind == .offline else { return nil }
        let address = fullEndpointURL.flatMap { url in url.host.map { h in url.port.map { "\(h):\($0)" } ?? h } }
        return ComputerSetupCopy.nothingAnswered(at: address ?? endpointHost, engine: engine)
    }

    // MARK: - A server that answers with no models ( 3a)

    /// The pull-onto-the-computer row: ollama only (/api/pull), and only where the model section shows.
    var offersServerDownload: Bool { scope == .full && conn == .connected && isOllama }

    /// Said under the model section while save is grey for want of a model.
    var whySaveIsGrey: String? {
        guard scope == .full, conn == .connected, !hadNoModel, fetchedModels.isEmpty,
              model.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return SetupCopy.saveNeedsModel
    }

    /// VoiceOver, on "save" while the server lists several models and none is picked.
    var saveHint: String? {
        guard scope == .full, conn == .connected, !hadNoModel, !fetchedModels.isEmpty,
              model.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return KeyAddCopy.chooseModelFirst([name])
    }

    // MARK: - The starting model (a known provider)

    var startingModelName: String {
        let id = model.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return SetupCopy.newestModel }
        if let known = fetchedModels.first(where: { $0.id == id }) { return known.displayName.lowercased() }
        // The saved list's name before any answer: the row must not change its words while it is read.
        if let saved = catalogStore.allModels(forEndpoint: savedEndpoint).first(where: { $0.id.lowercased() == id.lowercased() }) {
            return saved.displayName.lowercased()
        }
        return WhereProviderPresentation.modelLabel(for: Provider(name: name, endpoint: savedEndpoint, model: id)).lowercased()
    }

    /// Why the model list didn't open. A refused key is said under the key, not here.
    var modelListFailure: String? {
        guard layout == .key, !keyRejected, case .failed(let kind) = conn, kind != .unauthorized else { return nil }
        return failureMessage(kind)
    }

    /// The row's tap: the browser, asking for the list first if it isn't here.
    func openModelBrowser() async {
        if fetchedModels.isEmpty {
            await probe(userInitiated: true)
            if keyRejected { rejectKey() }
        }
        if !fetchedModels.isEmpty { showModelBrowser = true }
    }

    // MARK: - The form's own probe

    /// What the form's own probe waits on: the address, and whether it is still being typed.
    struct SettledAddress: Equatable {
        let endpoint: String
        let typing: Bool
    }
    var settledAddress: SettledAddress { SettledAddress(endpoint: fullEndpoint, typing: addressTyping) }
    /// The address was changed in its field and the edit is not finished (return, or leaving the field).
    private(set) var addressTyping = false
    @ObservationIgnored private var settledEndpoint = ""

    /// Return, or the keyboard leaving the address field.
    func addressEditFinished() {
        settledEndpoint = fullEndpoint
        addressTyping = false
    }

    /// The probe nobody tapped for, run by the view once the address has been still for a moment: a provider's key form
    /// and a saved setup's form only (a computer or a custom server is asked on "connect").
    func probeWhenSettled() async {
        guard layout == .key || layout == .edit else { return }
        // No key goes out while an address is being typed: a half-typed name is some other server's.
        guard !addressTyping else { return }
        guard probeBaseURL != nil, endpointHost.contains("/") else { return }
        // Not asked when the answer is known: no key, and this address answers 401 without one.
        guard !probeBlockedOnMissingKey else { return }
        await probe()
    }

    // MARK: - Copy

    func failureMessage(_ kind: EndpointModelCatalog.FailureKind) -> String {
        EndpointProbe.failureMessage(kind)
    }

    // MARK: - Actions

    /// Unused `KnownModel` is load-bearing: callers used to pass the model so the
    /// label could include it. `PlaceLabel` never reads it.
    func autofillLabel(from _: KnownModel) { autofillPlaceLabel() }

    func autofillPlaceLabel() {
        guard let next = PlaceLabel.proposed(
            currentName: name,
            lastAuto: autoLabel,
            presetName: layout == .computer ? computerLabel : selectedPresetName,
            host: fullEndpointURL?.host
        ) else { return }
        name = next
        autoLabel = next
    }

    /// "ollama", until a second one needs its host to tell them apart.
    private var computerLabel: String {
        let label = localKind == .lmStudio ? ComputerEngine.lmStudio.label
            : localKind == .ollama ? ComputerEngine.ollama.label : engine == .other ? "" : engine.label
        let taken = (providerStore?.providers ?? []).contains { $0.name.lowercased() == label }
        return taken && fullEndpointURL?.host != nil ? "" : label
    }

    func probe(select preferred: String? = nil, userInitiated: Bool = false) async {
        // A tap or return finishes the address. Nothing else asks one that is still being typed (a download ending
        // on that computer, a delete): the key in the field would go with it.
        if userInitiated { addressEditFinished() } else if addressTyping { return }
        guard let base = probeBaseURL else { return }
        // Nor does text that is no key for this address. The form's own probe changes nothing in the field, and says nothing.
        // A saved key on its way to another machine of the user's waits for the save tap: this address is asked with none.
        let waits = keyFollows && !checkingKeyForSave
        if userInitiated { guard settleKey() else { return } }
        else if !keyIsTheSavedOne, !keyFollows, !apiKey.isEmpty, KeyEntry.take(apiKey, for: keyPlace) != .key(apiKey) { return }
        lastProbeWasAsked = userInitiated
        let endpoint = fullEndpoint, askedKey = apiKey, askedChoice = apiChoice
        let preset = Provider.presets.first(where: { Provider.presetMatchKey($0.endpoint) == Provider.presetMatchKey(fullEndpoint) })
        let request = EndpointProbe.Request(
            baseURL: base,
            host: fullEndpointURL?.host,
            apiKey: waits ? "" : apiKey,
            authHeaderName: authHeaderName.isEmpty ? nil : authHeaderName,
            isSelfHosted: isSelfHosted,
            stickyKind: localKind,
            currentModel: model,
            preferredModel: preferred,
            userInitiated: userInitiated,
            existingModels: fetchedModels,
            defaultModelRule: preset?.defaultModelRule ?? matchedRecognised?.defaultModelRule,
            currentIsThePresets: layout == .key && fetchedModels.isEmpty && preset != nil && model == preset?.model,
            guessesFirst: layout == .computer || (layout == .edit && isSelfHosted),
            keyValidationEndpoint: preset?.keyValidationEndpoint,
            detectsAPI: detectsAPI,
            knownWire: apiChoice?.wire ?? ServerAPI.fromAddress(fullEndpointURL?.absoluteString ?? "")
        )
        if EndpointProbe.needsNetwork(request) {
            onAnimatedChange { self.conn = .testing }
        }
        let result = await EndpointProbe.run(request, catalog: probeCatalog)
        // The endpoint is the run token: an answer from a server the field no longer names writes nothing.
        guard fullEndpoint == endpoint else { return }
        // Nor does an answer about a key the field no longer holds, or asked before another API was picked:
        // "connected" would stand under a key or an API nobody asked with.
        guard apiKey == askedKey, apiChoice == askedChoice else {
            if conn == .testing { conn = .idle }
            return
        }
        hasProbed = true
        onAnimatedChange {
            self.applyProbe(result, askedKey: waits ? "" : askedKey)
            // It wants a key, and the one in the field was not shown to it: no verdict yet.
            if waits, result.outcome == .failed(.unauthorized) { self.conn = .idle }
        }
    }

    private func applyProbe(_ result: EndpointProbe.Result, askedKey: String) {
        if let found = result.detected {
            foundWire = found.wire
            authHeaderName = found.authHeaderName ?? ""
        }
        localKind = result.kind
        loadedModelIDs = result.loaded
        fetchedModels = result.models
        model = result.selectedModel
        if result.authNeeded { authRequirement = .needed }
        // The server answered about this key after all: "save without checking" is over.
        if result.outcome == .failed(.unauthorized), apiKey == askedKey,
           !askedKey.trimmingCharacters(in: .whitespaces).isEmpty {
            keyRejected = true
            keyUnchecked = false
        }
        if result.dismissEndpointFocus { onDismissEndpointFocus?() }
        if result.shouldAutofillLabel || typesModelName { autofillPlaceLabel() }
        switch result.outcome {
        case .idle: conn = .idle
        case .connected:
            conn = .connected
            // The server says what it is. Only with a typed port: an implied one would move with the engine.
            if layout == .computer, ComputerEngine.port(in: endpointHost) != nil {
                if localKind == .ollama { engine = .ollama } else if localKind == .lmStudio { engine = .lmStudio }
            }
        case .failed(let kind): conn = .failed(kind)
        }
    }

    /// Every edit of the endpoint field lands here (the connection section's
    /// onChange): peel a pasted scheme into the chip, invalidate everything the
    /// previous endpoint taught us, and drop a preset tile the edit walked away
    /// from.
    func endpointEdited(_ newValue: String) {
        if newValue.hasPrefix("https://") {
            endpointHost = String(newValue.dropFirst("https://".count)); scheme = .https
        } else if newValue.hasPrefix("http://") {
            endpointHost = String(newValue.dropFirst("http://".count)); scheme = .http
        }
        addressChanged()
        // Editing the endpoint away from the selected preset makes the tile
        // a lie ("provider: near.ai" with a different url) — move to custom.
        // apply(preset:) sets a matching endpoint, so it never trips this.
        if !selectedPresetName.isEmpty,
           Provider.presets.first(where: { $0.name == selectedPresetName })?.endpoint != fullEndpoint {
            selectedPresetName = ""
        }
    }

    /// Another address, scheme or port is another server: nothing learned from the last one stands.
    private func addressChanged() {
        leaveBroughtKeyBehind()
        // Not finished until return or the keyboard leaves the field. The address the form opened on is never "typed".
        addressTyping = fullEndpoint != settledEndpoint
        conn = .idle
        authRequirement = .unknown
        hasProbed = false
        localKind = .unknown
        loadedModelIDs = []
        keyRejected = false
        keyUnchecked = false
        // Another address: the API and header found for the last one are forgotten.
        if foundWire != nil { foundWire = nil; authHeaderName = "" }
        guard layout == .computer || layout == .custom else { return }
        fetchedModels = []
        model = ""
    }

    /// Picking a saved endpoint brings its saved key with it — the same endpoint
    /// needs the same credential, and typing it again from a password manager is
    /// the annoyance the suggestion list exists to remove. Never overwrites a key
    /// already typed here.
    func applySuggestion(_ sug: EndpointSuggestion) {
        let saved = sug.scheme.prefix + sug.hostPath
        scheme = sug.scheme
        // Saved with no port means port 80: the engine's port would make it another server, and a written ":80" a
        // second setup beside the saved one.
        let portless = layout == .computer && sug.scheme == .http && ComputerEngine.port(in: sug.hostPath) == nil
        savedPortlessAddress = portless ? sug.hostPath.trimmingCharacters(in: .whitespaces) : nil
        endpointHost = sug.hostPath
        addressChanged()
        if apiKey.trimmingCharacters(in: .whitespaces).isEmpty, let key = providerStore?.credential(forEndpoint: saved) {
            bring(key, savedFor: saved)
        }
    }

    private func bring(_ key: String, savedFor endpoint: String) {
        apiKey = key
        loadedKey = key.trimmingCharacters(in: .whitespaces)
        broughtKey = Self.server(endpoint).map { (key, $0) }
    }

    /// Whether a saved key may stay in the field at this address: at its own server, and, for a saved setup, from one of the user's
    /// own machines to another (a home server that got a new address, 2026-12-27). Never to a public host.
    private func goesAlong(_ saved: (key: String, server: String)) -> Bool {
        Self.server(fullEndpoint) == saved.server
            || (layout == .edit && isSelfHosted && Provider.isPrivateHost(URL(string: saved.server)?.host ?? ""))
    }

    /// The field holds a saved key for another machine of the user's than the one it is stored for. It is sent there on the save
    /// tap and not before.
    private var keyFollows: Bool {
        guard let broughtKey, !apiKey.isEmpty, apiKey == broughtKey.key else { return false }
        return Self.server(fullEndpoint) != broughtKey.server && goesAlong(broughtKey)
    }

    /// The user emptied the field of the key this form opened with ("remove key", or by hand).
    private var keyWasRemoved: Bool {
        !loadedKey.isEmpty && keyLeftBehind == nil && apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Another scheme, host or port: the key the form filled in stays behind, unless it goes along. One the user typed, or typed
    /// over it, is theirs to send where they type.
    private func leaveBroughtKeyBehind() {
        if let left = keyLeftBehind, apiKey.isEmpty, goesAlong(left) {
            keyLeftBehind = nil
            broughtKey = left
            apiKey = left.key
            return
        }
        guard let brought = broughtKey else { return }
        if apiKey == brought.key {
            guard !goesAlong(brought) else { return }
            if layout == .edit, !brought.key.isEmpty { keyLeftBehind = brought } else { loadedKey = "" }
            apiKey = ""
        }
        broughtKey = nil
    }

    /// "scheme://host:port", the port always said.
    private static func server(_ endpoint: String) -> String? {
        guard let url = URL(string: endpoint), let scheme = url.scheme, let host = url.host?.lowercased() else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "http" ? 80 : 443))"
    }

    /// The text the system's paste button brought.
    func paste(_ clipboard: String?) {
        switch KeyEntry.take(clipboard ?? "", for: keyPlace) {
        case .empty: return
        case .key(let key):
            apiKey = key
            keyFieldError = nil
        case .refused(let why): refuse(why)
        }
    }

    /// Whose key the field takes: by the address, so an edited one asks again at save.
    private var keyPlace: KeyEntry.Place {
        .at(fullEndpoint)
    }

    /// Never fills, saves or sends what is no key for this address.
    private func refuse(_ why: KeyEntry.Refusal) {
        keyFieldError = KeyAddCopy.refused(why, for: keyPlace)
        keyRejections += 1
    }

    /// Before the field's text is saved or sent anywhere: only this provider's key stays in it. False: there is none in it, and
    /// the row says why. A key already saved for this server is not judged again.
    private func settleKey() -> Bool {
        guard !keyIsTheSavedOne, !keyFollows else { return true }
        switch KeyEntry.take(apiKey, for: keyPlace) {
        case .empty: return true
        case .key(let key):
            if apiKey != key { apiKey = key }
            keyFieldError = nil
            return true
        case .refused(let why):
            refuse(why)
            return false
        }
    }

    private var keyIsTheSavedOne: Bool {
        if let broughtKey, apiKey == broughtKey.key, Self.server(fullEndpoint) == broughtKey.server { return true }
        return editingProvider != nil && !apiKey.isEmpty && !keyDiffersFromStored
    }

    func copyKey() {
        // Credential copy — local-only, self-expiring. See `Clipboard.copySensitive`.
        Clipboard.copySensitive(apiKey)
        apiKeyCopied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); self.apiKeyCopied = false }
    }

    /// True when the provider was removed and the screen should dismiss.
    func deleteProvider() -> Bool {
        guard case .edit(let provider) = mode, let providerStore else { return false }
        providerStore.removeProvider(provider)
        return true
    }

    /// Server-side delete of an Ollama model (from a confirmed swipe). Clears the
    /// selection if the deleted model was selected, then re-probes to refresh the
    /// list.
    ///
    /// The confirmation said "this frees disk and can't be undone" — so a FAILED
    /// delete must say so too, through the same alert mechanism as a keychain
    /// failure on save, not `try?` its way to a silently reappearing row. The
    /// selection is kept (the model is still on the server) and the re-probe
    /// still runs so the UI reflects the true state.
    func performDelete(_ m: KnownModel) async {
        pendingDelete = nil
        guard let base = probeBaseURL else { return }
        do {
            try await deleteModelFromServer(m.id, base)
        } catch {
            modelDeleteError = "“\(m.displayName)” is still on the server — \(error.localizedDescription)"
            await probe()
            return
        }
        if model == m.id { model = "" }
        onPlayHaptic?()
        await probe()
    }

    // MARK: - Preset / load / save (soft-gate)

    func apply(preset: Provider) {
        name = preset.name.lowercased()
        autoLabel = name   // treat the preset name as auto-generated so model selection can refresh it
        let (s, h) = AddEditProviderView.splitEndpoint(preset.endpoint)
        scheme = s; endpointHost = h
        model = preset.model
        authHeaderName = preset.authHeaderName ?? ""
        supportsModelBrowsing = preset.supportsModelBrowsing
        extraParamsList = preset.extraParams.map { ($0.key, $0.value) }.sorted { $0.key < $1.key }
        // Key, in order of authority: the key already saved for a provider on this endpoint → the
        // one onboarding stored under the preset's own id. Endpoint-matching is
        // what makes a key added from Settings show up again: `save()` stores it
        // under a fresh provider UUID, not the preset's.
        bring(providerStore?.credential(forEndpoint: preset.endpoint)
              ?? providerStore?.credential(for: preset)
              ?? "", savedFor: preset.endpoint)
        maxMessages = preset.maxMessages
        hasBuiltInGrounding = preset.hasBuiltInGrounding
        omitSystemPrompt = preset.omitSystemPrompt
        conn = .idle; fetchedModels = []
        // Seed the label as "provider model" on load from the curated display name, so
        // it reads right immediately — the live catalogue refreshes it if the name differs.
        if !preset.model.isEmpty {
            let known = WhereProviderPresentation.browseModels(for: preset, apiKey: apiKey)
                .first { $0.id == preset.model }
                ?? KnownModel(id: preset.model,
                              displayName: preset.model.split(separator: "/").last.map(String.init) ?? preset.model,
                              vendor: "", price: "")
            autofillLabel(from: known)
        }
    }

    func loadInitialValues() {
        loadValues()
        addressEditFinished()   // the address the form opens on was not typed here
    }

    private func loadValues() {
        guard case .edit(let provider) = mode else {
            if let initialPreset {
                selectedPresetName = initialPreset.name
                apply(preset: initialPreset)
                if let keyOverride { apiKey = keyOverride }   // the key from "add a key"
                return
            }
            // Custom mode: leave the preset unselected so the endpoint field is
            // the focus, and take the scheme from what this start is FOR — see
            // `CustomStart.defaultScheme`. It was `.http` for both, which is
            // right for a computer and wrong for a cloud key: a hosted endpoint
            // is https, and offering http on a public host suggests a mistake.
            if startsCustom {
                scheme = customStart.defaultScheme
                autofillPlaceLabel()
                if let keyOverride { apiKey = keyOverride }
                return
            }
            return
        }
        name = provider.name
        let (s, h) = AddEditProviderView.splitEndpoint(provider.endpoint)
        scheme = s; endpointHost = h
        model = provider.model
        loadedModel = provider.model
        authHeaderName = provider.authHeaderName ?? ""
        apiChoice = ServerAPI.Choice(stored: provider.apiChoice)
        supportsModelBrowsing = provider.supportsModelBrowsing
        extraParamsList = provider.extraParams.map { ($0.key, $0.value) }.sorted { $0.key < $1.key }
        // BOTH lookups, the way `hasKey` and the places-&-keys row already do it.
        // Keys are stored per provider INSTANCE, so a key saved from a different
        // screen lives under a different id for the same endpoint — and reading only
        // this record's id showed an EMPTY field for a provider that has a key. The
        // row one screen back says "key set", so the two disagreed; worse, saving
        // from that blank field is what revokes the key it failed to display.
        if let keyOverride {
            apiKey = keyOverride
        } else {
            let byID = providerStore?.credential(for: provider) ?? ""
            // As a key a suggestion fills in: it never follows the address to another server (2026-12-27: leaving the field sent it).
            bring(byID.isEmpty ? (providerStore?.credential(forEndpoint: provider.endpoint) ?? "") : byID, savedFor: provider.endpoint)
        }
        maxMessages = provider.maxMessages
        hasBuiltInGrounding = provider.hasBuiltInGrounding
        omitSystemPrompt = provider.omitSystemPrompt
    }

    /// Capabilities to persist for the selected model. A fresh fetch wins; else,
    /// on edit with the model unchanged, preserve what was stored; else unknown
    /// (nil) — never carry the OLD model's caps onto a newly-typed model.
    func capabilitiesToSave(for trimmedModel: String) -> ModelCapabilities? {
        if let fetched = fetchedModels.first(where: { $0.id == trimmedModel }) {
            return fetched.capabilities
        }
        return trimmedModel == loadedModel ? editingProvider?.modelCapabilities : nil
    }

    typealias SaveKeyCheck = SaveKeyProbe.Verdict

    /// `save()` behind one check of the key with this provider (1.1.2): a rejected key is not stored. Offline, a
    /// timeout, a 5xx or a 429 say nothing about the key: nothing is saved, and the form offers "try again" and "save
    /// without checking" (`skipsKeyCheck`). A key or endpoint edited while the check was out saves nothing on the
    /// stale answer.
    func saveChecked() async -> Bool {
        keySaveNotice = nil
        addressEditFinished()   // "save" is the user's word on the address as it stands
        guard settleKey() else { return false }
        // A key this server refused is asked about again, or not saved.
        let refused = keyRejected
        let skips = skipsKeyCheck || SaveKeyProbe.hasNoFreeCheck(endpoint: fullEndpoint)
        skipsKeyCheck = false
        keyUnchecked = false
        keyRejected = false
        if skips {
            guard !refused else { keyRejected = true; return false }
            let saved = save()
            savedByCheck = saved
            return saved
        }
        let asks = isValid && !missingRequiredKey && fixedModelID == nil
        // ollama and lm studio list to anyone: only the send address can say anything about a key there.
        let request = !asks || localKind != .unknown ? nil : probeBaseURL.flatMap {
            SaveKeyProbe.request(host: fullEndpointURL?.host, base: $0, model: model, key: apiKey,
                                 authHeaderName: authHeaderName,
                                 wire: Provider(name: "", endpoint: savedEndpoint, model: "").wireFormat)
        }
        //  3b: an open list takes any key; the server's own send address says whether it takes this one.
        let sendPath = asks && asksSendAddress && keyDiffersFromStored
            ? SaveKeyProbe.sendPathRequest(endpoint: savedEndpoint, key: apiKey, authHeaderName: authHeaderName) : nil
        guard request != nil || sendPath != nil else {
            guard !refused else { keyRejected = true; return false }
            let saved = save()
            savedByCheck = saved
            return saved
        }
        let askedKey = apiKey, askedEndpoint = fullEndpoint, askedChoice = apiChoice, askedVisit = leaves, before = conn
        // The save button's own haptics speak for this check; the connection row's must stay silent.
        lastProbeWasAsked = false
        checkingKeyForSave = true
        // A connected computer or server stays connected: its models must not vanish while the save button waits.
        if layout == .key || layout == .edit { onAnimatedChange { self.conn = .testing } }
        var verdict = SaveKeyCheck.accepted
        if let request { verdict = await SaveKeyProbe.check(request, key: apiKey, http: keyCheckHTTP) }
        checkingKeyForSave = false
        guard apiKey == askedKey, fullEndpoint == askedEndpoint, apiChoice == askedChoice, leaves == askedVisit else {
            if conn == .testing { conn = before }
            return false
        }
        switch verdict {
        case .rejected:
            onAnimatedChange { self.rejectKey() }
            return false
        case .unchecked:
            conn = before
            // A rename with the stored key untouched is not saving a key: offline must not block it.
            if keyDiffersFromStored {
                onAnimatedChange { self.keyUnchecked = true }
                return false
            }
        case .accepted, .noCredit:
            if verdict == .accepted, let sendPath {
                checkingKeyForSave = true
                let said = await SaveKeyProbe.checkSendPath(sendPath, key: apiKey, http: keyCheckHTTP)
                checkingKeyForSave = false
                guard apiKey == askedKey, fullEndpoint == askedEndpoint, apiChoice == askedChoice, leaves == askedVisit else {
                    if conn == .testing { conn = before }
                    return false
                }
                // A key refused before stays refused until the send address says otherwise.
                if said == .rejected || (said == nil && refused) {
                    onAnimatedChange { self.rejectKey() }
                    return false
                }
                if said == .unchecked {
                    conn = before
                    onAnimatedChange { self.keyUnchecked = true }
                    return false
                }
            }
            if model.trimmingCharacters(in: .whitespaces).isEmpty {
                // Still the save's own wait: the button keeps its spinner while the list is fetched.
                checkingKeyForSave = true
                await probe()
                checkingKeyForSave = false
                // The answer was about that key at that address: anything typed since is saved by nobody's yes.
                guard apiKey == askedKey, fullEndpoint == askedEndpoint, apiChoice == askedChoice, leaves == askedVisit else { return false }
            }
            conn = .connected
        }
        guard save() else { return false }
        savedByCheck = true
        if verdict == .noCredit { keySaveNotice = .noCredit }
        return true
    }

    private func rejectKey() {
        keyRejections += 1
        authRequirement = .needed
        conn = .failed(.unauthorized)
        keyRejected = true
    }

    /// A non-empty key that is not the one already stored for the setup being edited, or is stored for another server
    /// than the address now names: saving it there is saving a key, and it is checked like one.
    private var keyDiffersFromStored: Bool {
        let key = apiKey.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return false }
        guard let editingProvider, let providerStore else { return true }
        if Self.server(fullEndpoint) != Self.server(editingProvider.endpoint) { return true }
        let byID = providerStore.credential(for: editingProvider)
        let stored = byID.isEmpty ? (providerStore.credential(forEndpoint: editingProvider.endpoint) ?? "") : byID
        return key != stored
    }

    /// Final wording (the maintainer, 2026-12-16): change only with their go.
    enum KeySaveCopy {
        static let noCreditTitle = "key saved, no credit"
        static let noCredit = "this account is out of credit, so messages will fail until you add credit with the provider."
    }

    /// The one alert a checked save can raise after the key is stored.
    enum KeySaveNotice: Equatable {
        case noCredit

        var title: String { KeySaveCopy.noCreditTitle }
        var message: String { KeySaveCopy.noCredit }
    }

    /// True when everything saved and the screen should dismiss. False keeps the
    /// screen up — the keychain refused the key and `keySaveError` says why.
    func save() -> Bool {
        guard let providerStore, settleKey() else { return false }
        if missingRequiredKey {
            keyFieldError = "enter your \(consoleDisplayName) api key to save this setup."
            keyFocusRequest += 1
            return false
        }
        let id = editingProviderID ?? UUID()
        let key = apiKey.trimmingCharacters(in: .whitespaces), removesKey = keyWasRemoved
        // A key stored here that the field never showed is kept, and the setup keeps sending it.
        let keepsKey = key.isEmpty && !removesKey && !(providerStore.credential(forEndpoint: savedEndpoint) ?? "").isEmpty
        let extraParams = Dictionary(uniqueKeysWithValues: extraParamsList.filter { !$0.key.isEmpty })
        let trimmedModel = model.trimmingCharacters(in: .whitespaces)

        let provider = Provider(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            // The NORMALISED base, not the raw field. Saving what was typed is
            // what made a working "connect a computer" 404 at inference time.
            endpoint: savedEndpoint,
            model: trimmedModel,
            authHeaderName: authHeaderName.trimmingCharacters(in: .whitespaces).isEmpty ? nil : authHeaderName.trimmingCharacters(in: .whitespaces),
            requiresAPIKey: requiresAPIKey || keepsKey,
            supportsModelBrowsing: supportsModelBrowsing,
            extraParams: extraParams,
            maxMessages: maxMessages,
            hasBuiltInGrounding: hasBuiltInGrounding,
            omitSystemPrompt: omitSystemPrompt,
            modelCapabilities: capabilitiesToSave(for: trimmedModel),
            apiChoice: showsAPIChoice ? apiChoice?.rawValue : nil
        )

        // The address a saved setup is leaving, when no other setup stays on it: its key must not stay stored there.
        let leaving = editingProvider.map(\.endpoint).flatMap { old in
            ProviderStore.endpointKey(old) == ProviderStore.endpointKey(provider.endpoint)
                || providerStore.providers.contains { $0.id != id && ProviderStore.endpointKey($0.endpoint) == ProviderStore.endpointKey(old) }
                ? nil : old
        }
        let keyChanged = leaving != nil
            || (editingProvider.map { providerStore.credential(for: $0) != apiKey.trimmingCharacters(in: .whitespaces) } ?? false)
        // The key FIRST, as `connectProvider` does it: refused, nothing has changed and the form stays as it is. Its account is the
        // address, which every record at this place shares, so it is there whichever record the setup lands on.
        // A stored key is deleted only when the user removed it, and only the one of the address it was shown for; or below, once this
        // save has stored the setup's key at its new address. An empty field alone says nothing (2026-12-27).
        let landsOn = editingProviderID ?? providerStore.providers.first {
            !$0.isLocal && ProviderStore.endpointKey($0.endpoint) == ProviderStore.endpointKey(provider.endpoint)
        }?.id ?? id
        let staysPut = editingProvider.map { ProviderStore.endpointKey($0.endpoint) == ProviderStore.endpointKey(provider.endpoint) } ?? true
        do {
            if !key.isEmpty || (removesKey && staysPut) {
                try providerStore.setCredential(key, forEndpoint: provider.endpoint, legacyID: landsOn)
            }
        } catch {
            keySaveError = true
            return false
        }
        let savedID: UUID
        if editingProviderID != nil {
            providerStore.updateProvider(provider)
            savedID = id
        } else {
            savedID = providerStore.addProvider(provider)
        }
        // Only now: until the setup moved, the old address still needed its key.
        if let leaving, !key.isEmpty || removesKey { try? providerStore.setCredential("", forEndpoint: leaving, legacyID: nil) }
        // With the new key stored and the old address's gone, the active setup asks again.
        if keyChanged, savedID.uuidString == providerStore.currentProviderID {
            providerStore.onActiveProviderChanged?(providerStore.activeProvider)
        }
        // Settings is another door onto the same list — but only once the key
        // is SAVED. Recording from the probe wrote under whatever key was in
        // the field, and a test-then-cancel pruned the saved account's list.
        if !fetchedModels.isEmpty {
            catalogStore.record(fetchedModels, for: provider, apiKey: apiKey)
        }
        // Adding a provider activates it (you added it to use it); editing leaves
        // the active provider unchanged unless none is set.
        if editingProviderID == nil || providerStore.currentProviderID == nil {
            providerStore.currentProviderID = savedID.uuidString
        }
        return true
    }
}
