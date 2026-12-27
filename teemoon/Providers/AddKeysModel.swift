//
//  AddKeysModel.swift
//  teemoon
//
//  "autodetect keys": the found rows of one paste, each checked only with its own provider by the
//  shipped save check (SaveKeyProbe), a replace ask for a provider that already has a key, and one save.
//  The pasted text never comes here: KeyPasteCard parses and drops it. Never try one key against several providers.
//

import Foundation
import Observation

/// The answer to "which provider is this for?".
enum KeyChoice: Equatable {
    case service(KeyService)
    /// Another openai-compatible server: it needs an address, so the custom form takes it.
    case otherCompatible
    /// One of a two-region provider's addresses.
    case region(KeyServer.Address)
    /// Yes to the provider the pasted words name (`Found.hint`).
    case hinted
    /// Brave's one key for its search and its answers: saved in both places (the maintainer, 2026-12-22).
    case bothBrave
}

@Observable
@MainActor
final class AddKeysModel {

    enum NotChecked: Equatable {
        /// NVIDIA's /models answers 200 to any key.
        case nvidia
        /// Its only check is a paid search.
        case braveAnswers
        /// The web-search key is saved untested, as its own screen saves it.
        case webSearch
    }

    enum Check: Equatable {
        case idle
        case checking
        case works
        /// 402: the key authenticated, the account has no credit. Saves, and says so as the single-key screen does.
        case noCredit
        case rejected
        case couldNotCheck
        case notChecked(NotChecked)
        case alreadySaved
        case mismatch
        case unknown
        /// Answered "another openai-compatible server": it needs an address, so the custom form takes it.
        case notHere
        /// `Row.question` is open.
        case waitingForAnswer
    }

    /// One place that takes one key, however its address is spelled. `provider`: what is saved there; nil for the web-search key.
    struct Place: Equatable {
        let id: String
        let name: String
        let provider: Provider?
    }

    struct Row: Identifiable, Equatable {
        let id: Int
        let found: KeyPaste.Found
        var answer: KeyChoice?
        var check: Check
        /// D2: nil = not answered (the saved key stays), true = replace, false = keep.
        /// Read it through `replaceAnswer`: it holds only for the question it was given to.
        fileprivate(set) var replace: Bool?
        fileprivate(set) var answeredQuestion: String?
        /// The save tap has asked this row's pasted address about its key.
        fileprivate(set) var askedPasted = false
        /// The user's own yes to a key that looks like another provider's than the pasted address (`needsTurningOn`).
        fileprivate(set) var turnedOn = false
        /// What the server's own answer said of how it is sent to: `destination` and the save follow it.
        fileprivate(set) var learned: SaveKeyProbe.ServerAnswer?
        /// A preset's list of models, asked for once its check is done. A server's own list came with its check (`learned`).
        fileprivate(set) var list = ModelList.notAsked
        /// The model the user picked for this key. nil: the rule's.
        fileprivate(set) var picked: KnownModel?

        enum ModelList: Equatable { case notAsked, asking, read([KnownModel]), unread }

        /// What this key can start with, as its own provider said; empty until that is known.
        var models: [KnownModel] {
            if case .read(let models) = list { return models }
            return destination == nil ? [] : learned?.models ?? []
        }

        /// What the screen says of a row that `check` alone doesn't: read this first.
        enum Notice: Equatable {
            /// Named, never saved. `check` is `.unknown`.
            case notAChatKey(NeverChatKey)
            /// The address can't be used. `check` is `.unknown`; never saved.
            case badAddress(PastedAddress.Problem)
            /// The address came from the paste: show the host. `waiting` until the save tap checks the key there
            /// (`check` is then `.couldNotCheck`, which saves).
            case pastedAddress(host: String, waiting: Bool)
            /// Google refused a key of its newer AQ. format at this address. `check` is `.rejected`.
            case newGoogleKeyRefused
        }

        var notice: Notice? {
            switch found.verdict {
            case .notAChatKey(let never): return .notAChatKey(never)
            case .badAddress(let why): return .badAddress(why)
            case .pasted(let to): return .pastedAddress(host: to.host, waiting: !askedPasted && check != .alreadySaved)
            case .server where check == .rejected && found.key.hasPrefix("AQ."): return .newGoogleKeyRefused
            default: return nil
            }
        }

        enum Question: Equatable {
            /// Which service. With a hint, that provider is the first answer and preselected.
            case service(hint: KeyHint?)
            case brave
            /// Which of the provider's two addresses. `picked` is preselected; `said`: the text itself says that region.
            case region(KeyServer, picked: KeyServer.Address?, said: Bool = false)
        }

        /// The question this row still asks, or nil. Nothing is sent before it is answered.
        var question: Question? {
            guard check == .waitingForAnswer else { return nil }
            switch found.verdict {
            case .askBrave: return .brave
            case .askRegion(let s): return .region(s, picked: found.region, said: found.regionSaid)
            case .askSK, .unknown:
                if answer == .hinted, let s = found.hint?.regions { return .region(s, picked: found.region, said: found.regionSaid) }
                return .service(hint: found.hint)
            default: return nil
            }
        }

