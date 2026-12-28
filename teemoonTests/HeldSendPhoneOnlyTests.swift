//
//  HeldSendPhoneOnlyTests.swift
//  teemoonTests
//
//   held send, the held-send security review (2026-12-18). The maintainer's rule (2026-12-18): a question held for the phone
//  stays on the phone until a phone turn answers it. It never reaches a cloud or home-server place by any path (turn
//  history, title request, retry, re-verify-and-send), and its release carries no tools.
//    1 a released turn ran with web search      -> aReleasedTurnCarriesNoTools, aBackgroundReaskOfAHeldQuestionCarriesNoTools
//    2 the held question in another place's wire -> aCloudSendAfterAHoldNeverCarriesTheHeldQuestion,
//                                                  aRetryAfterAFailedCloudTurnLeavesTheHeldQuestionOut,
//                                                  aStoppedHoldStaysOffTheCloud, aCloudTitleNeverQuotesTheHeldQuestion,
//                                                  thePhoneOnlySetSurvivesARelaunch, phoneOnlyEndsOnAnswerRetryOrDelete,
//                                                  aHoldFromBeforeTheSetIsPhoneOnly
//    5 one chat, two phone models               -> eachModelReleasesOnlyItsOwnQuestions
//    6 refused before the release's turn         -> aReleaseWithPhotosTheModelCantSeeEndsNotSent,
//                                                  aReleaseThatCannotBeginEndsNotSent
//    7 a trust gate ends the hold                -> aGateThatEndsAHoldShowsNotSentWithTheRetry
//  (3, 4 are the downloader's: LocalModelDownloaderTests.)
//  The send-path review of round 3, 2026-12-18 (F1-F9; the maintainer's rule, 2026-12-18: a question held for the phone stays on
//  the phone until a phone turn completes an answer to it; its retry goes only to the phone model it was asked of):
//    F1 a not-sent retry deleted a later exchange -> aRetryOfANotSentQuestionKeepsTheLaterCloudExchange
//    F2 a re-ask read phone-only from a flag      -> aReaskAfterASwitchElsewhereStaysOnThePhone
//    F3 the user's retry stays on its phone model -> aUsersRetryOfAPhoneOnlyQuestionGoesToItsPhoneModel,
//                                                  aRetryWhileItsModelIsMissingHoldsItAgain
//    F4 a busy engine read as "reached"           -> aTurnRefusedForABusyEngineReadsAsRefused
//    F5 delete all chats left holds behind        -> deletingEveryChatDropsEveryHold
//    F6 "not sent" under the wrong row            -> notSentShowsOnItsOwnRowAndNotDuringALiveTurn
//    F7 a partial turn, or every id, cleared      -> onlyACompletePhoneTurnAnswers, aPhoneTurnAnswersOnlyItsOwnQuestions
//    F9 a joined hold's older question mid-history -> aJoinedHoldMovesToTheEndTogether
//  (F8 is the downloader's: LocalModelDownloaderTests.aRestartIntentForARetiredModelDoesNotArrive.)
//  The send-path review of round 4, 2026-12-18:
//    M1 a phone-only row left with no retry     -> aCutOffPhoneQuestionUnderACloudExchangeKeepsItsRetry,
//                                                  aKillBetweenTheTakeAndTheRequestEndsNotSentAtLaunch,
//                                                  HeldRowNoteHostedTests
//    M2 one retry cleared its neighbours        -> oneRetryClearsOnlyTheQuestionItAsked
//    L1 a shared refusal flag                   -> anotherCallsRefusalDoesNotMakeARunningTurnNotSent
//    L2 refusals that did not say so            -> aTurnWithNoQuestionLastIsRefused, aPhoneModelWithNoWeightsIsRefused
//    L3 L4 L5                                   -> holdingAQuestionTwiceListsItOnce, aRefusedPhoneOnlyRetryEndsNotSent,
//                                                  aRetryShowsOnlyWhereItCanGo
//    Android parity (a) (d)                     -> aPhoneTurnWithAPhoneOnlyQuestionInItsHistoryCarriesNoTools,
//                                                  aCompletedTurnElsewhereLeavesTheHoldWaiting
//  The review of round 5, 2026-12-18:
//    1 a held row with no way forward          -> aRetryWithItsWeightsGoneAndNoDownloadEndsNotSent,
//                                                  aHoldForAnInstalledModelOffersItsRetryWhileAnotherPlaceIsActive
//    2 the gate flag shared across chats       -> ConfirmPendingSendAnywayTests.aPhoneRetryInAnotherChatDoesNotLetATurnGoPlain
//    3 launch read a release's older question  -> aReleaseCutOffKeepsItsOlderQuestionSentAtLaunch
//    4 a phone reply that saw a phone-only question (the maintainer's call, 2026-12-18, the strict option: it is
//      phone-only too, and clears with that question)
//                                               -> aPhoneReplyThatSawAPhoneOnlyQuestionStaysOffTheCloud,
//                                                  aPhoneOnlyReplyClearsWhenItsQuestionIsAnsweredOnThePhone,
//                                                  theTitleRequestCarriesNoPhoneOnlyText
//    5 the M1 row check could skip             -> theRowNoteIsTheRowModels (HeldRowNoteHostedTests stays as an extra)
//  The review of round 6, 2026-12-18 (the wire text now ends in the send-time stamp: Call.lastUser strips it):
//    B1 a re-held question forgot its replies   -> aReheldQuestionKeepsItsPhoneOnlyReplies
//    B2 a phone think harder reply unmarked     -> aPhoneThinkHarderReplyThatSawAPhoneOnlyQuestionStaysOffTheCloud
//    B3 the title test recomputed the filter    -> theTitleRequestCarriesNoPhoneOnlyText
//    B4 launch read past every open entry       -> launchReadsPastOnlyTheReleasesOwnQuestions
//    B5 one gated turn for every chat           -> ConfirmPendingSendAnywayTests.eachChatsHeldBackTurnIsItsOwn
//    C  why a cloud model doesn't know a reply  -> aReplyKeptOffTheCloudSaysSoOnItsRow
//    Android parity                             -> aRetryPressedWhileAStoppedTurnFinishesStaysOnThePhone,
//                                                  aCutOffPhoneReplyLeavesTheCloudHistoryWithItsQuestion,
//                                                  unreadableHeldStateIsNeverOverwritten,
//                                                  aModelThisPhoneCanNeverRunOffersRemoveNotRetry,
//                                                  aNotSentQuestionIsRemovedWithItsOwnReplies,
//                                                  aCompletedReleaseClearsEveryQuestionItTook
//  The review of round 7, 2026-12-18 (the maintainer's calls: subtract, not patch):
//    A the ordinary retry only for the newest question; no parking
//                                               -> anOrdinaryRetryIsNotOfferedWhenALaterMessageExists,
//                                                  aPhoneActiveRetryAsksItsOwnQuestion,
//                                                  aTurnNeverAsksAQuestionItWasNotStartedFor, flagsLandOnTheAskedQuestion,
//                                                  ConfirmPendingSendAnywayTests.sendAnywayNeverAnswersAnOlderQuestion
//    B unreadable state fails closed           -> unreadableHeldStateIsNeverOverwritten, deleteAllClearsUnreadableHeldState,
//                                                  aHeldQuestionFromBeforeCannotLeaveWhileUnreadable,
//                                                  anEarlierMarkedReplyCannotLeaveWhileUnreadable,
//                                                  aRefusedHoldShowsTheUnreadableLine
//    remove during a live turn                 -> removeDuringALiveTurnIsRefused
//  The review of round 8, 2026-12-18:
//    1 a phone turn while unreadable carried history (the maintainer's call, 2026-12-18)
//                                               -> aPhoneTurnCarriesOnlyItsOwnQuestionWhileUnreadable
//    2 a release loop on an unreadable phone-only key -> anUnreadablePhoneOnlyKeyReleasesNothing
//    3 a retry drawn that does nothing          -> noRetryIsDrawnThatWouldSendNothingWhileUnreadable
//    4 flags on the passed question             -> flagsLandOnTheAskedQuestion,
//                                                  ConfirmPendingSendAnywayTests.sendAnywayOnAFreshSendUnderALaterRowReturnsItToTheComposer
//    5 a refused retry deleted its replies      -> aRetryRefusedBeforeTheWireDeletesNothing
//  Round 10 (the maintainer's call, 2026-12-18): one visible unreadable state, no dead ends:
//    no control for a question that may not leave -> noRetryIsDrawnThatWouldSendNothingWhileUnreadable
//    the unreadable line, not "sends when"     -> anUnreadablePhoneOnlyKeyReleasesNothing,
//                                                  theUnreadableLineShowsForAnOldQuestionUnderACloudModel
//    no orphan reply goes                      -> anUnreadableTurnCarriesOnlyItsQuestionPastAnOrphanReply
//  Round 11 (the maintainer's call, 2026-12-18): every per-turn value is its chat's (ChatViewModel.TurnState):
//    the ask, per chat                          -> ConfirmPendingSendAnywayTests.anAskLandsOnlyInItsOwnChat
//    Think Harder's supersession                -> ConfirmPendingSendAnywayTests.aPhoneRetryInAnotherChatTakesNoThinkHarder
//    returnToComposer's fallback                -> ConfirmPendingSendAnywayTests.aDeclineDuringAPhoneRetryReturnsItsOwnQuestion
//    the error card's question, the error       -> theErrorCardRetriesOnlyItsOwnChatsQuestion
//    a release while an older turn is live      -> ConfirmPendingSendAnywayTests.aReleaseWaitsForAnOlderLiveTurn
//    the "sending" line                         -> aSendInAnotherChatKeepsTheReleasingLine
//    the Think Harder chip level                -> ReasoningChipSyncTests.aPlainSendDropsTheThinkHarderLevel
//    "delete all chats to clear this"           -> deleteAllClearsTheUnreadableLine
//  Round 12 (ConfirmPendingSendAnywayTests unless named):
//    another chat's retry ask sends nothing     -> anAskForAnotherChatsRetrySendsNothingHere
//    a busy engine: a card, replies kept        -> aBusyEngineFailsTheTurnWithACard, aBusyEngineKeepsTheReplyARetryReplaces,
//                                                  aTurnOnABusyEngineIsMarkedBusy
//    a retired turn's late refusal              -> aRetiredTurnsLateRefusalLeavesNoCard
//    the ask re-read on open                    -> anAskWithNothingPendingIsDroppedWhenItsChatOpens
//    deleted chats' turn state                  -> deletedChatsLeaveNoTurnState
//    a refused turn is not sealed               -> aTurnRefusedBeforeItsRequestIsNotMarkedSealed
//    the verdict sink, the alert wiring         -> aLateVerdictReachesItsOwnTurn, theAlertFollowsTheOpenChat
//  Round 13 (an ask lives only while its chat is open; "send anyway" never waits):
//    leaving or deleting declines the ask       -> leavingAChatDeclinesItsAsk, deletingAChatWithAnOpenAskSendsNothing
//    a release waits only for the open ask      -> aReleaseWaitsForAnOlderLiveTurn,
//                                                  aHoldAndAnAskInOneChatReleaseOnlyAfterTheAnswer
//    a busy "send anyway" fails closed          -> aConfirmedSendWhileAnotherChatStreamsIsRefusedBusy,
//                                                  aBusyRefusalLeavesTheOtherTurnSealed
//    Android review, checked here: a phone retry leaves near.ai's session alone -> aPhoneRetryLeavesTheActivePlacesSessionAlone;
//    the phone-only mark: unknown shapes unreadable, written before the row -> anUnknownOrKeylessShapeIsUnreadable,
//                                                  theMarkIsWrittenBeforeTheRowIsSaved
//  Round 14 (ConfirmPendingSendAnywayTests unless named):
//    an untapped decline keeps the question     -> leavingAChatDeclinesItsAsk, aLateAskAfterLeavingThenAShareLosesNothing,
//                                                  anAskUnderASheetIsDeclinedToAnUnsentRow
//    a deleted chat returns nothing             -> deletingAChatWithAnOpenAskSendsNothing,
//                                                  aDeleteInOneWindowThenSendAnywayInAnotherSendsNothing
//    busy: no confirmation, no stale sealed     -> aConfirmedSendWhileAnotherChatStreamsIsRefusedBusy,
//                                                  aBusyRefusalPastPrepareDoesNotLeaveSealedSet
//    a declined retry ask, orphaned marks       -> aDeclinedRetryAskClearsItsTurn, aMarkWithNoRowIsDroppedAtLaunch
//  Round 15 (ConfirmPendingSendAnywayTests unless named):
//    no cleanup on the stand-in store           -> theStandInStoreDropsNoMarks
//    never into another chat's composer         -> aRefusedQuestionStaysInItsChatWhenAnotherIsOpen,
//                                                  aBusyQuestionStaysInItsChatWhenAnotherIsOpen
//    marked as it goes out sealed               -> aSealedSendIsMarkedAsItGoesAndAnAskedOneIsNot,
//                                                  anUnsentQuestionIsNeverMarkedSealed
//    the engine's holder, a tapped delete       -> theEngineHolderIsTheEnginesNotAWindows, aDeleteTappedWhileCheckingSendsNothing
//  Round 16 (ConfirmPendingSendAnywayTests):
//    pin refusal and stale gate end unsealed    -> aRefusedPinEndsUnsealed, aStaleGateTakesItsMarkBack
//    marked as it goes, timed as it was asked   -> aConfirmedSendIsMarkedAsItGoes, aSealedThinkHarderIsRestampedAtItsEnd
//    stand-in store, plain tier, covered, probe -> noReleaseOnTheStandInStore, aQuestionThatWouldGoPlainStaysInItsChat,
//                                                  anAskReopenedUnderASheetIsDeclined, theProbeSeesAPresentedController
//  Round 17: a mark is taken back only when nothing provably left -> aPinRefusalAfterAToolRoundKeepsTheMark,
//    aSealedThinkHarderIsTimedAtItsGate, sendAnywayTakesTheConfirmsTime
//  Round 18: a sealed question keeps T1; each sealed send has its own reply row -> aResentSealedRetryKeepsItsTime-
//    AndRecordsItsSendOnTheReply, aRetriedQuestionSealedInAClosedWindowStillMarksItsChat,
//    aRetryKilledInAnOpenWindowIsFoundThroughItsReply; ReasoningEffortTests.anEffortResendIsASecondRequest;
//    GatewayPinTests.anotherRequestsRefusalIsNotThisOnes
//  Written without Xcode: not compiled or run here.
//

import Foundation
import SwiftData
import Testing
@testable import teemoon

@Suite(.serialized)
@MainActor struct HeldSendPhoneOnlyTests {
    private let gemma = LocalModelCatalog.all[0].id
    private let second = LocalModelCatalog.all[1].id

    struct Call {
        let place: String
        let messages: [[String: Any]]
        let includeTools: Bool
        /// Every message's text, joined: what the request said, whatever shape its content had.
        var text: String { messages.map { ($0["content"] as? String) ?? "\($0["content"] ?? "")" }.joined(separator: "\n") }
        /// The last question asked, without the send-time stamp the app adds on the wire.
        var lastUser: String? { WireQuestion.text(messages.last { $0["role"] as? String == "user" }?["content"] as? String) }
    }

    final class Recorder: GenerationTransport, @unchecked Sendable {
        let place: String
        let calls: LockedBox<[Call]>
        let failNext: LockedBox<Bool>
        let cutNext: LockedBox<Bool>
        /// As an on-device eviction: the history sent is only this many of the newest earlier messages.
        let historyLimit: LockedBox<Int?>
        init(place: String, calls: LockedBox<[Call]>, failNext: LockedBox<Bool>,
             cutNext: LockedBox<Bool> = LockedBox<Bool>(false), historyLimit: LockedBox<Int?> = LockedBox<Int?>(nil)) {
            self.place = place
            self.calls = calls
            self.failNext = failNext
            self.cutNext = cutNext
            self.historyLimit = historyLimit
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            // Reports what it sent, as the on-device transport does (TurnReport.historyKept); nil would read as none.
            let earlier = messages.dropLast().filter { $0["role"] as? String != "system" }
            let kept = min(earlier.count, historyLimit.value ?? earlier.count)
            let sent = Array(messages.prefix { $0["role"] as? String == "system" }) + earlier.suffix(kept) + messages.suffix(1)
            calls.withValue { $0.append(Call(place: place, messages: sent, includeTools: includeTools)) }
            let report = TurnReport(historyKept: kept)
            if failNext.value {
                failNext.value = false
                throw URLError(.cannotConnectToHost)
            }
            onPartialContent("an answer")
            if cutNext.value {
                cutNext.value = false
                return TurnOutput(content: "an answer", finish: .length, report: report)
            }
            return TurnOutput(content: "an answer", finish: .stop, report: report)
        }
    }

    private struct Rig {
        let container: ModelContainer
        let store: ProviderStore
        let phone: Provider
        let phoneB: Provider
        let cloud: Provider
        let llm: ChatGeneration
        let calls: LockedBox<[Call]>
        let failNext: LockedBox<Bool>
        let cutNext: LockedBox<Bool>
        let historyLimit: LockedBox<Int?>
        let vm: ChatViewModel
        let settings: AppSettings
        let session: ConfidentialSession
        let defaults: UserDefaults
        @MainActor var context: ModelContext { container.mainContext }
    }

