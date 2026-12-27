//
//  KeyPageHardeningTests.swift
//  teemoonTests
//
//  The autodetect page after its attack review (2026-12-23): what sees a key on its way in, a shown key masked again, the four points it
//  takes from Android, and no key kept once the page is gone. No request leaves the process. Each test names its promise.
//

import Foundation
import Testing
@testable import teemoon

/// Answers by what the request carries and asks; keeps every request.
final class RequestWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URLRequest] = []
    private let answer: @Sendable (URLRequest) -> (Int, String)
    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, String)) { self.answer = answer }
    var asked: [URLRequest] { lock.withLock { all } }
    /// "bearer /v1/models", "x-api-key …", "none …".
    var log: [String] { asked.map { "\(Self.carried($0)) \($0.url!.path)" } }
    static func carried(_ r: URLRequest) -> String {
        r.value(forHTTPHeaderField: "Authorization") != nil ? "bearer" : r.value(forHTTPHeaderField: "x-api-key") != nil ? "x-api-key" : "none"
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { all.append(request) }
        let (status, body) = answer(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

/// Holds every answer until `open`; a cancelled request ends at once.
final class GateWire: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var all: [URLRequest] = []
    private var ended = 0
    var asked: [URLRequest] { lock.withLock { all } }
    var cancelled: Int { lock.withLock { ended } }
    func open() { lock.withLock { isOpen = true } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { all.append(request) }
        while !lock.withLock({ isOpen }) {
            do { try await Task.sleep(for: .milliseconds(2)) } catch {
                lock.withLock { ended += 1 }
                throw error
            }
        }
        let status = KeyedListWire.keyed(request) ? 200 : 401
        return (Data(#"{"data":[{"id":"text-embedding-3-small"}]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
@Suite("Autodetect keys — hardened, 2026-12-23", .serialized)
struct KeyPageHardeningTests {

    nonisolated static let key = "TESTtest01abcdef0123456789"
    nonisolated static let acme = "ACME_API_KEY=\(key)\nACME_BASE_URL=https://llm.acme.example/v1\n"
    nonisolated static let list = #"{"object":"list","data":[{"id":"m1","object":"model"}]}"#
    nonisolated static let messagesList = #"{"data":[{"type":"model","id":"m1"}],"has_more":false}"#

    private func model(_ wire: any HTTPClient, keepsKeys: Duration = .seconds(60)) -> (AddKeysModel, ProviderStore) {
        let store = ProviderStore(inMemory: true)
        let model = AddKeysModel(http: wire, keepsKeysAfterLeaving: keepsKeys)
        model.providerStore = store
        model.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in .failed(.offline) })
        return (model, store)
    }

    private func cleanUp(_ store: ProviderStore) {
        for p in store.providers {
            try? store.setCredential("", forProviderID: p.id)
            store.removeProvider(p)
        }
    }

    // MARK: 1. What may see a key on its way in

    /// protects: no other company's keyboard sees a key on its way in, and the app never reads the clipboard. The paste card and
    /// the page it opens have no field at all, only the system's paste button.
    @Test func thePasteCardAndItsPageHaveNoField() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let settings = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("teemoon/Views/Settings")
        for file in ["AddKeysView.swift", "KeyPasteCard.swift", "KeyPageControls.swift"] {
            let source = try String(contentsOf: settings.appendingPathComponent(file), encoding: .utf8)
            for word in ["TextEditor(", "TextField(", "SecureField(", "UITextView", "Clipboard.", "UIPasteboard.", "SceneStorage", "AppStorage"] {
                #expect(!source.contains(word), "\(file): \(word)")
            }
        }
    }

    /// protects: a key is never read off the clipboard by the app, which raises the system's question: every "paste" for a key is
    /// the system's button (2026-12-26). The composer's pictures are read from the board of the user's own paste.
    @Test func noScreenReadsTheClipboardsText() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("teemoon")
        let files = try #require(FileManager.default.enumerator(at: app.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        var besideAField: Set<String> = []
        for file in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            if source.contains("KeyPasteBeside(paste:") { besideAField.insert(file.lastPathComponent) }
            for line in source.split(separator: "\n") where !line.drop(while: \.isWhitespace).hasPrefix("//") {
                let writes = line.contains("general.string = ")
                #expect(writes || !line.contains("general.string"), "\(file.lastPathComponent): \(line)")
                #expect(!line.contains("Clipboard.string"), "\(file.lastPathComponent): \(line)")
            }
        }
        #expect(besideAField == ["AddSetupForm.swift", "KeyFixCard.swift", "WebSearchOffer.swift"])
    }

    /// protects: "teemoon checks keys with their provider. nothing else leaves your phone." (the maintainer, 2026-12-26). After a
    /// paste each key goes to its own provider's host and no other, the web-search key and the rest of the text nowhere, and an
    /// address in the text is asked nothing before the save tap, then only with the key beside it.
    @Test func afterAPasteOnlyEachKeysOwnProviderIsAsked() async throws {
        let wire = RequestWire { KeyedListWire.keyed($0) ? (200, Self.list) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        let lists = LockedBox([(host: String, key: String)]())
        m.catalogStore = LiveCatalogStore(directory: nil, list: { _, base, key, _ in
            lists.withValue { (all: inout [(host: String, key: String)]) -> Void in all.append((host: base.host ?? "", key: key)) }
            return .failed(.offline)
        })
        m.shown(.found)
        m.paste("""
            # meet at the harbour at nine
            HOME=/Users/someone
            OPENROUTER_API_KEY=\(AddKeysModelTests.or1)
            XAI_API_KEY=\(AddKeysModelTests.xai)
            NVIDIA_API_KEY=\(AddKeysModelTests.nv)
            BRAVE_SEARCH_API_KEY=\(AddKeysModelTests.bsa)

            ACME_API_KEY=\(Self.key)
            ACME_BASE_URL=https://llm.acme.example/v1
            """)
        #expect(m.rows.count == 5)
        await m.checkAll()
        for _ in 0..<500 where lists.value.count < 3 { try await Task.sleep(for: .milliseconds(2)) }

        let owners = [AddKeysModelTests.or1: "openrouter.ai", AddKeysModelTests.xai: "api.x.ai",
                      AddKeysModelTests.nv: "integrate.api.nvidia.com", Self.key: "llm.acme.example"]
        func holdsOnlyItsOwn(_ requests: [URLRequest]) {
            for request in requests {
                let host = request.url?.host ?? ""
                let sent = ([request.url?.absoluteString ?? "", String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""]
                            + (request.allHTTPHeaderFields ?? [:]).map { "\($0.key): \($0.value)" }).joined(separator: "\n")
                for (key, owner) in owners where owner != host { #expect(!sent.contains(key), "another provider's key went to \(host)") }
                for word in [AddKeysModelTests.bsa, "harbour", "someone", "ACME", "BRAVE"] { #expect(!sent.contains(word), "\(word) went to \(host)") }
            }
        }
        holdsOnlyItsOwn(wire.asked)
        #expect(Set(wire.asked.compactMap { $0.url?.host }) == ["openrouter.ai", "api.x.ai"])
        #expect(Set(lists.value.map(\.host)) == ["openrouter.ai", "api.x.ai", "integrate.api.nvidia.com"])
        #expect(lists.value.allSatisfy { $0.key.isEmpty || owners[$0.key] == $0.host })

        let before = wire.asked.count
        #expect(await m.checkPasted())
        let atTheTap = Array(wire.asked.dropFirst(before))
        holdsOnlyItsOwn(atTheTap)
        #expect(!atTheTap.isEmpty && atTheTap.allSatisfy { $0.url?.host == "llm.acme.example" })
    }

    // MARK: 2. A shown key

    /// protects: a key is in full only in the app in front, on a screen nothing else reads, and only after its own tap.
    @Test func aKeyIsShownOnlyInFrontUncapturedAndTapped() {
        let front = KeyScreen(isActive: true, isCaptured: false)
        var reveal = KeyReveal()
        #expect(!reveal.shows(on: front), "masked before a tap")
        for screen in [KeyScreen(isActive: false, isCaptured: false), .init(isActive: true, isCaptured: true), .init(isActive: false, isCaptured: true)] {
            reveal.toggle(on: screen)
            #expect(!reveal.shows(on: screen) && !reveal.shows(on: front), "a tap there shows nothing, then or later")
        }
        reveal.toggle(on: front)
        #expect(reveal.shows(on: front) && !reveal.shows(1, on: front), "the tapped key alone")
        #expect(!reveal.shows(on: .init(isActive: false, isCaptured: false)) && !reveal.shows(on: .init(isActive: true, isCaptured: true)), "masked in the same reading")
        reveal.toggle(on: front)
        #expect(!reveal.shows(on: front))
        reveal.toggle(3, on: front)
        reveal.hide(3)
        #expect(!reveal.shows(3, on: front), "scrolled off and back")
    }

    /// protects: a key masked because the app was left or the screen was read stays masked after, until its own tap.
    @Test(arguments: [(false, false, 0), (true, true, 0), (true, false, 1)])
    func aKeyOnceMaskedWaitsForItsTap(_ away: (active: Bool, captured: Bool, left: Int)) {
        let memory = KeyScreenMemory()
        var reveal = KeyReveal()
        reveal.toggle(on: memory.screen(isActive: true, isCaptured: false, left: 0))
        #expect(reveal.shows(on: memory.screen(isActive: true, isCaptured: false, left: 0)), "a redraw masks nothing")
        // The third case is a sheet whose own state never said that the app was left.
        #expect(!reveal.shows(on: memory.screen(isActive: away.active, isCaptured: away.captured, left: away.left)))
        let back = memory.screen(isActive: true, isCaptured: false, left: away.left)
        #expect(!reveal.shows(on: back))
        reveal.toggle(on: back)
        #expect(reveal.shows(on: back))
    }

    /// protects: what is shown of a key is its own letters: no lower case over the question that names two keys, and none over the
    /// field of the key card at send, whose words are drawn in it.
    @Test func noKeyIsDrawnInLowerCase() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("teemoon/Views")
        func lines(_ file: String) throws -> [Substring] {
            try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8).split(separator: "\n")
        }
        let question = try #require(try lines("Settings/AddKeysView.swift").first { $0.contains("Text(question)") })
        #expect(!question.contains("textCase"))
        for file in ["Settings/AddKeysView.swift", "Settings/AddSetupForm.swift", "Chat/WebSearchOffer.swift"] {
            for line in try lines(file) where line.contains("KeyMask.") { #expect(!line.contains("textCase"), "\(file): \(line)") }
        }
        let card = try String(contentsOf: views.appendingPathComponent("Chat/KeyFixCard.swift"), encoding: .utf8)
        let field = try #require(card.range(of: "private var keyField")), after = try #require(card.range(of: "private var pasteButton"))
        #expect(card[field.lowerBound..<after.lowerBound].contains(".textCase(nil)"))
    }

    /// protects: every screen with a key field follows that one rule, read in the body that draws it. KeyPageMaskingUITests
    /// walks the four; this one finds a fifth.
    @Test func everyScreenThatCanShowAKeyFollowsTheRule() throws {
        guard TestFixture.sourceTreeAvailable() else { return }
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("teemoon/Views")
        let files = try #require(FileManager.default.enumerator(at: views.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        var found: Set<String> = []
        for file in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("SecureField(") || source.contains("KeyReveal()") else { continue }
            found.insert(file.lastPathComponent)
            #expect(source.contains("@ReadsKeyScreen private var keyScreen"), "\(file.lastPathComponent)")
            #expect(source.contains(".shows(") && source.contains(".toggle(") && (source.contains(".hideAll() }") || source.contains(".hide(row.id) }")), "\(file.lastPathComponent)")
        }
        #expect(found == ["AddKeysView.swift", "AddSetupForm.swift", "SearchSettingsView.swift", "KeyFixCard.swift"])
    }

    /// protects: no paste's requests outlive its rows: a new paste and dropped rows cut them off.
    @Test func pastingAgainCancelsTheChecksThatAreOut() async throws {
        let wire = GateWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        let first = Task { await m.checkAll() }
        while wire.asked.isEmpty { await Task.yield() }
        m.clear()
        await first.value
        #expect(wire.cancelled == 1 && m.rows.isEmpty)
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        let second = Task { await m.checkAll() }
        while wire.asked.count < 2 { await Task.yield() }
        m.paste("GROQ_API_KEY=gsk_\(Self.key)\n")
        await second.value
        #expect(wire.cancelled == 2 && m.rows.count == 1 && m.rows[0].check == .idle)
    }

    // MARK: 4a. An open list

    /// protects: a wrong key at a provider that lists for anyone is refused, not saved as "couldn't check".
    @Test func aWrongKeyAtAnOpenListIsRefusedWhereMessagesGo() async throws {
        let wire = RequestWire { $0.httpMethod == "POST" ? (401, "{}") : (200, Self.list) }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("HF_TOKEN=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .rejected && m.saveCount == 0)
        #expect(wire.log == ["bearer /v1/models", "none /v1/models", "bearer /v1/chat/completions"])
        let send = try #require(wire.asked.last)
        #expect(send.httpBody == Data("{}".utf8), "no model and no message: nothing is billed")
        #expect(Set(wire.asked.compactMap(\.url?.host)) == ["router.huggingface.co"])
        #expect(KeyedRedirectGuard.delegate(for: send) is RefusesRedirects)
    }

    /// protects: "key works" is never made up. Only a refusal is taken from the send address.
    @Test(arguments: [200, 400, 403, 404, 500])
    func anyOtherAnswerThereLeavesTheKeyUnchecked(status: Int) async {
        let (m, store) = model(RequestWire { $0.httpMethod == "POST" ? (status, "{}") : (200, Self.list) })
        defer { cleanUp(store) }
        m.paste("HF_TOKEN=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .couldNotCheck && m.saveCount == 1)
    }

    /// protects: a list that refuses the keyless ask has said all there is: the key is sent once.
    @Test func aClosedListIsNotAskedAtItsSendAddress() async {
        let wire = RequestWire { KeyedListWire.keyed($0) ? (200, Self.list) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .works && wire.log == ["bearer /v1/models", "none /v1/models"])
    }

    // MARK: 4b. x-api-key

    /// protects: a good key is not refused because its server reads it from another header, and the setup sends it there.
    @Test func aServerThatWantsXAPIKeyIsAskedAgainAndSavedSo() async throws {
        let wire = RequestWire { RequestWire.carried($0) == "x-api-key" ? (200, Self.list) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste(Self.acme)
        #expect(await m.checkPasted())
        #expect(m.rows[0].check == .works)
        #expect(wire.log == ["bearer /v1/models", "x-api-key /v1/models", "none /v1/models"])
        #expect(wire.asked.allSatisfy { $0.url?.host == "llm.acme.example" && !$0.httpShouldHandleCookies })
        // KeyedRequestsKeepToOriginTests reads that the guard is there; here it is the second ask's delegate.
        #expect(KeyedRedirectGuard.delegate(for: wire.asked[1]) === KeyedRedirectGuard.shared)
        #expect(try m.save() == 1)
        let saved = try #require(store.providers.first)
        #expect(saved.authHeaderName == "x-api-key" && saved.endpoint == "https://llm.acme.example/v1/chat/completions")
    }

    /// protects: a refused key is not saved by a list that anyone may read in the second header.
    @Test func anOpenListInTheOtherHeaderLeavesTheRefusal() async {
        let wire = RequestWire { RequestWire.carried($0) == "bearer" ? (401, "{}") : (200, Self.list) }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste(Self.acme)
        #expect(await m.checkPasted() == false)
        #expect(m.rows[0].check == .rejected && m.saveCount == 0)
        #expect(wire.log.count == 3)
    }

    /// protects: a key goes twice at most to a server that refuses it, and once to a provider whose header the table knows.
    @Test func aRefusedKeyIsAskedAboutTwiceAtMost() async {
        let wire = RequestWire { _ in (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste(Self.acme)
        #expect(await m.checkPasted() == false)
        #expect(m.rows[0].check == .rejected && wire.log == ["bearer /v1/models", "x-api-key /v1/models"])
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        #expect(m.rows[0].check == .rejected && wire.log.count == 3 && wire.log.last == "bearer /v1/models")
        _ = await ServerAPI.detect(baseURL: URL(string: "https://api.mistral.ai/v1")!, apiKey: Self.key, known: nil) { try await wire.data(for: $0) }
        #expect(wire.log.count == 4 && wire.log.last == "bearer /v1/models", "nor by the custom server form")
        m.paste("OPENAI_API_KEY=\(Self.key)\nOPENAI_BASE_URL=https://api.x.ai/v1\n")
        #expect(await m.checkPasted() == false)
        #expect(wire.log.count == 5, "grok takes Bearer")
    }

    /// protects: a server that is Messages by its list is saved as one, and a key already there is asked about first.
    @Test func aMessagesListIsSavedAsMessagesAfterAskingToReplace() async throws {
        let wire = RequestWire { KeyedListWire.keyed($0) ? (200, Self.messagesList) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        try store.connectProvider(Provider(name: "work", endpoint: "https://llm.acme.example/v1/messages", model: "m", authHeaderName: "x-api-key"),
                                  apiKey: "old-key-of-this-server-0001")
        m.paste(Self.acme)
        #expect(m.saveCount == 1)
        #expect(await m.checkPasted() == false, "the answer changed what there is to save")
        #expect(m.replaceQuestion(m.rows[0]) == "replace your llm.acme.example key …0001 with …6789?")
        #expect(try m.save() == 0)
        m.decideReplace(0, replace: true)
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
        #expect(store.credential(forEndpoint: "https://llm.acme.example/v1/messages") == Self.key)
        #expect(store.providers.count == 1 && store.providers.first?.name == "work")
    }

    /// protects: an address that says chat completions is taken at its word, whatever its list looks like.
    @Test func anAddressThatSaysChatStaysChat() async throws {
        let wire = RequestWire { KeyedListWire.keyed($0) ? (200, Self.messagesList) : (401, "{}") }
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("ACME_API_KEY=\(Self.key)\nACME_API_URL=https://llm.acme.example/v1/chat/completions\n")
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
        #expect(store.providers.first?.endpoint == "https://llm.acme.example/v1/chat/completions")
        #expect(wire.log == ["bearer /v1/models", "none /v1/models"])
    }

    // MARK: 4c. The page comes back

    /// protects: a check cut off by the background is made again, not left spinning or read as "couldn't check".
    @Test func checksCutOffInTheBackgroundAreMadeAgain() async {
        let wire = GateWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        let first = Task { await m.checkAll() }
        while wire.asked.isEmpty { await Task.yield() }
        m.sceneInBackground(true)
        await first.value
        #expect(wire.cancelled == 1 && m.rows[0].check == .idle)
        await m.checkAll()
        #expect(wire.asked.count == 1, "nothing is sent from the background")
        wire.open()
        m.sceneInBackground(false)
        await m.checkAll()
        #expect(m.rows[0].check == .works && m.checksFinished == 1)
    }

    /// protects: the same for a page that slid away and came back; its keys are still there.
    @Test func checksCutOffByLeavingAreMadeAgainWhenThePageComesBack() async {
        let wire = GateWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste((0..<20).map { "xai-TESTxTESTxTESTxTEST\(String(format: "%04d", $0))abcdef" }.joined(separator: "\n"))
        let first = Task { await m.checkAll() }
        while wire.asked.count < AddKeysModel.maxChecksAtOnce { await Task.yield() }
        m.leave()
        await first.value
        #expect(m.rows.allSatisfy { $0.check == .idle } && wire.asked.count == AddKeysModel.maxChecksAtOnce)
        wire.open()
        #expect(m.returned())
        await m.checkAll()
        #expect(m.rows.count == 20 && m.rows.allSatisfy { $0.check == .works })
    }

    /// protects: nothing is saved by a tap whose page went away, and the next tap asks the pasted address afresh.
    @Test func aSaveTapCutOffAsksAgainOnTheNextTap() async throws {
        let wire = GateWire()
        let (m, store) = model(wire)
        defer { cleanUp(store) }
        m.paste(Self.acme)
        let tap = Task { await m.checkPasted() }
        while wire.asked.isEmpty { await Task.yield() }
        m.leave()
        #expect(await m.checkPasted() == false, "a tap after leaving asks nobody")
        #expect(m.returned())
        #expect(await tap.value == false)
        #expect(m.rows[0].notice == .pastedAddress(host: "llm.acme.example", waiting: true) && wire.asked.count == 1)
        #expect(try m.save() == 0)
        wire.open()
        #expect(await m.checkPasted())
        #expect(try m.save() == 1)
    }

    // MARK: 4d. "your text says china"

    /// protects: the page never says the text says "china" when it doesn't. Android's own cases.
    @Test(arguments: [("# 月之暗面\nMOONSHOT_API_KEY=KEY", false), ("# api.moonshot.cn\nMOONSHOT_API_KEY=KEY", false),
                      ("月之暗面 key: sk-KEY", false), ("# 月之暗面 https://china.example.com/v1\nMOONSHOT_API_KEY=KEY", false),
                      ("# 月之暗面 chinatown\nMOONSHOT_API_KEY=KEY", false), ("# 月之暗面 China\nMOONSHOT_API_KEY=KEY", true),
                      ("# moonshot (china) api.moonshot.cn\nMOONSHOT_API_KEY=KEY", true), ("月之暗面（中国）：sk-KEY", true)])
    func aRegionIsSaidOnlyWhenTheTextSaysIt(paste: String, says: Bool) async throws {
        let (m, store) = model(RequestWire { _ in (401, "{}") })
        defer { cleanUp(store) }
        m.paste(paste.replacingOccurrences(of: "KEY", with: Self.key).replacingOccurrences(of: "API_\(Self.key)", with: "API_KEY"))
        if case .service? = m.rows[0].question { await m.answer(0, .hinted) }
        guard case .region(_, let picked, let said)? = m.rows[0].question else { Issue.record("no region question"); return }
        #expect(picked?.region == "china", "it is still suggested")
        #expect(said == says)
    }

    @Test func aLongLineOfMarksIsReadQuicklyForChina() {
        let took = ContinuousClock().measure {
            _ = KeyPaste.redact("月之暗面 \(String(repeating: "a:", count: 80_000))\nMOONSHOT_API_KEY=\(Self.key)")
        }
        #expect(took < .seconds(3), "took \(took)")
    }

    // MARK: 5. Nothing kept

    /// protects: once the page is gone no found key stays in its model, and no request holding one stays out.
    @Test func leavingDropsTheFoundKeys() async throws {
        let wire = GateWire()
        let (m, store) = model(wire, keepsKeys: .zero)
        defer { cleanUp(store) }
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        let checking = Task { await m.checkAll() }
        while wire.asked.isEmpty { await Task.yield() }
        m.leave()
        await checking.value
        #expect(wire.cancelled == 1)
        for _ in 0..<500 where !m.rows.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(m.rows.isEmpty && m.saveCount == 0)
        #expect(!m.returned(), "the page starts empty")
    }

    /// protects: a saved key isn't sent for a list its check has just read: that list names the model, and the page may be gone.
    @Test func aSavedServersModelComesFromTheListItsCheckRead() async throws {
        let wire = RequestWire { KeyedListWire.keyed($0) ? (200, #"{"object":"list","data":[{"id":"mistral-large","object":"model"},{"id":"b","object":"model"}]}"#) : (401, "{}") }
        let (m, store) = model(wire, keepsKeys: .zero)
        defer { cleanUp(store) }
        let asked = LockedBox(0)
        m.catalogStore = LiveCatalogStore(directory: nil, list: { _, _, _, _ in asked.value += 1; return .failed(.unauthorized) })
        m.paste("MISTRAL_API_KEY=\(Self.key)\n")
        await m.checkAll()
        m.startWith(m.rows[0].models[0], for: 0)
        #expect(try m.save() == 1)
        m.leave()
        for _ in 0..<500 where !m.rows.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(m.rows.isEmpty)
        await m.listing?.value
        #expect(store.providers.first?.model == "mistral-large")
        #expect(asked.value == 0 && wire.asked.filter(KeyedListWire.keyed).count == 1, "the key went out again")
        let setup = try #require(store.providers.first)
        #expect(m.catalogStore.models(for: setup, apiKey: Self.key).map(\.id) == ["mistral-large", "b"], "the where sheet has the list")
    }

    /// protects: nothing of a key under 16 characters is shown.
    @Test func aShortKeyShowsNothingInTheReplaceQuestion() {
        #expect(KeyAddCopy.replace("mistral", old: "abc1234", new: Self.key) == "replace your mistral key ••• with …6789?")
        #expect(KeyAddCopy.replace("Mistral", old: "TESTtest01abcdef01234a1Bc", new: "TESTtest01abcdef0123XyZ9")
                == "replace your mistral key …a1Bc with …XyZ9?", "the key's own letters (2026-12-27)")
        #expect(KeyMask.ending(String(repeating: "a", count: 15)) == "•••" && KeyMask.ending(String(repeating: "a", count: 16)) == "…aaaa")
    }
}