        /// The open question's answers in the order to show them.
        var choices: [KeyChoice] {
            switch question {
            case .service(let hint)?:
                let first: [KeyChoice] = hint == nil || hint == .service(.nearAI) ? [] : [.hinted]
                // near.ai's keys all start sk-, so it is no answer for another.
                return first + (found.verdict == .askSK ? [.service(.nearAI)] : hint == .service(.nearAI) ? [.hinted] : []) + [.otherCompatible]
            case .brave?: return [.service(.braveSearch), .service(.braveAnswers), .bothBrave]
            case .region(let s, _, _)?: return s.addresses.map(KeyChoice.region)
            case nil: return []
            }
        }

        /// The answer to show as picked before the user confirms it. Never act on it.
        var preselected: KeyChoice? {
            switch question {
            case .service(let hint?)?: return choices.contains(.hinted) ? .hinted : hint == .service(.nearAI) ? .service(.nearAI) : nil
            case .region(_, let picked?, _)?: return .region(picked)
            default: return nil
            }
        }

        /// Where a key with no preset goes, once known.
        var destination: KeyDestination? { tableOrPasted?.learning(learned) }

        private var tableOrPasted: KeyDestination? {
            switch found.verdict {
            case .askSK, .unknown:
                guard case .server(let s)? = found.hint else { return nil }
                if answer == .hinted, !s.asksRegion { return s.destination(s.addresses[0]) }
                if case .region(let picked)? = answer, s.addresses.contains(picked) { return s.destination(picked) }
                return nil
            case .server(let s): return s.destination(s.addresses[0])
            case .askRegion(let s):
                if case .region(let picked)? = answer, s.addresses.contains(picked) { return s.destination(picked) }
                return nil
            case .pasted(let to): return to
            default: return nil
            }
        }

        /// What this key is saved as, before any setup it already has; nil for the web-search key, an unanswered row, and a key
        /// saved in both of Brave's places (`places`).
        var provider: Provider? { service?.preset ?? destination?.provider }

        /// The name of the place the key goes to: "openrouter", "mistral", a pasted host.
        var placeName: String? { places.isEmpty ? nil : places.map(\.name).joined(separator: " and ") }

        /// Everywhere this key is to be saved, once known: one place, or Brave's two.
        var places: [Place] {
            if answer == .bothBrave, found.verdict == .askBrave {
                return [Place(id: KeyService.braveSearch.rawValue, name: KeyAddCopy.braveWebSearchName, provider: nil)]
                    + (KeyService.braveAnswers.preset.map { [Place(id: Provider.presetMatchKey($0.endpoint), name: KeyService.braveAnswers.displayName, provider: $0)] } ?? [])
            }
            if let service {
                return [Place(id: service.preset.map { Provider.presetMatchKey($0.endpoint) } ?? service.rawValue,
                              name: service.displayName, provider: service.preset)]
            }
            guard let destination else { return [] }
            return [Place(id: Provider.presetMatchKey(destination.endpoint), name: destination.label, provider: destination.provider)]
        }

        /// The provider this key's own start says it is from, when the pasted address is some other host: the row names
        /// it, so the user sees whose key the text sends elsewhere before the save tap. nil when the start says nothing.
        var keyOfAnotherProvider: String? {
            guard case .pasted(let to) = found.verdict, let host = URL(string: to.base)?.host?.lowercased() else { return nil }
            switch KeyPrefix.guess(found.key) {
            case .service(let s)?: return s.host == host ? nil : s.displayName
            case .server(let s)?: return s.addresses.contains { PastedAddress.host(of: $0.base) == host } ? nil : s.label
            case .askBrave?, .askSK?, .notAChatKey?, nil: return nil
            }
        }

        /// The service this row's key goes to, once known; nil for a key saved in both of Brave's places.
        var service: KeyService? {
            switch found.verdict {
            case .service(let s): return s
            case .askBrave, .askSK, .unknown:
                if case .service(let s)? = answer { return s }
                if answer == .hinted, case .service(let s)? = found.hint { return s }
                return nil
            case .mismatch, .server, .askRegion, .pasted, .badAddress, .notAChatKey: return nil
            }
        }

        /// The service, the question still open, or "not recognised". Never a dash.
        var title: String {
            if let placeName { return placeName }
            switch found.verdict {
            case .askBrave: return KeyAddCopy.whichBrave
            case .askSK, .unknown:
                if case .region(let s, _, _)? = question { return s.label }
                return found.verdict == .askSK || found.hint != nil ? KeyAddCopy.whichService : KeyAddCopy.notRecognised
            case .askRegion(let s): return s.label
            case .notAChatKey(let never): return never.label
            case .service, .mismatch, .server, .pasted, .badAddress: return KeyAddCopy.notRecognised
            }
        }
    }

    /// The most rows one paste becomes, and the most keys being checked at one moment. Never lift either: a paste of
    /// thousands of key-shaped words is then thousands of requests at once, and a page that can't draw.
    static let maxRows = 100
    static let maxChecksAtOnce = 8

    private(set) var rows: [Row] = []
    private(set) var ignoredLines = 0
    /// Found keys past `maxRows`: no row, never checked.
    private(set) var notTaken = 0
    /// For a place with more than one row, the row to save.
    private(set) var picked: [String: Int] = [:]

