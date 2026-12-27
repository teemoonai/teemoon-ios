import Foundation
import SwiftData
import Testing
@testable import teemoon

///, end to end below the views: a reply carries the offer card, the
/// user adds a key in Settings → search instead of in the card, and closing the
/// sheet hands back the question to re-ask — or nothing.
///
/// The wiring under test: `ChatViewModel`'s epilogue raises the offer through
/// `ChatGeneration.attachPendingOffer(to:question:)`; `SearchSettingsView`'s
/// `BraveKeyCheckRun` checks through `ChatGeneration.checkSearchKey`, which records
/// a `.valid` answer; `ChatView` closes the sheet into
/// `ChatViewModel.searchRetryAfterSettings` and `retry(from:)`.
///
/// Before this, `ChatGeneration.pendingSearchRetry` was read on sheet close but
/// never set by anything, so only the card's own key field ever re-asked.
///
/// In-memory store, no network: the Brave key check is `HeldCheck`, which answers
/// only when told to.
@Suite("Search key retry · from settings", .serialized)
@MainActor
struct SearchKeyRetryFromSettingsTests {

    private let key = "BSAvalidkey1234567890"

    /// A question, then the reply that carries the offer card for it.
    @MainActor private struct Rig {
        let container: ModelContainer
        let thread: teemoon.Thread
        let question: Message
        let reply: Message
        /// The current place, and the one the fixture's question was asked of.
        let store: ProviderStore
        let place: Provider
        let llm = ChatGeneration()
        let vm = ChatViewModel.offline()

        var context: ModelContext { container.mainContext }

        func add(_ role: Role, _ content: String, after seconds: TimeInterval) throws -> Message {
            let message = Message(role: role, content: content, thread: thread)
            message.timestamp = question.timestamp.addingTimeInterval(seconds)
            context.insert(message)
            try context.save()
            thread.invalidateSortedMessages()
            return message
        }
    }

    /// A key check that is still running until `answer` is called.
    @MainActor final class HeldCheck {
        private(set) var calls: [String] = []
        private var waiters: [CheckedContinuation<BraveWebSearchTool.KeyCheck, Never>] = []

        func run(_ key: String) async -> BraveWebSearchTool.KeyCheck {
            calls.append(key)
            return await withCheckedContinuation { waiters.append($0) }
        }

        func answer(_ result: BraveWebSearchTool.KeyCheck) {
            let pending = waiters
            waiters = []
            for waiter in pending { waiter.resume(returning: result) }
        }

        func started() async {
            for _ in 0..<500 where waiters.isEmpty { await Task.yield() }
        }
    }

    private func rigWithOffer() throws -> Rig {
        let container = try TestStore.keep(ModelContainer(
            for: teemoon.Thread.self, Message.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
        let context = container.mainContext
        let thread = teemoon.Thread()
        context.insert(thread)
        let question = Message(role: .user, content: "who won the match last night", thread: thread)
        // In the past: the turn sends from sortedMessages and sends nothing unless a user message is last,
        // so a fixture reply dated after "now" would silence the epilogue test's turn.
        question.timestamp = Date().addingTimeInterval(-60)
        context.insert(question)
        let reply = Message(role: .assistant, content: "I can't look that up without web search.", thread: thread)
        reply.timestamp = question.timestamp.addingTimeInterval(1)
        context.insert(reply)
        try context.save()
        thread.invalidateSortedMessages()

        let store = ProviderStore(inMemory: true)
        store.currentProviderID = store.addProvider(
            Provider(name: "fixture", endpoint: "http://127.0.0.1:8/v1", model: "m", requiresAPIKey: false)
        ).uuidString
        let place = try #require(store.activeProvider)
        let rig = Rig(container: container, thread: thread, question: question, reply: reply, store: store, place: place)
        // What the epilogue does once the keyless web_search call has been seen.
        rig.llm.unconfiguredSearchQuery = "match result last night"
        rig.llm.unconfiguredSearchThreadID = thread.id
        rig.llm.attachPendingOffer(
            to: reply.id,
            question: PendingSearchRetry(threadID: thread.id, userMessageID: question.id, askedOf: place)
        )
        return rig
    }

    @Test func aKeyAddedInSettingsRetriesThePendingQuestion() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        #expect(rig.llm.offerByMessageID[rig.reply.id] != nil, "the card is showing")

        rig.llm.searchKeyRetry.keyAccepted(key)  // SearchSettingsView, check == .valid
        let due = rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place)

        #expect(due?.id == rig.question.id)
    }