    private func rig(_ name: String) throws -> Rig {
        let container = try TestStore.inMemory()
        let store = ProviderStore(inMemory: true)
        let phone = Provider(name: "phone", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                             localModelID: gemma)
        let phoneB = Provider(name: "phoneB", endpoint: "http://127.0.0.1:11/v1", model: "m", requiresAPIKey: false,
                              localModelID: second)
        let cloud = Provider(name: "cloud", endpoint: "http://127.0.0.1:10/v1", model: "m", requiresAPIKey: false)
        _ = store.addProvider(phone)
        _ = store.addProvider(phoneB)
        _ = store.addProvider(cloud)
        store.currentProviderID = phone.id.uuidString
        let calls = LockedBox<[Call]>([])
        let failNext = LockedBox<Bool>(false)
        let cutNext = LockedBox<Bool>(false)
        let historyLimit = LockedBox<Int?>(nil)
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: Recorder(place: provider.name, calls: calls, failNext: failNext,
                                                       cutNext: cutNext, historyLimit: historyLimit),
                                   priorMessages: prior, events: events)
        }
        let defaults = UserDefaults(suiteName: name)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: name)
        let vm = ChatViewModel()
        vm.heldSends = HeldSendStore(testDefaults: defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        vm.phoneModelArriving = { _ in false }
        let settingsSuite = "\(name).settings"
        UserDefaults(suiteName: settingsSuite)!.removePersistentDomain(forName: settingsSuite)
        let settings = AppSettings(defaults: UserDefaults(suiteName: settingsSuite)!)
        return Rig(container: container, store: store, phone: phone, phoneB: phoneB, cloud: cloud, llm: llm,
                   calls: calls, failNext: failNext, cutNext: cutNext, historyLimit: historyLimit, vm: vm, settings: settings,
                   session: ConfidentialSession(providers: store), defaults: defaults)
    }

    private func settle(_ vm: ChatViewModel) async throws {
        try await Task.sleep(for: .milliseconds(20))
        for _ in 0..<250 where vm.generatingThreadID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(vm.generatingThreadID == nil, "the turn is still running")
    }

    private func hold(_ r: Rig, _ text: String, in thread: inout ChatThread?, for modelID: String) {
        r.vm.prompt = text
        r.vm.hold(currentThread: &thread, modelContext: r.context, modelID: modelID)
    }

    private func send(_ r: Rig, _ text: String, in thread: inout ChatThread?, on provider: Provider) {
        r.store.currentProviderID = provider.id.uuidString
        r.vm.prompt = text
        r.vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                      session: r.session, llm: r.llm)
    }

    /// As ChatView.releaseHeldQuestion: take, then the ordinary retry with the release.
    private func release(_ r: Rig, on provider: Provider, thread: inout ChatThread?) throws -> ChatViewModel.HeldRelease {
        r.store.currentProviderID = provider.id.uuidString
        let released = try #require(r.vm.takeHeldRelease(activeModelID: provider.localModelID, installed: { _ in true },
                                                         in: r.context))
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, release: released)
        return released
    }

    // MARK: 1. No tools on a phone-only turn

    /// With a Brave key saved and the web chip on, an ordinary phone send carries the search tool (the control); the
    /// released held question's request carries none, and no offer card is raised.
    @Test func aReleasedTurnCarriesNoTools() async throws {
        let r = try rig("phone-only-tools")
        let savedKey = r.settings.braveSearchKey
        let savedChip = r.settings.braveGroundingEnabled
        defer {
            r.settings.braveSearchKey = savedKey
            r.settings.braveGroundingEnabled = savedChip
        }
        r.settings.braveSearchKey = "test-brave-key"
        r.settings.braveGroundingEnabled = true

        var control: ChatThread?
        send(r, "an ordinary phone send", in: &control, on: r.phone)
        try await settle(r.vm)
        #expect(r.calls.value.first?.includeTools == true, "control: the chip on and a key saved send the tool")

        var thread: ChatThread?
        hold(r, "held for the phone", in: &thread, for: gemma)
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        let call = try #require(r.calls.value.last)
        #expect(call.lastUser == "held for the phone")
        #expect(call.includeTools == false, "a released held question went out with web search")
        #expect(r.llm.unconfiguredSearchQuery == nil, "no offer card for a phone-only turn")
    }

    /// The release's turn was cut off in the background and is re-asked on return (interruptedUserMessage): still no tools.
    @Test func aBackgroundReaskOfAHeldQuestionCarriesNoTools() async throws {
        let r = try rig("phone-only-reask")
        let savedKey = r.settings.braveSearchKey
        let savedChip = r.settings.braveGroundingEnabled
        defer {
            r.settings.braveSearchKey = savedKey
            r.settings.braveGroundingEnabled = savedChip
        }
        r.settings.braveSearchKey = "test-brave-key"
        r.settings.braveGroundingEnabled = true

        var thread: ChatThread?
        hold(r, "held, then cut off in the background", in: &thread, for: gemma)
        let t = try #require(thread)
        r.llm.interruptedThreadID = t.id   // what the on-device transport leaves when iOS revokes the GPU
        r.llm.interruptedModelID = gemma
        let question = try #require(r.vm.interruptedUserMessage(in: t, llm: r.llm, activeModelID: gemma))
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, reaskOn: gemma)
        try await settle(r.vm)
        let call = try #require(r.calls.value.last)
        #expect(call.lastUser == "held, then cut off in the background")
        #expect(call.includeTools == false)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty, "a phone turn answered it")
    }

    // MARK: 2. Never on another place's wire

    @Test func aCloudSendAfterAHoldNeverCarriesTheHeldQuestion() async throws {
        let r = try rig("phone-only-cloud-send")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloudCall = try #require(r.calls.value.last)
        #expect(cloudCall.place == "cloud")
        #expect(!cloudCall.text.contains("HELD-SECRET"), "a held question went to the cloud in the turn's history")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil,
                "a cloud turn does not answer it: it still waits for gemma")

        // gemma lands and answers it; from then on it is ordinary history.
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.calls.value.last?.place == "phone")
        #expect(r.calls.value.last?.lastUser == "HELD-SECRET")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty)
        send(r, "and the cloud again", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(r.calls.value.last?.text.contains("HELD-SECRET") == true, "answered on the phone: ordinary history now")
    }

    @Test func aRetryAfterAFailedCloudTurnLeavesTheHeldQuestionOut() async throws {
        let r = try rig("phone-only-cloud-retry")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        r.failNext.value = true
        send(r, "asked of the cloud, which fails", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let t = try #require(thread)
        let asked = try #require(t.sortedMessages.last { $0.content == "asked of the cloud, which fails" })
        r.vm.retry(from: asked, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        let cloudCalls = r.calls.value.filter { $0.place == "cloud" }
        #expect(cloudCalls.count == 2)
        #expect(cloudCalls.allSatisfy { !$0.text.contains("HELD-SECRET") })
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil)
    }

    /// The hold ended (its download stopped) but no phone turn answered the question: still phone-only.
    @Test func aStoppedHoldStaysOffTheCloud() async throws {
        let r = try rig("phone-only-stopped")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        r.vm.heldStops.stopped(modelID: gemma)
        #expect(r.vm.heldSends.all.isEmpty)
        send(r, "asked of the cloud after the stop", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(r.calls.value.count == 1)
        #expect(!(r.calls.value.first?.text.contains("HELD-SECRET") ?? true))
    }

    @Test func aCloudTitleNeverQuotesTheHeldQuestion() async throws {
        let r = try rig("phone-only-title")
        r.settings.generatedTitlesEnabled = true
        let titleCalls = LockedBox<[Call]>([])
        r.vm.makeTitleTransport = { _, _, _ in
            Recorder(place: "title", calls: titleCalls, failNext: LockedBox<Bool>(false))
        }
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        send(r, "what should i see in paris?", in: &thread, on: r.cloud)
        try await settle(r.vm)
        await r.vm.titleTask?.value
        let title = try #require(titleCalls.value.first, "the cloud turn asked for a title")
        #expect(!title.text.contains("HELD-SECRET"), "the title request quoted a question held for the phone")
        #expect(title.text.contains("what should i see in paris?"))
    }

    @Test func thePhoneOnlySetSurvivesARelaunch() async throws {
        let r = try rig("phone-only-relaunch")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.heldStops.stopped(modelID: gemma)

        let after = ChatViewModel()   // a new process: only UserDefaults and the store carry over
        after.heldSends = HeldSendStore(testDefaults: r.defaults)
        #expect(after.heldSends.phoneOnlyIDs(in: t.id).count == 1)
        r.store.currentProviderID = r.cloud.id.uuidString
        after.prompt = "asked of the cloud after a relaunch"
        after.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                       session: r.session, llm: r.llm)
        try await settle(after)
        #expect(!(r.calls.value.last?.text.contains("HELD-SECRET") ?? true))
    }

    /// F3: the user's own retry no longer ends phone-only; only an answer or a delete does.
    @Test func phoneOnlyEndsOnAnswerOrDelete() {
        let defaults = UserDefaults(suiteName: "phone-only-store")!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: "phone-only-store")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), a = UUID(), b = UUID(), c = UUID()
        store.hold(messageID: a, threadID: thread, modelID: gemma)
        store.hold(messageID: b, threadID: thread, modelID: gemma)
        store.hold(messageID: c, threadID: thread, modelID: second)
        #expect(store.withheld(in: thread, localModelID: nil) == [a, b, c], "every place but the phone")
        #expect(store.withheld(in: thread, localModelID: gemma) == [c], "gemma's turn: only what waits for another")
        store.clear(threadID: thread, modelID: gemma)
        #expect(store.phoneOnlyIDs(in: thread) == [a, b, c], "a hold ending is not an answer")
        store.answered([a])
        store.drop(messageIDs: [b, c])
        #expect(store.phoneOnlyIDs(in: thread).isEmpty)
        #expect(store.all.isEmpty)
    }

    /// A hold saved by the build before this one has no phone-only entry: it joins the set when the store opens.
    @Test func aHoldFromBeforeTheSetIsPhoneOnly() throws {
        let suite = "phone-only-legacy"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let thread = UUID(), question = UUID()
        defaults.set(try JSONEncoder().encode([HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)]),
                     forKey: UserDefaultsKey.heldSends)
        let store = HeldSendStore(testDefaults: defaults)
        store.clear(modelID: gemma)   // its download stopped: still phone-only
        #expect(store.phoneOnlyIDs(in: thread) == [question])
        #expect(store.withheld(in: thread, localModelID: nil) == [question])
    }

    // MARK: 5. Per-model release

    @Test func eachModelReleasesOnlyItsOwnQuestions() async throws {
        let r = try rig("phone-only-two-models")
        var thread: ChatThread?
        hold(r, "FOR-GEMMA", in: &thread, for: gemma)
        hold(r, "FOR-SECOND", in: &thread, for: second)
        let t = try #require(thread)
        #expect(r.vm.heldSends.all.count == 2, "one hold per model in the chat")

        #expect(r.vm.takeHeldRelease(activeModelID: second, installed: { $0 == gemma }, in: r.context) == nil,
                "the second model has not landed")
        let first = try release(r, on: r.phone, thread: &thread)
        #expect(first.question.content == "FOR-GEMMA")
        #expect(r.vm.heldSends.held(in: t.id, modelID: second) != nil, "gemma landing released only gemma's")
        try await settle(r.vm)
        let gemmaCall = try #require(r.calls.value.last)
        #expect(gemmaCall.lastUser == "FOR-GEMMA")
        #expect(!gemmaCall.text.contains("FOR-SECOND"), "a question waiting for another model is not gemma's to answer")
        #expect(t.sortedMessages.contains { $0.content == "FOR-SECOND" }, "and its release did not replace it")

        let next = try release(r, on: r.phoneB, thread: &thread)
        #expect(next.question.content == "FOR-SECOND")
        try await settle(r.vm)
        #expect(r.calls.value.last?.place == "phoneB")
        #expect(r.calls.value.last?.lastUser == "FOR-SECOND")
        #expect(r.vm.heldSends.all.isEmpty)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty)
        #expect(t.sortedMessages.map(\.role) == [.user, .assistant, .user, .assistant])
    }

    // MARK: 6, 7. Ended, never silently

    @Test func aReleaseWithPhotosTheModelCantSeeEndsNotSent() async throws {
        let r = try rig("phone-only-photos")
        #expect(!r.phone.modelSeesImages, "the rig's phone model reads no images")
        var thread: ChatThread?
        hold(r, "what is in this photo?", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.last)
        r.context.insert(ImageAttachment(id: UUID(), messageID: question.id, index: 0, mimeType: "image/png",
                                         width: 1, height: 1, data: Data([1]), thumbnail: Data([1])))
        try r.context.save()
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        r.vm.heldReleaseSettled()
        #expect(r.calls.value.isEmpty)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [question.id])
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id) == [question.id], "not sent: still phone-only")
    }

    /// ChatView's prepareSend for a release says anything but ready (no place, no key, an E2EE ask): it ends, and is
    /// never parked as a pending retry that a later "send anyway" would send wherever is active then.
    @Test func aReleaseThatCannotBeginEndsNotSent() throws {
        let r = try rig("phone-only-cannot-begin")
        var thread: ChatThread?
        hold(r, "held, and the release cannot begin", in: &thread, for: gemma)
        let t = try #require(thread)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context))
        #expect(!r.vm.releaseMayStart(released, prep: .blockedNoProvider))
        #expect(r.vm.pendingRetry == nil)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [released.question.id])
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == released.question.id, "with the ordinary retry")
    }

    @Test func aGateThatEndsAHoldShowsNotSentWithTheRetry() async throws {
        let r = try rig("phone-only-gate")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context))
        #expect(!r.vm.releaseMayStart(released, prep: .confirmE2EE))
        #expect(r.vm.pendingRetry == nil, "no \"send anyway\" can carry it")
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [released.question.id])
        #expect(HeldSendStore.Copy.notSent == "not sent")
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == released.question.id, "with the ordinary retry")
        // Ended is not answered: a cloud send afterwards still leaves it out.
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(r.calls.value.count == 1)
        #expect(!(r.calls.value.last?.text.contains("HELD-SECRET") ?? true))
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [released.question.id], "on its own row, above the cloud exchange")
    }

    // MARK: The send-path review of round 3

    /// A question the gate ended "not sent".
    private func notSent(_ r: Rig, _ text: String, in thread: inout ChatThread?, for modelID: String) throws -> Message {
        hold(r, text, in: &thread, for: modelID)
        let released = try #require(r.vm.takeHeldRelease(activeModelID: modelID, installed: { _ in true }, in: r.context))
        #expect(!r.vm.releaseMayStart(released, prep: .confirmE2EE))
        return released.question
    }

    private func userTexts(_ call: Call?) -> [String] {
        (call?.messages ?? []).filter { $0["role"] as? String == "user" }.compactMap { WireQuestion.text($0["content"] as? String) }
    }

    /// F1 HIGH: the retry of a not-sent question used to replace everything after it, a later cloud exchange included.
    @Test func aRetryOfANotSentQuestionKeepsTheLaterCloudExchange() async throws {
        let r = try rig("f1-not-sent-retry")
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(t.sortedMessages.map(\.content) == ["asked of the cloud", "an answer", "HELD-SECRET", "an answer"],
                "the later cloud exchange survives, and the retried question moved to the end")
        #expect(r.calls.value.last?.place == "phone")
    }

    /// F2: a background re-ask after the user moved to another place (an attested one in the field, whose ask
    /// consumed the one-shot flag and a re-read then sent it as a user retry). Phone-only is read from the store.
    /// From the re-ask rule (the maintainer's call, 2026-12-22): once the place has moved nothing is asked without a
    /// tap, not even of the phone; the retry the user taps still goes to the phone model.
    @Test func aReaskAfterASwitchElsewhereStaysOnThePhone() async throws {
        let r = try rig("f2-reask-after-switch")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.llm.interruptedThreadID = t.id
        r.llm.interruptedModelID = gemma
        r.store.currentProviderID = r.cloud.id.uuidString
        #expect(r.vm.interruptedUserMessage(in: t, llm: r.llm, activeModelID: r.store.activeProvider?.localModelID) == nil,
                "a re-ask was offered with another place active")
        let question = try #require(t.sortedMessages.last { $0.role == .user })
        // A re-ask that names another model than the question's own sends nothing.
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, reaskOn: second)
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty, "asked without a tap: \(r.calls.value.map(\.place))")
        #expect(r.vm.retriesOnPhone(question), "ChatView sends it past the active place's gate")
        r.vm.holdRetryForAlert(question, effort: .chatDefault)   // the ask the attested place raised
        #expect(r.vm.pendingRetry == nil, "never parked for a \"send anyway\" to the active place")
        // The retry the user taps.
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.map(\.place) == ["phone"])
        #expect(r.calls.value.first?.includeTools == false)
    }

    /// F3 (the maintainer's call, 2026-12-18): with the cloud active, the user's retry goes to the phone model the
    /// question was asked of, with no tools, and the control says so.
    @Test func aUsersRetryOfAPhoneOnlyQuestionGoesToItsPhoneModel() async throws {
        let r = try rig("f3-retry-on-phone")
        let savedKey = r.settings.braveSearchKey
        let savedChip = r.settings.braveGroundingEnabled
        defer {
            r.settings.braveSearchKey = savedKey
            r.settings.braveGroundingEnabled = savedChip
        }
        r.settings.braveSearchKey = "test-brave-key"
        r.settings.braveGroundingEnabled = true
        var thread: ChatThread?
        hold(r, "FOR-SECOND", in: &thread, for: second)
        let t = try #require(thread)
        r.vm.heldStops.stopped(modelID: second)
        let question = try #require(t.sortedMessages.last)
        let name = try #require(LocalModelCatalog.model(id: second)).displayName.lowercased()
        #expect(r.vm.heldRows(in: t, providers: r.store).retryLabels[question.id] == "retry on \(name)")
        #expect(HeldSendStore.Copy.rowNote(notSent: true, retryLabel: "retry on \(name)") == "not sent · retry on \(name)")
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.map(\.place) == ["phoneB"], "the retry went to the active place, not its phone model")
        #expect(r.calls.value.first?.includeTools == false)
        #expect(r.store.activeProvider?.id == r.cloud.id, "the active place does not move")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty, "a completed phone turn answered it")
    }

    @Test func aRetryWhileItsModelIsMissingHoldsItAgain() async throws {
        let r = try rig("f3-retry-missing")
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.phoneModelInstalled = { _ in false }   // downloading again
        r.vm.phoneModelArriving = { _ in true }
        r.vm.holdsOffered = true
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty, "nothing goes anywhere while its model is not on the phone")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma)?.messageIDs == [question.id], "held again")
        #expect(r.vm.heldLine(in: t.id, fraction: 0.4, activeModelID: gemma) == "sends when gemma is ready · 40%")
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent.isEmpty)
        // A re-ask nobody tapped does not wait again: it ends "not sent".
        r.vm.heldStops.stopped(modelID: gemma)
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, reaskOn: gemma)
        #expect(r.vm.heldSends.all.isEmpty)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [question.id])
    }

    /// protects: A, a question an earlier build held never sends itself after the update: it reads "not sent" with
    /// retry and remove, and a retry while its model still downloads leaves it there.
    @Test func withHoldingOffAnOldHoldEndsNotSentAndStaysPut() async throws {
        let r = try rig("194-old-hold")
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.heldSends.hold(messageID: question.id, threadID: t.id, modelID: gemma)
        r.vm.heldStops.sweep(installed: { _ in true }, downloading: { _ in true })
        #expect(r.vm.heldSends.all.isEmpty, "still held: it would send by itself")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil)
        r.vm.phoneModelInstalled = { _ in false }
        r.vm.phoneModelArriving = { _ in true }
        #expect(r.vm.modelMissing(forRetryOf: question) == gemma)
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty)
        #expect(r.vm.heldSends.all.isEmpty, "a retry must not hold it again")
        let rows = r.vm.heldRows(in: t, providers: r.store)
        #expect(rows.notSent == [question.id])
        #expect(rows.removable == [question.id])
        #expect(rows.retryLabels[question.id] != nil)
    }

    final class Waiting: GenerationTransport, @unchecked Sendable {
        let open = LockedBox<Bool>(false)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            while !open.value { try await Task.sleep(for: .milliseconds(10)) }
            return TurnOutput(content: "late", finish: .stop)
        }
    }

    /// F4: a turn refused because another holds the engine sent nothing; it read as "reached" from the turn before.
    @Test func aTurnRefusedForABusyEngineReadsAsRefused() async throws {
        let r = try rig("f4-busy-engine")
        let waiting = Waiting()
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: waiting, priorMessages: prior, events: events)
        }
        let thread = ChatThread()
        r.context.insert(thread)
        r.context.insert(Message(role: .user, content: "first", thread: thread))
        let llm = r.llm
        let phone = r.phone
        let first = Task { await llm.generateTurn(provider: phone, thread: thread, systemPrompt: "", groundingAPIKey: nil,
                                                  apiKey: "") }
        for _ in 0..<250 where !llm.running { try await Task.sleep(for: .milliseconds(10)) }
        try #require(llm.running)
        let busy = await llm.generateTurn(provider: phone, thread: thread, systemPrompt: "", groundingAPIKey: nil, apiKey: "")
        #expect(busy.refused, "a turn that never started must not read as having reached the engine")
        waiting.open.value = true
        #expect(await first.value.refused == false, "control: the running turn was not refused")
    }

    /// F5: "delete all chats" went around MessageDeletion and left every hold and phone-only id behind.
    @Test func deletingEveryChatDropsEveryHold() async throws {
        let r = try rig("f5-delete-all")
        var held: ChatThread?
        hold(r, "still held", in: &held, for: gemma)
        var ended: ChatThread?
        _ = try notSent(r, "not sent", in: &ended, for: second)
        #expect(!r.vm.heldSends.all.isEmpty)
        #expect(r.vm.heldSends.phoneOnly.count == 2)
        try ThreadDeletion.deleteAll(in: r.context, held: r.vm.heldSends)
        #expect(r.vm.heldSends.all.isEmpty)
        #expect(r.vm.heldSends.phoneOnly.isEmpty)
    }

    /// F6: "not sent" was one composer line shown while any ended id existed, under later turns and live ones.
    @Test func notSentShowsOnItsOwnRowAndNotDuringALiveTurn() async throws {
        let r = try rig("f6-not-sent-row")
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [question.id])
        #expect(r.vm.heldLine(in: t.id, fraction: nil) == nil, "never above the composer")
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent.isEmpty, "no retry offered while a turn is live")
        try await settle(r.vm)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [question.id], "on its own row, under a later exchange")
        #expect(r.vm.unsentQuestionID(in: t, providers: r.store) == nil, "and not on the newest question, which was answered")
    }

    /// F7: a cut-off or failed phone turn has not answered: the question stays off the cloud.
    @Test func onlyACompletePhoneTurnAnswers() async throws {
        let r = try rig("f7-complete-only")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.cutNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).count == 1, "cut off is not an answer")
        let question = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        r.failNext.value = true
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id) == [question.id], "failed is not an answer")
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(!(r.calls.value.last?.text.contains("HELD-SECRET") ?? true))
    }

    /// F7: a phone turn clears only the question(s) it answered, not every phone-only id in the chat.
    @Test func aPhoneTurnAnswersOnlyItsOwnQuestions() async throws {
        let r = try rig("f7-own-only")
        var thread: ChatThread?
        let first = try notSent(r, "FIRST-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let later = try notSent(r, "LATER-SECRET", in: &thread, for: gemma)
        r.vm.retry(from: later, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id) == [first.id], "the other question is still unanswered")
        send(r, "and the cloud again", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(!cloud.text.contains("FIRST-SECRET"))
        #expect(cloud.text.contains("LATER-SECRET"), "answered on the phone: ordinary history now")
    }

    /// F9: a joined hold's older question is answered with the newest; it moves to the end with it, so the next
    /// cloud request reads the chat in the order it happened.
    @Test func aJoinedHoldMovesToTheEndTogether() async throws {
        let r = try rig("f9-joined-order")
        var thread: ChatThread?
        hold(r, "OLDER", in: &thread, for: gemma)
        hold(r, "NEWER", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "CLOUD", in: &thread, on: r.cloud)
        try await settle(r.vm)
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty, "one turn answered both")
        send(r, "NEXT", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(userTexts(r.calls.value.last) == ["CLOUD", "OLDER", "NEWER", "NEXT"])
    }

    // MARK: The send-path review of round 4 (2026-12-18)

    private func gemmaRetryLabel() throws -> String {
        let model = try #require(LocalModelCatalog.model(id: gemma))
        return "retry on \(model.displayName.lowercased())"
    }

    /// M1: a phone turn went out and was cut off, then the cloud answered after it: the question was neither "not sent"
    /// nor the newest, and its row offered no retry at all.
    @Test func aCutOffPhoneQuestionUnderACloudExchangeKeepsItsRetry() async throws {
        let r = try rig("m1-cut-off-then-cloud")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.cutNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let question = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        let label = try gemmaRetryLabel()
        let rows = r.vm.heldRows(in: t, providers: r.store)
        #expect(rows.notSent.isEmpty, "it went out: not \"not sent\"")
        #expect(rows.retryLabels[question.id] == label)
        #expect(rows.offersRetry(question.id, ordinary: false), "mid-history, not newest: its row still offers the retry")
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.last?.place == "phone")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty)
    }

    /// M1: killed between takeHeldRelease clearing the hold and the request: no hold, no reply, not ended. The launch
    /// ends it "not sent"; a question whose turn went out (a reply row) is left as it is.
    @Test func aKillBetweenTheTakeAndTheRequestEndsNotSentAtLaunch() throws {
        let r = try rig("m1-kill-after-take")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let taken = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context))
        var other: ChatThread?
        hold(r, "WENT-OUT", in: &other, for: second)
        let o = try #require(other)
        let wentOut = try #require(r.vm.takeHeldRelease(activeModelID: second, installed: { _ in true }, in: r.context))
        r.context.insert(Message(role: .assistant, content: "", thread: o))   // the reply row a turn saves at its start
        o.invalidateSortedMessages()
        try r.context.save()
        #expect(r.vm.heldSends.entry(for: taken.question.id)?.ended == false, "control: what the kill left")

        let relaunched = HeldSendStore(testDefaults: r.defaults)
        HeldSendStops(store: relaunched).endUnreplied { HeldSendStore.hasReply($0, in: r.context, joined: $1) }
        let after = ChatViewModel()
        after.heldSends = relaunched
        let label = try gemmaRetryLabel()
        let rows = after.heldRows(in: t, providers: r.store)
        #expect(rows.notSent == [taken.question.id])
        #expect(rows.retryLabels[taken.question.id] == label)
        #expect(relaunched.entry(for: wentOut.question.id)?.ended == false, "a turn went out for it: not \"not sent\"")
        #expect(after.heldRows(in: o, providers: r.store).retryLabels[wentOut.question.id] != nil, "it keeps its retry")
    }

    /// M2: answeredBy absorbed every un-held phone-only question right before the asked one, so one retry cleared two,
    /// even for different phone models, and both went to the cloud as history afterwards.
    @Test func oneRetryClearsOnlyTheQuestionItAsked() async throws {
        let r = try rig("m2-adjacent")
        var thread: ChatThread?
        let forGemma = try notSent(r, "FOR-GEMMA", in: &thread, for: gemma)
        let forSecond = try notSent(r, "FOR-SECOND", in: &thread, for: second)
        let t = try #require(thread)
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: forSecond, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.last?.place == "phoneB")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id) == [forGemma.id], "a retry on another model cleared gemma's")
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [forGemma.id])

        // Same model, adjacent: still only the asked one.
        let older = try notSent(r, "OLDER-GEMMA", in: &thread, for: gemma)
        let newer = try notSent(r, "NEWER-GEMMA", in: &thread, for: gemma)
        r.vm.retry(from: newer, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id) == [forGemma.id, older.id])
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(!cloud.text.contains("FOR-GEMMA") && !cloud.text.contains("OLDER-GEMMA"))
        #expect(cloud.text.contains("FOR-SECOND") && cloud.text.contains("NEWER-GEMMA"), "answered: ordinary history")
    }

    final class CutOffGate: GenerationTransport, @unchecked Sendable {
        let open = LockedBox<Bool>(false)
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            while !open.value { try await Task.sleep(for: .milliseconds(10)) }
            onPartialContent("part of an answer")
            return TurnOutput(content: "part of an answer", finish: .length)
        }
    }

    /// L1: refusedBeforeRequest was one shared flag. Another call refused while a phone-only turn ran (the engine busy)
    /// made that turn read as never sent: "not sent" on a question that went out.
    @Test func anotherCallsRefusalDoesNotMakeARunningTurnNotSent() async throws {
        let r = try rig("l1-per-call")
        let gate = CutOffGate()
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: gate, priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let released = try release(r, on: r.phone, thread: &thread)
        for _ in 0..<250 where !r.llm.running { try await Task.sleep(for: .milliseconds(10)) }
        try #require(r.llm.running)
        let elsewhere = ChatThread()
        r.context.insert(elsewhere)
        r.context.insert(Message(role: .user, content: "another", thread: elsewhere))
        let refused = await r.llm.generateTurn(provider: r.phone, thread: elsewhere, systemPrompt: "",
                                               groundingAPIKey: nil, apiKey: "")
        #expect(refused.refused, "control: the engine was busy")
        gate.open.value = true
        try await settle(r.vm)
        let rows = r.vm.heldRows(in: t, providers: r.store)
        #expect(rows.notSent.isEmpty, "the turn went out; another call's refusal made it \"not sent\"")
        #expect(r.vm.heldSends.entry(for: released.question.id)?.ended == false)
        #expect(rows.retryLabels[released.question.id] != nil, "cut off: still phone-only, with its retry")
    }

    /// L2: no question last, and no model to run, returned without saying "refused".
    @Test func aTurnWithNoQuestionLastIsRefused() async throws {
        let calls = LockedBox<[Call]>([])
        let llm = ChatGeneration()
        llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: Recorder(place: provider.name, calls: calls, failNext: LockedBox(false)),
                                   priorMessages: prior, events: events)
        }
        let container = try TestStore.inMemory()
        let thread = ChatThread()
        container.mainContext.insert(thread)
        container.mainContext.insert(Message(role: .user, content: "q", thread: thread))
        container.mainContext.insert(Message(role: .assistant, content: "an answer", thread: thread))
        thread.invalidateSortedMessages()
        let cloud = Provider(name: "cloud", endpoint: "http://127.0.0.1:10/v1", model: "m", requiresAPIKey: false)
        let result = await llm.generateTurn(provider: cloud, thread: thread, systemPrompt: "", groundingAPIKey: nil,
                                            apiKey: "")
        #expect(result.refused)
        #expect(calls.value.isEmpty)
    }

    @Test func aPhoneModelWithNoWeightsIsRefused() async throws {
        let llm = ChatGeneration()   // the real resolver: a phone model not on the phone has no model to run
        let container = try TestStore.inMemory()
        let thread = ChatThread()
        container.mainContext.insert(thread)
        container.mainContext.insert(Message(role: .user, content: "q", thread: thread))
        let phone = Provider(name: "phone", endpoint: "http://127.0.0.1:9/v1", model: "m", requiresAPIKey: false,
                             localModelID: "test/not-on-this-phone-\(UUID().uuidString.prefix(8))")
        let result = await llm.generateTurn(provider: phone, thread: thread, systemPrompt: "", groundingAPIKey: nil,
                                            apiKey: "")
        #expect(result.refused)
        #expect(llm.lastError != nil, "the card says why")
    }

    /// L3: holding the same question twice listed it twice.
    @Test func holdingAQuestionTwiceListsItOnce() {
        let suite = "l3-duplicate-hold"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), question = UUID()
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        #expect(store.held(in: thread, modelID: gemma)?.messageIDs == [question])
        #expect(store.phoneOnly.count == 1)
    }

    /// L4: a phone-only retry the turn refuses (a photo the phone model can't see) ends "not sent", never silently.
    @Test func aRefusedPhoneOnlyRetryEndsNotSent() async throws {
        let r = try rig("l4-refused-retry")
        #expect(!r.phone.modelSeesImages)
        var thread: ChatThread?
        let question = try notSent(r, "what is in this photo?", in: &thread, for: gemma)
        let t = try #require(thread)
        r.context.insert(ImageAttachment(id: UUID(), messageID: question.id, index: 0, mimeType: "image/png",
                                         width: 1, height: 1, data: Data([1]), thumbnail: Data([1])))
        try r.context.save()
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.map(\.place) == ["cloud"], "the phone turn was refused before any request")
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent == [question.id])
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(question.id), "not sent: still phone-only")
    }

    /// L5: an entry saved before `modelID` takes its hold's model; one whose model no place runs shows "not sent" and
    /// no retry (its retry could only end it again).
    @Test func aRetryShowsOnlyWhereItCanGo() throws {
        let suite = "l5-backfill"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let thread = UUID(), question = UUID()
        defaults.set(try JSONEncoder().encode([HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)]),
                     forKey: UserDefaultsKey.heldSends)
        defaults.set(try JSONEncoder().encode([HeldSendStore.PhoneOnly(threadID: thread, messageID: question, ended: false,
                                                                       modelID: nil)]),
                     forKey: UserDefaultsKey.heldSendsPhoneOnly)
        #expect(HeldSendStore(testDefaults: defaults).entry(for: question)?.modelID == gemma)

        let r = try rig("l5-no-place")
        var chat: ChatThread?
        let q = try notSent(r, "HELD-SECRET", in: &chat, for: gemma)
        let t = try #require(chat)
        let placed = r.vm.heldRows(in: t, hasPhonePlace: { _ in true })
        #expect(placed.offersRetry(q.id, ordinary: false))
        let removed = r.vm.heldRows(in: t, hasPhonePlace: { _ in false })
        #expect(removed.notSent == [q.id], "the note stays")
        #expect(removed.retryLabels[q.id] == nil)
        #expect(!removed.offersRetry(q.id, ordinary: true), "no retry, even as the chat's unsent newest question")
    }

    /// Parity (a), the maintainer's call 2026-12-18: an ordinary phone send carries no tools while an unanswered
    /// phone-only question is in its history (the control, with none: aReleasedTurnCarriesNoTools).
    @Test func aPhoneTurnWithAPhoneOnlyQuestionInItsHistoryCarriesNoTools() async throws {
        let r = try rig("parity-a-tools")
        let savedKey = r.settings.braveSearchKey
        let savedChip = r.settings.braveGroundingEnabled
        defer {
            r.settings.braveSearchKey = savedKey
            r.settings.braveGroundingEnabled = savedChip
        }
        r.settings.braveSearchKey = "test-brave-key"
        r.settings.braveGroundingEnabled = true
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        let phoneCall = try #require(r.calls.value.last)
        #expect(phoneCall.text.contains("HELD-SECRET"), "control: it is in this turn's history")
        #expect(phoneCall.includeTools == false, "a search query could quote it off the phone")
    }

    /// Parity (d): a turn on another phone model, or the cloud, completes and leaves gemma's hold waiting.
    @Test func aCompletedTurnElsewhereLeavesTheHoldWaiting() async throws {
        let r = try rig("parity-d-holds")
        var thread: ChatThread?
        hold(r, "FOR-GEMMA", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "asked of phone b", in: &thread, on: r.phoneB)
        try await settle(r.vm)
        #expect(r.calls.value.last.map { !$0.text.contains("FOR-GEMMA") } == true)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "still waiting for gemma")
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent.isEmpty)
    }
    // MARK: The review of round 5 (2026-12-18)

    /// 1: weights deleted and no download coming. The tap used to hold it again: "sends when gemma is ready" with no
    /// retry until a relaunch. It ends "not sent" and keeps its retry.
    @Test func aRetryWithItsWeightsGoneAndNoDownloadEndsNotSent() async throws {
        let r = try rig("r5-1-no-download")
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.phoneModelInstalled = { _ in false }
        r.vm.phoneModelArriving = { _ in false }
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty)
        #expect(r.vm.heldSends.all.isEmpty, "held for a download that is not coming")
        #expect(r.vm.heldLine(in: t.id, fraction: nil, activeModelID: gemma) == nil)
        let rows = r.vm.heldRows(in: t, providers: r.store)
        let label = try gemmaRetryLabel()
        #expect(rows.notSent == [question.id])
        #expect(rows.row(question.id, ordinary: false, didntFinishOf: nil).retryOf == question.id, "a way forward")
        #expect(rows.row(question.id, ordinary: false, didntFinishOf: nil).note == "\(HeldSendStore.Copy.notSent) · \(label)")
    }

    /// 1: a hold whose model is on the phone while another place is active is never released (the release needs its
    /// model active); its row offered nothing. It offers the retry, and the retry goes to its phone model.
    @Test func aHoldForAnInstalledModelOffersItsRetryWhileAnotherPlaceIsActive() async throws {
        let r = try rig("r5-1-installed-hold")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.store.currentProviderID = r.cloud.id.uuidString
        let question = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        let notYet = r.vm.heldRows(in: t, hasPhonePlace: { _ in true }, installed: { _ in false })
        #expect(notYet.retryLabels[question.id] == nil, "control: still downloading, it waits")
        let rows = r.vm.heldRows(in: t, providers: r.store)
        #expect(rows.notSent.isEmpty)
        let label = try gemmaRetryLabel()
        #expect(rows.retryLabels[question.id] == label)
        #expect(rows.row(question.id, ordinary: false, didntFinishOf: nil).retryOf == question.id)
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.map(\.place) == ["phone"])
        #expect(r.vm.heldSends.all.isEmpty)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty, "answered on the phone")
    }

    /// 3: a release moves its older question, then the newest, to the end, and one turn answers both: the older one is
    /// followed by a question, not a reply. Cut off, the launch marked it "not sent" though it went to its model.
    @Test func aReleaseCutOffKeepsItsOlderQuestionSentAtLaunch() async throws {
        let r = try rig("r5-3-joined-launch")
        var thread: ChatThread?
        hold(r, "OLDER", in: &thread, for: gemma)
        hold(r, "NEWER", in: &thread, for: gemma)
        let t = try #require(thread)
        r.cutNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        let older = try #require(t.sortedMessages.first { $0.content == "OLDER" })
        let newer = try #require(t.sortedMessages.first { $0.content == "NEWER" })
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id) == [older.id, newer.id], "control: cut off, still phone-only")
        #expect(!HeldSendStore.hasReply(older.id, in: r.context), "control: what the old launch read")

        // Killed between the take and the request, in another chat: both of its questions end.
        var other: ChatThread?
        hold(r, "KILLED-OLDER", in: &other, for: second)
        hold(r, "KILLED-NEWER", in: &other, for: second)
        let o = try #require(other)
        let killed = try #require(r.vm.takeHeldRelease(activeModelID: second, installed: { _ in true }, in: r.context))

        let relaunched = HeldSendStore(testDefaults: r.defaults)
        HeldSendStops(store: relaunched).endUnreplied { HeldSendStore.hasReply($0, in: r.context, joined: $1) }
        #expect(relaunched.entry(for: older.id)?.ended == false, "it went out with the newest")
        #expect(relaunched.entry(for: newer.id)?.ended == false)
        #expect(Set(killed.held.messageIDs).allSatisfy { relaunched.entry(for: $0)?.ended == true })
        let after = ChatViewModel()
        after.heldSends = relaunched
        #expect(after.heldRows(in: t, providers: r.store).notSent.isEmpty)
        #expect(after.heldRows(in: o, providers: r.store).notSent == Set(killed.held.messageIDs))
    }

    /// Phone replies are numbered: what reached the cloud says which one.
    final class NumberedPhone: GenerationTransport, @unchecked Sendable {
        let place: String
        let calls: LockedBox<[Call]>
        let phoneReplies: LockedBox<Int>
        let cutNext: LockedBox<Bool>?
        init(place: String, calls: LockedBox<[Call]>, phoneReplies: LockedBox<Int>, cutNext: LockedBox<Bool>? = nil) {
            self.place = place
            self.calls = calls
            self.phoneReplies = phoneReplies
            self.cutNext = cutNext
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.withValue { $0.append(Call(place: place, messages: messages, includeTools: includeTools)) }
            var text = "an answer"
            if place.hasPrefix("phone") {
                phoneReplies.withValue { $0 += 1 }
                text = "PHONE-REPLY-\(phoneReplies.value)"
            }
            onPartialContent(text)
            if let cutNext, cutNext.value {
                cutNext.value = false
                return TurnOutput(content: text, finish: .length)
            }
            return TurnOutput(content: text, finish: .stop)
        }
    }

    private func numberPhoneReplies(_ r: Rig) {
        let count = LockedBox<Int>(0)
        r.llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: NumberedPhone(place: provider.name, calls: r.calls, phoneReplies: count,
                                                            cutNext: r.cutNext),
                                   priorMessages: prior, events: events)
        }
    }

    /// 4: an ordinary phone send whose history carries an unanswered phone-only question: its reply may paraphrase it.
    @Test func aPhoneReplyThatSawAPhoneOnlyQuestionStaysOffTheCloud() async throws {
        let r = try rig("r5-4-reply-off-cloud")
        numberPhoneReplies(r)
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.calls.value.last?.text.contains("HELD-SECRET") == true, "control: the phone turn saw it")
        let reply = try #require(t.sortedMessages.first { $0.content == "PHONE-REPLY-1" })
        #expect(r.vm.heldSends.withheld(in: t.id, localModelID: nil).contains(reply.id))
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("PHONE-REPLY-1"), "a reply that saw a phone-only question reached the cloud")
        #expect(!cloud.text.contains("HELD-SECRET"))
        #expect(cloud.text.contains("an ordinary phone send"), "its question is ordinary history")
        // Another phone model's turn still sees it: phone-only, not gemma-only.
        send(r, "asked of phone b", in: &thread, on: r.phoneB)
        try await settle(r.vm)
        #expect(r.calls.value.last?.text.contains("PHONE-REPLY-1") == true)
    }

    /// 4: the reply clears with its question: once a phone turn answers that question, it is ordinary history.
    @Test func aPhoneOnlyReplyClearsWhenItsQuestionIsAnsweredOnThePhone() async throws {
        let r = try rig("r5-4-reply-clears")
        numberPhoneReplies(r)
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.last?.place == "phone", "control: answered on its phone model")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty)
        #expect(r.vm.heldSends.withheld(in: t.id, localModelID: nil).isEmpty)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.text.contains("PHONE-REPLY-1") && cloud.text.contains("HELD-SECRET"), "ordinary history now")
    }

    /// 4, round 6 B3: the title, driven through makeTitleTransport. A title is asked on a chat's first completed reply:
    /// the phone reply is cut off (still phone-only: it saw the question), so the cloud's reply is that first one.
    @Test func theTitleRequestCarriesNoPhoneOnlyText() async throws {
        let r = try rig("r6-b3-title")
        numberPhoneReplies(r)
        let titleCalls = LockedBox<[Call]>([])
        r.vm.makeTitleTransport = { _, _, _ in
            Recorder(place: "title", calls: titleCalls, failNext: LockedBox<Bool>(false))
        }
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.cutNext.value = true
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        let reply = try #require(t.sortedMessages.first { $0.content == "PHONE-REPLY-1" })
        #expect(r.vm.heldSends.withheld(in: t.id, localModelID: nil).contains(reply.id), "control: it saw the question")
        #expect(titleCalls.value.isEmpty, "control: a phone turn asks no title")
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        for _ in 0..<150 where titleCalls.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let title = try #require(titleCalls.value.first, "no title was asked")
        #expect(!title.text.contains("HELD-SECRET"), "the title quoted a phone-only question")
        #expect(!title.text.contains("PHONE-REPLY-1"), "the title quoted a phone-only reply")
        #expect(title.text.contains("an ordinary phone send"), "the chat's first words on the wire")
    }

    /// 5: the M1 row, checked on the row model ConversationView renders (HeldRows.row), with no host to skip on.
    @Test func theRowNoteIsTheRowModels() async throws {
        let r = try rig("r5-5-row")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        r.cutNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let sorted = t.sortedMessages
        let question = try #require(sorted.first { $0.content == "HELD-SECRET" })
        let cutOff = try #require(sorted.first { $0.role == .assistant })
        let label = try gemmaRetryLabel()
        let rows = r.vm.heldRows(in: t, providers: r.store)
        // Mid-history, not "not sent": its row still says where its retry goes, and is that retry.
        let row = rows.row(question.id, ordinary: false, didntFinishOf: nil)
        #expect(row == ChatViewModel.HeldRows.Row(retryOf: question.id, retryLabel: label, notSent: false))
        #expect(row.note == label)
        #expect(rows.row(cutOff.id, ordinary: false, didntFinishOf: nil).note == nil, "not newest: the reply offers nothing")
        // No place left for its model: "not sent" only once ended, and never a retry, even as the unsent newest row.
        r.vm.heldStops.stopped(modelID: gemma)
        r.vm.heldSends.end([question.id])
        let removed = r.vm.heldRows(in: t, hasPhonePlace: { _ in false })
        let gone = removed.row(question.id, ordinary: true, didntFinishOf: nil)
        #expect(gone.retryOf == nil)
        #expect(gone.note == HeldSendStore.Copy.notSent)
        #expect(removed.row(cutOff.id, ordinary: false, didntFinishOf: question.id).retryOf == nil,
                "a didn't-finish reply offers no retry of a question with nowhere to go")
    }

    // MARK: The review of round 6 (2026-12-18)

    /// B1: a question re-held for its phone model (weights deleted, download restarted) was saved with no replies, so
    /// the phone reply that had carried it reached the next cloud send.
    @Test func aReheldQuestionKeepsItsPhoneOnlyReplies() async throws {
        let r = try rig("r6-b1-reheld")
        numberPhoneReplies(r)
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        let reply = try #require(t.sortedMessages.first { $0.content == "PHONE-REPLY-1" })
        #expect(r.vm.heldSends.entry(for: question.id)?.replies == [reply.id], "control: the reply is marked")
        r.vm.phoneModelInstalled = { _ in false }
        r.vm.phoneModelArriving = { _ in true }
        r.vm.holdsOffered = true
        r.store.currentProviderID = r.cloud.id.uuidString
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma)?.messageIDs == [question.id], "control: held again")
        #expect(r.vm.heldSends.entry(for: question.id)?.replies == [reply.id])
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("PHONE-REPLY-1"), "a re-held question's reply reached the cloud")
        #expect(!cloud.text.contains("HELD-SECRET"))
    }

    /// B2: a think harder's row exists only when it ends, so its reply was never marked and reached the cloud.
    @Test func aPhoneThinkHarderReplyThatSawAPhoneOnlyQuestionStaysOffTheCloud() async throws {
        let r = try rig("r6-b2-think-harder")
        numberPhoneReplies(r)
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        let asked = try #require(t.sortedMessages.first { $0.content == "an ordinary phone send" })
        r.vm.retry(from: asked, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, effort: .thinkHarder)
        try await settle(r.vm)
        let harder = try #require(t.sortedMessages.first { $0.content == "PHONE-REPLY-2" }, "control: the think harder landed")
        #expect(r.calls.value.last?.text.contains("HELD-SECRET") == true, "control: its turn saw the question")
        #expect(r.vm.heldSends.withheld(in: t.id, localModelID: nil).contains(harder.id))
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("PHONE-REPLY-2"), "a phone think harder reply reached the cloud")
        #expect(cloud.text.contains("an ordinary phone send"))
    }

    /// B4: at launch an open question read past every other open question of its chat and model, not only those its
    /// own release took; a question asked alone could read as answered by a neighbour's reply.
    @Test func launchReadsPastOnlyTheReleasesOwnQuestions() throws {
        let suite = "r6-b4-release-group"
        let defaults = try #require(UserDefaults(suiteName: suite))
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let store = HeldSendStore(testDefaults: defaults)
        let chat = UUID()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        store.hold(messageID: a, threadID: chat, modelID: gemma)
        store.clear(threadID: chat, modelID: gemma)
        store.hold(messageID: b, threadID: chat, modelID: gemma)
        store.clear(threadID: chat, modelID: gemma)
        store.hold(messageID: c, threadID: chat, modelID: second)
        store.hold(messageID: d, threadID: chat, modelID: second)
        store.clear(threadID: chat, modelID: second)
        var joined: [UUID: Set<UUID>] = [:]
        store.endUnreplied { id, others in
            joined[id] = others
            return true
        }
        #expect(joined[a] == [], "another release's question is not A's to read past")
        #expect(joined[b] == [])
        #expect(joined[c] == [d], "one release took C and D: its turn answers both")
        #expect(joined[d] == [c])
    }

    /// C (the product call, 2026-12-18): a phone reply withheld from cloud requests says so on its row, so the user can see why
    /// a cloud model doesn't know it.
    @Test func aReplyKeptOffTheCloudSaysSoOnItsRow() async throws {
        let r = try rig("r6-c-kept")
        numberPhoneReplies(r)
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let reply = try #require(t.sortedMessages.first { $0.content == "PHONE-REPLY-1" })
        let asked = try #require(t.sortedMessages.first { $0.content == "an ordinary phone send" })
        let cloudReply = try #require(t.sortedMessages.last { $0.role == .assistant })
        let rows = r.vm.heldRows(in: t, providers: r.store)
        #expect(rows.keptOnPhone == [reply.id])
        #expect(rows.row(reply.id, ordinary: false, didntFinishOf: nil).keptOnPhone)
        #expect(!rows.row(asked.id, ordinary: false, didntFinishOf: nil).keptOnPhone)
        #expect(!rows.row(cloudReply.id, ordinary: false, didntFinishOf: nil).keptOnPhone)
        #expect(HeldSendStore.Copy.keptOnPhone == "kept on this phone")
        // Answered on the phone, the question and its reply are ordinary history: the note goes.
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.vm.heldRows(in: t, providers: r.store).keptOnPhone.isEmpty)
    }

    /// Phone transport that lingers on its first turn until cancelled (or 3 s), after showing part of an answer.
    final class Lingering: GenerationTransport, @unchecked Sendable {
        let place: String
        let calls: LockedBox<[Call]>
        let lingerNext: LockedBox<Bool>
        init(place: String, calls: LockedBox<[Call]>, lingerNext: LockedBox<Bool>) {
            self.place = place
            self.calls = calls
            self.lingerNext = lingerNext
        }
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            calls.withValue { $0.append(Call(place: place, messages: messages, includeTools: includeTools)) }
            onPartialContent("part of an answer")
            if lingerNext.value {
                lingerNext.value = false
                for _ in 0..<150 { try await Task.sleep(for: .milliseconds(20)) }
            }
            return TurnOutput(content: "an answer", finish: .stop)
        }
    }

    /// Android parity: "retry on <model>" pressed while a stopped phone-only turn is still finishing goes to its phone
    /// model with no tools, whatever place is active.
    @Test func aRetryPressedWhileAStoppedTurnFinishesStaysOnThePhone() async throws {
        let r = try rig("r6-d-stop-window")
        let savedKey = r.settings.braveSearchKey
        let savedChip = r.settings.braveGroundingEnabled
        defer {
            r.settings.braveSearchKey = savedKey
            r.settings.braveGroundingEnabled = savedChip
        }
        r.settings.braveSearchKey = "test-brave-key"
        r.settings.braveGroundingEnabled = true
        let linger = LockedBox<Bool>(true)
        r.llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: Lingering(place: provider.name, calls: r.calls, lingerNext: linger),
                                   priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        _ = try release(r, on: r.phone, thread: &thread)
        for _ in 0..<150 where r.calls.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try #require(r.calls.value.count == 1, "control: the phone turn is running")
        r.store.currentProviderID = r.cloud.id.uuidString
        r.llm.stop()
        #expect(r.vm.generatingThreadID == t.id, "control: the stopped turn is still finishing")
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.map(\.place) == ["phone", "phone"], "the retry went to the active place")
        #expect(r.calls.value.last?.includeTools == false)
        #expect(r.calls.value.last?.lastUser == "HELD-SECRET")
    }

    /// Android parity: a cut-off phone reply to a phone-only question leaves the cloud's history with its question; it
    /// never opens that history as an orphan assistant turn.
    @Test func aCutOffPhoneReplyLeavesTheCloudHistoryWithItsQuestion() async throws {
        let r = try rig("r6-d-orphan")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        r.cutNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        let t = try #require(thread)
        #expect(t.sortedMessages.map(\.role) == [.user, .assistant], "control: a cut-off reply under the question")
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        let turns = cloud.messages.filter { ($0["role"] as? String) != "system" }
        #expect(turns.count == 1)
        #expect(turns.first?["role"] as? String == "user", "an orphan reply opened the cloud history")
        #expect(cloud.lastUser == "asked of the cloud")
    }

    /// The round-7 review (the maintainer's call A, 2026-12-18): the ordinary retry is offered only for the newest
    /// question. A failed question with a later (ended hold) row offers none; that row keeps its own retry.
    @Test func anOrdinaryRetryIsNotOfferedWhenALaterMessageExists() async throws {
        let r = try rig("r7-a-not-offered")
        var thread: ChatThread?
        r.failNext.value = true
        send(r, "FAILED-CLOUD", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let t = try #require(thread)
        let failed = try #require(t.sortedMessages.first { $0.content == "FAILED-CLOUD" })
        #expect(r.vm.errorRetryQuestionID(in: t, providers: r.store) == failed.id, "control: the newest failed question offers its retry")
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        r.vm.heldStops.stopped(modelID: gemma)
        let held = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        let before = t.sortedMessages.map(\.id)
        #expect(r.vm.errorRetryQuestionID(in: t, providers: r.store) == nil, "the card offered a retry under a later row")
        #expect(!ChatViewModel.ordinaryRetryAllowed(failed, in: t))
        r.vm.retry(from: failed, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.count == 1, "a retry that is not offered sent")
        #expect(t.sortedMessages.map(\.id) == before, "a row moved or went")
        #expect(r.vm.heldRows(in: t, providers: r.store).retryLabels[held.id] != nil, "the later row lost its own retry")
    }

    /// Call A: with the phone active, the failed phone question's ordinary retry is not offered under a later phone-only
    /// row; that row's own retry asks its own question, never another.
    @Test func aPhoneActiveRetryAsksItsOwnQuestion() async throws {
        let r = try rig("r7-a-phone-own")
        var thread: ChatThread?
        r.failNext.value = true
        send(r, "FIRST", in: &thread, on: r.phone)
        try await settle(r.vm)
        let t = try #require(thread)
        let first = try #require(t.sortedMessages.first { $0.content == "FIRST" })
        let held = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        r.vm.retry(from: first, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.count == 1, "the ordinary retry under a later row sent")
        r.vm.retry(from: held, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.count == 2)
        #expect(r.calls.value.last?.place == "phone")
        #expect(r.calls.value.last?.lastUser == "HELD-SECRET", "the phone retry asked another question")
    }

    /// Call A: a turn asks the question it was started for; one that would sort another question last sends nothing.
    @Test func aTurnNeverAsksAQuestionItWasNotStartedFor() async throws {
        let r = try rig("r7-a-asking")
        let t = ChatThread()
        r.context.insert(t)
        let older = Message(role: .user, content: "OLDER", thread: t)
        r.context.insert(older)
        r.context.insert(Message(role: .assistant, content: "its answer", thread: t))
        let newer = Message(role: .user, content: "NEWER", thread: t)
        r.context.insert(newer)
        try r.context.save()
        let refused = await r.llm.generateTurn(provider: r.phone, thread: t, systemPrompt: "", groundingAPIKey: nil,
                                               apiKey: "", asking: older.id)
        #expect(refused.refused)
        #expect(r.calls.value.isEmpty, "a turn for OLDER asked NEWER")
        let asked = await r.llm.generateTurn(provider: r.phone, thread: t, systemPrompt: "", groundingAPIKey: nil,
                                             apiKey: "", asking: newer.id)
        #expect(!asked.refused)
        #expect(r.calls.value.last?.lastUser == "NEWER")
    }

    /// Call A: the sent-before-confirmed mark lands on the question passed with the gate event, never on the user row
    /// that sorts last before the reply.
    @Test func flagsLandOnTheAskedQuestion() throws {
        let r = try rig("r7-a-flags")
        let t = ChatThread()
        r.context.insert(t)
        let asked = Message(role: .user, content: "ASKED", thread: t)
        asked.timestamp = Date().addingTimeInterval(-10)
        r.context.insert(asked)
        // Later than ASKED, earlier than the reply row the send writes now: the old rule's "last user row before it".
        let later = Message(role: .user, content: "LATER", thread: t)
        later.timestamp = Date().addingTimeInterval(-5)
        r.context.insert(later)
        try r.context.save()
        let turns = ReplyTurns()
        let g = turns.newGeneration()
        turns.handle(.send(g, place: .remote), in: t, context: r.context)
        turns.handle(.gatePassed(g, sealed: true, sentBeforeConfirmed: "record-key"), in: t, context: r.context,
                     question: asked)
        #expect(asked.sentBeforeConfirmed == "record-key")
        #expect(later.sentBeforeConfirmed == nil, "the mark landed on the last user row")
        #expect(turns.message(for: g, in: t)?.sentBeforeConfirmed == "record-key")
        // The isE2EE raise lands on the passed question too, with the later row present.
        ChatViewModel.stampAsked(asked, ended: .complete, usedE2EE: true, reasked: false, effort: .chatDefault)
        #expect(asked.isE2EE)
        #expect(!later.isE2EE, "isE2EE was raised on the last user row")
        // And the Think Harder restamp: on a passed (unsealed) question, never the later row.
        let reasked = Message(role: .user, content: "REASKED", thread: t)
        reasked.timestamp = Date().addingTimeInterval(-20)
        r.context.insert(reasked)
        let laterTime = later.timestamp
        let now = Date().addingTimeInterval(100)
        ChatViewModel.stampAsked(reasked, ended: .complete, usedE2EE: false, reasked: true, effort: .thinkHarder, now: now)
        #expect(reasked.timestamp == now)
        #expect(later.timestamp == laterTime, "the restamp landed on the later row")
        // A sealed question keeps its send time.
        let sealedTime = asked.timestamp
        ChatViewModel.stampAsked(asked, ended: .complete, usedE2EE: true, reasked: true, effort: .thinkHarder, now: now)
        #expect(asked.timestamp == sealedTime)
    }

    /// Android parity: state a build cannot read is kept as it is; nothing but "delete all chats" writes over it.
    @Test func unreadableHeldStateIsNeverOverwritten() throws {
        let suite = "r6-d-unreadable-store"
        let defaults = try #require(UserDefaults(suiteName: suite))
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let raw = Data("written by another build".utf8)
        defaults.set(raw, forKey: UserDefaultsKey.heldSendsPhoneOnly)
        let store = HeldSendStore(testDefaults: defaults)
        #expect(store.unreadable)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        store.end([UUID()])
        store.answered([UUID()])
        #expect(defaults.data(forKey: UserDefaultsKey.heldSendsPhoneOnly) == raw)
        #expect(defaults.object(forKey: UserDefaultsKey.heldSends) == nil, "nothing written beside it either")
    }

    /// Call B (2026-12-18): "delete all chats" is the way out of an unreadable state; it clears the raw value.
    @Test func deleteAllClearsUnreadableHeldState() throws {
        let r = try rig("r7-b-delete-all")
        r.defaults.set(Data("written by another build".utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        #expect(r.vm.heldSends.unreadable)
        try ThreadDeletion.deleteAll(in: r.context, held: r.vm.heldSends)
        #expect(r.defaults.object(forKey: UserDefaultsKey.heldSendsPhoneOnly) == nil)
        #expect(!r.vm.heldSends.unreadable)
    }

    /// Call B: while unreadable, a question from an earlier launch never leaves the phone: a cloud send carries only its
    /// own question (no history, no title), and a cloud retry of the earlier question sends nothing.
    @Test func aHeldQuestionFromBeforeCannotLeaveWhileUnreadable() async throws {
        let r = try rig("r7-b-from-before")
        r.settings.generatedTitlesEnabled = true
        let titleCalls = LockedBox<[Call]>([])
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let held = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        // The next launch, with state it cannot read.
        let raw = Data("written by another build".utf8)
        r.defaults.removeObject(forKey: UserDefaultsKey.heldSends)
        r.defaults.set(raw, forKey: UserDefaultsKey.heldSendsPhoneOnly)
        let vm = ChatViewModel()
        vm.heldSends = HeldSendStore(testDefaults: r.defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        vm.phoneModelArriving = { _ in false }
        vm.makeTitleTransport = { _, _, _ in Recorder(place: "title", calls: titleCalls, failNext: LockedBox<Bool>(false)) }
        #expect(vm.heldSends.unreadable)
        #expect(vm.heldSends.entry(for: held.id) == nil, "control: the hold can't be read")
        r.store.currentProviderID = r.cloud.id.uuidString
        vm.retry(from: held, currentThread: &thread, modelContext: r.context, settings: r.settings,
                 providers: r.store, session: r.session, llm: r.llm)
        try await settle(vm)
        #expect(r.calls.value.isEmpty, "a question from before reached the cloud")
        #expect(t.sortedMessages.map(\.content) == ["HELD-SECRET"], "the refused retry touched a row")
        vm.prompt = "asked of the cloud"
        vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                    session: r.session, llm: r.llm)
        try await settle(vm)
        await vm.titleTask?.value
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(userTexts(cloud) == ["asked of the cloud"], "the cloud request carried history")
        #expect(titleCalls.value.isEmpty, "a title request went out while unreadable")
        #expect(r.defaults.data(forKey: UserDefaultsKey.heldSendsPhoneOnly) == raw)
    }

    /// Call B: a phone reply marked as having seen a phone-only question, from before the state became unreadable, never
    /// reaches the cloud; a phone turn meanwhile carries no tools.
    @Test func anEarlierMarkedReplyCannotLeaveWhileUnreadable() async throws {
        let r = try rig("r7-b-marked")
        let savedKey = r.settings.braveSearchKey
        let savedChip = r.settings.braveGroundingEnabled
        defer {
            r.settings.braveSearchKey = savedKey
            r.settings.braveGroundingEnabled = savedChip
        }
        r.settings.braveSearchKey = "test-brave-key"
        r.settings.braveGroundingEnabled = true
        numberPhoneReplies(r)
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        let t = try #require(thread)
        let reply = try #require(t.sortedMessages.first { $0.content == "PHONE-REPLY-1" })
        #expect(r.vm.heldSends.withheld(in: t.id, localModelID: nil).contains(reply.id), "control: marked")
        let raw = Data("written by another build".utf8)
        r.defaults.set(raw, forKey: UserDefaultsKey.heldSendsPhoneOnly)
        let vm = ChatViewModel()
        vm.heldSends = HeldSendStore(testDefaults: r.defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        vm.phoneModelArriving = { _ in false }
        vm.prompt = "a phone send while unreadable"
        r.store.currentProviderID = r.phone.id.uuidString
        vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                    session: r.session, llm: r.llm)
        try await settle(vm)
        #expect(r.calls.value.last?.place == "phone")
        #expect(r.calls.value.last?.includeTools == false, "a phone turn carried tools while unreadable")
        vm.prompt = "asked of the cloud"
        r.store.currentProviderID = r.cloud.id.uuidString
        vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                    session: r.session, llm: r.llm)
        try await settle(vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("PHONE-REPLY-1"), "a marked reply reached the cloud")
        #expect(!cloud.text.contains("HELD-SECRET"))
        #expect(userTexts(cloud) == ["asked of the cloud"])
        // Android parity (d): a search query could carry a held question's words off the phone too.
        #expect(cloud.includeTools == false, "a cloud turn carried tools while unreadable")
    }

    /// Call B: while unreadable a hold is refused, the draft stays, and the composer says why (wording PENDING).
    @Test func aRefusedHoldShowsTheUnreadableLine() throws {
        let r = try rig("r7-b-line")
        r.defaults.set(Data("written by another build".utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        var thread: ChatThread?
        hold(r, "NOT-HELD", in: &thread, for: gemma)
        #expect(r.vm.prompt == "NOT-HELD")
        #expect(!(thread?.sortedMessages.contains { $0.content == "NOT-HELD" } ?? false))
        #expect(r.vm.imageNote == HeldSendStore.Copy.heldUnreadable)
        #expect(HeldSendStore.Copy.heldUnreadable == HeldSendStore.Copy.heldUnreadable.lowercased())
    }

    /// Android parity: a model this phone can never run shows a neutral line and "remove", not a retry.
    @Test func aModelThisPhoneCanNeverRunOffersRemoveNotRetry() async throws {
        let r = try rig("r6-d-never")
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        r.vm.phoneModelCanRun = { _ in false }
        let rows = r.vm.heldRows(in: t, providers: r.store)
        let row = rows.row(question.id, ordinary: false, didntFinishOf: nil)
        #expect(row.retryOf == nil)
        #expect(!row.notSent)
        #expect(row.removable)
        #expect(row.note == HeldSendStore.Copy.cannotRun(name: HeldSendStore.shortName(ofModelID: gemma)))
        r.vm.removeQuestion(question, in: t, modelContext: r.context, providers: r.store)
        #expect(t.sortedMessages.map(\.content) == ["asked of the cloud", "an answer"])
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty)
    }

    /// Android parity: "remove" on a not-sent row deletes the question and its own replies, nothing after them; a row
    /// still waiting for its download offers no remove.
    @Test func aNotSentQuestionIsRemovedWithItsOwnReplies() async throws {
        let r = try rig("r6-d-remove")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        #expect(!r.vm.heldRows(in: t, providers: r.store).removable.contains(question.id), "control: still waiting")
        r.vm.removeQuestion(question, in: t, modelContext: r.context, providers: r.store)
        #expect(t.sortedMessages.count == 1, "a waiting question was removed")
        r.cutNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        r.vm.heldSends.end([question.id])
        let row = r.vm.heldRows(in: t, providers: r.store).row(question.id, ordinary: false, didntFinishOf: nil)
        #expect(row.removable && row.notSent)
        r.vm.removeQuestion(question, in: t, modelContext: r.context, providers: r.store)
        #expect(t.sortedMessages.map(\.content) == ["asked of the cloud", "an answer"], "its cut-off reply goes with it")
        #expect(r.vm.heldSends.entry(for: question.id) == nil)
    }

    /// The round-7 review: "remove" during a live turn in the chat is refused; the row stays until the turn ends.
    @Test func removeDuringALiveTurnIsRefused() async throws {
        let r = try rig("r7-remove-live")
        let linger = LockedBox<Bool>(false)
        r.llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: Lingering(place: provider.name, calls: r.calls, lingerNext: linger),
                                   priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        let question = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        #expect(r.vm.heldRows(in: t, providers: r.store).removable.contains(question.id), "control: removable when idle")
        linger.value = true
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        for _ in 0..<150 where r.calls.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try #require(r.vm.generatingThreadID == t.id, "control: the cloud turn is live")
        r.vm.removeQuestion(question, in: t, modelContext: r.context, providers: r.store)
        #expect(t.sortedMessages.contains { $0.id == question.id }, "removed during a live turn")
        #expect(r.vm.heldSends.entry(for: question.id) != nil)
        try await settle(r.vm)
        #expect(r.vm.heldRows(in: t, providers: r.store).removable.contains(question.id), "removable again once it ends")
    }

    /// Android parity: a completed release clears every question its hold took, not only the one it asked.
    @Test func aCompletedReleaseClearsEveryQuestionItTook() async throws {
        let r = try rig("r6-d-release-clears")
        var thread: ChatThread?
        hold(r, "OLDER", in: &thread, for: gemma)
        hold(r, "NEWER", in: &thread, for: gemma)
        let t = try #require(thread)
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).isEmpty)
        #expect(r.vm.heldRows(in: t, providers: r.store).notSent.isEmpty)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(userTexts(r.calls.value.last) == ["OLDER", "NEWER", "asked of the cloud"])
    }

    // MARK: Round 8

    /// The next launch, with a phone-only key this build cannot read (the held key as it was).
    private func relaunchedUnreadable(_ r: Rig) -> ChatViewModel {
        r.defaults.set(Data("written by another build".utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        let vm = ChatViewModel()
        vm.heldSends = HeldSendStore(testDefaults: r.defaults)
        vm.heldStops = HeldSendStops(store: vm.heldSends)
        vm.phoneModelInstalled = { _ in true }
        vm.phoneModelArriving = { _ in false }
        return vm
    }

    /// Item 1 (the maintainer's call, 2026-12-18): while unreadable a phone turn carries only its own question, so no
    /// reply is written that saw a held question it could not be marked for.
    @Test func aPhoneTurnCarriesOnlyItsOwnQuestionWhileUnreadable() async throws {
        let r = try rig("r8-1-phone-own")
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let vm = relaunchedUnreadable(r)
        #expect(vm.heldSends.unreadable)
        r.store.currentProviderID = r.phone.id.uuidString
        vm.prompt = "a phone send while unreadable"
        vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                    session: r.session, llm: r.llm)
        try await settle(vm)
        let call = try #require(r.calls.value.last)
        #expect(call.place == "phone")
        #expect(userTexts(call) == ["a phone send while unreadable"], "a phone turn carried history while unreadable")
        #expect(!call.text.contains("HELD-SECRET"))
    }

    /// Item 2: an unreadable store hands out no release (its clear could not be written, so the same question would be
    /// released after every turn), says so on every composer line, and a release taken before sends nothing.
    @Test func anUnreadablePhoneOnlyKeyReleasesNothing() async throws {
        let r = try rig("r8-2-no-loop")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        // Read before the state goes unreadable: since round 36 holds and marks are one value, and an unreadable store
        // reads no part of it (all is empty, never a guess).
        let held = try #require(r.vm.heldSends.all.first, "control: the hold was saved")
        let vm = relaunchedUnreadable(r)
        #expect(vm.heldSends.all.isEmpty, "an unreadable store read a hold")
        // The take is refused by its unreadable guard (the holds read as none, so it could hand out nothing anyway).
        let revision = vm.heldRevision
        #expect(vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil)
        #expect(vm.heldRevision == revision, "a refused take still bumped the release key")
        let t = try #require(thread)
        // Round 10: no "sends when gemma is ready" for a release that will not come.
        #expect(vm.heldLine(in: t.id, fraction: 0.5, activeModelID: gemma) == HeldSendStore.Copy.heldUnreadable)
        #expect(vm.heldLine(in: t, fraction: 0.5, activeModelID: gemma) == HeldSendStore.Copy.heldUnreadable)
        // A release made anyway (an old take) sends nothing either.
        let question = try #require(t.sortedMessages.first { $0.content == "HELD-SECRET" })
        r.store.currentProviderID = r.phone.id.uuidString
        vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                 providers: r.store, session: r.session, llm: r.llm,
                 release: ChatViewModel.HeldRelease(question: question, held: held, stops: 0, installed: { _ in true }))
        try await settle(vm)
        #expect(r.calls.value.isEmpty, "a release went out while unreadable")
    }

    /// Item 3: while unreadable with a cloud model active, an old newest question draws no retry (retry would do
    /// nothing); on the phone, or for a question of this launch, it does.
    @Test func noRetryIsDrawnThatWouldSendNothingWhileUnreadable() async throws {
        let r = try rig("r8-3-no-silent-retry")
        let t = ChatThread()
        r.context.insert(t)
        let old = Message(role: .user, content: "OLD", thread: t)
        r.context.insert(old)
        try r.context.save()
        let vm = relaunchedUnreadable(r)
        r.store.currentProviderID = r.cloud.id.uuidString
        #expect(vm.unsentQuestionID(in: t, providers: r.store) == nil, "an unsent retry that sends nothing")
        #expect(vm.errorRetryQuestionID(in: t, providers: r.store) == nil, "an error-card retry that sends nothing")
        r.store.currentProviderID = r.phone.id.uuidString
        #expect(vm.unsentQuestionID(in: t, providers: r.store) == old.id, "control: the phone may ask it")
        #expect(vm.errorRetryQuestionID(in: t, providers: r.store) == old.id)
        // A question of this launch keeps its cloud retry.
        var thread: ChatThread? = t
        r.failNext.value = true
        r.store.currentProviderID = r.cloud.id.uuidString
        vm.prompt = "NEW"
        vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                    session: r.session, llm: r.llm)
        try await settle(vm)
        let new = try #require(t.sortedMessages.first { $0.content == "NEW" })
        #expect(vm.errorRetryQuestionID(in: t, providers: r.store) == new.id)
        // Round 10: a cut-off reply under an old question offers no retry, no Think Harder, no error-card retry and no
        // alert resend under the cloud; on the phone each is offered.
        let t2 = ChatThread()
        r.context.insert(t2)
        let old2 = Message(role: .user, content: "OLD", thread: t2)
        old2.timestamp = Date().addingTimeInterval(-10)
        r.context.insert(old2)
        let cut = Message(role: .assistant, content: "OLD-REPLY cut off", thread: t2)
        cut.timestamp = Date().addingTimeInterval(-9)
        r.context.insert(cut)
        try r.context.save()
        r.store.currentProviderID = r.cloud.id.uuidString
        let rows = vm.heldRows(in: t2, providers: r.store)
        #expect(rows.row(cut.id, ordinary: false, didntFinishOf: old2.id).retryOf == nil, "a cut-off reply's retry")
        #expect(rows.row(old2.id, ordinary: true, didntFinishOf: nil).retryOf == nil, "the question's own retry")
        #expect(!vm.thinkHarderMayAsk(in: t2, providers: r.store), "think harder on a question that may not leave")
        #expect(vm.errorRetryQuestionID(in: t2, providers: r.store) == nil, "an error-card retry")
        vm.holdRetryForAlert(old2, effort: .chatDefault)
        #expect(vm.pendingRetry == nil, "a send anyway that would send nothing")
        r.store.currentProviderID = r.phone.id.uuidString
        #expect(vm.heldRows(in: t2, providers: r.store).row(cut.id, ordinary: false, didntFinishOf: old2.id).retryOf
                == old2.id, "control: the phone may ask it")
        #expect(vm.thinkHarderMayAsk(in: t2, providers: r.store))
        #expect(vm.errorRetryQuestionID(in: t2, providers: r.store) == old2.id)
    }

    /// Round 10: the composer says why whenever the chat has a question that may not leave, not only on a refused
    /// hold. Since round 47, while unreadable every composer says so, on the phone and in a new chat too.
    @Test func theUnreadableLineShowsForAnOldQuestionUnderACloudModel() async throws {
        let r = try rig("r10-composer-line")
        let t = ChatThread()
        r.context.insert(t)
        r.context.insert(Message(role: .user, content: "OLD", thread: t))
        try r.context.save()
        let vm = relaunchedUnreadable(r)
        #expect(vm.heldLine(in: t, fraction: nil, activeModelID: nil) == HeldSendStore.Copy.heldUnreadable)
        // Round 47 (the maintainer's call, 2026-12-19): unreadable, every composer says so, the phone's too.
        #expect(vm.heldLine(in: t, fraction: nil, activeModelID: gemma) == HeldSendStore.Copy.heldUnreadable)
        // A new question sends; the old one still may not leave, so the line stays.
        var thread: ChatThread? = t
        r.store.currentProviderID = r.cloud.id.uuidString
        vm.prompt = "NEW"
        vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                    session: r.session, llm: r.llm)
        try await settle(vm)
        #expect(userTexts(r.calls.value.last) == ["NEW"])
        #expect(vm.heldLine(in: t, fraction: nil, activeModelID: nil) == HeldSendStore.Copy.heldUnreadable)
        // A chat of this launch too: nothing can say what waits while unreadable.
        let fresh = ChatThread()
        r.context.insert(fresh)
        #expect(vm.heldLine(in: fresh, fraction: nil, activeModelID: nil) == HeldSendStore.Copy.heldUnreadable)
        #expect(HeldSendStore.Copy.heldUnreadable == HeldSendStore.Copy.heldUnreadable.lowercased())
    }

    /// Round 10: while unreadable a turn carries its own question and no other row: a reply with no question before
    /// it (which wireHistory alone keeps) never goes.
    @Test func anUnreadableTurnCarriesOnlyItsQuestionPastAnOrphanReply() async throws {
        let r = try rig("r10-orphan")
        let t = ChatThread()
        r.context.insert(t)
        let orphan = Message(role: .assistant, content: "ORPHAN-REPLY", thread: t)
        orphan.timestamp = Date().addingTimeInterval(-20)
        r.context.insert(orphan)
        let old = Message(role: .user, content: "OLD", thread: t)
        old.timestamp = Date().addingTimeInterval(-10)
        r.context.insert(old)
        let oldReply = Message(role: .assistant, content: "OLD-REPLY", thread: t)
        oldReply.timestamp = Date().addingTimeInterval(-9)
        r.context.insert(oldReply)
        try r.context.save()
        let vm = relaunchedUnreadable(r)
        var thread: ChatThread? = t
        for place in [r.cloud, r.phone] {
            r.store.currentProviderID = place.id.uuidString
            vm.prompt = "NEW on \(place.name)"
            vm.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                        session: r.session, llm: r.llm)
            try await settle(vm)
            let call = try #require(r.calls.value.last)
            #expect(call.place == place.name)
            #expect(userTexts(call) == ["NEW on \(place.name)"], "a turn carried history while unreadable")
            #expect(!call.messages.contains { $0["role"] as? String == "assistant" }, "a reply went with it")
            #expect(!call.text.contains("ORPHAN-REPLY"))
        }
        let asked = try #require(t.sortedMessages.last { $0.role == .user })
        #expect(vm.turnWithheld(in: t, localModelID: nil, asking: asked) == Set(t.messages.map(\.id)).subtracting([asked.id]))
    }

    /// Item 5: a retry that may not leave (here: tapped under a cloud place, and the question is from before an
    /// unreadable launch) is refused at its tap (`mayLeaveWhileUnreadable`): the reply it would replace stays. It no
    /// longer reaches generateResponse's own wire refusal (`wireAsks`), which the race below used to reach.
    @Test func aRetryRefusedBeforeTheWireDeletesNothing() async throws {
        let r = try rig("r8-5-refused-retry")
        var thread: ChatThread? = ChatThread()
        let t = try #require(thread)
        r.context.insert(t)
        let old = Message(role: .user, content: "OLD", thread: t)
        old.timestamp = Date().addingTimeInterval(-10)
        r.context.insert(old)
        let reply = Message(role: .assistant, content: "OLD-REPLY", thread: t)
        reply.timestamp = Date().addingTimeInterval(-9)
        r.context.insert(reply)
        try r.context.save()
        let vm = relaunchedUnreadable(r)
        // A retry goes where it was tapped (212); tapped under a cloud place while the phone-only set is unreadable,
        // the question from before may not leave, so the retry is refused before the wire.
        r.store.currentProviderID = r.cloud.id.uuidString
        vm.retry(from: old, currentThread: &thread, modelContext: r.context, settings: r.settings,
                 providers: r.store, session: r.session, llm: r.llm)
        try await settle(vm)
        #expect(r.calls.value.isEmpty, "a question from before reached the cloud")
        #expect(t.sortedMessages.map(\.content) == ["OLD", "OLD-REPLY"], "a refused retry deleted the reply it replaces")
        #expect(t.sortedMessages.contains { $0.id == reply.id })
    }

    /// protects: `wireAsks` in generateResponse (the review of 2026-12-23 found no path to it; this is one). The held
    /// state is readable at the tap, so the retry begins; a write of it fails before the turn reads it (a full disk,
    /// another chat's hold), so the question from before may no longer leave. Nothing goes, and the reply stays.
    @Test func aRetryWhoseHeldStateTurnsUnreadableDuringItsWaitDeletesNothing() async throws {
        let r = try rig("r212-wire-asks")
        var thread: ChatThread? = ChatThread()
        let t = try #require(thread)
        r.context.insert(t)
        let old = Message(role: .user, content: "OLD", thread: t)
        old.timestamp = Date().addingTimeInterval(-10)
        r.context.insert(old)
        let reply = Message(role: .assistant, content: "OLD-REPLY", thread: t)
        reply.timestamp = Date().addingTimeInterval(-9)
        r.context.insert(reply)
        try r.context.save()
        r.store.currentProviderID = r.cloud.id.uuidString
        try #require(!r.vm.heldSends.unreadable, "precondition: readable at the tap")
        r.vm.retry(from: old, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm)
        try #require(r.vm.generatingThreadID == t.id, "precondition: the retry began")
        // Before the turn's task runs.
        r.vm.heldSends.failWrites = true
        r.vm.heldSends.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        try #require(r.vm.heldSends.unreadable, "precondition: unreadable before the turn reads it")
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty, "a question from before reached the cloud")
        #expect(t.sortedMessages.map(\.content) == ["OLD", "OLD-REPLY"], "a refused retry deleted the reply it replaces")
        #expect(t.sortedMessages.contains { $0.id == reply.id })
    }

    /// The rule itself: the turn's own question is the last one on its wire.
    @Test func theWireAsksOnlyTheTurnsOwnQuestion() throws {
        let r = try rig("r212-wire-rule")
        let t = ChatThread()
        r.context.insert(t)
        func row(_ role: Role, _ text: String, _ ago: TimeInterval) -> Message {
            let m = Message(role: role, content: text, thread: t)
            m.timestamp = Date().addingTimeInterval(-ago)
            r.context.insert(m)
            return m
        }
        let first = row(.user, "FIRST", 30)
        _ = row(.assistant, "REPLY", 20)
        let later = row(.user, "LATER", 10)
        try r.context.save()
        t.invalidateSortedMessages()
        #expect(ChatViewModel.wireAsks(later, in: t, withheld: []))
        #expect(!ChatViewModel.wireAsks(first, in: t, withheld: []), "a later question would be asked in its place")
        #expect(ChatViewModel.wireAsks(first, in: t, withheld: [later.id]), "a held later question is not on the wire")
        #expect(!ChatViewModel.wireAsks(later, in: t, withheld: [later.id]), "its own question is held off the wire")
        #expect(!ChatViewModel.wireAsks(later, in: t, withheld: [first.id, later.id]), "an empty wire asks nothing")
        #expect(ChatViewModel.wireAsks(nil, in: t, withheld: []), "a turn with no question of its own")
    }

    /// protects: the race aRetryRefusedBeforeTheWireDeletesNothing held before a retry kept the place of its tap (the review of 2026-12-23).
    /// Tapped under the phone while the phone-only set is unreadable, a cloud place picked before the turn's task
    /// reads the place: the question from before never reaches the cloud; it is asked on the phone, where it was tapped.
    @Test func aRetryTappedOnThePhoneNeverReachesACloudPickedDuringItsStopWait() async throws {
        let r = try rig("r8-5-retry-keeps-phone")
        var thread: ChatThread? = ChatThread()
        let t = try #require(thread)
        r.context.insert(t)
        let old = Message(role: .user, content: "OLD", thread: t)
        old.timestamp = Date().addingTimeInterval(-10)
        r.context.insert(old)
        let reply = Message(role: .assistant, content: "OLD-REPLY", thread: t)
        reply.timestamp = Date().addingTimeInterval(-9)
        r.context.insert(reply)
        try r.context.save()
        let vm = relaunchedUnreadable(r)
        r.store.currentProviderID = r.phone.id.uuidString
        vm.retry(from: old, currentThread: &thread, modelContext: r.context, settings: r.settings,
                 providers: r.store, session: r.session, llm: r.llm)
        // Before the turn's task reads the place.
        r.store.currentProviderID = r.cloud.id.uuidString
        try await settle(vm)
        #expect(!r.calls.value.contains { $0.place == r.cloud.name }, "a question from before reached the cloud")
        #expect(r.calls.value.map(\.place) == [r.phone.name], "the retry did not run where it was tapped")
    }

    // MARK: Round 11: per-chat turn state

    /// Round 11, items 4 and 6: the error card read the one `turnQuestion` and the engine's one error. A's failed
    /// question with a later held row offers no retry after B's turn (it offered the held question's), and A keeps its
    /// own error while B's turn succeeds.
    @Test func theErrorCardRetriesOnlyItsOwnChatsQuestion() async throws {
        let r = try rig("r11-4-error-card")
        var a: ChatThread?
        r.failNext.value = true
        send(r, "FAILED-CLOUD", in: &a, on: r.cloud)
        try await settle(r.vm)
        let chatA = try #require(a)
        let failed = try #require(chatA.sortedMessages.first { $0.content == "FAILED-CLOUD" })
        #expect(r.vm.errorRetryQuestionID(in: chatA, providers: r.store) == failed.id, "control: the failed question")
        #expect(r.vm.lastError(in: chatA.id) != nil, "control: A's card")
        hold(r, "HELD", in: &a, for: gemma)
        var b: ChatThread?
        send(r, "B-QUESTION", in: &b, on: r.cloud)
        try await settle(r.vm)
        let chatB = try #require(b)
        #expect(r.vm.errorRetryQuestionID(in: chatA, providers: r.store) == nil,
                "A's card offered a retry of a question that never failed")
        #expect(r.vm.lastError(in: chatA.id) != nil, "B's turn cleared A's card")
        #expect(r.vm.lastError(in: chatB.id) == nil, "A's error showed in B")
    }

    /// Round 11, item 6: the release's "sending" line was one chat id; a send in another chat cleared it.
    @Test func aSendInAnotherChatKeepsTheReleasingLine() async throws {
        let r = try rig("r11-6-releasing")
        var a: ChatThread?
        hold(r, "HELD", in: &a, for: gemma)
        let chatA = try #require(a)
        _ = try release(r, on: r.phone, thread: &a)
        #expect(r.vm.isReleasing(in: chatA.id), "precondition: A's line says sending")
        var b: ChatThread?
        send(r, "B-QUESTION", in: &b, on: r.cloud)
        #expect(r.vm.isReleasing(in: chatA.id), "B's send cleared A's sending line")
        #expect(!r.vm.isReleasing(in: try #require(b).id))
        try await settle(r.vm)
        r.vm.heldReleaseSettled()
        #expect(!r.vm.isReleasing(in: chatA.id), "the line outlived its turn")
    }

    /// The unreadable line ends "delete all chats to clear this": after delete all, a held question shows the ordinary
    /// line and is held again.
    @Test func deleteAllClearsTheUnreadableLine() async throws {
        let r = try rig("r11-delete-all-line")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let vm = relaunchedUnreadable(r)
        #expect(vm.heldLine(in: t, fraction: nil, activeModelID: nil) == HeldSendStore.Copy.heldUnreadable,
                "precondition: the line that names delete all")
        try ThreadDeletion.deleteAll(in: r.context, held: vm.heldSends)
        #expect(!vm.heldSends.unreadable)
        var fresh: ChatThread?
        vm.prompt = "NEW"
        vm.hold(currentThread: &fresh, modelContext: r.context, modelID: gemma)
        let n = try #require(fresh)
        let line = vm.heldLine(in: n, fraction: nil, activeModelID: nil)
        #expect(line != nil && line != HeldSendStore.Copy.heldUnreadable, "the unreadable line outlived delete all")
        #expect(vm.imageNote != HeldSendStore.Copy.heldUnreadable)
        #expect(vm.heldSends.all.map(\.threadID) == [n.id], "nothing is held again")
    }

    /// Android review (b), checked on iOS (2026-12-18): a stored shape this build does not know, an unknown key or a
    /// missing one, is unreadable, never "nothing held", and is not written over.
    @Test func anUnknownOrKeylessShapeIsUnreadable() throws {
        let suite = "r13-b-unknown-shape"
        let defaults = try #require(UserDefaults(suiteName: suite))
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let thread = UUID().uuidString, question = UUID().uuidString
        let shapes = [
            #"[{"threadID":"\#(thread)","messageID":"\#(question)","ended":false,"modelID":"m","kind":"any"}]"#,
            #"[{"messageID":"\#(question)"}]"#,
            #"[{}]"#,
            #"{"threadID":"\#(thread)"}"#,
        ]
        for shape in shapes {
            defaults.set(Data(shape.utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
            let store = HeldSendStore(testDefaults: defaults)
            #expect(store.unreadable, "read as nothing held: \(shape)")
            store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
            #expect(defaults.data(forKey: UserDefaultsKey.heldSendsPhoneOnly) == Data(shape.utf8), "written over: \(shape)")
        }
        let legacy = #"[{"threadID":"\#(thread)","messageID":"\#(question)","ended":true}]"#
        defaults.set(Data(legacy.utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        #expect(!HeldSendStore(testDefaults: defaults).unreadable, "control: an entry saved before modelID reads")
    }

    /// Android review (b): the held question's row was saved before its phone-only mark; killed between, it was an
    /// ordinary question a cloud retry could send. The mark is written first.
    @Test func theMarkIsWrittenBeforeTheRowIsSaved() throws {
        let r = try rig("r13-b-mark-first")
        let markedAtSave = LockedBox<[Bool]>([])
        let defaults = r.defaults
        let token = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: r.context,
                                                           queue: nil) { _ in
            markedAtSave.withValue { $0.append(!HeldSendStore(testDefaults: defaults).phoneOnly.isEmpty) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        try #require(!markedAtSave.value.isEmpty, "control: the row was saved")
        #expect(markedAtSave.value.first == true, "the row was saved before its phone-only mark")
    }

    /// Round 14, L3: a mark whose row never saved (a kill between the two) is dropped at launch; a row's mark stays.
    @Test func aMarkWithNoRowIsDroppedAtLaunch() throws {
        let r = try rig("r14-l3-orphans")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let kept = try #require(t.sortedMessages.first).id
        let orphan = UUID()
        r.vm.heldSends.hold(messageID: orphan, threadID: t.id, modelID: gemma)   // killed before its row was saved
        let relaunched = ChatViewModel()
        relaunched.heldSends = HeldSendStore(testDefaults: r.defaults)
        relaunched.dropOrphanedHolds(in: r.context)
        #expect(relaunched.heldSends.entry(for: orphan) == nil, "the orphaned mark survived the launch")
        #expect(!relaunched.heldSends.all.flatMap(\.messageIDs).contains(orphan))
        #expect(relaunched.heldSends.entry(for: kept) != nil, "a saved question lost its mark")
        #expect(relaunched.heldSends.all.flatMap(\.messageIDs).contains(kept))
    }

    /// Round 15, H1: on the empty stand-in store (the real one failed to open) every row reads as gone, and the launch
    /// cleanup wiped every mark. It never drops marks then.
    @Test func theStandInStoreDropsNoMarks() throws {
        let r = try rig("r15-h1-stand-in")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let held = try #require(thread)
        let kept = try #require(held.sortedMessages.first).id
        let standIn = try TestStore.inMemory()
        let before = TeemoonApp.storeOpenFailure
        TeemoonApp.storeOpenFailure = "the store did not open"
        defer { TeemoonApp.storeOpenFailure = before }
        let relaunched = ChatViewModel()
        relaunched.heldSends = HeldSendStore(testDefaults: r.defaults)
        relaunched.dropOrphanedHolds(in: standIn.mainContext)
        #expect(relaunched.heldSends.entry(for: kept) != nil, "the stand-in store wiped a phone-only mark")
        #expect(relaunched.heldSends.all.flatMap(\.messageIDs).contains(kept), "the stand-in store wiped a hold")
    }

    /// Android parity (e): a phone Think Harder over a chat holding a phone-only question wrote its reply row, and
    /// marked it as having seen the question, only at the end. Killed before, nothing marked the reply. Its row is made
    /// and marked before the request.
    @Test func aPhoneThinkHardersReplyIsMarkedBeforeItsRequest() async throws {
        let r = try rig("parity-e-th-mark")
        var thread: ChatThread?
        let phoneOnly = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        send(r, "ordinary", in: &thread, on: r.phone)
        try await settle(r.vm)
        let t = try #require(thread)
        let question = try #require(t.sortedMessages.last { $0.content == "ordinary" })
        let answers = Set(t.sortedMessages.filter { $0.role == .assistant }.map(\.id))
        let latch = ConfirmPendingSendAnywayTests.Latched()
        r.llm.makeLanguageModel = { _, _, prior, _, events, _ in
            TransportLanguageModel(transport: latch, priorMessages: prior, events: events)
        }
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, effort: .thinkHarder)
        await latch.entered()   // a kill now leaves the store as it is
        let marked = Set(r.vm.heldSends.entry(for: phoneOnly.id)?.replies ?? [])
        #expect(!marked.subtracting(answers).isEmpty, "the Think Harder's reply was not marked before its request")
        latch.open()
        try await settle(r.vm)
    }

    /// Round 22, 5: a phone Think Harder the engine refused (nothing ran) left its early row, empty, reading "didn't
    /// finish". The row goes, and with it the mark that named it.
    @Test func aRefusedPhoneThinkHarderLeavesNoEmptyRow() async throws {
        let r = try rig("r22-5-refused-th")
        var thread: ChatThread?
        let phoneOnly = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = Message(role: .user, content: "what is in this photo", thread: t)
        question.timestamp = Date().addingTimeInterval(1)
        r.context.insert(question)
        r.context.insert(ImageAttachment(id: UUID(), messageID: question.id, index: 0, mimeType: "image/jpeg",
                                         width: 1, height: 1, data: Data([1]), thumbnail: Data([1])))
        let old = Message(role: .assistant, content: "old answer", thread: t)
        old.timestamp = Date().addingTimeInterval(2)
        r.context.insert(old)
        try r.context.save()
        t.invalidateSortedMessages()
        r.store.currentProviderID = r.phone.id.uuidString
        try #require(!r.phone.modelSeesImages, "precondition: the phone model refuses the photo")
        let calls = r.calls.value.count
        r.vm.retry(from: question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, effort: .thinkHarder)
        try await settle(r.vm)
        #expect(r.calls.value.count == calls, "control: the engine refused before any request")
        #expect(t.sortedMessages.filter { $0.role == .assistant }.map(\.content) == ["old answer"],
                "the refused Think Harder left an empty row")
        #expect((r.vm.heldSends.entry(for: phoneOnly.id)?.replies ?? []).allSatisfy { id in t.messages.contains { $0.id == id } },
                "a mark names a row that is gone")
    }

    /// Android parity (markPhoneOnly / markPhoneOnlyReply): a phone-only mark that cannot be written was ignored (an
    /// encode failure wrote nothing, or erased the key). It fails closed: the hold is refused with the draft kept, and
    /// the store reads as unreadable, so no earlier question or marked reply goes to the cloud and no hold is released.
    @Test func aMarkThatCannotBeWrittenFailsClosed() throws {
        let r = try rig("parity-mark-write-fails")
        var earlier: ChatThread?
        hold(r, "EARLIER-HELD", in: &earlier, for: gemma)
        let saved = try #require(r.vm.heldSends.storedData)
        r.vm.heldSends.failWrites = true
        var thread: ChatThread?
        hold(r, "NOT-HELD", in: &thread, for: gemma)
        #expect(r.vm.prompt == "NOT-HELD", "the draft was taken by a hold that was not written")
        #expect(thread == nil || !(thread?.sortedMessages.contains { $0.content == "NOT-HELD" } ?? false),
                "an unmarked question was saved as held")
        #expect(r.vm.heldSends.unreadable, "a failed write did not fail closed")
        #expect(r.vm.heldSends.storedData == saved, "a failed write erased the marks")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil,
                "a hold was released after a failed write")
    }

    /// Round 24, 1 and 2: the failed-write state was in one instance's memory: a relaunch, or any other instance,
    /// read the store as readable again. It is stored; a fresh instance (a relaunch) reads it, and only delete all,
    /// through any instance, clears it.
    @Test func aFailedWriteOutlivesARelaunchUntilDeleteAll() throws {
        let r = try rig("r24-failed-write-relaunch")
        r.vm.heldSends.failWrites = true
        var thread: ChatThread?
        hold(r, "NOT-HELD", in: &thread, for: gemma)
        try #require(r.vm.heldSends.unreadable, "precondition: the failed write")
        #expect(HeldSendStore(testDefaults: r.defaults).unreadable, "a relaunch read the store as readable")
        try ThreadDeletion.deleteAll(in: r.context, held: HeldSendStore(testDefaults: r.defaults))
        #expect(!r.vm.heldSends.unreadable, "delete all, through another instance, left the view model's store unreadable")
    }

    /// Round 24, 1: a phone reply whose "saw a phone-only question" mark could not be written was saved unmarked; after
    /// a relaunch it could reach the cloud. The store stays unreadable, so the cloud gets no history at all.
    @Test func aReplyWhoseMarkFailedNeverReachesTheCloudAfterARelaunch() async throws {
        let r = try rig("r24-reply-mark-fails")
        numberPhoneReplies(r)
        var thread: ChatThread?
        _ = try notSent(r, "HELD-SECRET", in: &thread, for: gemma)
        r.vm.heldSends.failWrites = true
        send(r, "an ordinary phone send", in: &thread, on: r.phone)
        try await settle(r.vm)
        let t = try #require(thread)
        // Since round 40 (L5) the mark is written before the request leaves, or nothing leaves: the phone turn whose
        // mark failed sends nothing, so no reply that saw the question exists to leak.
        #expect(!t.sortedMessages.contains { $0.content == "PHONE-REPLY-1" }, "a phone turn went out with its mark unwritten")
        #expect(!r.calls.value.contains { $0.place == "phone" })
        #expect(r.vm.lastError(in: t.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
        let relaunched = ChatViewModel()
        relaunched.heldSends = HeldSendStore(testDefaults: r.defaults)
        relaunched.heldStops = HeldSendStops(store: relaunched.heldSends)
        relaunched.phoneModelInstalled = { _ in true }
        relaunched.phoneModelArriving = { _ in false }
        relaunched.prompt = "asked of the cloud"
        r.store.currentProviderID = r.cloud.id.uuidString
        relaunched.generate(currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                            session: r.session, llm: r.llm)
        try await settle(relaunched)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("PHONE-REPLY-1"), "an unmarked reply that saw the question reached the cloud")
        #expect(!cloud.text.contains("HELD-SECRET"))
        #expect(userTexts(cloud) == ["asked of the cloud"], "the cloud request carried history while unreadable")
    }

    /// Round 24, 5: a refused hold in an existing chat left its question in the chat's messages (made with the chat,
    /// then deleted). It is made outside the chat until its mark is written.
    @Test func aRefusedHoldInAnExistingChatLeavesNoRow() throws {
        let r = try rig("r24-existing-chat")
        let chat = ChatThread()
        r.context.insert(chat)
        r.context.insert(Message(role: .user, content: "EARLIER", thread: chat))
        try r.context.save()
        chat.invalidateSortedMessages()
        r.vm.heldSends.failWrites = true
        var thread: ChatThread? = chat
        hold(r, "NOT-HELD", in: &thread, for: gemma)
        #expect(thread?.id == chat.id, "the existing chat was let go")
        #expect(!chat.messages.contains { $0.content == "NOT-HELD" }, "a refused hold left a row in the chat")
        #expect(r.vm.prompt == "NOT-HELD")
    }

    /// Round 25, 7: the hold's mark took and its hold write failed: the mark stayed, an orphan until delete all. Both go
    /// or neither does; since round 36 they are one write (HeldSendStore.State).
    @Test func aHoldWhoseSecondWriteFailsLeavesNoMark() throws {
        let r = try rig("r25-partial-write")
        let before = r.vm.heldSends.storedData
        r.vm.heldSends.writesBeforeFailure = 0   // the one write fails
        var thread: ChatThread?
        hold(r, "NOT-HELD", in: &thread, for: gemma)
        try #require(r.vm.heldSends.unreadable, "precondition: the hold write failed")
        #expect(r.vm.heldSends.storedData == before, "an orphan phone-only mark stayed")
        #expect(r.vm.prompt == "NOT-HELD")
    }

    /// Round 27 (the maintainer's call, 2026-12-18): a completed turn on the hold's own phone model, in its chat, carried
    /// the held question as context but left the hold, so the release asked it again: a duplicate answer. Round 28: the
    /// hold ends but the question stays phone-only (only a turn that asks it answers it), "kept on this phone", with no
    /// retry and no "not sent", also after a relaunch.
    @Test func aCompletedTurnOnTheHeldModelInItsChatEndsTheHold() async throws {
        let r = try rig("r27-turn-ends-hold")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let heldID = try #require(t.messages.first { $0.content == "HELD-Q" }).id
        send(r, "something else", in: &thread, on: r.phone)   // the file has landed: phoneModelInstalled is true
        try await settle(r.vm)
        let call = try #require(r.calls.value.last)
        #expect(call.place == "phone" && call.lastUser == "something else")
        #expect(call.text.contains("HELD-Q"), "precondition: the phone turn carried the held question")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) == nil, "the hold outlived a turn that carried it")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil,
                "the release would ask the held question again")
        #expect(r.calls.value.filter { $0.lastUser == "HELD-Q" }.isEmpty)

        // Round 28, 1: the mark stays.
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(heldID), "carrying a question is not answering it")
        #expect(r.vm.heldSends.isKept(heldID))
        let row = r.vm.heldRows(in: t, hasPhonePlace: { _ in true }).row(heldID, ordinary: false, didntFinishOf: nil)
        #expect(row.retryOf == nil && !row.notSent)
        #expect(row.note == HeldSendStore.Copy.keptOnPhone)

        // The cloud is sent neither the question nor the phone reply that saw it.
        send(r, "now the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("HELD-Q"))
        #expect(!cloud.messages.contains { $0["role"] as? String == "assistant" }, "the reply that saw it went to the cloud")

        // A relaunch: the launch sweep does not call it unsent.
        let after = ChatViewModel()
        after.heldSends = HeldSendStore(testDefaults: r.defaults)
        after.heldStops = HeldSendStops(store: after.heldSends)
        after.heldStops.endUnreplied { HeldSendStore.hasReply($0, in: r.context, joined: $1) }
        #expect(after.heldSends.isKept(heldID))
        let relaunched = after.heldRows(in: t, hasPhonePlace: { _ in true }).row(heldID, ordinary: false, didntFinishOf: nil)
        #expect(relaunched.retryOf == nil, "a kept question offers a retry after a relaunch")
        #expect(!relaunched.notSent)
        #expect(relaunched.note == HeldSendStore.Copy.keptOnPhone)
    }

    @Test func aFailedTurnOnTheHeldModelKeepsTheHold() async throws {
        let r = try rig("r27-failed-turn-keeps-hold")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.failNext.value = true
        send(r, "something else, which fails", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "a failed turn ended the hold")
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.calls.value.last?.lastUser == "HELD-Q", "the hold released later")
    }

    @Test func aTurnInAnotherChatEndsNoHold() async throws {
        let r = try rig("r27-other-chat")
        var held: ChatThread?
        hold(r, "HELD-Q", in: &held, for: gemma)
        let c = try #require(held)
        var other: ChatThread?
        send(r, "in another chat", in: &other, on: r.phone)
        try await settle(r.vm)
        let o = try #require(other)
        #expect(o.id != c.id)
        #expect(r.vm.heldSends.held(in: c.id, modelID: gemma) != nil, "a turn in another chat ended this chat's hold")
    }

    /// Round 28, 6: a cut-off phone turn ends nothing; the hold releases later.
    @Test func aCutOffTurnOnTheHeldModelKeepsTheHold() async throws {
        let r = try rig("r28-cutoff-keeps-hold")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.cutNext.value = true
        send(r, "something else, cut off", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "a cut-off turn ended the hold")
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.calls.value.last?.lastUser == "HELD-Q")
    }

    /// Round 28, 6: a completed turn on one phone model ends no hold for another.
    @Test func aCompletedTurnEndsNoOtherModelsHold() async throws {
        let r = try rig("r28-other-model")
        var thread: ChatThread?
        hold(r, "HELD-FOR-SECOND", in: &thread, for: second)
        let t = try #require(thread)
        send(r, "asked of gemma", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.calls.value.last?.place == "phone")
        #expect(r.vm.heldSends.held(in: t.id, modelID: second) != nil, "gemma's turn ended a hold for another model")
        let id = try #require(t.messages.first { $0.content == "HELD-FOR-SECOND" }).id
        #expect(!r.vm.heldSends.isKept(id))
    }

    /// Round 28, 6: with the store unreadable the turn's bookkeeping writes nothing: the stored hold is not erased.
    @Test func anUnreadableStoreKeepsItsHoldThroughACompletedTurn() async throws {
        let r = try rig("r28-unreadable")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let raw = try #require(r.vm.heldSends.storedData)
        r.vm.heldSends.failWrites = true
        send(r, "something else", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.vm.heldSends.unreadable)
        #expect(r.vm.heldSends.storedData == raw, "the stored hold changed while unreadable")
        let id = try #require(t.messages.first { $0.content == "HELD-Q" }).id
        #expect(!r.vm.heldSends.isKept(id))
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil)
    }

    /// Round 28, 2: a held question the request trimmed out (maxMessages) was not sent: its hold stays.
    @Test func aHeldQuestionTrimmedOutOfTheRequestKeepsItsHold() async throws {
        let r = try rig("r28-trimmed")
        let short = Provider(name: "phone-short", endpoint: "http://127.0.0.1:12/v1", model: "m", requiresAPIKey: false,
                             maxMessages: 2, localModelID: gemma)
        _ = r.store.addProvider(short)
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "asked of the cloud", in: &thread, on: r.cloud)   // history now runs past the held question
        try await settle(r.vm)
        send(r, "a short-window phone turn", in: &thread, on: short)
        try await settle(r.vm)
        let call = try #require(r.calls.value.last)
        #expect(call.place == "phone-short" && call.lastUser == "a short-window phone turn")
        #expect(!call.text.contains("HELD-Q"), "precondition: the window left the held question out")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "a question the request never carried lost its hold")
    }

    /// Round 28, 2: the on-device eviction reports how much history fit, newest kept.
    @Test func onDeviceEvictionReportsTheKeptSuffix() {
        let wire: [[String: Any]] = [["role": "user", "content": String(repeating: "old ", count: 400)],
                                     ["role": "assistant", "content": "a"], ["role": "user", "content": "b"]]
        let fit = LiteRTTransport.historyTurnsKept(wire, budgetTokens: 50)
        #expect(fit.suffix == 2)
        #expect(fit.turns.count == 2)
        #expect(LiteRTTransport.historyTurnsKept(wire, budgetTokens: 100_000).suffix == 3)
    }

    /// Round 28, 3: a release taken but not yet started when an ordinary phone turn in its chat completes with the
    /// question in its history asks nothing.
    @Test func aTakenReleaseOvertakenByACompletedTurnAsksNothing() async throws {
        let r = try rig("r28-taken-release")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.store.currentProviderID = r.phone.id.uuidString
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context))
        send(r, "something else", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.calls.value.last?.text.contains("HELD-Q") == true, "precondition: the turn carried the taken question")
        #expect(r.vm.heldSends.isKept(released.question.id))
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, release: released)
        try await settle(r.vm)
        #expect(r.calls.value.filter { $0.lastUser == "HELD-Q" }.isEmpty, "the taken release asked it again")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) == nil, "a kept question was held again")
        #expect(r.vm.heldSends.isKept(released.question.id))
    }

    /// Round 29: a transport that reports nothing about the history it sent keeps nothing (unknown is none).
    @Test func anUnreportedHistoryKeepsNoHold() async throws {
        let r = try rig("r29-unreported")
        r.llm.makeLanguageModel = { provider, _, prior, _, events, _ in
            TransportLanguageModel(transport: Silent(), priorMessages: prior, events: events)
        }
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        send(r, "something else", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "an unreported history read as all sent")
    }

    private struct Silent: GenerationTransport {
        func runTurn(messages: [[String: Any]], includeTools: Bool,
                     onPartialContent: @escaping @Sendable (String) -> Void) async throws -> TurnOutput {
            onPartialContent("an answer")
            return TurnOutput(content: "an answer", finish: .stop)
        }
    }

    /// Round 29: end to end, an on-device eviction that left the held question out leaves its hold.
    @Test func anEvictedHeldQuestionKeepsItsHold() async throws {
        let r = try rig("r29-evicted")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.historyLimit.value = 0   // the budget fit no earlier message
        send(r, "something else", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.calls.value.last?.text.contains("HELD-Q") == false, "precondition: evicted")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "an evicted question lost its hold")
        let id = try #require(t.messages.first { $0.content == "HELD-Q" }).id
        #expect(!r.vm.heldSends.isKept(id))
    }

    /// Round 29, 5: a release whose older sibling was kept asks its own question, leaves the kept sibling where it was
    /// and does not answer it (kept is phone-only for good).
    @Test func aReleaseWithAKeptSiblingAsksTheRest() async throws {
        let r = try rig("r29-partial-keep")
        var thread: ChatThread?
        hold(r, "OLDER", in: &thread, for: gemma)
        hold(r, "NEWER", in: &thread, for: gemma)
        let t = try #require(thread)
        let older = try #require(t.messages.first { $0.content == "OLDER" })
        let olderAt = older.timestamp
        r.store.currentProviderID = r.phone.id.uuidString
        let released = try #require(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context))
        #expect(released.question.content == "NEWER")
        // As a completed phone turn that sent only the older one (keptByTurn's own contract).
        r.vm.heldSends.keptByTurn(threadID: t.id, modelID: gemma, sent: [older.id])
        r.vm.retry(from: released.question, currentThread: &thread, modelContext: r.context, settings: r.settings,
                   providers: r.store, session: r.session, llm: r.llm, release: released)
        try await settle(r.vm)
        #expect(r.calls.value.last?.lastUser == "NEWER", "the rest of the release was not asked")
        #expect(older.timestamp == olderAt, "a kept sibling was moved")
        #expect(r.vm.heldSends.isKept(older.id))
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(older.id), "the release's turn answered a kept sibling")
        #expect(!r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(released.question.id), "the asked question is answered")
    }

    /// Round 29, 7: ending a kept question (a stopped download, endHeld) never makes it "not sent".
    @Test func keptWinsOverEnded() throws {
        let suite = "r29-kept-ended"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), q = UUID()
        store.hold(messageID: q, threadID: thread, modelID: gemma)
        store.keptByTurn(threadID: thread, modelID: gemma, sent: [q])
        store.end([q])
        store.clear(modelID: gemma)
        let entry = try #require(store.entry(for: q))
        #expect(entry.kept == true)
        #expect(!entry.ended, "a kept question became \"not sent\"")
        #expect(store.phoneOnlyIDs(in: thread).contains(q))
    }

    /// Round 30, merge row 1: a chat delete whose store save throws keeps the chat's holds and marks; only a save that
    /// landed drops them, on the main actor (HeldSendStore.dropDeleted), never on the detached store step.
    @Test func aDeleteWhoseSaveThrowsKeepsTheMarks() async throws {
        struct Refused: Error {}
        let suite = "r30-delete-marks"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let held = HeldSendStore(testDefaults: defaults)
        let chat = UUID(), q = UUID()
        held.hold(messageID: q, threadID: chat, modelID: gemma)
        let deletion = ChatListDeletion(defaults: defaults)
        await deletion.delete(chat, store: { _ in throw Refused() },
                              deleted: { HeldSendStore.dropDeleted($0, in: HeldSendStore(testDefaults: defaults)) }).value
        #expect(held.held(in: chat) != nil, "a failed delete dropped the hold")
        #expect(held.phoneOnlyIDs(in: chat).contains(q), "a failed delete dropped the phone-only mark")
        await deletion.delete(chat, store: { _ in [q] },
                              deleted: { HeldSendStore.dropDeleted($0, in: HeldSendStore(testDefaults: defaults)) }).value
        #expect(held.all.isEmpty)
        #expect(held.phoneOnlyIDs(in: chat).isEmpty)
    }

    /// Round 30, merge row 2: a chat on its way out sends and releases nothing; chatRestored (its store delete failed and
    /// the row came back) lets it do both again.
    @Test func aRestoredChatSendsAndReleasesAgain() async throws {
        let r = try rig("r30-restored")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.chatDeleted(t.id)
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil,
                "a chat being deleted released its held question")
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "the skipped release took the hold anyway")
        send(r, "while deleting", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty, "a chat being deleted sent")
        r.vm.chatRestored(t.id)
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.calls.value.last?.lastUser == "HELD-Q", "a restored chat's hold did not release")
    }

    /// Round 32: a message delete dropped its held-send marks before the caller's save; a failed save left the row in
    /// the store with no mark. Marks go only once the save succeeded.
    @Test func aMessageDeleteWhoseSaveFailsKeepsItsMarks() throws {
        struct Refused: Error {}
        let r = try rig("r32-delete-save")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.messages.first { $0.content == "HELD-Q" })
        let id = question.id
        #expect(throws: Refused.self) {
            try MessageDeletion.deleteAndSave([question], in: r.context, held: r.vm.heldSends, save: { throw Refused() })
        }
        #expect(r.vm.heldSends.held(in: t.id) != nil, "a failed save dropped the hold")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(id), "a failed save dropped the phone-only mark")
        // Round 33: the failed delete is not left pending, so the orphan sweep still finds the row and keeps its marks.
        r.vm.dropOrphanedHolds(in: r.context)
        let fetched = try r.context.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == id }))
        #expect(fetched.count == 1, "the row read as gone after a failed save")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(id), "the orphan sweep dropped the marks of a row still stored")
    }

    /// Round 32: after a kill mid-delete the chat is still in the store until launch finishes the delete; a view model
    /// made before that never releases its hold.
    @Test func aChatWhoseDeleteAKillCutOffReleasesNothing() throws {
        let r = try rig("r32-pending-delete")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        PendingChatDeletes.add(t.id)
        defer { PendingChatDeletes.remove(t.id) }
        let relaunched = ChatViewModel.offline()
        relaunched.heldSends = HeldSendStore(testDefaults: r.defaults)
        relaunched.phoneModelInstalled = { _ in true }
        #expect(relaunched.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil,
                "a chat being deleted released its held question at launch")
        #expect(relaunched.heldSends.held(in: t.id, modelID: gemma) != nil)
        PendingChatDeletes.remove(t.id)
        let control = ChatViewModel.offline()
        control.heldSends = HeldSendStore(testDefaults: r.defaults)
        #expect(control.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) != nil, "control")
    }

    private struct SaveRefused: Error {}

    /// A chat with a question and a finished reply (generation `old`), saved.
    private func answered(_ r: Rig, turns: ReplyTurns) throws -> (ChatThread, Message, ReplyGeneration) {
        let t = ChatThread()
        r.context.insert(t)
        let q = Message(role: .user, content: "Q", thread: t)
        r.context.insert(q)
        try r.context.save()
        let old = turns.newGeneration()
        turns.handle(.send(old, place: .remote), in: t, context: r.context)
        turns.handle(.gatePassed(old, sealed: false, sentBeforeConfirmed: nil), in: t, context: r.context, question: q)
        turns.handle(.firstToken(old, text: "OLD"), in: t, context: r.context)
        turns.handle(.finish(old, reason: .stop), in: t, context: r.context)
        try #require(turns.message(for: old, in: t)?.content == "OLD", "precondition: the old reply is written")
        return (t, q, old)
    }

    /// Round 34: a failed save after a Think Harder finished rolled the whole batch back with its delete; the new
    /// reply's text was lost. Writes are saved before deletes; a failed save keeps them pending and deletes nothing.
    @Test func aFailedSaveAtAThinkHarderEndKeepsTheReplysText() throws {
        let r = try rig("r34-think-harder-save")
        let turns = ReplyTurns()
        let (t, q, old) = try answered(r, turns: turns)
        let g = turns.newGeneration()
        turns.handle(.thinkHarder(g, place: .remote, supersedes: [old]), in: t, context: r.context)
        turns.handle(.gatePassed(g, sealed: false, sentBeforeConfirmed: nil), in: t, context: r.context, question: q)
        turns.handle(.firstToken(g, text: "NEW"), in: t, context: r.context)
        turns.save = { _ in throw SaveRefused() }
        turns.handle(.finish(g, reason: .stop), in: t, context: r.context)
        #expect(turns.message(for: g, in: t)?.content == "NEW", "a failed save lost the Think Harder's text")
        #expect(t.messages.contains { $0.content == "NEW" })
    }

    /// Round 34: an unsent question's retry commits at its gate (the mark, and the old reply's delete). A failed save
    /// rolled the mark back while the request may still leave. The mark stays; the old reply is not deleted.
    @Test func aFailedSaveAtARetrysGateKeepsTheQuestionsMark() throws {
        let r = try rig("r34-retry-gate-save")
        let turns = ReplyTurns()
        let (t, q, old) = try answered(r, turns: turns)
        let oldID = try #require(turns.message(for: old, in: t)).id
        // Round 34, (9): a question inserted and not yet saved stays in the chat through a failed delete.
        let pending = Message(role: .user, content: "PENDING", thread: t)
        r.context.insert(pending)
        let g = turns.newGeneration()
        turns.handle(.retry(g, place: .remote, replaces: [old], restorable: true), in: t, context: r.context)
        turns.save = { _ in throw SaveRefused() }
        turns.handle(.gatePassed(g, sealed: false, sentBeforeConfirmed: "record-key"), in: t, context: r.context,
                     question: q)
        #expect(q.sentBeforeConfirmed == "record-key", "a failed save lost the question's mark")
        #expect(t.messages.contains { $0.id == oldID }, "a delete went pending with nothing saved")
        #expect(t.messages.contains { $0.content == "PENDING" }, "an unsaved question left the chat")
    }

    /// Round 35, 1 and 2: a row made at a gate and never saved was dropped through deleteAndSave, whose pre-save wrote
    /// it first (an empty "didn't finish" row in the store) or, failing, left it pending with nothing mapping it.
    @Test func aNeverSavedRowIsDroppedWithoutASave() throws {
        let r = try rig("r35-never-saved")
        let turns = ReplyTurns()
        let (t, _, _) = try answered(r, turns: turns)
        let g = turns.newGeneration()
        let rowID = turns.makeRow(for: g, in: t, context: r.context).id
        var saves = 0
        turns.save = { _ in saves += 1; throw SaveRefused() }
        turns.dropRow(for: g, in: t, context: r.context)
        #expect(saves == 0, "a never-saved row was saved before its delete")
        #expect(!t.messages.contains { $0.id == rowID }, "a stray row stayed pending")
        try r.context.save()
        let stored = try ModelContext(r.container).fetch(FetchDescriptor<Message>())
        #expect(!stored.contains { $0.id == rowID })
        #expect(stored.filter { $0.role == .assistant }.count == 1, "only the old reply is stored")
    }

    /// Round 35, 3: a plain retry whose gate save fails sent anyway and left two replies under its question. It fails
    /// closed: nothing goes, the reply it replaces stays, the can't-save card shows.
    @Test func aPlainRetryWhoseGateSaveFailsSendsNothing() async throws {
        let r = try rig("r35-plain-retry-save")
        var thread: ChatThread?
        send(r, "Q", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let t = try #require(thread)
        let q = try #require(t.messages.first { $0.content == "Q" })
        try #require(r.calls.value.count == 1)
        r.vm.saveGate = { _ in throw SaveRefused() }
        r.vm.retry(from: q, currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                   session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.count == 1, "a retry whose gate could not save went out")
        #expect(t.messages.filter { $0.role == .assistant }.count == 1, "two replies under one question")
        #expect(r.vm.lastError(in: t.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
    }

    /// Round 36, 3: only a send with replies to replace (or a sealed one) saves before its gate; a plain fresh send goes
    /// out as before round 35 with the gate's save down.
    @Test func aPlainFreshSendStillGoesWithTheGateSaveDown() async throws {
        let r = try rig("r36-fresh-send")
        r.vm.saveGate = { _ in throw SaveRefused() }
        var thread: ChatThread?
        send(r, "FRESH", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let t = try #require(thread)
        #expect(r.calls.value.last?.lastUser == "FRESH", "a plain fresh send was held by the gate's save")
        #expect(r.vm.lastError(in: t.id) == nil)
    }

    /// Round 36, 7: with the store down, a refused retry of a reply that can't be restored (it failed) made a new failed
    /// row and kept the old one: two rows for one send. The old row stands alone with the can't-save card.
    @Test func aRefusedRetryWithTheStoreDownShowsOneRow() async throws {
        let r = try rig("r36-one-row")
        var thread: ChatThread?
        r.failNext.value = true
        send(r, "Q", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let t = try #require(thread)
        let q = try #require(t.messages.first { $0.content == "Q" })
        try #require(t.messages.filter { $0.role == .assistant }.count == 1, "precondition: one failed row")
        r.vm.saveGate = { _ in throw SaveRefused() }
        r.vm.replies.save = { _ in throw SaveRefused() }
        r.vm.retry(from: q, currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                   session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.count == 1, "the retry went out")
        #expect(t.messages.filter { $0.role == .assistant }.count == 1, "two rows for one send")
        #expect(r.vm.lastError(in: t.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
    }

    /// Round 36, 5: a saved row whose delete's save fails stays mapped to its generation, never a stray.
    @Test func aSavedRowWhoseDropFailsStaysMapped() throws {
        let r = try rig("r36-drop-mapped")
        let turns = ReplyTurns()
        let (t, _, _) = try answered(r, turns: turns)
        let g = turns.newGeneration()
        let rowID = turns.makeRow(for: g, in: t, context: r.context).id
        try r.context.save()   // now in the store
        turns.save = { _ in throw SaveRefused() }
        turns.dropRow(for: g, in: t, context: r.context)
        #expect(turns.message(for: g, in: t)?.id == rowID, "a row whose delete did not save lost its mapping")
        #expect(t.messages.contains { $0.id == rowID })
    }

    /// Round 35, 5: the deletes' own save fails after the writes saved: the writes stay saved, the deleted row comes
    /// back, its marks stay.
    @Test func aFailedDeleteSaveRollsBackOnlyTheDelete() throws {
        let r = try rig("r35-delete-only-rollback")
        let turns = ReplyTurns()
        turns.heldSends = r.vm.heldSends
        let (t, q, old) = try answered(r, turns: turns)
        let oldID = try #require(turns.message(for: old, in: t)).id
        r.vm.heldSends.hold(messageID: q.id, threadID: t.id, modelID: gemma)
        r.vm.heldSends.carried([q.id], by: oldID)
        let g = turns.newGeneration()
        turns.handle(.retry(g, place: .remote, replaces: [old], restorable: true), in: t, context: r.context)
        var calls = 0
        turns.save = { context in
            calls += 1
            if calls > 1 { throw SaveRefused() }
            try context.save()
        }
        turns.handle(.gatePassed(g, sealed: false, sentBeforeConfirmed: "record-key"), in: t, context: r.context,
                     question: q)
        try #require(calls == 2, "precondition: the writes saved, then the delete's save failed")
        #expect(t.messages.contains { $0.id == oldID }, "the rolled-back delete's row did not come back")
        #expect(q.sentBeforeConfirmed == "record-key")
        let qid = q.id
        let stored = try ModelContext(r.container).fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == qid }))
        #expect(stored.first?.sentBeforeConfirmed == "record-key", "the writes' save was rolled back too")
        #expect(r.vm.heldSends.entry(for: q.id)?.replies?.contains(oldID) == true, "a rolled-back row lost its mark")
    }

    /// Round 35, 6 (Android parity): the ids a request carried skip system rows exactly as the wire does, so a system
    /// row after a held question can't shift the count and leave the question uncounted.
    @Test func carriedHistorySkipsSystemRowsAsTheWireDoes() throws {
        let r = try rig("r35-system-rows")
        let t = ChatThread()
        r.context.insert(t)
        let base = Date().addingTimeInterval(-100)
        func row(_ role: Role, _ text: String, _ at: Double) -> Message {
            let m = Message(role: role, content: text, thread: t)
            m.timestamp = base.addingTimeInterval(at)
            r.context.insert(m)
            return m
        }
        let held = row(.user, "HELD-Q", 1)
        _ = row(.system, "a system row", 2)
        let reply = row(.assistant, "an answer", 3)
        _ = row(.user, "now", 4)
        let transcript = ChatGeneration.buildTranscript(from: t.sortedMessages, systemPrompt: "persona", maxMessages: nil)
        #expect(transcript.priorIDs == [held.id, reply.id])
        let wirePrior = transcript.messages.filter { $0.role != "system" }
        #expect(wirePrior.count == transcript.priorIDs.count, "ids and wire messages disagree")
        // The newest one only (an eviction that kept 1): the held question is not counted as sent.
        let kept = 1
        #expect(!Set(transcript.priorIDs.suffix(kept)).contains(held.id))
        let short = ChatGeneration.buildTranscript(from: t.sortedMessages, systemPrompt: "persona", maxMessages: 2)
        #expect(short.priorIDs == [reply.id], "the system row took the held question's place in the window")
    }

    /// Round 35, 7 (Android parity): a file write that throws reads fail-closed after a restart (the marker file), and
    /// delete all clears it. A kill mid-write is covered by the atomic file (aKillMidWriteReadsTheOldOrTheNewState).
    @Test func aFailedWriteReadsFailClosedAfterARestart() {
        let suite = "r36-failed-write-restart"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let store = HeldSendStore(testDefaults: defaults)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        #expect(!store.writeFailed, "a write that landed set the flag")
        store.failWrites = true
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        let restarted = HeldSendStore(testDefaults: defaults)
        #expect(restarted.writeFailed, "a restart after a failed write read as writable")
        #expect(restarted.unreadable)
        restarted.dropAll()
        #expect(!HeldSendStore(testDefaults: defaults).writeFailed)
        #expect(!HeldSendStore(testDefaults: defaults).unreadable)
    }

    /// Round 36, 4: with the flag set before every write, a kill between setting and clearing it left the store
    /// unreadable until delete all. One atomic file: a kill mid-write reads the old state or the new one,
    /// never fail-closed.
    @Test func aKillMidWriteReadsTheOldOrTheNewState() {
        let suite = "r36-kill-mid-write"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), first = UUID(), second = UUID()
        store.hold(messageID: first, threadID: thread, modelID: gemma)
        store.killAtNextWrite = true
        store.hold(messageID: second, threadID: thread, modelID: gemma)
        let restarted = HeldSendStore(testDefaults: defaults)
        #expect(!restarted.unreadable, "a kill mid-write read as fail-closed")
        #expect(restarted.held(in: thread)?.messageIDs == [first], "the old state")
        #expect(restarted.entry(for: second) == nil, "half of the new state")
    }

    /// Round 36, 4: the two keys of the builds before are read once and become one value; an unreadable one is kept
    /// as it is and reads as unreadable.
    @Test func theOldKeysAreMigratedOnce() throws {
        let suite = "r36-migrate"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let thread = UUID(), question = UUID()
        defaults.set(try JSONEncoder().encode([HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)]),
                     forKey: UserDefaultsKey.heldSends)
        let store = HeldSendStore(testDefaults: defaults)
        #expect(store.held(in: thread)?.messageIDs == [question])
        #expect(store.phoneOnlyIDs(in: thread) == [question])
        #expect(defaults.object(forKey: UserDefaultsKey.heldSends) == nil, "the old key stayed")
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path), "no file was written")
        // An old key written again beside the new one (a build before ran): unreadable, nothing written over it.
        defaults.set(Data("from an older build".utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        #expect(HeldSendStore(testDefaults: defaults).unreadable)
        #expect(defaults.data(forKey: UserDefaultsKey.heldSendsPhoneOnly) == Data("from an older build".utf8))
    }

    private func suiteDefaults(_ suite: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    /// Round 37, 1 and 5: a kill between the file's write and the old keys' removal left the store unreadable for good.
    /// An old key equal to the file's part goes; one that differs (an older build ran since) stays unreadable.
    @Test func leftoverKeysEqualToTheFileAreRemoved() throws {
        let defaults = suiteDefaults("r37-leftover-equal")
        let thread = UUID(), question = UUID()
        let held = [HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)]
        let marks = [HeldSendStore.PhoneOnly(threadID: thread, messageID: question, ended: false, modelID: gemma)]
        let first = HeldSendStore(testDefaults: defaults)
        first.hold(messageID: question, threadID: thread, modelID: gemma)
        try #require(first.phoneOnly == marks && first.all == held, "precondition: the file holds them")
        // The old keys, as a kill after the file's write left them.
        defaults.set(try JSONEncoder().encode(held), forKey: UserDefaultsKey.heldSends)
        defaults.set(try JSONEncoder().encode(marks), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        defaults.set(try JSONEncoder().encode(HeldSendStore.State(held: held, phoneOnly: marks)),
                     forKey: UserDefaultsKey.heldSendState)
        let relaunched = HeldSendStore(testDefaults: defaults)
        #expect(!relaunched.unreadable, "identical leftovers left the store unreadable")
        #expect(defaults.object(forKey: UserDefaultsKey.heldSends) == nil)
        #expect(defaults.object(forKey: UserDefaultsKey.heldSendsPhoneOnly) == nil)
        #expect(defaults.object(forKey: UserDefaultsKey.heldSendState) == nil)
        #expect(relaunched.held(in: thread)?.messageIDs == [question])
        // A differing one: an older build wrote it since.
        defaults.set(try JSONEncoder().encode([HeldSendStore.Held(threadID: thread, messageIDs: [UUID()], modelID: gemma)]),
                     forKey: UserDefaultsKey.heldSends)
        #expect(HeldSendStore(testDefaults: defaults).unreadable)
        #expect(defaults.object(forKey: UserDefaultsKey.heldSends) != nil, "a differing leftover was removed")
    }

    /// Round 37, 5: each older shape migrates into the file with every mark.
    @Test func everyOlderShapeMigratesWithItsMarks() throws {
        let thread = UUID(), question = UUID(), reply = UUID()
        let held = [HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)]
        let marks = [HeldSendStore.PhoneOnly(threadID: thread, messageID: question, ended: false, modelID: gemma,
                                             replies: [reply])]
        let twoKeys = suiteDefaults("r37-from-two-keys")
        twoKeys.set(try JSONEncoder().encode(held), forKey: UserDefaultsKey.heldSends)
        twoKeys.set(try JSONEncoder().encode(marks), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        let oneKey = suiteDefaults("r37-from-one-key")
        oneKey.set(try JSONEncoder().encode(HeldSendStore.State(held: held, phoneOnly: marks)),
                   forKey: UserDefaultsKey.heldSendState)
        for defaults in [twoKeys, oneKey] {
            let store = HeldSendStore(testDefaults: defaults)
            #expect(!store.unreadable)
            #expect(store.all == held)
            #expect(store.phoneOnly == marks, "a mark was lost in the migration")
            #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
            #expect(HeldSendStore(testDefaults: defaults).phoneOnly == marks, "the file does not keep them")
        }
    }

    /// Round 37, 5: a file write that throws sets the flag, and a restart reads fail-closed.
    @Test func aFileWriteThatThrowsReadsFailClosedAfterARestart() {
        let defaults = suiteDefaults("r37-write-throws")
        let store = HeldSendStore(testDefaults: defaults)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        let saved = store.storedData
        store.failWrites = true
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        #expect(store.storedData == saved, "a failed write changed the file")
        let restarted = HeldSendStore(testDefaults: defaults)
        #expect(restarted.writeFailed && restarted.unreadable)
    }

    /// Round 37, 3: a part that is not an array of objects (a string, a number, null) crashed the launch; it reads as
    /// unreadable.
    @Test func aPartThatIsNotAListIsUnreadable() throws {
        for (n, part) in [#""text""#, "42", "null"].enumerated() {
            let defaults = suiteDefaults("r37-not-a-list-\(n)")
            let store = HeldSendStore(testDefaults: defaults)
            try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(#"{"held":\#(part),"phoneOnly":[]}"#.utf8).write(to: store.fileURL)
            #expect(HeldSendStore(testDefaults: defaults).unreadable, "read as nothing held: \(part)")
            try Data(#"{"held":[],"phoneOnly":\#(part)}"#.utf8).write(to: store.fileURL)
            #expect(HeldSendStore(testDefaults: defaults).unreadable, "read as nothing held: \(part)")
        }
    }

    /// A read of the file that fails as a sealed file does before the first unlock, while `sealed` is true.
    private func sealable(_ sealed: LockedBox<Bool>) -> (URL) throws -> Data {
        { url in
            if sealed.value { throw CocoaError(.fileReadNoPermission) }
            return try Data(contentsOf: url)
        }
    }

    /// Round 39, F2: "before the first unlock" is read from the file itself (it is complete-until-first-unlock): a
    /// read refused for permission while it exists. The store is unreadable then and writes, migrates and removes
    /// nothing; at the first read that opens it, the launch's sweep and endUnreplied run again. A lock after the first
    /// unlock changes nothing (isProtectedDataAvailable is false then too, and was the wrong signal).
    @Test func aSealedFileIsUnreadableUntilItOpens() throws {
        let defaults = suiteDefaults("r39-sealed")
        let thread = UUID(), question = UUID()
        let first = HeldSendStore(testDefaults: defaults)
        first.hold(messageID: question, threadID: thread, modelID: gemma)
        let saved = try #require(first.storedData)
        HeldSendStore.forgetProcessState(for: first)
        defaults.set(true, forKey: UserDefaultsKey.heldSendsWriteFailed)   // the old flag, unreadable while sealed
        let sealed = LockedBox(true)
        let ran = LockedBox(0)
        let locked = HeldSendStore(testDefaults: defaults, read: sealable(sealed))
        locked.becameReadable = { ran.withValue { $0 += 1 } }   // this store's, never the app-wide hook
        #expect(locked.unreadable, "read as nothing held before the first unlock")
        #expect(locked.read() == nil)
        locked.hold(messageID: UUID(), threadID: thread, modelID: gemma)
        locked.dropAll()   // round 40, L2: queued, not dropped
        #expect(locked.storedData == saved, "the sealed file was written or removed")
        #expect(defaults.bool(forKey: UserDefaultsKey.heldSendsWriteFailed), "delete all touched the old flag while sealed")
        #expect(ran.value == 0)
        // The first unlock: the next read opens it, runs the queued delete all (the old flag, now the marker, goes
        // with it) and the launch's checks once.
        sealed.value = false
        #expect(!locked.unreadable, "the queued delete all did not run once the file opened")
        #expect(locked.all.isEmpty && locked.phoneOnly.isEmpty)
        #expect(!locked.writeFailed)
        #expect(!defaults.bool(forKey: UserDefaultsKey.heldSendsWriteFailed))
        #expect(ran.value == 1, "sweep and endUnreplied did not run once the file opened")
        // Locked again after that: the snapshot is already read, nothing changes.
        locked.hold(messageID: question, threadID: thread, modelID: gemma)
        sealed.value = true
        #expect(!locked.unreadable, "a lock after the first unlock closed the store")
        #expect(locked.withheld(in: thread, localModelID: nil).contains(question))
        #expect(ran.value == 1)
    }

    /// A store in its own temporary folder, with a known name.
    /// Never the app's own name ("state"): clearHeldSendFiles would reach the app's folder.
    private func ownStore(_ suite: String, name: String = "test-\(UUID().uuidString)") -> (UserDefaults, URL) {
        let defaults = suiteDefaults(suite)
        defaults.set(name, forKey: UserDefaultsKey.heldSendStateFile)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return (defaults, base)
    }

    /// Round 41, M1: the flat file and marker of rounds 37-39 move into the store's folder: every mark kept, the
    /// marker still set.
    @Test func theFlatFileAndMarkerMoveIntoTheFolder() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r41-flat", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        let thread = UUID(), question = UUID(), reply = UUID()
        let state = HeldSendStore.State(
            held: [HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)],
            phoneOnly: [HeldSendStore.PhoneOnly(threadID: thread, messageID: question, ended: false, modelID: gemma,
                                                replies: [reply])])
        try JSONEncoder().encode(state).write(to: base.appendingPathComponent("\(name).json"))
        FileManager.default.createFile(atPath: base.appendingPathComponent("\(name).failed").path, contents: Data())
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path), "the flat file did not move in")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path))
        #expect(store.writeFailed, "the flat marker was lost in the move")
        #expect(store.phoneOnly == state.phoneOnly && store.all == state.held, "a mark was lost in the move")
        store.dropAll(chatStoreOpen: true)
        #expect(!store.unreadable)
    }

    /// Round 42, M1: the flat files of rounds 37-39 at every point a kill can leave them. Before the rename: the flat
    /// files (and a stale staging folder) move in. After it: the folder wins and the matching flat files go. A flat
    /// file that differs from the folder's: nothing removed, unreadable.
    @Test func theFlatFilesSurviveAKillAtEveryPoint() throws {
        let thread = UUID(), question = UUID()
        let state = HeldSendStore.State(
            held: [HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)],
            phoneOnly: [HeldSendStore.PhoneOnly(threadID: thread, messageID: question, ended: false, modelID: gemma)])
        let data = try JSONEncoder().encode(state)
        func flat(_ base: URL, _ name: String) throws {
            try data.write(to: base.appendingPathComponent("\(name).json"))
            FileManager.default.createFile(atPath: base.appendingPathComponent("\(name).failed").path, contents: Data())
        }
        // Killed before the rename: flat files and a staging folder with copies.
        do {
            let name = "test-\(UUID().uuidString)"
            let (defaults, base) = ownStore("r42-kill-before-rename", name: name)
            defer { try? FileManager.default.removeItem(at: base) }
            try flat(base, name)
            let staging = base.appendingPathComponent(".\(name)-killed", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try data.write(to: staging.appendingPathComponent("state.json"))
            let store = HeldSendStore(testDefaults: defaults, directory: base)
            #expect(store.all == state.held && store.phoneOnly == state.phoneOnly, "a kill before the rename lost the marks")
            #expect(store.writeFailed)
            #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path))
        }
        // Killed after the rename, before the flat files went: the folder wins, the matching flat files go.
        do {
            let name = "test-\(UUID().uuidString)"
            let (defaults, base) = ownStore("r42-kill-after-rename", name: name)
            defer { try? FileManager.default.removeItem(at: base) }
            try flat(base, name)
            let folder = base.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("state.json"))
            let store = HeldSendStore(testDefaults: defaults, directory: base)
            #expect(store.all == state.held && store.phoneOnly == state.phoneOnly)
            #expect(store.writeFailed, "the flat marker was lost after the rename")
            #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path))
            #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).failed").path))
        }
        // A flat file that differs from the folder's (an older build wrote it since): nothing removed, unreadable.
        do {
            let name = "test-\(UUID().uuidString)"
            let (defaults, base) = ownStore("r42-flat-differs", name: name)
            defer { try? FileManager.default.removeItem(at: base) }
            try data.write(to: base.appendingPathComponent("\(name).json"))
            let folder = base.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(HeldSendStore.State()).write(to: folder.appendingPathComponent("state.json"))
            let store = HeldSendStore(testDefaults: defaults, directory: base)
            #expect(store.unreadable, "a differing flat file was ignored")
            #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path),
                    "a differing flat file was removed")
        }
    }

    /// Round 42, L2 and L3, with round 43's back-off: a move that can't be done (the folder can't be made) removes
    /// nothing and reads unreadable; it is not tried again inside its back-off, and the first load after it brings the
    /// flat file in, in the same process. Nothing is moved while a file is sealed.
    @Test func aFailedMoveIsTriedAgainAfterItsBackOff() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r42-move-retry", name: name)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
            try? FileManager.default.removeItem(at: base)
        }
        let thread = UUID(), question = UUID()
        let state = HeldSendStore.State(held: [HeldSendStore.Held(threadID: thread, messageIDs: [question], modelID: gemma)])
        try JSONEncoder().encode(state).write(to: base.appendingPathComponent("\(name).json"))
        // Sealed: nothing moves.
        let sealed = LockedBox(true)
        let locked = HeldSendStore(testDefaults: defaults, directory: base, read: sealable(sealed))
        #expect(locked.unreadable)
        #expect(!FileManager.default.fileExists(atPath: locked.fileURL.deletingLastPathComponent().path),
                "a sealed flat file was moved")
        HeldSendStore.forgetProcessState(for: locked)
        // The folder can't be made: unreadable, the flat file stays.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: base.path)
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        #expect(store.unreadable)
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path),
                "a failed move removed the flat file")
        // It can now: the first read after the back-off brings it in, in the same process (round 43: not every read).
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
        #expect(store.unreadable, "a failed move was tried again inside its back-off")
        var clock = Date()
        store.now = { clock }
        clock = clock.addingTimeInterval(HeldSendStore.moveBackoff + 1)
        #expect(!store.unreadable, "a failed move closed the store for the whole process")
        #expect(store.held(in: thread)?.messageIDs == [question])
    }

    private func flatState(_ base: URL, _ name: String, marker: Bool = false) throws -> HeldSendStore.State {
        let state = HeldSendStore.State(held: [HeldSendStore.Held(threadID: UUID(), messageIDs: [UUID()], modelID: gemma)])
        try JSONEncoder().encode(state).write(to: base.appendingPathComponent("\(name).json"))
        if marker { FileManager.default.createFile(atPath: base.appendingPathComponent("\(name).failed").path, contents: Data()) }
        return state
    }

    /// Round 43, 1, 2 and 6: a move that fails on the load after a sealed one leaves the store unsealed (delete all
    /// runs now); it is not tried again on every read but after the back-off, and when it then succeeds the launch's
    /// checks run once.
    @Test func aFailedMoveBacksOffAndOwesTheLaunchChecks() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r43-move-backoff", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        let state = try flatState(base, name)
        let ran = LockedBox(0)
        let sealed = LockedBox(true)
        let store = HeldSendStore(testDefaults: defaults, directory: base, read: sealable(sealed))
        store.becameReadable = { ran.withValue { $0 += 1 } }
        #expect(store.unreadable)
        sealed.value = false
        store.failFlatMove = true
        #expect(store.unreadable, "precondition: the move failed")
        store.failFlatMove = false
        #expect(store.unreadable, "a failed move was tried again at once, on the next read")
        #expect(ran.value == 0)
        var clock = Date()
        store.now = { clock }
        clock = clock.addingTimeInterval(HeldSendStore.moveBackoff + 1)
        #expect(!store.unreadable, "the move was not tried again after the back-off")
        #expect(store.all == state.held)
        #expect(ran.value == 1, "the launch's checks did not run once the move succeeded")
    }

    /// Round 44, 1: a waiting delete all runs at load before any move, even one that can't succeed (or is backed off).
    @Test func aWaitingDeleteAllRunsBeforeAMoveThatFails() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r44-drop-all-first", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try flatState(base, name, marker: true)
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(HeldSendStore.State()).write(to: folder.appendingPathComponent("state.json"))
        FileManager.default.createFile(atPath: folder.appendingPathComponent("drop-all").path, contents: Data())
        let store = HeldSendStore(testDefaults: defaults, directory: base, failMarker: true)   // the move would fail
        #expect(!store.unreadable, "a waiting delete all did not run because the move could not")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("drop-all").path))
    }

    /// Round 44, 2: a delete all whose folder had to go while a flat file stayed leaves its marker in the parent, so
    /// the next launch finishes it rather than move the old flat state back in.
    @Test func aDeleteAllThatLeavesAFlatFileFinishesAtTheNextLaunch() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r44-parent-drop-all", name: name)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
            try? FileManager.default.removeItem(at: base)
        }
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        // A flat entry that can't be removed (a folder whose contents can't go).
        let stuck = base.appendingPathComponent("\(name).json", isDirectory: true)
        try FileManager.default.createDirectory(at: stuck, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: stuck.appendingPathComponent("x").path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }
        store.dropAll(chatStoreOpen: true)
        #expect(store.unreadable, "delete all read as done with the flat file still there")
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).drop-all").path),
                "no marker in the parent to finish it")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
        HeldSendStore.forgetProcessState(for: store)
        let relaunched = HeldSendStore(testDefaults: defaults, directory: base)
        #expect(!relaunched.unreadable, "the next launch did not finish delete all")
        #expect(relaunched.all.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: stuck.path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).drop-all").path))
    }

    /// Round 44, 3: during a failed move's back-off a read does not list the folder or read the flat file again.
    @Test func aReadDuringTheBackOffTouchesNothing() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r44-backoff-quiet", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try flatState(base, name, marker: true)
        let reads = LockedBox(0)
        // The flat marker can't be set in the folder: the move fails at init and backs off.
        let store = HeldSendStore(testDefaults: defaults, directory: base, read: { url in
            reads.withValue { $0 += 1 }
            return try Data(contentsOf: url)
        }, failMarker: true)
        #expect(store.unreadable, "precondition: the move failed")
        let before = reads.value
        try FileManager.default.createDirectory(at: base.appendingPathComponent(".\(name)-later", isDirectory: true),
                                                withIntermediateDirectories: true)
        #expect(store.unreadable)
        #expect(reads.value == before, "a read during the back-off read the flat file again")
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent(".\(name)-later").path),
                "a read during the back-off swept the folder")
    }

    /// A backed-off store whose folder exists (state.json in it): the flat marker can't be set there, so the move fails.
    private func backedOff(_ suite: String, reads: LockedBox<Int>) throws -> (HeldSendStore, URL, String) {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore(suite, name: name)
        _ = try flatState(base, name, marker: true)
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(HeldSendStore.State()).write(to: folder.appendingPathComponent("state.json"))
        let store = HeldSendStore(testDefaults: defaults, directory: base, read: { url in
            reads.withValue { $0 += 1 }
            return try Data(contentsOf: url)
        }, failMarker: true)
        return (store, base, name)
    }

    /// Round 47, F2: a release that asked the newer of two held questions answered the older one too, though the
    /// on-device trim left it out of the request; it lost phone-only and the next cloud turn sent it. Only what the
    /// request carried is answered.
    @Test func aTrimmedSiblingStaysPhoneOnly() async throws {
        let r = try rig("r47-trimmed-sibling")
        var thread: ChatThread?
        hold(r, "OLDER-Q", in: &thread, for: gemma)
        hold(r, "NEWER-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let older = try #require(t.messages.first { $0.content == "OLDER-Q" })
        r.historyLimit.value = 0   // the budget fit no earlier message
        let released = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        try #require(released.question.content == "NEWER-Q")
        #expect(r.calls.value.last?.text.contains("OLDER-Q") == false, "precondition: trimmed out")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(older.id), "a trimmed sibling lost phone-only")
        // Round 48: never asked, so it reads "not sent", with no release, still phone-only.
        let entry = try #require(r.vm.heldSends.entry(for: older.id))
        #expect(entry.ended, "a trimmed sibling read as asked")
        #expect(entry.release == nil)
        #expect(r.vm.heldRows(in: t, hasPhonePlace: { _ in true }).notSent.contains(older.id))
        r.historyLimit.value = nil
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        #expect(r.calls.value.last?.text.contains("OLDER-Q") == false, "a trimmed sibling reached the cloud")
    }

    /// Round 49, F-1: a release that did not complete knows no history: its older question stays as it was, never
    /// "not sent" (the model may have had it). Ended by a trim, a later completed phone turn that carries it keeps it.
    @Test func aReleaseThatFailedLeavesItsSiblingAndAKeptOneIsKept() async throws {
        let r = try rig("r49-failed-release-sibling")
        var thread: ChatThread?
        hold(r, "OLDER-Q", in: &thread, for: gemma)
        hold(r, "NEWER-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let older = try #require(t.messages.first { $0.content == "OLDER-Q" })
        r.failNext.value = true
        _ = try release(r, on: r.phone, thread: &thread)
        try await settle(r.vm)
        #expect(r.vm.heldSends.entry(for: older.id)?.ended == false, "a sibling of a failed turn read as not sent")
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(older.id))

        // The trimmed case: ended, then a completed phone turn that carries it keeps it.
        let r2 = try rig("r49-ended-then-kept")
        var chat: ChatThread?
        hold(r2, "OLDER-Q", in: &chat, for: gemma)
        hold(r2, "NEWER-Q", in: &chat, for: gemma)
        let c = try #require(chat)
        let old2 = try #require(c.messages.first { $0.content == "OLDER-Q" })
        r2.historyLimit.value = 0
        _ = try release(r2, on: r2.phone, thread: &chat)
        try await settle(r2.vm)
        try #require(r2.vm.heldSends.entry(for: old2.id)?.ended == true, "precondition: trimmed, not sent")
        r2.historyLimit.value = nil
        send(r2, "a later phone turn", in: &chat, on: r2.phone)
        try await settle(r2.vm)
        #expect(r2.vm.heldSends.isKept(old2.id), "a completed turn that carried a not-sent sibling did not keep it")
        #expect(r2.vm.heldSends.phoneOnlyIDs(in: c.id).contains(old2.id))
    }

    /// Round 48: a prune skipped for a pending write runs at the end of a later turn, once the write saved.
    @Test func aSkippedPruneRunsAtATurnsEnd() async throws {
        let r = try rig("r48-prune-at-turn-end")
        let orphan = UUID()
        r.vm.heldSends.hold(messageID: orphan, threadID: UUID(), modelID: second)   // a mark whose row is gone
        let pending = ChatThread()
        r.context.insert(pending)   // a write not yet saved
        r.vm.dropOrphanedHolds(in: r.context)
        try #require(r.vm.heldSends.entry(for: orphan) != nil, "precondition: skipped while a write was pending")
        try r.context.save()
        var thread: ChatThread?
        send(r, "a phone turn", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.vm.heldSends.entry(for: orphan) == nil, "the skipped prune never ran")
    }

    /// Round 49, F-2: a pending field edit (no insert, no delete) does not hold the prune off.
    @Test func aPendingFieldEditDoesNotHoldThePruneOff() throws {
        let r = try rig("r49-prune-field-edit")
        let t = ChatThread()
        r.context.insert(t)
        try r.context.save()
        let orphan = UUID()
        r.vm.heldSends.hold(messageID: orphan, threadID: UUID(), modelID: second)
        t.title = "edited, not saved"
        try #require(r.context.hasChanges, "precondition: a pending field edit")
        r.vm.dropOrphanedHolds(in: r.context)
        #expect(r.vm.heldSends.entry(for: orphan) == nil, "a pending field edit held the prune off")
    }

    /// Round 48: a delete rolled back keeps its row's mark, and the prune that runs then (the row is stored) drops
    /// nothing. Read from the store, not the chat's loaded messages.
    @Test func aRolledBackDeleteKeepsItsMark() throws {
        let r = try rig("r48-prune-rollback")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let id = try #require(t.messages.first { $0.content == "HELD-Q" }).id
        let question = try #require(try r.context.fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })).first)
        r.context.delete(question)
        r.vm.dropOrphanedHolds(in: r.context)
        #expect(r.vm.heldSends.entry(for: id) != nil, "a mark was pruned while its row's delete was pending")
        r.context.rollback()
        let stored = try ModelContext(r.container).fetch(FetchDescriptor<Message>(predicate: #Predicate { $0.id == id }))
        try #require(stored.count == 1, "precondition: the row is still stored")
        let orphan = UUID()   // proves the prune below ran
        r.vm.heldSends.hold(messageID: orphan, threadID: UUID(), modelID: second)
        r.vm.dropOrphanedHolds(in: r.context)
        #expect(r.vm.heldSends.entry(for: orphan) == nil, "precondition: the prune ran")
        #expect(r.vm.heldSends.entry(for: id) != nil, "a prune with the row stored dropped its mark")
    }

    /// Round 46 (b), the Android port's race: the launch's orphan prune ran while a delete was still pending; it read
    /// the row as gone and dropped its mark, and a failed save or a kill then left the row stored and unmarked. It never
    /// prunes while the context has a pending write, and runs at its next call once the write landed.
    @Test func theOrphanPruneWaitsForPendingWrites() throws {
        let r = try rig("r46-prune-pending")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.messages.first { $0.content == "HELD-Q" })
        let id = question.id
        r.context.delete(question)   // a delete not yet saved
        r.vm.dropOrphanedHolds(in: r.context)
        #expect(r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(id), "a mark was pruned while its row's delete was pending")
        // Once the delete lands, the prune (not marked done while skipped) runs and the row's mark goes.
        try r.context.save()
        r.vm.dropOrphanedHolds(in: r.context)
        #expect(!r.vm.heldSends.phoneOnlyIDs(in: t.id).contains(id), "the skipped prune never ran")
    }

    /// Round 45, F3: with the folder there too, a read during the back-off reads and decodes nothing.
    @Test func aReadDuringTheBackOffReadsNoStateFile() throws {
        let reads = LockedBox(0)
        let (store, base, _) = try backedOff("r45-backoff-folder", reads: reads)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(store.unreadable, "precondition: the move failed")
        let before = reads.value
        #expect(store.unreadable)
        #expect(store.read() == nil)
        #expect(reads.value == before, "a read during the back-off read state.json again")
    }

    /// Round 45, F4: a delete all asked for mid-back-off still runs at the next read.
    @Test func aDeleteAllAskedForDuringTheBackOffRuns() throws {
        let reads = LockedBox(0)
        let (store, base, name) = try backedOff("r45-backoff-drop-all", reads: reads)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(store.unreadable, "precondition: backed off")
        FileManager.default.createFile(atPath: store.dropAllURL.path, contents: Data())   // e.g. queued by another instance
        #expect(!store.unreadable, "a waiting delete all waited out the back-off")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).failed").path))
    }

    /// Round 45, F1: a drop-all marker that can't be removed leaves the store closed, never open and empty: it would
    /// run delete all again at the next launch, over marks made since.
    @Test func aDropAllMarkerThatStaysLeavesTheStoreClosed() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r45-stuck-drop-all", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        let stuck = store.dropAllURL   // a marker that can't be removed: a folder whose contents can't go
        try FileManager.default.createDirectory(at: stuck, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: stuck.appendingPathComponent("x").path, contents: Data())
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }
        store.dropAll(chatStoreOpen: true)
        #expect(FileManager.default.fileExists(atPath: stuck.path), "precondition: the marker stayed")
        #expect(store.unreadable, "a stuck drop-all marker left the store open")
    }

    /// Round 43, 1: after a failed move the store is no longer sealed: delete all runs in that same process.
    @Test func deleteAllRunsAfterAFailedMove() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r43-drop-all-after-failed-move", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try flatState(base, name, marker: true)
        let sealed = LockedBox(true)
        let store = HeldSendStore(testDefaults: defaults, directory: base, read: sealable(sealed))
        sealed.value = false
        store.failFlatMove = true
        #expect(store.unreadable)
        store.dropAll(chatStoreOpen: true)
        #expect(!FileManager.default.fileExists(atPath: store.dropAllURL.path), "delete all was queued as if sealed")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path))
        #expect(!store.unreadable && store.all.isEmpty)
    }

    /// Round 43, 4 and 8: a flat file that can't be removed leaves the move not done; a kill between the marker's
    /// removal and the file's leaves a folder with the marker and the matching flat file, which then goes.
    @Test func aFlatFileThatStaysLeavesTheMoveNotDone() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r43-flat-stays", name: name)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
            try? FileManager.default.removeItem(at: base)
        }
        let state = try flatState(base, name)
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: folder.appendingPathComponent("state.json"))
        FileManager.default.createFile(atPath: folder.appendingPathComponent("write-failed").path, contents: Data())
        try FileManager.default.createDirectory(at: base.appendingPathComponent(".\(name)-stray", isDirectory: true),
                                                withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: base.path)
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        #expect(store.unreadable, "a flat file that could not be removed read as moved")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
        var clock = Date()
        store.now = { clock }
        clock = clock.addingTimeInterval(HeldSendStore.moveBackoff + 1)
        #expect(store.all == state.held, "the move did not finish once the flat file could go")
        #expect(store.writeFailed, "the marker was lost")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name).json").path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(".\(name)-stray").path),
                "a stray staging folder was left")
    }

    /// Round 43, 3: live questions are counted: of two overlapping turns, the first to end leaves the question live.
    @Test func overlappingTurnsKeepTheQuestionLive() {
        let defaults = suiteDefaults("r43-overlap")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), question = UUID()
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        store.clear(threadID: thread, modelID: gemma)
        let stops = HeldSendStops(store: store)
        HeldSendStops.markLive([question])
        HeldSendStops.markLive([question])
        HeldSendStops.markEnded([question])
        stops.endUnreplied { _, _ in false }
        #expect(store.entry(for: question)?.ended == false, "the first turn to end cleared the other's")
        HeldSendStops.markEnded([question])
        stops.endUnreplied { _, _ in false }
        #expect(store.entry(for: question)?.ended == true)
    }

    /// Round 43, 8: the view model marks a release's questions live from its queueing to its turn's end.
    @Test func aReleaseIsLiveFromItsQueueingToItsEnd() async throws {
        let r = try rig("r43-release-live")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let released = try release(r, on: r.phone, thread: &thread)
        #expect(HeldSendStops.liveQuestions.value[released.question.id] != nil, "a queued release was not live")
        try await settle(r.vm)
        #expect(HeldSendStops.liveQuestions.value[released.question.id] == nil, "an ended release stayed live")
    }

    /// Round 42, L4: a deferred endUnreplied never ends a question whose turn or release is queued or in flight.
    @Test func aLiveQuestionIsNeverEndedNotSent() {
        let defaults = suiteDefaults("r42-live-unreplied")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), question = UUID()
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        store.clear(threadID: thread, modelID: gemma)   // taken by a release: not held, open, no reply yet
        let stops = HeldSendStops(store: store)
        HeldSendStops.markLive([question])
        stops.endUnreplied { _, _ in false }
        #expect(store.entry(for: question)?.ended == false, "a live release was marked not sent")
        HeldSendStops.markEnded([question])
        stops.endUnreplied { _, _ in false }
        #expect(store.entry(for: question)?.ended == true, "control: once it ended, an unreplied question is not sent")
    }

    /// Round 42, L1: a retry whose pre-commit save fails drops the row it made for its carried mark.
    @Test func aRetryWhosePreCommitSaveFailsLeavesNoStrayRow() async throws {
        let r = try rig("r42-precommit-row")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        send(r, "Q2", in: &thread, on: r.phone)
        try await settle(r.vm)
        let t = try #require(thread)
        let q2 = try #require(t.messages.first { $0.content == "Q2" })
        let before = Set(t.messages.map(\.id))
        r.vm.saveGate = { _ in throw SaveRefused() }
        r.vm.retry(from: q2, currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                   session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(Set(t.messages.map(\.id)) == before, "a stray row stayed after the pre-commit save failed")
        #expect(r.vm.lastError(in: t.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
    }

    /// Round 41, L1: the folder appears only with its file in it, so a kill can't leave it empty; a staged folder a kill
    /// left behind is not the store's.
    @Test func theFolderAppearsWithItsFile() throws {
        let name = "test-\(UUID().uuidString)"
        let (defaults, base) = ownStore("r41-folder-with-file", name: name)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base.appendingPathComponent(".\(name)-killed", isDirectory: true),
                                                withIntermediateDirectories: true)
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        #expect(!store.unreadable, "a staged folder a kill left read as the store's")
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        let folder = store.fileURL.deletingLastPathComponent()
        let staged = try FileManager.default.contentsOfDirectory(atPath: base.path).filter { $0.hasPrefix(".\(name)-") && $0 != ".\(name)-killed" }
        #expect(staged.isEmpty, "a staging folder was left after the first write")
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    /// Round 41, L2: delete all on a full disk (its empty file can't be written) removes the folder: a fresh install.
    @Test func deleteAllOnAFullDiskRemovesTheFolder() {
        let (defaults, base) = ownStore("r41-drop-all-full")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        store.failWrites = true
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        store.dropAll(chatStoreOpen: true)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.deletingLastPathComponent().path))
        #expect(!store.unreadable && !store.writeFailed, "delete all on a full disk left the store closed")
        HeldSendStore.forgetProcessState(for: store)
        #expect(!HeldSendStore(testDefaults: defaults, directory: base).unreadable)
    }

    /// Round 41, L5: on the empty stand-in store, delete all deleted no real chat: nothing here goes, now or queued.
    @Test func deleteAllDoesNothingWithTheChatStoreClosed() throws {
        let (defaults, base) = ownStore("r41-drop-all-stand-in")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = HeldSendStore(testDefaults: defaults, directory: base)
        let thread = UUID(), question = UUID()
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        store.dropAll(chatStoreOpen: false)
        #expect(store.held(in: thread) != nil, "delete all on the stand-in store dropped a real hold")
        #expect(!FileManager.default.fileExists(atPath: store.dropAllURL.path), "it was queued")
    }

    /// Round 41, I2: a delete all asked for while sealed survives a kill and runs once the file opens.
    @Test func aQueuedDeleteAllSurvivesAKill() throws {
        let (defaults, base) = ownStore("r41-queued-drop-all")
        defer { try? FileManager.default.removeItem(at: base) }
        let first = HeldSendStore(testDefaults: defaults, directory: base)
        first.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        HeldSendStore.forgetProcessState(for: first)
        let sealed = LockedBox(true)
        let locked = HeldSendStore(testDefaults: defaults, directory: base, read: sealable(sealed))
        locked.dropAll(chatStoreOpen: true)
        #expect(FileManager.default.fileExists(atPath: locked.dropAllURL.path), "the queued delete all is not on disk")
        HeldSendStore.forgetProcessState(for: locked)   // killed before the first unlock
        let relaunched = HeldSendStore(testDefaults: defaults, directory: base)
        #expect(!relaunched.unreadable)
        #expect(relaunched.all.isEmpty && relaunched.phoneOnly.isEmpty, "the queued delete all was lost in the kill")
        #expect(!FileManager.default.fileExists(atPath: relaunched.dropAllURL.path))
    }

    /// Round 41, I1: only a phone turn carries held questions; a cloud (and so a sealed) turn never does.
    @Test func onlyAPhoneTurnCarriesHeldQuestions() {
        let ids: Set<UUID> = [UUID(), UUID()]
        #expect(ChatViewModel.carriedIDs(local: false, phoneOnlyInChat: ids, withheld: []).isEmpty)
        #expect(ChatViewModel.carriedIDs(local: true, phoneOnlyInChat: ids, withheld: []) == ids)
    }

    /// Round 41, L3: the carried mark is written before the commit that deletes the replies a retry replaces: a phone
    /// retry whose mark can't be written keeps the old reply and sends nothing.
    @Test func aRefusedPhoneRetryKeepsTheOldReply() async throws {
        let r = try rig("r41-retry-keeps-reply")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        send(r, "Q2", in: &thread, on: r.phone)
        try await settle(r.vm)
        let t = try #require(thread)
        let q2 = try #require(t.messages.first { $0.content == "Q2" })
        let oldReplies = Set(t.messages.filter { $0.role == .assistant }.map(\.id))
        try #require(!oldReplies.isEmpty)
        let calls = r.calls.value.count
        r.vm.heldSends.failWrites = true
        r.vm.retry(from: q2, currentThread: &thread, modelContext: r.context, settings: r.settings, providers: r.store,
                   session: r.session, llm: r.llm)
        try await settle(r.vm)
        #expect(r.calls.value.count == calls, "a retry went out with its carried mark unwritten")
        #expect(oldReplies.isSubset(of: Set(t.messages.map(\.id))), "the replies the retry replaces were deleted")
        #expect(r.vm.lastError(in: t.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
    }

    /// Round 41, L4: once a release's held-back hold heals, the screens hear it, so the release is tried by itself.
    @Test func aHealedClearTellsTheScreens() throws {
        let r = try rig("r41-heal-notifies")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        r.vm.heldSends.failWrites = true
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil)
        let heard = LockedBox(0)
        let token = NotificationCenter.default.addObserver(forName: .heldSendsChanged, object: nil, queue: nil) { _ in
            heard.withValue { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        r.vm.heldSends.failWrites = false
        #expect(r.vm.heldSends.retryFailedWrite())
        #expect(heard.value >= 1, "a heal no screen heard: the release waits for an unrelated change")
    }

    /// Round 40, L3: once the file opens, the sweep runs always; endUnreplied only with the chat store open.
    @Test func theLaunchChecksRunWhetherOrNotTheChatStoreOpened() {
        var swept = 0, ended = 0
        HeldSendLaunchChecks.becameReadable(chatStoreOpen: false, sweep: { swept += 1 }, endUnreplied: { ended += 1 })
        #expect(swept == 1 && ended == 0, "endUnreplied ran with no chat store to read")
        HeldSendLaunchChecks.becameReadable(chatStoreOpen: true, sweep: { swept += 1 }, endUnreplied: { ended += 1 })
        #expect(swept == 2 && ended == 1)
    }

    /// Round 40, L4: a store's folder without its file is never a state this code leaves (delete all writes an empty
    /// file), so it reads unreadable; no folder at all is a fresh install.
    @Test func aFolderWithoutItsFileIsUnreadable() throws {
        let defaults = suiteDefaults("r40-folder-no-file")
        let fresh = HeldSendStore(testDefaults: defaults)
        #expect(!fresh.unreadable, "a fresh install read as unreadable")
        fresh.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        fresh.dropAll()
        #expect(FileManager.default.fileExists(atPath: fresh.fileURL.path), "delete all left no file")
        try FileManager.default.removeItem(at: fresh.fileURL)
        HeldSendStore.forgetProcessState(for: fresh)
        #expect(HeldSendStore(testDefaults: defaults).unreadable, "a folder without its file read as nothing held")
    }

    /// Round 40, L5: the carried mark is on disk before a phone request leaves, or nothing leaves.
    @Test func aPhoneTurnWhoseCarriedMarkCannotBeWrittenSendsNothing() async throws {
        let r = try rig("r40-carried-first")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.heldSends.failWrites = true
        send(r, "something else", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(r.calls.value.isEmpty, "a phone request left before its carried mark was written")
        #expect(r.vm.lastError(in: t.id)?.userMessage == ChatViewModel.recordNotSavedMessage)
    }

    /// Round 40, L6: a release whose clear can't be written releases nothing and keeps the hold.
    @Test func aReleaseWhoseClearFailsKeepsTheHold() throws {
        let r = try rig("r40-release-clear")
        var thread: ChatThread?
        hold(r, "HELD-Q", in: &thread, for: gemma)
        let t = try #require(thread)
        r.vm.heldSends.failWrites = true
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) == nil,
                "a release went out with its clear unwritten")
        r.vm.heldSends.failWrites = false
        #expect(r.vm.heldSends.retryFailedWrite())
        #expect(r.vm.heldSends.held(in: t.id, modelID: gemma) != nil, "the hold was dropped")
        #expect(r.vm.takeHeldRelease(activeModelID: gemma, installed: { _ in true }, in: r.context) != nil, "control")
    }

    /// Round 39, F2: carried and withheld come from one read per turn; a change after it does not reach that turn.
    @Test func aTurnReadsTheStateOnce() {
        let defaults = suiteDefaults("r39-one-read")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), first = UUID(), later = UUID()
        store.hold(messageID: first, threadID: thread, modelID: gemma)
        let view = store.read()
        store.hold(messageID: later, threadID: thread, modelID: gemma)
        #expect(view?.withheld(in: thread, localModelID: nil) == [first])
        #expect(view?.phoneOnlyIDs(in: thread) == [first], "the turn's two reads disagree")
    }

    /// Round 39, F1: a write that fails while the marker can't be made either (a full disk) failed open. It is
    /// unreadable for every instance in the process, keeps the earlier mark, and the question never reaches the cloud.
    @Test func aFailedWriteWithNoMarkerStillFailsClosed() async throws {
        let r = try rig("r39-no-marker")
        var thread: ChatThread?
        hold(r, "HELD-SECRET", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.messages.first { $0.content == "HELD-SECRET" })
        r.vm.heldSends.failWrites = true
        r.vm.heldSends.failMarker = true
        r.vm.heldSends.end([question.id])   // a write that throws, and no marker
        try #require(!FileManager.default.fileExists(atPath: r.vm.heldSends.failedURL.path), "precondition: no marker")
        let other = HeldSendStore(testDefaults: r.defaults)   // as dropDeleted makes one
        #expect(other.unreadable, "a failed write with no marker read as writable")
        #expect(other.phoneOnly.contains { $0.messageID == question.id }, "the mark was lost")
        r.vm.heldSends = other
        send(r, "asked of the cloud", in: &thread, on: r.cloud)
        try await settle(r.vm)
        let cloud = try #require(r.calls.value.last)
        #expect(cloud.place == "cloud")
        #expect(!cloud.text.contains("HELD-SECRET"), "a held question reached the cloud after a failed write")
    }

    /// Round 39, F3: a hold the view model refused (its write failed) leaves the memory too: when a later write lands,
    /// no phantom hold reaches the disk.
    @Test func aRefusedHoldLeavesNoPhantomHold() throws {
        let r = try rig("r39-phantom")
        r.vm.heldSends.failWrites = true
        var thread: ChatThread?
        hold(r, "NOT-HELD", in: &thread, for: gemma)
        #expect(r.vm.prompt == "NOT-HELD", "precondition: refused")
        r.vm.heldSends.failWrites = false
        r.vm.heldSends.retryFailedWrite()
        #expect(!r.vm.heldSends.writeFailed)
        #expect(r.vm.heldSends.all.isEmpty, "a refused hold reached the disk")
        #expect(r.vm.heldSends.phoneOnly.isEmpty)
    }

    /// Round 39, F4: a failed write heals at the next retry (the app retries on the foreground and after each turn);
    /// a marker found at launch does not.
    @Test func aFailedWriteHealsAtTheNextRetryInTheSameProcess() async throws {
        let r = try rig("r39-retry")
        var thread: ChatThread?
        hold(r, "HELD", in: &thread, for: gemma)
        let t = try #require(thread)
        let question = try #require(t.messages.first { $0.content == "HELD" })
        r.vm.heldSends.failWrites = true
        r.vm.heldSends.end([question.id])
        try #require(r.vm.heldSends.writeFailed)
        r.vm.heldSends.failWrites = false   // space freed
        send(r, "a phone turn", in: &thread, on: r.phone)
        try await settle(r.vm)
        #expect(!r.vm.heldSends.writeFailed, "a completed turn did not retry the failed write")
        #expect(r.vm.heldSends.entry(for: question.id)?.ended == true, "the failed write's change was lost")

        let defaults = suiteDefaults("r39-retry-launch")
        let first = HeldSendStore(testDefaults: defaults)
        first.failWrites = true
        first.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        HeldSendStore.forgetProcessState(for: first)
        let next = HeldSendStore(testDefaults: defaults)
        next.retryFailedWrite()
        #expect(next.writeFailed, "a marker found at launch cleared without delete all")
    }

    /// Round 39, F5: while unreadable the mutators change nothing: none builds a new state from an empty one.
    @Test func mutatorsWriteNothingWhileUnreadable() async throws {
        let defaults = suiteDefaults("r39-mutators")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), question = UUID()
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        let saved = store.storedData
        defaults.set(Data("from an older build".utf8), forKey: UserDefaultsKey.heldSendsPhoneOnly)
        #expect(store.unreadable)
        store.hold(messageID: UUID(), threadID: thread, modelID: gemma)
        store.end([question])
        store.restore(HeldSendStore.Held(threadID: thread, messageIDs: [UUID()], modelID: gemma))
        store.clear(threadID: thread, modelID: gemma)
        #expect(store.storedData == saved, "a mutator wrote over state it could not read")
        defaults.removeObject(forKey: UserDefaultsKey.heldSendsPhoneOnly)
        // Off the main thread: unreadable, never empty.
        nonisolated(unsafe) let offMain = store
        let read = await Task.detached { offMain.read() == nil && offMain.unreadable }.value
        #expect(read, "a read off the main thread was not unreadable")
    }

    /// Round 39, F6: the old flag whose marker can't be made keeps the store closed; delete all on a sealed file
    /// leaves the old flag alone.
    @Test func theOldFlagWithNoMarkerStaysClosed() {
        let defaults = suiteDefaults("r39-old-flag-no-marker")
        defaults.set(true, forKey: UserDefaultsKey.heldSendsWriteFailed)
        let store = HeldSendStore(testDefaults: defaults, failMarker: true)
        #expect(store.unreadable, "the old flag was lost when its marker could not be made")
        #expect(defaults.bool(forKey: UserDefaultsKey.heldSendsWriteFailed), "the old flag went with no marker")
    }

    /// Round 38, 1: the old write-failed flag in UserDefaults becomes the marker file; a set flag stays set.
    @Test func theOldFlagStaysSetAfterTheMigration() {
        let defaults = suiteDefaults("r38-old-flag")
        defaults.set(true, forKey: UserDefaultsKey.heldSendsWriteFailed)
        let store = HeldSendStore(testDefaults: defaults)
        #expect(store.writeFailed && store.unreadable, "the old flag was lost in the migration")
        #expect(FileManager.default.fileExists(atPath: store.failedURL.path))
        #expect(defaults.object(forKey: UserDefaultsKey.heldSendsWriteFailed) == nil)
        HeldSendStore.forgetProcessState(for: store)
        #expect(HeldSendStore(testDefaults: defaults).writeFailed, "a restart lost the flag")
    }

    /// Round 38, 2 (the maintainer's call, 2026-12-18): a full disk makes a write throw and sets the flag; once space is free,
    /// the next write of the whole state in the same process puts the failed write's marks on disk and clears it. A
    /// flag found at launch stays until delete all.
    @Test func aFullDiskClearsWithTheNextWriteInTheSameProcessOnly() {
        let defaults = suiteDefaults("r38-full-disk")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), lost = UUID(), next = UUID()
        store.failWrites = true
        store.hold(messageID: lost, threadID: thread, modelID: gemma)
        #expect(store.writeFailed && store.unreadable)
        store.failWrites = false   // space freed
        store.hold(messageID: next, threadID: thread, modelID: gemma)
        #expect(!store.writeFailed, "a write that landed left the flag on")
        HeldSendStore.forgetProcessState(for: store)
        let restarted = HeldSendStore(testDefaults: defaults)
        #expect(restarted.held(in: thread)?.messageIDs == [lost, next], "the failed write's hold never reached the disk")
        #expect(restarted.entry(for: lost) != nil)

        // Killed before such a write: the next process finds the flag and keeps it.
        let other = suiteDefaults("r38-full-disk-killed")
        let first = HeldSendStore(testDefaults: other)
        first.failWrites = true
        first.hold(messageID: UUID(), threadID: thread, modelID: gemma)
        HeldSendStore.forgetProcessState(for: first)
        let second = HeldSendStore(testDefaults: other)
        second.hold(messageID: UUID(), threadID: thread, modelID: gemma)
        #expect(second.writeFailed, "a flag found at launch cleared without delete all")
        second.dropAll()
        #expect(!second.writeFailed)
    }

    /// Round 38, 3: every decision reads one snapshot. A file that goes bad on disk after the load can't make one read
    /// say "readable" and the next say "nothing withheld".
    @Test func decisionsReadOneSnapshot() throws {
        let defaults = suiteDefaults("r38-snapshot")
        let store = HeldSendStore(testDefaults: defaults)
        let thread = UUID(), question = UUID()
        store.hold(messageID: question, threadID: thread, modelID: gemma)
        try Data("not json".utf8).write(to: store.fileURL)   // the disk changes under it
        #expect(!store.unreadable)
        #expect(store.withheld(in: thread, localModelID: nil).contains(question), "a read failure emptied withheld")
    }

    /// Round 38, 5: a file that exists but can't be read (here a directory where it should be) is unreadable, and a
    /// hold leaves it as it was.
    @Test func aFileThatCannotBeReadIsUnreadableAndUntouched() throws {
        let defaults = suiteDefaults("r38-unreadable-file")
        let first = HeldSendStore(testDefaults: defaults)
        try FileManager.default.createDirectory(at: first.fileURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: first.fileURL) }
        HeldSendStore.forgetProcessState(for: first)
        let store = HeldSendStore(testDefaults: defaults)
        #expect(store.unreadable)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path, isDirectory: &isDirectory) && isDirectory.boolValue,
                "a hold wrote over a file it could not read")
    }

    /// Round 38, 5: delete all clears the flag only once the file is gone.
    @Test func deleteAllKeepsTheFlagWhenTheFileCannotBeRemoved() throws {
        let defaults = suiteDefaults("r38-drop-all-stuck")
        // Its own folder: locking it never touches another suite's files.
        let own = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: own) }
        let store = HeldSendStore(testDefaults: defaults, directory: own)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        store.failWrites = true
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        try #require(store.writeFailed)
        let directory = store.fileURL.deletingLastPathComponent()
        let before = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions]
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: before ?? 0o755], ofItemAtPath: directory.path) }
        store.dropAll()
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path), "precondition: the file could not be removed")
        #expect(store.writeFailed, "delete all cleared the flag with the file still there")
        #expect(store.unreadable)
    }

    /// Round 38, 7: a sealed send's take-back runs restore(before) right after generateTurn returns, for a retired turn
    /// too. That is safe only because the engine is free by then, with no hop for a newer turn to run its gate.
    @Test func aTurnFreesTheEngineBeforeItReturns() async throws {
        let r = try rig("r38-engine-free")
        let t = ChatThread()
        r.context.insert(t)
        r.context.insert(Message(role: .user, content: "Q", thread: t))
        try r.context.save()
        _ = await r.llm.generateTurn(provider: r.cloud, thread: t, systemPrompt: "", groundingAPIKey: nil, apiKey: "")
        #expect(!r.llm.running, "the engine was still held when generateTurn returned")
        #expect(r.llm.runningThreadID == nil)
    }

    /// Round 38, 13: a take-back whose own save failed lands with a later save, and its row's marks go then.
    @Test func aPendingTakeBackDropsItsMarksWhenItLands() throws {
        let r = try rig("r38-pending-take-back")
        let turns = ReplyTurns()
        turns.heldSends = r.vm.heldSends
        let (t, q, _) = try answered(r, turns: turns)
        let g = turns.newGeneration()
        let rowID = turns.makeRow(for: g, in: t, context: r.context).id
        try r.context.save()   // the gate's save landed
        r.vm.heldSends.hold(messageID: q.id, threadID: t.id, modelID: gemma)
        r.vm.heldSends.carried([q.id], by: rowID)
        turns.save = { _ in throw SaveRefused() }
        turns.takeBack(g, in: t, context: r.context)
        #expect(r.vm.heldSends.entry(for: q.id)?.replies?.contains(rowID) == true, "control: the mark stays until it lands")
        turns.save = { try $0.save() }
        let later = turns.newGeneration()
        turns.handle(.send(later, place: .remote), in: t, context: r.context)
        turns.handle(.gatePassed(later, sealed: false, sentBeforeConfirmed: "k"), in: t, context: r.context, question: q)
        let stored = try ModelContext(r.container).fetch(FetchDescriptor<Message>()).map(\.id)
        #expect(!stored.contains(rowID), "precondition: the take-back landed with the later save")
        #expect(r.vm.heldSends.entry(for: q.id)?.replies?.contains(rowID) != true, "a landed take-back kept its row's mark")
    }

    /// A value this build cannot read (a string where an old build kept its marks, with the write-failed flag set) is
    /// never erased by a hold; and a write that fails leaves the saved file byte for byte as it was.
    @Test func aHoldNeverErasesAPhoneOnlyValueItCannotRead() throws {
        let suite = "r26-rollback-raw"
        let defaults = UserDefaults(suiteName: suite)!
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        defaults.set("not a list", forKey: UserDefaultsKey.heldSendsPhoneOnly)
        defaults.set(true, forKey: UserDefaultsKey.heldSendsWriteFailed)
        let store = HeldSendStore(testDefaults: defaults)
        store.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        #expect(defaults.string(forKey: UserDefaultsKey.heldSendsPhoneOnly) == "not a list", "the unreadable value was erased")
        #expect(store.unreadable)
        #expect(store.all.isEmpty, "nothing new is held over an unreadable store")

        // A failed write leaves the stored value exactly as it was (one atomic file).
        clearHeldSendFiles(defaults)
        defaults.removePersistentDomain(forName: suite)
        let fresh = HeldSendStore(testDefaults: defaults)
        fresh.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        let raw = try #require(fresh.storedData)
        fresh.writesBeforeFailure = 0
        fresh.hold(messageID: UUID(), threadID: UUID(), modelID: gemma)
        #expect(fresh.writeFailed)
        #expect(fresh.storedData == raw)
    }
}

/// A test suite's held-send files go with its defaults: no file is left for a later run (or another suite) to read.
func clearHeldSendFiles(_ defaults: UserDefaults) {
    guard let name = defaults.string(forKey: UserDefaultsKey.heldSendStateFile) else { return }
    let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HeldSends", isDirectory: true)
    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name, isDirectory: true))
}