    @ObservationIgnored weak var providerStore: ProviderStore?
    let http: any HTTPClient
    /// Where a save's model lists are kept: the where chip names a model from it.
    @ObservationIgnored var catalogStore: LiveCatalogStore = .shared
    /// The lists a save asked for, still arriving. Tests wait on it.
    @ObservationIgnored private(set) var listing: Task<Void, Never>?
    /// The saved web-search key ("" when none) and its save; wired to AppSettings by the view.
    @ObservationIgnored var webSearchKey: () -> String = { "" }
    @ObservationIgnored var saveWebSearchKey: (String) throws -> Void = { _ in }
    /// Bumped by every paste so a check that lands after a new paste is dropped.
    @ObservationIgnored private var generation = 0
    /// Bumped each time the page goes away: a check or a save tap belongs to the visit it was made in.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var left = false
    @ObservationIgnored private var inBackground = false
    /// Requests out now. They hold keys, so going away cancels them.
    @ObservationIgnored private var inFlight: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var flights = 0
    @ObservationIgnored private var dropping: Task<Void, Never>?
    /// Lists asked for now, by row. One a save has taken (`takenBySave`) outlives the page, as `listing` does.
    @ObservationIgnored private var listAsks: [Int: Task<[KnownModel]?, Never>] = [:]
    @ObservationIgnored private var takenBySave: Set<Int> = []
    @ObservationIgnored private var onScreen: Set<Page> = []
    /// How long a page that went away keeps its keys: one shown again at once (a swipe back let go) still has them.
    let keepsKeysAfterLeaving: Duration
    /// Bumped once per paste when every check it started has finished: the step's one success.
    private(set) var checksFinished = 0
    /// Bumped once per batch of checks that held a rejection: one error signal, never one per key.
    private(set) var rejections = 0
    @ObservationIgnored private var finishedGeneration = -1

    init(http: any HTTPClient = KeyCheckHTTP(), keepsKeysAfterLeaving: Duration = .seconds(1)) {
        self.http = http
        self.keepsKeysAfterLeaving = keepsKeysAfterLeaving
    }

    /// For a preview or a test that draws the page: no check and no model list leaves the phone, and every key that would
    /// have been checked reads "couldn't check".
    static func asksNobody() -> AddKeysModel {
        struct Nobody: HTTPClient {
            func data(for request: URLRequest) async throws -> (Data, URLResponse) { throw URLError(.notConnectedToInternet) }
        }
        let model = AddKeysModel(http: Nobody())
        model.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        return model
    }

    // MARK: - Paste

    /// The rows of a parsed paste (the card parses once, for the redacted drawing too).
    func apply(_ result: KeyPaste.Result) {
        generation += 1
        cancelChecks(rowsGo: true)
        ignoredLines = result.ignoredLines
        picked = [:]
        notTaken = max(0, result.found.count - Self.maxRows)
        rows = result.found.prefix(Self.maxRows).enumerated().map { i, found in
            var row = Row(id: i, found: found, answer: nil, check: .idle, replace: nil)
            row.check = initialCheck(row)
            return row
        }
    }

    /// The pages of this step, all in one sheet: the found list, and the model list a row opens, with a model's own page.
    enum Page: Hashable { case found, models, modelInfo }

    /// A page of the step came on screen. False: no found keys (`returned`).
    @discardableResult
    func shown(_ page: Page) -> Bool {
        onScreen.insert(page)
        return returned()
    }

    /// A page of the step left the screen. The step is left when none of them shows: the model list over the found list is
    /// not leaving, the sheet closed from any of them is.
    func hidden(_ page: Page) {
        onScreen.remove(page)
        // Decided a turn later: in a push the old page may go before the new one comes. Strong, so the keys go with it.
        guard onScreen.isEmpty else { return }
        Task { if onScreen.isEmpty { leave() } }
    }