    @Test func retriesExactlyOnce() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        rig.llm.searchKeyRetry.keyAccepted(key)

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) != nil)
        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
    }

    /// The question still exists, so the pre- check (thread + message exists)
    /// would have rewound the thread past the newer exchange.
    @Test func noRetryWhenANewerQuestionWasAsked() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        _ = try rig.add(.user, "never mind, what's the weather", after: 2)
        _ = try rig.add(.assistant, "Sunny.", after: 3)
        rig.llm.searchKeyRetry.keyAccepted(key)

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
    }

    /// Replies after the question do not move it on: `retry(from:)` deletes them.
    @Test func repliesAfterTheQuestionDoNotBlockTheRetry() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        _ = try rig.add(.assistant, "a second reply", after: 2)
        rig.llm.searchKeyRetry.keyAccepted(key)

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place)?.id == rig.question.id)
    }

    /// protects: a key saved in settings never replaces a turn on its way: one in its stop wait or key wait, or held back by the ask, has not
    /// reached the engine yet (2026-12-26). Before, only a running engine kept the old question where it was.
    @Test func noRetryWhileATurnIsUnderWay() throws {
        for isUnderWay in [false, true] {
            let rig = try rigWithOffer()
            defer { withExtendedLifetime(rig.container) {} }
            rig.llm.searchKeyRetry.keyAccepted(key)
            if isUnderWay { rig.vm.generatingThreadID = rig.thread.id }
            #expect(!rig.llm.running, "precondition: nothing runs")
            let due = rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place)
            #expect(due?.id == (isUnderWay ? nil : rig.question.id))
        }
    }

    /// Another chat on screen (the offer's thread opened elsewhere, or deleted) never receives it.
    @Test func noRetryInAnotherThread() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        rig.llm.searchKeyRetry.keyAccepted(key)
        let other = teemoon.Thread()
        rig.context.insert(other)

        #expect(rig.vm.searchRetryMessage(in: other, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
        #expect(rig.vm.searchRetryMessage(in: nil, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
    }

    /// The offer's thread is not on screen (deleted, or the user moved on):
    /// closing Settings must not spend a Brave request on its behalf.
    @Test func closingSettingsInAnotherThreadSendsNoCheck() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)
        let other = teemoon.Thread()
        rig.context.insert(other)

        #expect(await rig.vm.searchRetryAfterSettings(thread: { other }, llm: rig.llm, currentKey: { key }, currentPlace: { rig.place }) == nil)
        #expect(await rig.vm.searchRetryAfterSettings(thread: { nil }, llm: rig.llm, currentKey: { key }, currentPlace: { rig.place }) == nil)
        #expect(held.calls.isEmpty)
        #expect(rig.llm.searchKeyRetry.pending != nil, "its card is still showing in its own thread")
    }

    @Test func noRetryWhileSomethingIsGenerating() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        rig.llm.searchKeyRetry.keyAccepted(key)
        rig.llm.running = true

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
        rig.llm.running = false
        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil,
                "consumed: a turn that finishes later must not be followed by a surprise re-ask")
    }

    /// No `keyAccepted`: the check came back rejected, out of credit, or never ran.
    @Test func anInvalidKeyDoesNotRetry() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: "BSAtypo", currentPlace: rig.place) == nil)
    }

    @Test func aKeyRemovedBeforeReturnDoesNotRetry() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        rig.llm.searchKeyRetry.keyAccepted(key)

        let settings = AppSettings()
        settings.braveGroundingEnabled = false  // or the key cleared: groundingAPIKey is nil either way
        #expect(settings.groundingAPIKey == nil)
        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: settings.groundingAPIKey, currentPlace: rig.place) == nil)
    }

    /// The card's own key field already re-asked (`onRetryAfterSetup`); closing
    /// Settings afterwards must not ask a second time.
    @Test func theOfferCardsRetryIsNotRepeatedBySettings() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }

        rig.llm.offerAnsweredInCard(messageID: rig.reply.id, inThread: rig.thread.id)
        #expect(rig.llm.offerByMessageID[rig.reply.id] == nil)
        rig.llm.searchKeyRetry.keyAccepted(key)  // the same key re-checked in Settings

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
    }

    /// Both decline routes go through `declineOffer`: the card's dismiss and the
    /// error card's "turn off web search & retry".
    @Test func aDismissedOfferIsNotRetried() throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }

        rig.llm.declineOffer(inThread: rig.thread.id, messageIDs: [rig.question.id, rig.reply.id])
        rig.llm.searchKeyRetry.keyAccepted(key)

        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place) == nil)
    }

    // MARK: - The sheet closes while the key check is still running

    /// The common path: paste, tap done. The field's release starts the check,
    /// and the sheet is gone before Brave answers.
    @Test func aCheckStillRunningWhenTheSheetClosesRetriesOnceItReturnsValid() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        let field = Task { await rig.llm.checkSearchKey(key) }  // SearchSetupSections, focus released
        await held.started()
        let close = Task {                                        // ChatView, showSettings → false
            await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, currentKey: { key }, currentPlace: { rig.place })
        }
        for _ in 0..<50 { await Task.yield() }
        #expect(rig.llm.searchKeyRetry.pending != nil, "nothing is decided before Brave answers")

        held.answer(.valid)
        #expect(await close.value?.id == rig.question.id)
        #expect(await field.value == .valid)
        #expect(held.calls == [key], "the close waits on the field's request, it does not send a second one")
        #expect(await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, currentKey: { key }, currentPlace: { rig.place }) == nil,
                "retried once")
    }

    /// Done tapped with the field still focused: focus may only be released after
    /// the sheet's close has been seen, so the close starts the check itself.
    @Test func aKeyNeverCheckedBeforeTheSheetClosesIsCheckedThenRetried() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        let close = Task {
            await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, currentKey: { key }, currentPlace: { rig.place })
        }
        await held.started()
        let lateField = Task { await rig.llm.checkSearchKey(key) }  // the release arriving after the close
        for _ in 0..<50 { await Task.yield() }
        held.answer(.valid)

        #expect(await close.value?.id == rig.question.id)
        #expect(await lateField.value == .valid)
        #expect(held.calls == [key])
    }

    @Test func aCheckThatReturnsRejectedAfterTheSheetClosesDoesNotRetry() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        let close = Task {
            await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, currentKey: { "BSAtypo" }, currentPlace: { rig.place })
        }
        await held.started()
        held.answer(.rejected)

        #expect(await close.value == nil)
        #expect(rig.llm.searchKeyRetry.pending != nil, "the card is still showing; a valid key may still answer it")
    }

    // MARK: - Through the real AppSettings, search chip off ( in 1.2.1)

    /// Settings as a keyless user has them: chip off, no key. Writes the shared Brave keychain
    /// item, so `restore` puts back whatever the simulator had.
    private func keylessSettings() -> (settings: AppSettings, restore: () -> Void) {
        let suite = "SearchKeyRetryFromSettings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let promptURL = FileManager.default.temporaryDirectory.appending(path: "\(suite).txt")
        let settings = AppSettings(defaults: defaults, promptFile: SystemPromptFile(url: promptURL))
        let prior = Keychain.load(for: BraveWebSearchTool.keychainKey)
        settings.braveSearchKey = ""
        settings.braveGroundingEnabled = false
        return (settings, {
            if let prior { try? Keychain.save(prior, for: BraveWebSearchTool.keychainKey) }
            else { try? Keychain.delete(for: BraveWebSearchTool.keychainKey) }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: promptURL)
        })
    }

    /// The field's release as `SearchSetupSections` runs it: only a `.valid` answer lights the chip.
    private func releaseField(_ key: String, llm: ChatGeneration, settings: AppSettings) -> Task<Void, Never> {
        let run = BraveKeyCheckRun()
        let checker = llm.searchKeyChecker
        return Task { if await run.check(key, using: checker) == .valid { settings.braveGroundingEnabled = true } }
    }

    /// "set it up" from the card, paste, Done: the sheet closes while Brave is still checking and
    /// `groundingAPIKey` is still nil (chip off). 1.2.1 waited on nothing, kept the offer, and
    /// re-asked on a later, unrelated Settings close.
    @Test func chipOffKeyPastedDoneBeforeBraveAnswersRetriesOnceThenNever() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        settings.braveSearchKey = key
        #expect(settings.groundingAPIKey == nil, "the chip is still off while Brave checks")
        let field = releaseField(key, llm: rig.llm, settings: settings)
        await held.started()
        let close = Task { await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings, providers: rig.store) }
        for _ in 0..<50 { await Task.yield() }

        held.answer(.valid)
        await field.value
        #expect(await close.value?.id == rig.question.id, "the close waits for Brave and asks the waiting question")
        #expect(settings.groundingAPIKey == key)
        #expect(held.calls == [key], "the close shares the field's request")

        // Later, Settings opened and closed for something unrelated.
        #expect(await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings, providers: rig.store) == nil)
        #expect(held.calls == [key])
    }

    /// The same, but the user asked something else before Brave answered: no rewind past it.
    @Test func chipOffKeyPastedThenANewQuestionBeforeBraveAnswersDoesNotRetry() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        settings.braveSearchKey = key
        let field = releaseField(key, llm: rig.llm, settings: settings)
        await held.started()
        let close = Task { await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings, providers: rig.store) }
        for _ in 0..<50 { await Task.yield() }
        _ = try rig.add(.user, "never mind, what's the weather", after: 2)

        held.answer(.valid)
        await field.value
        #expect(await close.value == nil)
        #expect(await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings, providers: rig.store) == nil,
                "consumed: a later close does not ask it either")
    }

    /// Done with the field still focused and the chip off: the close checks the saved key itself.
    @Test func chipOffKeyNeverCheckedBeforeTheSheetClosesIsCheckedThenRetried() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        settings.braveSearchKey = key
        let close = Task { await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings, providers: rig.store) }
        await held.started()
        held.answer(.valid)

        #expect(await close.value?.id == rig.question.id)
        #expect(settings.groundingAPIKey == key, "a key Brave accepted turns search on, as the field does")
        #expect(held.calls == [key])
    }

    /// A rejected key leaves the chip off and the offer waiting, as before.
    @Test func chipOffRejectedKeyDoesNotRetryOrTurnSearchOn() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        settings.braveSearchKey = "BSAtypo"
        let close = Task { await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings, providers: rig.store) }
        await held.started()
        held.answer(.rejected)

        #expect(await close.value == nil)
        #expect(settings.groundingAPIKey == nil)
        #expect(rig.llm.searchKeyRetry.pending != nil)
    }

    /// No offer waiting: closing Settings must not spend a Brave request.
    @Test func closingSettingsWithNoOfferSendsNoCheck() async throws {
        let llm = ChatGeneration()
        let held = HeldCheck()
        llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        #expect(await ChatViewModel.offline().searchRetryAfterSettings(thread: { nil }, llm: llm, currentKey: { key }, currentPlace: { nil }) == nil)
        #expect(held.calls.isEmpty)
    }

    /// The settings field's own `BraveKeyCheckRun` must check through `llm`, or a
    /// `.valid` answer it gets never reaches the retry.
    @Test func theSettingsFieldsCheckRecordsTheAcceptedKey() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        rig.llm.searchKeyCheck = SearchKeyCheck(run: { _ in .valid })
        let field = BraveKeyCheckRun(checker: { _ in
            Issue.record("the settings field must check through ChatGeneration")
            return .rejected
        })

        #expect(await field.check(key, using: rig.llm.searchKeyChecker) == .valid)
        #expect(field.result == .valid)
        #expect(rig.llm.searchKeyRetry.acceptedKey == key)
        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: rig.place)?.id == rig.question.id)
    }

    // MARK: - The epilogue records the right question

    /// Keyless `web_search` on the first request, a refusal on the second: the
    /// shape of a real turn that raises the card.
    final class KeylessSearchTurn: GenerationTransport, @unchecked Sendable {
        private let calls = LockedBox(0)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.value += 1
            if calls.value == 1 {
                var call = ToolCallState(); call.id = "c1"; call.name = "web_search"
                call.arguments = #"{"query":"who scored last night"}"#
                return TurnOutput(content: "", toolCalls: [0: call])
            }
            onPartialContent("I can't look that up right now.")
            return TurnOutput(content: "I can't look that up right now.")
        }
    }

    @Test func theEpilogueRecordsTheQuestionTheKeylessSearchCameFrom() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        // The fixture's offer is the OLDER one; this turn must replace it.
        let store = ProviderStore(inMemory: true)
        let provider = Provider(name: "p", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.addProvider(provider)
        store.currentProviderID = provider.id.uuidString
        let settings = AppSettings()
        settings.braveGroundingEnabled = false  // groundingAPIKey nil → the keyless tool is attached
        rig.llm.isNetworkSatisfied = { true }   // offline + keyless raises no card
        rig.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: KeylessSearchTurn(), priorMessages: prior, events: events)
        }

        rig.vm.prompt = "and who scored?"
        var current: teemoon.Thread? = rig.thread
        rig.vm.generate(currentThread: &current, modelContext: rig.context, settings: settings,
                        providers: store, session: ConfidentialSession(providers: store), llm: rig.llm)
        for _ in 0..<250 where rig.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }

        let sorted = rig.thread.sortedMessages
        let asked = try #require(sorted.last(where: { $0.role == .user }))
        let reply = try #require(sorted.last)
        #expect(reply.id != rig.reply.id, "the turn ran: its reply sorts after the fixture's")
        #expect(asked.content == "and who scored?")
        #expect(reply.role == .assistant)
        #expect(rig.llm.offerByMessageID[reply.id] == "who scored last night", "the card is on this turn's reply")
        let askedPlace = try #require(store.activeProvider)
        #expect(rig.llm.searchKeyRetry.pending == PendingSearchRetry(
            threadID: rig.thread.id, userMessageID: asked.id, askedOf: askedPlace
        ), "the place is the one the turn was sent to")
        #expect(rig.llm.searchKeyRetry.pending?.endpointKey == "http://127.0.0.1:9/v1", "its endpoint included")
        #expect(asked.id != rig.question.id)

        rig.llm.searchKeyRetry.keyAccepted(key)
        #expect(rig.vm.searchRetryMessage(in: rig.thread, llm: rig.llm, currentKey: key, currentPlace: askedPlace)?.id == asked.id)
    }

    // MARK: - A stored key with search switched off (1.2.1 audit F-1)

    /// Brave's key check, answered here with 200. Every request the check would have sent is kept.
    final class BraveRequests: HTTPClient, @unchecked Sendable {
        let seen = LockedBox<[URLRequest]>([])
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            seen.value = seen.value + [request]
            return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    /// The real key check over a transport that only records: a key Brave would accept.
    private func recordBrave(_ llm: ChatGeneration) -> BraveRequests {
        let brave = BraveRequests()
        llm.searchKeyCheck = SearchKeyCheck(run: { await BraveWebSearchTool.checkKey($0, http: brave) })
        return brave
    }

    /// Audit F-1, introduced by the fix: a key stored long ago, the web chip switched off, a
    /// cloud model's offer waiting. Settings opened and closed for something else checked that key with
    /// Brave, lit the chip and re-asked with live search: the off switch undone with no tap, and queries
    /// built from the question sent to Brave. 2026-12-16: a close acts only on a key added or changed
    /// in that visit.
    @Test func aStoredKeyWithSearchOffIsLeftAloneWhenSettingsCloses() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        settings.braveSearchKey = key
        #expect(settings.searchKeyTurnedOff, "a key is stored and the user has search off")
        let brave = recordBrave(rig.llm)
        let waiting = rig.llm.searchKeyRetry

        for visit in 1...2 {
            rig.vm.settingsOpened(llm: rig.llm, settings: settings)
            let reAsked = await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm,
                                                                settings: settings, providers: rig.store)

            #expect(brave.seen.value.isEmpty, "visit \(visit): no request to Brave for a key nobody touched")
            #expect(!settings.braveGroundingEnabled, "visit \(visit): the chip stays off")
            #expect(reAsked == nil, "visit \(visit): nothing is re-asked")
            #expect(rig.llm.searchKeyRetry == waiting, "visit \(visit): the offer waits as it was")
        }
    }

    /// The other half of the rule, and itself with a key already stored: the key was replaced in
    /// this visit, so the close checks it, turns search on and re-asks. Once.
    @Test func aStoredKeyChangedInTheVisitIsCheckedAndReAsksOnce() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        settings.braveSearchKey = "BSAoldkey0987654321"
        #expect(settings.searchKeyTurnedOff)
        let brave = recordBrave(rig.llm)

        rig.vm.settingsOpened(llm: rig.llm, settings: settings)
        settings.braveSearchKey = key
        let reAsked = await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm,
                                                            settings: settings, providers: rig.store)

        #expect(reAsked?.id == rig.question.id)
        #expect(settings.groundingAPIKey == key, "a key Brave accepted turns search on, as the field does")
        #expect(brave.seen.value.map { $0.value(forHTTPHeaderField: "X-Subscription-Token") } == [key],
                "one check, of the new key")

        // Later, Settings opened and closed for something unrelated.
        rig.vm.settingsOpened(llm: rig.llm, settings: settings)
        #expect(await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm,
                                                      settings: settings, providers: rig.store) == nil, "once")
        #expect(brave.seen.value.count == 1)
    }

    // MARK: - 1.2.1 delta audit

    /// A visit that only flips the switch changes no key, so its close re-asks nothing, even with a key Brave
    /// already accepted for the waiting question: the switch is not a send.
    @Test func aSwitchOnlyVisitDoesNotReAskAWaitingQuestion() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        settings.braveSearchKey = key
        rig.llm.searchKeyRetry.keyAccepted(key)
        let waiting = rig.llm.searchKeyRetry
        let brave = recordBrave(rig.llm)

        rig.vm.settingsOpened(llm: rig.llm, settings: settings)
        settings.braveGroundingEnabled = true
        rig.llm.searchKeyVisit.searchSwitched(on: true)
        let reAsked = await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm,
                                                            settings: settings, providers: rig.store)

        #expect(reAsked == nil, "a switch flip re-asked the waiting question")
        #expect(brave.seen.value.isEmpty)
        #expect(rig.llm.searchKeyRetry == waiting, "the offer still waits for a key change")
    }

    /// A changed key Brave rejects: the field's release asked once, and the close reuses that answer.
    @Test func aChangedKeyBraveRejectsIsCheckedOnce() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let calls = LockedBox<[String]>([])
        rig.llm.searchKeyCheck = SearchKeyCheck(run: { calls.value = calls.value + [$0]; return .rejected })

        rig.vm.settingsOpened(llm: rig.llm, settings: settings)
        settings.braveSearchKey = "BSAtypo"
        #expect(await rig.llm.checkSearchKey("BSAtypo") == .rejected)   // the field's release
        let reAsked = await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm,
                                                            settings: settings, providers: rig.store)

        #expect(reAsked == nil)
        #expect(calls.value == ["BSAtypo"], "the close asked Brave about the same key a second time")
        #expect(settings.groundingAPIKey == nil)
        #expect(rig.llm.searchKeyRetry.pending != nil, "the card still waits for a key Brave accepts")
    }

    /// Paste, switch off while Brave checks, close: the pass neither switches search on (field or close) nor re-asks.
    @Test func aSwitchOffInTheVisitWinsOverAPass() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)
        let run = BraveKeyCheckRun()

        rig.vm.settingsOpened(llm: rig.llm, settings: settings)
        run.fieldOpened(storedKey: settings.braveSearchKey)
        settings.braveSearchKey = key
        let checker = rig.llm.searchKeyChecker
        let field = Task { if await run.fieldReleased(key, using: checker) { settings.braveGroundingEnabled = true } }
        await held.started()
        // SearchSetupSections' switch, on and then off, forwarded to both visits.
        for on in [true, false] {
            settings.braveGroundingEnabled = on
            run.userSwitched(on, llm: rig.llm)
        }
        let close = Task { await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm,
                                                                 settings: settings, providers: rig.store) }
        for _ in 0..<50 { await Task.yield() }
        held.answer(.valid)
        await field.value

        #expect(await close.value == nil, "search is off, so nothing is re-asked with it")
        #expect(!settings.braveGroundingEnabled, "a pass undid the switch-off made in the same visit")
        #expect(held.calls == [key], "one check")
    }

    /// A check started in one visit and answered after the next opened: the new visit asks Brave itself.
    @Test func anAnswerFromAnEarlierVisitDoesNotSeedTheNext() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let held = HeldCheck()
        rig.llm.searchKeyCheck = SearchKeyCheck(run: held.run)

        rig.vm.settingsOpened(llm: rig.llm, settings: settings)
        let first = Task { await rig.llm.checkSearchKey("BSAtypo") }
        await held.started()
        rig.vm.settingsOpened(llm: rig.llm, settings: settings)   // closed and opened again meanwhile
        held.answer(.rejected)
        #expect(await first.value == .rejected)

        #expect(rig.llm.searchKeyVisit.answer(for: "BSAtypo") == nil, "the earlier visit's answer seeded this one")
    }

    // MARK: - The place the question was asked of

    /// A keyless turn asked of `asked`, the store's current place. Its offer is the pending one.
    @MainActor private struct AskedTurn {
        let store: ProviderStore
        let asked: Provider
        let question: Message
    }

    private func askKeyless(_ rig: Rig, settings: AppSettings) async throws -> AskedTurn {
        let store = ProviderStore(inMemory: true)
        let place = Provider(name: "asked", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false)
        store.currentProviderID = store.addProvider(place).uuidString
        rig.llm.isNetworkSatisfied = { true }
        rig.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: KeylessSearchTurn(), priorMessages: prior, events: events)
        }
        rig.llm.searchKeyCheck = SearchKeyCheck(run: { _ in .valid })

        rig.vm.prompt = "and who scored?"
        var current: teemoon.Thread? = rig.thread
        rig.vm.generate(currentThread: &current, modelContext: rig.context, settings: settings,
                        providers: store, session: ConfidentialSession(providers: store), llm: rig.llm)
        for _ in 0..<250 where rig.vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }

        let question = try #require(rig.thread.sortedMessages.last(where: { $0.role == .user }))
        #expect(question.content == "and who scored?")
        #expect(rig.llm.searchKeyRetry.pending?.userMessageID == question.id, "the card is up for this question")
        let asked = try #require(store.activeProvider)
        return AskedTurn(store: store, asked: asked, question: question)
    }

    /// ChatView's close, as `runPendingSearchRetryIfReady` makes it. Non-nil is a send: ChatView
    /// hands the message straight to `retry(from:)`, which asks whatever place is current.
    private func closeSettings(_ rig: Rig, _ turn: AskedTurn, settings: AppSettings) async -> Message? {
        await rig.vm.searchRetryAfterSettings(thread: { rig.thread }, llm: rig.llm, settings: settings,
                                              providers: turn.store)
    }

    /// One Settings visit: a new place saved (saving makes it current), then a Brave key that Brave
    /// accepts, then Done. 1.2.1 re-asked through the new place, so the question, its photos and the
    /// chat history left the place they were asked of with no tap. The asked place here is a stub
    /// endpoint, not the phone model: the rule is the place's identity, not its kind.
    @Test func aPlaceAddedInTheSameSettingsVisitIsNotSentTheWaitingQuestion() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let turn = try await askKeyless(rig, settings: settings)
        let before = rig.thread.sortedMessages.map(\.id)

        let cloud = Provider(name: "cloud", endpoint: "https://cloud.invalid/v1", model: "big", requiresAPIKey: false)
        turn.store.currentProviderID = turn.store.addProvider(cloud).uuidString
        #expect(turn.store.activeProvider?.id != turn.asked.id, "the new place is current")
        settings.braveSearchKey = key

        #expect(await closeSettings(rig, turn, settings: settings) == nil, "nothing is sent to a place the question was not asked of")
        #expect(rig.llm.searchKeyRetry.pending == nil, "consumed: the user asks again if they want it there")
        #expect(rig.thread.sortedMessages.map(\.id) == before, "the question and its reply stay as they were")

        // Back on the asked place later: still no surprise re-ask.
        turn.store.currentProviderID = turn.asked.id.uuidString
        #expect(await closeSettings(rig, turn, settings: settings) == nil)
    }

    /// The asked place's model was changed in that visit: a different model is a different place.
    @Test func aModelChangedOnTheAskedPlaceIsNotSentTheWaitingQuestion() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let turn = try await askKeyless(rig, settings: settings)

        var edited = turn.asked
        edited.model = "another-model"
        turn.store.updateProvider(edited)
        #expect(turn.store.activeProvider?.id == turn.asked.id)
        #expect(turn.store.activeProvider?.model == "another-model")
        settings.braveSearchKey = key

        #expect(await closeSettings(rig, turn, settings: settings) == nil)
        #expect(rig.llm.searchKeyRetry.pending == nil)
    }

    /// The asked place's endpoint was edited in that visit. The record keeps its id and model, but
    /// the server behind it is one the user never asked: found by the Android port, 2026-12-16.
    @Test func anEndpointChangedOnTheAskedPlaceIsNotSentTheWaitingQuestion() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let turn = try await askKeyless(rig, settings: settings)
        let before = rig.thread.sortedMessages.map(\.id)

        var edited = turn.asked
        edited.endpoint = "https://elsewhere.invalid/v1"
        turn.store.updateProvider(edited)
        #expect(turn.store.activeProvider?.id == turn.asked.id, "same record")
        #expect(turn.store.activeProvider?.model == turn.asked.model, "same model")
        #expect(turn.store.activeProvider?.endpoint == "https://elsewhere.invalid/v1")
        settings.braveSearchKey = key

        #expect(await closeSettings(rig, turn, settings: settings) == nil, "nothing is sent to a server the question was not asked of")
        #expect(rig.llm.searchKeyRetry.pending == nil, "consumed: the user asks again if they want it there")
        #expect(rig.thread.sortedMessages.map(\.id) == before, "the question and its reply stay as they were")

        // The endpoint put back later: still no surprise re-ask.
        turn.store.updateProvider(turn.asked)
        #expect(await closeSettings(rig, turn, settings: settings) == nil)
    }

    /// itself, with the place unchanged: the key is the only thing that moved, so it re-asks.
    @Test func theSamePlaceIsStillAskedAgain() async throws {
        let rig = try rigWithOffer()
        defer { withExtendedLifetime(rig.container) {} }
        let (settings, restore) = keylessSettings()
        defer { restore() }
        let turn = try await askKeyless(rig, settings: settings)
        settings.braveSearchKey = key

        #expect(await closeSettings(rig, turn, settings: settings)?.id == turn.question.id)
        #expect(await closeSettings(rig, turn, settings: settings) == nil, "once")
    }
}