    /// The page is gone: a check or a save tap still running is cut off and saves nothing, and the found keys are let go
    /// of. A saved key's own work (`listing`) holds what it needs until it is done.
    func leave() {
        left = true
        stopChecks()
        dropping?.cancel()
        dropping = Task { [weak self, keepsKeysAfterLeaving] in
            try? await Task.sleep(for: keepsKeysAfterLeaving)
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }

    /// The page is shown (again). False when it has no found keys. Call `checkAll` after it.
    func returned() -> Bool {
        dropping?.cancel()
        dropping = nil
        left = false
        return !rows.isEmpty
    }

    /// The app went to the background, where a request dies and would read as "couldn't check", or came back: call
    /// `checkAll` then. The found keys stay: the user may be fetching something from another app.
    func sceneInBackground(_ away: Bool) {
        guard away != inBackground else { return }
        inBackground = away
        if away { stopChecks() }
    }

    /// A check cut off is as before it was asked; a pasted address waits for the next save tap.
    private func stopChecks() {
        visit += 1
        cancelChecks()
        for i in rows.indices where rows[i].check == .checking {
            if rows[i].destination?.fromPaste == true {
                rows[i].askedPasted = false
                rows[i].check = .couldNotCheck
            } else {
                rows[i].check = .idle
            }
        }
    }

    /// Every request out holds a key: none outlives the rows it was asked for. A list a save has taken goes on, and its row
    /// still waits for it: asked again, its key would go out twice. `rowsGo`: a new row may have an old one's number.
    private func cancelChecks(rowsGo: Bool = false) {
        for task in inFlight.values { task.cancel() }
        for (id, task) in listAsks where !takenBySave.contains(id) {
            task.cancel()
            listAsks[id] = nil
            if let i = rows.firstIndex(where: { $0.id == id }), rows[i].list == .asking { rows[i].list = .notAsked }
        }
        guard rowsGo else { return }
        listAsks = [:]
        takenBySave = []
    }

    func clear() {
        generation += 1
        cancelChecks(rowsGo: true)
        rows = []
        ignoredLines = 0
        notTaken = 0
        picked = [:]
    }

    var notTakenLine: String? { notTaken > 0 ? KeyAddCopy.tooManyKeys(rows.count) : nil }

    // MARK: - Checks

    /// Checks every row still `.idle`, all at once, each with its own provider only.
    func checkAll() async {
        askForLists()
        let ids = rows.filter { $0.check == .idle }.map(\.id)
        let asked = generation
        await check(ids)
        guard asked == generation, finishedGeneration != generation, !rows.isEmpty,
              !rows.contains(where: { $0.check == .idle || $0.check == .checking }) else { return }
        finishedGeneration = generation
        checksFinished += 1
    }

    /// Counts only while the row's question is open and the choice is one it shows: a second tap on an answer already
    /// taken would send the key again.
    func answer(_ id: Int, _ choice: KeyChoice) async {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].question != nil, rows[i].choices.contains(choice),
              Self.answers(choice, rows[i]) else { return }
        rows[i].answer = choice
        rows[i].replace = nil
        rows[i].learned = nil
        rows[i].check = initialCheck(rows[i])
        askForLists()
        await check([id])
    }

    /// Whether the choice answers the question this row asks. Anything else would send a key where nobody chose.
    private static func answers(_ choice: KeyChoice, _ row: Row) -> Bool {
        let hint = row.found.hint
        switch (row.found.verdict, choice) {
        case (.askSK, .hinted), (.unknown, .hinted), (.unknown, .otherCompatible): return hint != nil
        case (.askSK, .region(let picked)), (.unknown, .region(let picked)):
            // Only after a yes to the provider itself.
            guard let regions = hint?.regions else { return false }
            if case .region? = row.answer {} else if row.answer != .hinted { return false }
            return regions.addresses.contains(picked)
        case (.askSK, .service(.nearAI)), (.askSK, .otherCompatible): return true
        case (.askBrave, .service(.braveSearch)), (.askBrave, .service(.braveAnswers)), (.askBrave, .bothBrave): return true
        case (.askRegion(let s), .region(let picked)): return s.addresses.contains(picked)
        default: return false
        }
    }

    private func initialCheck(_ row: Row) -> Check {
        switch row.found.verdict {
        case .mismatch: return .mismatch
        case .unknown where row.found.hint == nil: return .unknown
        case .badAddress, .notAChatKey: return .unknown
        case .server, .askRegion, .pasted:
            guard let to = row.destination else { return .waitingForAnswer }
            if isSavedEverywhere(row) { return .alreadySaved }
            // Never `.idle`: the paste's own checks must not reach an address the text chose.
            return to.fromPaste ? .couldNotCheck : .idle
        case .askBrave, .askSK, .unknown:
            if row.answer == .otherCompatible { return .notHere }
            if row.answer == nil { return .waitingForAnswer }
            if row.destination != nil { return isSavedEverywhere(row) ? .alreadySaved : .idle }
            // Only the answers side has a check at all, and that one is a paid search.
            if row.answer == .bothBrave { return isSavedEverywhere(row) ? .alreadySaved : .notChecked(.braveAnswers) }
        case .service: break
        }
        guard let service = row.service else { return .waitingForAnswer }
        if isSavedEverywhere(row) { return .alreadySaved }
        switch service {
        case .nvidia: return .notChecked(.nvidia)
        case .braveAnswers: return .notChecked(.braveAnswers)
        case .braveSearch: return .notChecked(.webSearch)
        case .nearAI, .openRouter, .grok, .fireworks: return .idle
        }
    }

    private struct Ask {
        let id: Int
        let request: URLRequest
        let key: String
        /// nil: a preset, with its own check. Else a server, and what is known of how it is sent to.
        let server: (wire: Provider.WireFormat?, header: String?)?
    }

    private func check(_ ids: [Int]) async {
        guard !left, !inBackground else { return }   // left `.idle`: asked when the page is back
        var asks: [Ask] = []
        for id in ids {
            guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].check == .idle,
                  var place = rows[i].service?.preset ?? rows[i].destination?.provider else { continue }
            let to = rows[i].destination
            var wire = to?.wire
            // A pasted address that is a server already set up by hand is asked as that setup sends: in its own header.
            if to?.fromPaste == true, place.model.isEmpty, let store = providerStore,
               let had = Self.saved(place, in: store) { place = had; wire = had.wireFormat }
            guard let base = place.openAIBaseURL,
                  let request = SaveKeyProbe.request(host: base.host, base: base, model: place.model,
                                                     key: rows[i].found.key, authHeaderName: place.authHeaderName,
                                                     wire: place.wireFormat),
                  request.url?.host?.lowercased() == base.host?.lowercased()   // never a second host
            else { rows[i].check = .couldNotCheck; continue }
            rows[i].check = .checking
            asks.append(Ask(id: id, request: request, key: rows[i].found.key,
                            server: to == nil ? nil : (wire, place.authHeaderName)))
        }
        guard !asks.isEmpty else { return }
        let work = Task { await run(asks) }
        flights += 1
        let flight = flights
        inFlight[flight] = work
        await work.value
        inFlight[flight] = nil
    }

    private func run(_ asks: [Ask]) async {
        let asked = generation, askedVisit = visit
        let http = self.http
        var sawRejection = false
        await withTaskGroup(of: (Int, SaveKeyProbe.ServerAnswer).self) { group in
            var waiting = asks.makeIterator()
            var running = 0
            while true {
                // A few at a time, and none started once the page has moved on: those keys are then never sent.
                while running < Self.maxChecksAtOnce, generation == asked, visit == askedVisit, let ask = waiting.next() {
                    let (id, request, key) = (ask.id, ask.request, ask.key)
                    if let (wire, header) = ask.server {
                        group.addTask { (id, await SaveKeyProbe.checkServer(request, key: key, wire: wire, header: header, http: http)) }
                    } else {
                        group.addTask { (id, SaveKeyProbe.ServerAnswer(verdict: await SaveKeyProbe.check(request, key: key, http: http))) }
                    }
                    running += 1
                }
                guard let (id, answer) = await group.next() else { break }
                running -= 1
                guard generation == asked, visit == askedVisit, let i = rows.firstIndex(where: { $0.id == id }),
                      rows[i].check == .checking else { continue }
                if rows[i].destination != nil { rows[i].learned = answer }
                switch answer.verdict {
                case .accepted: rows[i].check = .works
                // Never "works": the account can't answer until it has credit (the maintainer's call, 2026-12-18).
                case .noCredit: rows[i].check = .noCredit
                case .rejected: rows[i].check = .rejected; sawRejection = true
                case .unchecked: rows[i].check = .couldNotCheck
                }
                askForLists()
            }
        }
        if sawRejection { rejections += 1 }
    }

    /// The save tap's first step: checks each key it is about to save at a pasted address, there only. False when the
    /// page went away, or an answer changed what there is to save (a key refused, a place that already has one) or
    /// brought a list to pick a model from: save nothing on this tap, its row now says so.
    func checkPasted() async -> Bool {
        guard !left, !inBackground, withoutAModel.isEmpty else { return false }
        let chosen = rowsToSave.map(\.id)
        let ids = rowsToSave.filter { $0.destination?.fromPaste == true && !$0.askedPasted }.map(\.id)
        guard !ids.isEmpty else { return true }
        for i in rows.indices where ids.contains(rows[i].id) {
            rows[i].askedPasted = true
            rows[i].check = .idle
        }
        let asked = generation, askedVisit = visit
        await check(ids)
        return asked == generation && askedVisit == visit && rowsToSave.map(\.id) == chosen && withoutAModel.isEmpty
    }

    // MARK: - VoiceOver

    /// The whole result in one sentence: "found 4 keys: openrouter, grok, brave web search, nvidia. ignored 1 other line."
    var announcement: String {
        let names = rows.map { row -> String in
            switch row.found.verdict {
            case .service(.braveSearch): return KeyAddCopy.braveWebSearchName
            case .service(let s): return s.displayName
            case .askBrave: return row.service == .braveSearch ? KeyAddCopy.braveWebSearchName : row.placeName ?? KeyAddCopy.aBraveKey
            case .askSK: return row.placeName ?? KeyAddCopy.anSKKey
            case .unknown: return row.placeName ?? KeyAddCopy.anUnrecognisedKey
            case .server, .askRegion, .pasted, .notAChatKey: return row.title
            case .mismatch, .badAddress: return KeyAddCopy.anUnrecognisedKey
            }
        }
        var sentence = KeyAddCopy.foundKeys(names)
        if ignoredLines > 0 { sentence += " " + KeyAddCopy.ignoredLines(ignoredLines) + "." }
        return sentence
    }

    // MARK: - Pick and replace

    /// The places this row's key still goes to. Of Brave's two, only the ones that don't have it yet: a save that failed at the
    /// second leaves that one. All of them once each has it, so the count under the drawn check does not roll to 0.
    private func open(_ row: Row) -> [Place] {
        let places = row.places
        guard places.count > 1 else { return places }
        let left = places.filter { existingKey(at: $0) != row.found.key }
        return left.isEmpty ? places : left
    }

    /// Another row's key wants the same place.
    private func contested(_ place: Place) -> Bool { wanting(place).count > 1 }

    /// The text sends this key to an address that is not its own provider's: it is left out of the save, and asked nowhere, until
    /// the user turns the row on (2026-12-27). Its warning says why.
    func needsTurningOn(_ row: Row) -> Bool { Self.savable(row.check) && row.keyOfAnotherProvider != nil }

    private static func isLeftOut(_ row: Row) -> Bool { !row.turnedOn && row.keyOfAnotherProvider != nil }

    /// The rows whose key goes to this place.
    private func wanting(_ place: Place) -> [Int] {
        rows.filter { row in Self.savable(row.check) && !Self.isLeftOut(row) && open(row).contains { $0.id == place.id } }.map(\.id)
    }

    /// Several rows want this place and none of them is picked yet.
    private func waitsForPick(_ place: Place) -> Bool {
        let ids = wanting(place)
        return ids.count > 1 && !ids.contains { picked[place.id] == $0 }
    }

    /// The line above the choice: a place that takes one key, by name, one line for each. nil for a server beside the presets.
    func pickLine(_ row: Row) -> String? {
        guard row.service != nil || row.places.count > 1 else { return nil }
        let names = open(row).filter(contested).map(\.name)
        return names.isEmpty ? nil : names.map(KeyAddCopy.pickOne).joined(separator: "\n")
    }

    /// Two different keys for one place: the user picks the one to save.
    func needsPick(_ row: Row) -> Bool { !Self.isLeftOut(row) && open(row).contains(where: contested) }

    /// The row's own button: which of several keys, and on or off for one that needs turning on.
    func pick(_ id: Int) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        if needsTurningOn(rows[i]) { rows[i].turnedOn = !isPicked(rows[i]) }
        let row = rows[i]
        guard !Self.isLeftOut(row) else { return }
        for place in open(row) where contested(place) { picked[place.id] = id }
        askForLists()
    }

    func isPicked(_ row: Row) -> Bool {
        guard !Self.isLeftOut(row) else { return false }
        let wanted = open(row).filter(contested)
        return (!wanted.isEmpty || needsTurningOn(row)) && wanted.allSatisfy { picked[$0.id] == row.id }
    }

    /// D2's question, a line for each place that already has another key; nil when none has.
    func replaceQuestion(_ row: Row) -> String? {
        guard row.check != .alreadySaved else { return nil }
        let lines = open(row).compactMap { place -> String? in
            guard let old = existingKey(at: place), !old.isEmpty,
                  old != row.found.key   // just saved from this row
            else { return nil }
            return KeyAddCopy.replace(place.name, old: old, new: row.found.key)
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    func decideReplace(_ id: Int, replace: Bool) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].replace = replace
        rows[i].answeredQuestion = replaceQuestion(rows[i])
        askForLists()
    }

    /// The answer to the question as it stands. Another line in it, or one less, is another question: a yes to one saved key is
    /// never a yes to a key that came up later.
    func replaceAnswer(_ row: Row) -> Bool? { row.answeredQuestion == replaceQuestion(row) ? row.replace : nil }

    // MARK: - The starting model

    /// What a row's model line says. `isAsking`: its list is on the way, so there is nothing to open yet.
    struct StartingModel: Equatable {
        let id: String
        let name: String
        let isAsking: Bool
        /// None yet, and teemoon doesn't guess: the user picks one, and save waits for it.
        var needsPick: Bool { id.isEmpty && !isAsking }
    }

    /// The model this key starts with, by name, for a row that will be saved and whose provider's list is read or on its
    /// way. nil: no line (web search, one fixed answer service, a list that can't be read, a pasted address not asked yet).
    func startingModel(_ row: Row) -> StartingModel? {
        guard row.list == .asking || !row.models.isEmpty, let place = row.provider, !place.isFixedAnswerService,
              willSave(row) else { return nil }
        let had = providerStore.flatMap { Self.saved(place, in: $0) }
        let id = startingModelID(row, place: place, had: had)
        let isAsking = row.list == .asking
        return StartingModel(id: id, name: id.isEmpty && !isAsking ? KeyAddCopy.chooseModel : name(of: id, row: row, at: had ?? place),
                             isAsking: isAsking)
    }

    /// The keys that will be saved and still wait for the user to pick their model, by their places' names. Never one whose list
    /// is not known: that key saves without a model, and the first send asks for one.
    var withoutAModel: [String] { rowsToSave.filter(needsModel).map(\.title) }

    /// Why save is off, for VoiceOver; nil while a check runs, or when no model is missing.
    var chooseModelLine: String? {
        let names = withoutAModel
        guard !names.isEmpty, !rows.contains(where: { $0.check == .checking || $0.check == .idle }) else { return nil }
        return KeyAddCopy.chooseModelFirst(names)
    }

    private func needsModel(_ row: Row) -> Bool { startingModel(row)?.needsPick == true }

    /// The user's pick; else the model the provider's setup already has; else the rule's from the list, or the list's only
    /// one; else the preset's, which is "" for a provider with no rule: the user picks (the maintainer, 2026-12-26).
    private func startingModelID(_ row: Row, place: Provider, had: Provider?) -> String {
        if let picked = row.picked { return picked.id }
        if let had, !had.model.isEmpty { return had.model }
        return Self.unasked(place, from: row.models) ?? place.model
    }

    /// The model a setup takes with nobody asked: its provider's rule, or the only one there is. Never the first of several.
    private static func unasked(_ place: Provider, from models: [KnownModel]) -> String? {
        if let rule = place.defaultModelRule { return rule.resolve(from: models) }
        return models.count == 1 ? models[0].id : nil
    }

    /// As the key form's `startingModelName` says it.
    private func name(of id: String, row: Row, at place: Provider) -> String {
        guard !id.isEmpty else { return SetupCopy.newestModel }
        let listed = row.models.first { $0.id.lowercased() == id.lowercased() } ?? row.picked
            ?? catalogStore.allModels(forEndpoint: place.endpoint).first { $0.id.lowercased() == id.lowercased() }
        if let listed { return listed.displayName.lowercased() }
        var named = place
        named.model = id
        return WhereProviderPresentation.modelLabel(for: named).lowercased()
    }

    /// The model list's title: the setup the provider already has, else the provider.
    func modelListTitle(_ row: Row) -> String? {
        row.provider.flatMap { place in ModelListTitle.name(for: providerStore.flatMap { Self.saved(place, in: $0) } ?? place) }
    }

    /// near.ai's rows carry their tier, as in every other list of its models.
    func showsConfidentialityTags(_ row: Row) -> Bool {
        row.provider.map { WhereProviderPresentation.showsConfidentialityTags(for: $0) } ?? false
    }

    func startWith(_ model: KnownModel, for id: Int) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].picked = model
    }

    /// Asks for the list of each preset's row that will be saved, once. A key goes only to its own provider, and only after
    /// that provider took it; a public list is asked for with no key. Never for a server: its check read the list, or, at a
    /// pasted address, nothing goes there before the save tap.
    private func askForLists() {
        guard !left, !inBackground, let store = providerStore else { return }
        // A place with another key still being checked waits: the user may have to pick one of them.
        let busy = Set(rows.filter { $0.check == .idle || $0.check == .checking }.flatMap { $0.places.map(\.id) })
        for row in rows where row.list == .notAsked && row.service != nil && Self.savable(row.check) {
            guard let place = row.provider, !place.isFixedAnswerService, !busy.contains(place.presetMatchKey) else { continue }
            let isPublic = LiveCatalogStore.listsForAnyone(place)
            guard isPublic || row.check == .works || row.check == .noCredit, willSave(row),
                  let i = rows.firstIndex(where: { $0.id == row.id }) else { continue }
            let from = Self.saved(place, in: store) ?? place, lists = catalogStore, key = isPublic ? "" : row.found.key
            let ask = Task { () -> [KnownModel]? in
                isPublic ? await lists.refresh(from, apiKey: key, maxAge: 3600) : await lists.listBeforeSaving(from, apiKey: key)
            }
            rows[i].list = .asking
            listAsks[row.id] = ask
            let id = row.id
            Task { [weak self] in
                let models = await ask.value
                guard let self, self.listAsks[id] == ask, let i = self.rows.firstIndex(where: { $0.id == id }) else { return }
                self.listAsks[id] = nil
                self.takenBySave.remove(id)
                self.rows[i].list = models.map(Row.ModelList.read) ?? .unread
            }
        }
    }

    // MARK: - Save

    private static func savable(_ check: Check) -> Bool {
        switch check {
        case .works, .noCredit, .couldNotCheck, .notChecked: true
        default: false
        }
    }

    /// Where this row's key would be written now: not where another row was picked, nor over a saved key nobody said to replace.
    /// Nowhere while one of its places waits for a pick: the page would save the rest and close over the open question.
    private func targets(_ row: Row) -> [Place] {
        guard Self.savable(row.check), !Self.isLeftOut(row) else { return [] }
        let places = open(row), replaces = replaceAnswer(row) == true
        guard !places.contains(where: waitsForPick) else { return [] }
        return places.filter { place in
            if contested(place), picked[place.id] != row.id { return false }
            let old = existingKey(at: place) ?? ""
            return old.isEmpty || old == row.found.key || replaces
        }
    }

    private func willSave(_ row: Row) -> Bool { !targets(row).isEmpty }

    var rowsToSave: [Row] { rows.filter { willSave($0) } }

    var saveCount: Int { rowsToSave.count }

    var canSave: Bool { saveCount > 0 && withoutAModel.isEmpty && !rows.contains { $0.check == .checking || $0.check == .idle } }

    /// Writes each chosen key under its own provider. Returns how many were saved: none while one waits for its model.
    @discardableResult
    func save() throws -> Int {
        guard let providerStore, withoutAModel.isEmpty else { return 0 }
        var saved = 0
        let before = Set(providerStore.providers.map(\.id)), hadActive = providerStore.currentProviderID != nil
        // The first key saved is selected as it goes in (`connectProvider`): not if it has no model and another one does.
        defer { if !hadActive, providerStore.activeProvider?.model.isEmpty == true { providerStore.selectAdded(since: before) } }
        var keys: [String: String] = [:]
        var listed: [Provider] = []
        /// The lists the checks read with these keys: kept, never asked for again.
        var read: [String: [KnownModel]] = [:]
        /// The lists still on their way, and every place already asked: one that could not be read is not asked again.
        var asking: [String: Task<[KnownModel]?, Never>] = [:]
        var asked: Set<String> = []
        /// New setups saved with the shipped model because their list was still coming: the rule's, once it lands.
        var unruled: [UUID: String] = [:]
        defer { nameModels(of: listed, keys: keys, read: read, asking: asking, asked: asked, unruled: unruled) }
        // Never a key at a pasted address the save tap has not asked there: one picked while the tap waited waits for the next.
        // Decided before the first write: a key just saved must not change what the next row was going to do.
        let plan = rowsToSave.map { ($0, targets($0)) }
        for (row, targets) in plan where row.destination?.fromPaste != true || row.askedPasted {
            // A failed write ends the save there and then. What was written stays, and the row still offers the rest.
            for target in targets {
                guard let place = target.provider else {
                    try saveWebSearchKey(row.found.key)
                    continue
                }
                // A place that already has a setup keeps it, its label and its model; only what follows changes.
                let had = Self.saved(place, in: providerStore)
                var setup = had ?? place
                if had != nil {
                    // The key was just taken in another header than this setup sends: its own, if it names one, stays.
                    if setup.authHeaderName?.isEmpty != false, let header = row.learned?.authHeaderName { setup.authHeaderName = header }
                    setup.requiresAPIKey = true   // one saved with no key would never send this one
                }
                // The model goes in with the setup: what the row's line said. "" only while no list is known.
                let id = startingModelID(row, place: place, had: had)
                if !id.isEmpty, id != setup.model {
                    if had == nil { setup.model = id } else { setup = setup.equipping(id) }
                    setup.modelCapabilities = (row.models.first { $0.id == id } ?? row.picked)?.capabilities
                }
                try providerStore.connectProvider(had ?? setup, apiKey: row.found.key)
                keys[setup.endpoint] = row.found.key
                listed.append(setup)
                if !row.models.isEmpty, row.service == nil || !LiveCatalogStore.listsForAnyone(place) { read[setup.endpoint] = row.models }
                if row.list != .notAsked { asked.insert(setup.endpoint) }
                if let ask = listAsks[row.id] {
                    asking[setup.endpoint] = ask
                    takenBySave.insert(row.id)
                    if had == nil, row.picked == nil { unruled[setup.id] = setup.model }
                }
                // The active setup re-attests with the key just stored, as the key form's save does.
                if let had, setup != had {
                    providerStore.updateProvider(setup)   // tells of an active one itself
                } else if let active = providerStore.activeProvider,
                          ProviderStore.endpointKey(active.endpoint) == ProviderStore.endpointKey(setup.endpoint) {
                    providerStore.onActiveProviderChanged?(active)
                }
            }
            saved += 1
        }
        return saved
    }

    /// The saved providers' model lists, so the where chip names a model as it does after a key-form save.
    /// Only through `refreshAll`: it sends no key with a public list and asks no server it has no adapter for.
    private func nameModels(of saved: [Provider], keys: [String: String], read: [String: [KnownModel]],
                            asking: [String: Task<[KnownModel]?, Never>], asked: Set<String>, unruled: [UUID: String]) {
        guard !saved.isEmpty else { return }
        let lists = catalogStore
        // First: `refreshAll` then finds a list just read, and sends no key for it again.
        for preset in saved { if let models = read[preset.endpoint] { lists.record(models, for: preset, apiKey: keys[preset.endpoint] ?? "") } }
        listing = Task { [weak providerStore] in
            for setup in saved {
                guard let ask = asking[setup.endpoint], let models = await ask.value else { continue }
                if !LiveCatalogStore.listsForAnyone(setup) { lists.record(models, for: setup, apiKey: keys[setup.endpoint] ?? "") }
                // Only while the setup is as it was saved: another model on it since is the user's.
                guard let shipped = unruled[setup.id], let store = providerStore,
                      var now = store.providers.first(where: { $0.id == setup.id }), now.model == shipped,
                      now.equipped == (shipped.isEmpty ? [] : [shipped]),
                      let id = Self.unasked(setup, from: models), id != shipped else { continue }
                now.equippedModels = nil
                now.model = id
                now.modelCapabilities = models.first { $0.id == id }?.capabilities
                store.updateProvider(now)
            }
            await lists.refreshAll(saved.filter { !asked.contains($0.endpoint) }, maxAge: 3600) { keys[$0.endpoint] ?? "" }
            // One saved before its list was known takes what that list says with nobody asked. Else it stays without: the
            // first send opens its models (ChatView, `blockedNoModel`).
            for preset in saved {
                guard let store = providerStore, let setup = Self.saved(preset, in: store), setup.model.isEmpty,
                      let id = Self.unasked(preset, from: lists.models(for: setup, apiKey: keys[preset.endpoint] ?? ""))
                else { continue }
                store.updateProvider(setup.equipping(id))
            }
        }
    }

    /// The setup a place already has. Of two old spellings the row asks about, checks with and replaces one and the same.
    private static func saved(_ place: Provider, in store: ProviderStore) -> Provider? {
        store.record(at: place) ?? store.providers.first { !$0.isLocal && $0.sameEndpoint(as: place) }
    }

    // MARK: - Lookups

    private func isSavedEverywhere(_ row: Row) -> Bool {
        !row.places.isEmpty && row.places.allSatisfy { existingKey(at: $0) == row.found.key }
    }

    private func existingKey(at target: Place) -> String? {
        if let place = target.provider {
            guard let store = providerStore else { return nil }
            // The setup the save would write to first: its key is the one replaced.
            if let had = Self.saved(place, in: store) {
                let key = store.credential(for: had)
                if !key.isEmpty { return key }
            }
            return store.credential(anySpellingOf: place.endpoint)
        }
        let web = webSearchKey().trimmingCharacters(in: .whitespacesAndNewlines)
        return web.isEmpty ? nil : web
    }
}
