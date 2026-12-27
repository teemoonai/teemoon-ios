//
//  ChatGeneration.swift
//  teemoon
//
//  Observable state + orchestration for one streaming chat generation.
//

import Foundation
import ModelBackend
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "llm")

@Observable
@MainActor
final class ChatGeneration {
    var running = false
    /// The turn on this engine and whether its request is the session's (the active place's). Here, not on a view
    /// model: every window's turns share the engine.
    @ObservationIgnored var engineHolder: (token: UUID, ownsSession: Bool)?
    var cancelled = false
    /// The accumulated response text, updated per snapshot. Views that render
    /// it during streaming pace it through DisplayLinkPacer.
    var output = ""
    var thinkingTime: TimeInterval?
    var isThinking: Bool = false
    var collapsed: Bool = false
    var lastError: LLMError? = nil
    var lastErrorThreadID: UUID? = nil
    /// The last request's earlier images that were not sent: (model can't see images, over the budget).
    var imagesLeftOut: (forModel: Int, forSize: Int) = (0, 0)
    /// Refusal for a message with images to a model that can't see them (the maintainer's approved string).
    static let cantSeeImagesMessage = "this model can't see images. remove them or choose another model."
    /// Images one request may carry, current and earlier together: a phone model's measured number, else the cloud's.
    static func requestImageBudget(localModelID: String?) -> Int {
        localModelID.map(PhoneImageMemory.maxImages(modelID:)) ?? maxImagesPerRequest
    }

    /// DRAFT wording.
    static func tooManyOnDeviceMessage(max: Int, model: String) -> String {
        "\(model) takes up to \(max) images per message. remove the others."
    }

    /// Why the message being sent can't go as it is, or nil. Never sent without its images.
    static func imageRefusal(count: Int, seesImages: Bool, onDeviceMax: Int?, memoryLine: String? = nil,
                             model: String = "this model") -> String? {
        guard count > 0 else { return nil }
        if !seesImages { return cantSeeImagesMessage }
        if let memoryLine { return memoryLine }
        if let onDeviceMax, count > onDeviceMax { return tooManyOnDeviceMessage(max: onDeviceMax, model: model) }
        return nil
    }
    /// The thread whose last turn was cut off by the app leaving the
    /// foreground — not by the user. Consumed by `ChatViewModel.
    /// interruptedUserMessage` when the app returns, which re-asks it.
    var interruptedThreadID: UUID? = nil { didSet { if interruptedThreadID == nil { interruptedModelID = nil } } }
    /// The phone model that turn ran on, pinned at the cut-off. Never read the active place instead: a re-ask is a
    /// send nobody tapped, and it goes to this model or nowhere.
    var interruptedModelID: String? = nil
    /// iOS ended this turn's background time (not the user): the reply is interrupted, not stopped.
    @ObservationIgnored private(set) var backgroundTimeExpired = false
    /// How the last turn's stream ended, from its transport (reply-machine.json G4).
    @ObservationIgnored private(set) var lastTurnEnd: TurnEnd?
    /// Bumped per turn; a callback carrying an older one belongs to a stopped turn and changes nothing.
    @ObservationIgnored private(set) var turnToken = 0
    var lastRequestDebugInfo: LastRequestDebugInfo? = nil
    /// Each chat's title request (docs/CHAT_TITLES.md), its own card below the turn's. `generate` never touches it.
    var titleRequestDebugInfo: [UUID: TitleRequestDebug] = [:]
    var groundingSources: [GroundingSource] = []
    var searchQueries: [String] = []
    var isExecutingTools: Bool = false

    /// The turn teemoon is waiting on, when that turn has produced no visible
    /// text yet — nil when text is flowing or nothing is in flight.
    ///
    /// Held as the turn's INDEX rather than a Bool so a late "finished" for an
    /// earlier turn cannot clear a later turn's wait. Both edges cross an actor
    /// hop; only their order relative to the same turn is meaningful.
    var awaitingTurn: Int?

    /// Whether the model is working with nothing yet to show. Drives the
    /// activity chip — see `StreamingMessageView.showTrailingChip`.
    var isAwaitingModel: Bool { awaitingTurn != nil }

    /// Whose words the turn waits for, as the chip names it (`Provider.canonicalName`); nil on the phone's own model. Set at the
    /// tap, so the wait has its name from the moment the gate lets the send go, and again with the turn's own provider.
    var chipProvider: String?
    /// What the model of the request in flight has written so far; nil: nothing. Cleared when another request is due.
    var modelText: ModelText? { didSet { if modelText == nil { wroteText = false } } }
    /// The last thing it wrote is text of the answer, not reasoning.
    var wroteText = false
    /// The reply on screen is over for the user while the turn still waits, a few seconds at most, for the stream's own end: no chip,
    /// and send is back (`StreamCallbacks.onReplyOver`).
    var replyIsOver = false
    /// The turn is still being written: what stop is for.
    var isWriting: Bool { running && !replyIsOver }
    /// The request `modelText` is about.
    @ObservationIgnored var chipRequest: Int?
    /// This turn waits to try a busy near.ai again.
    var busyWaiting = false
    @ObservationIgnored var busyClock = BusyClock()

    /// The query the model asked to search when no provider was configured, or
    /// nil. Set from the tool's own call, so it is evidence rather than a guess.
    ///
    /// IN MEMORY ONLY — deliberately not on `Message`. Persisting it would mean
    /// a SwiftData schema change on the type that holds every conversation, and
    /// the card is worth nothing next to that risk. Cost of not persisting: the
    /// offer disappears on relaunch, which is the correct behaviour anyway —
    /// an offer about a question you asked last week is nagging, not helping.
    var unconfiguredSearchQuery: String?
    /// Which thread asked. Without it the card would follow the user into
    /// whatever chat they opened next — the same bug the error banner and the
    /// debug card each carry a thread ID to avoid.
    var unconfiguredSearchThreadID: UUID?

    /// Assistant message ID -> the query that turn wanted to look up.
    ///
    /// THE CARD BELONGS TO ITS TURN. Rendering it from the single per-turn
    /// value above put it at the bottom of the transcript, where it vanished
    /// the moment the next message arrived — so ignoring the offer lost it
    /// silently and forever. Keying it to the message pins it in place: it
    /// scrolls away with the answer it explains, and it never reappears under
    /// an unrelated reply, which is the nagging version.
    ///
    /// In memory only — see the note on `unconfiguredSearchQuery`. Persisting
    /// would mean a schema change on `Message`.
    var offerByMessageID: [UUID: String] = [:]

    /// Builds the `LanguageModel` for one generation. Production is nil —
    /// `generate` constructs `LocalLanguageModel` / `ConfidentialLanguageModel`.
    /// Tests set this to wrap a stub `GenerationTransport` so the send path
    /// is what runs, not a second copy of the loop.
    @ObservationIgnored
    var makeLanguageModel: ((
        Provider, String, [WireMessage], TEEContext?, StreamCallbacks, [WireImage]
    ) -> any LanguageModel)?

    /// The offer's question, re-asked once a key added in Settings is still in effect on return.
    var searchKeyRetry = SearchKeyRetry()
    @ObservationIgnored
    var searchKeyVisit = SearchKeyVisit()
    @ObservationIgnored
    var searchKeyCheck = SearchKeyCheck()

    /// Threads where the offer was declined. Suppresses the card AND stops
    /// attaching the keyless tool at all — see `makeGroundingTools`.
    var declinedOfferThreadIDs: Set<UUID> = []
    /// Whether the device has a network path. Tests replace it; never read `NetworkPathObserver` directly here.
    @ObservationIgnored var isNetworkSatisfied: @MainActor () -> Bool = { NetworkPathObserver.shared.isSatisfied }

    var scrollInterrupted: Bool = false
    var scrollToBottomToken: Int = 0

    var elapsedTime: TimeInterval? {
        if let startTime { return Date().timeIntervalSince(startTime) }
        return nil
    }

    var startTime: Date?
    /// This turn runs on the phone, so an engine load can stand in for "thinking".
    var turnIsOnDevice = false

    /// The chip's line for what this turn waits on before it can think: a busy near.ai, or the engine's load
    /// (EngineLoadLine, counted from `startTime`). nil: neither.
    func engineLoadLine(at now: Date) -> String? {
        if busyWaiting { return BusyCopy.waiting }
        guard turnIsOnDevice else { return nil }
        return EngineLoadObserver.shared.line(sentAt: startTime, now: now)
    }
    /// The tap, and the moment the attestation gate let the send through.
    /// `startTime` is later: it opens when the request is built.
    var turnOrigin: Date?
    var turnIsFirstMessage = false
    var gateEndedAt: Date?
    /// prepareTurn is holding this turn's send. Set only for a provider whose gate waits (`.attestation`).
    var waitingForVerification = false

    /// The reply placeholder's phase at `now`. `thinkingHarder`: the open chat's own supersession is active.
    func pendingReplyPhase(at now: Date, thinkingHarder: Bool = false) -> PendingReplyPhase {
        PendingReplyPhase.of(gateWaiting: waitingForVerification, loadLine: engineLoadLine(at: now),
                             awaited: chipProvider, thinkingHarder: thinkingHarder)
    }

    /// What the chip says while the turn runs, between its tools. `leading`: no text is on screen yet. An answer's first
    /// words are then about to be drawn: the chip goes on waiting until they are, it never says "thinking…" in between. Under text
    /// that stands still it waits as well: words that stopped are no thought (2026-12-27, conformance/turnends.json `chip`).
    func livePhase(at now: Date, leading: Bool, thinkingHarder: Bool = false) -> PendingReplyPhase {
        let waits = modelText == nil || modelText == .answer || !leading && wroteText
        return PendingReplyPhase.of(gateWaiting: false, loadLine: engineLoadLine(at: now),
                                    awaited: waits ? chipProvider : nil, thinkingHarder: thinkingHarder)
    }

    static func chipName(_ provider: Provider?) -> String? {
        provider.flatMap { $0.isLocal ? nil : $0.canonicalName }
    }

    /// One turn's own values, from its tap. Passed into `generateTurn`; never left on this type for whichever turn
    /// runs next (one chat's turn would read another's).
    struct TurnContext {
        /// The tap, and the moment the attestation gate let it through: the card's phases.
        var origin: Date?
        var gateEndedAt: Date?
        /// A retry or Think Harder: the prompt was just sent, so a 0% cache is a miss.
        var reask = false
        /// Think Harder's old reply: left out of the request, and the question is asked "now".
        var superseding = ReplySupersession()
        /// The new reply's first text: the caller's chat swaps the old reply out of its transcript.
        var onFirstText: (() -> Void)?
        var onReplyVerified: ((ResponseVerification) -> Void)?
        /// Read before each follow-up request of the turn: the message to stop with, nil to go on.
        var roundGate: (@MainActor @Sendable () async -> String?)?
        /// Read as the last thing before the turn's first request: the refusal to end with, nil to send.
        var handOverGate: (@MainActor @Sendable () -> String?)?
        /// Read before the turn's message goes to a busy near.ai once more: everything a first send asks. The message to stop with.
        var retryGate: (@MainActor @Sendable () async -> String?)?
        /// The turn's place was left or changed since: a wait ends at once.
        var placeLeft: (@MainActor @Sendable () -> Bool)?
        /// Its setup is still saved as the turn used it, selected or not (`StreamCallbacks.placeStands`).
        var placeStands: (@MainActor @Sendable () -> Bool)?
        /// What the turn's requests are sealed to, moved by `roundGate`.
        var seal: TurnSeal?
    }
    /// Where a reply-signature verdict goes once it lands after the turn.
    var onReplyVerified: ((ResponseVerification) -> Void)?
    var firstTokenTime: Date?

    /// Called once per generation, the first time the model produces output —
    /// i.e. when a provider+model has demonstrably *answered*.
    ///
    /// The recents list is "recently used", not "recently selected": picking a
    /// model in the Where sheet and never sending anything shouldn't put it in
    /// a history of what you use, and an unusable setup (dead key, host asleep)
    /// should drop out of that history rather than sit at the top of it.
    ///
    /// First token rather than completion: it proves the model answered, and it
    /// doesn't lose the record to a mid-stream cancel or a network drop. Wired
    /// at the app entry point, the same way `onActiveProviderChanged` keeps
    /// ProviderStore from depending on the attestation layer — this type has no
    /// business knowing what a recents store is.
    @ObservationIgnored
    var onFirstToken: ((Provider) -> Void)?

    /// The system APIs that keep a reply alive off screen. Tests set a fake.
    @ObservationIgnored var backgroundScheduler: any ReplyBackgroundScheduling = SystemReplyBackgroundScheduler.shared
    /// The current turn's background time; nil between turns.
    @ObservationIgnored private(set) var replyLease: ReplyBackgroundLease?

    /// Takes background time for a new turn (BackgroundReplyPolicy); a previous turn's lease ends here.
    @discardableResult
    func holdInBackground(onDevice: Bool) -> ReplyBackgroundLease {
        replyLease?.end()
        let lease = ReplyBackgroundLease(turnID: UUID(), onDevice: onDevice, scheduler: backgroundScheduler) {
            [weak self] in
            for step in BackgroundReplyPolicy.onExpiry {
                switch step {
                case .markBackgroundTimeExpired: self?.backgroundTimeExpired = true
                case .stopTurn: self?.stop()
                case .releaseSystemTask: break   // the lease's own step
                }
            }
        }
        replyLease = lease
        return lease
    }

    func release(_ lease: ReplyBackgroundLease) {
        lease.end()
        if replyLease === lease { replyLease = nil }
    }

    func stop() {
        isThinking = false
        SealedTails.shared.end()
        // Text the transport opened but had not shown yet stays; set before `cancelled`, which drops later snapshots.
        if let kept = turnGateLink?.flushForStop(), kept.utf8.count > output.utf8.count { output = kept }
        cancelled = true
        // Cancel the consumer, do not only flag it: a flag is read when the
        // next snapshot arrives, and during engine load, prefill or a stalled
        // decode none does — the stop button greyed and never left.
        streamConsumer?.cancel()
    }

    /// The task consuming the current turn's stream; nil between turns.
    @ObservationIgnored
    private var streamConsumer: Task<Int, any Error>?

    /// The running turn's link to its transport's publish gate; nil between turns.
    @ObservationIgnored private var turnGateLink: StreamGateLink?

    /// Waiters for `waitUntilStopped`. Resumed when `generate` clears
    /// `running` — `stop()` only sets `cancelled`; the defer ends the turn.
    @ObservationIgnored
    private var stoppedWaiters: [(UUID, CheckedContinuation<Void, Never>)] = []

    /// The chat the running turn writes into; nil between turns.
    @ObservationIgnored private(set) var runningThreadID: UUID?

    /// Stops `threadID`'s turn if it is the running one and returns once it has ended. Do not delete a chat's rows
    /// before this returns: the turn's own save would write into the deleted chat (ChatListDeletionTests).
    func stopTurn(in threadID: UUID, timeout: Duration = .seconds(5)) async {
        guard running, runningThreadID == threadID else { return }
        stop()
        await waitUntilStopped(timeout: timeout)
    }

    /// Awaitable: the current turn has left `running`. No 50ms spin.
    func waitUntilStopped(timeout: Duration) async {
        guard running else { return }
        let id = UUID()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            stoppedWaiters.append((id, cont))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resumeStopped(id: id)
            }
        }
    }

    private func resumeStopped(id: UUID? = nil) {
        if let id {
            guard let i = stoppedWaiters.firstIndex(where: { $0.0 == id }) else { return }
            stoppedWaiters.remove(at: i).1.resume()
        } else {
            let all = stoppedWaiters
            stoppedWaiters.removeAll()
            all.forEach { $0.1.resume() }
        }
    }

    /// The connection broke or went silent (StreamStallWatchdog) after words were shown: no failure of those words. The reply ends
    /// as one cut short, as when the connection closes; the error card cleared them all (2026-12-27). A sealed reply's too: each of
    /// its chunks was authenticated before it was shown. One that did not open is no network error, and keeps nothing.
    nonisolated static func keepsShownText(after error: Error, shown: String) -> Bool {
        guard !shown.isEmpty, let code = NetworkFailure.code(of: error) else { return false }
        return code != .cancelled
    }

    /// Any other failure after words were shown (an HTTP error on the request after a search, an error event in the stream): the card
    /// says what went wrong, and the words stay under it as a reply cut short (2026-12-27: they were cleared, and saved as failed with none).
    /// Never those of a sealed reply with a chunk that did not open. A Think Harder keeps the whole old reply instead.
    /// conformance/turnends.json `failureAfterText`.
    nonisolated static func keepsTextUnderCard(after error: Error, shown: String, thinkHarder: Bool) -> Bool {
        let cause = (error as? LLMError)?.underlyingError ?? error
        return !thinkHarder && (cause as? E2EEError) != .decryptionFailed
            && !shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The error card's line for a failure that isn't already an `LLMError`.
    nonisolated static func cardMessage(for error: Error, provider: Provider, answerStarted: Bool, earlierRequestLeft: Bool = false,
                                        onlineAtStart: Bool = false, online: Bool = true) -> String {
        if let failure = networkFailure(error, provider: provider, answerStarted: answerStarted, earlierRequestLeft: earlierRequestLeft,
                                        onlineAtStart: onlineAtStart, online: online) { return failure.message(provider: provider.name) }
        if let local = error as? LocalInferenceError, let line = local.errorDescription { return line }
        return NetworkFailure.other.message(provider: provider.name)
    }

    nonisolated static func networkFailure(_ error: Error, provider: Provider, answerStarted: Bool, earlierRequestLeft: Bool,
                                           onlineAtStart: Bool, online: Bool) -> NetworkFailure? {
        NetworkFailure.code(of: error).map {
            NetworkFailure($0, answerStarted: answerStarted, selfHosted: provider.isSelfHosted, earlierRequestLeft: earlierRequestLeft,
                           onlineAtStart: onlineAtStart, online: online)
        }
    }

    /// One `generate` call's outcome. `refused`: no request was built (a busy engine, nothing to ask, a bad address,
    /// images the model can't take, no model). Per call: never read it from shared state, a later call overwrites that.
    /// `busy`: another turn held the engine, so every engine field (cancelled, debug info, timings) is that turn's.
    struct TurnResult {
        let output: String
        let refused: Bool
        var error: LLMError? = nil
        var busy = false
        /// Requests the turn started (a tool round's follow-up is the second): only a refusal of the first sent nothing.
        var requests = 0
        /// The earlier messages the final request carried after every trim (maxMessages, an on-device eviction);
        /// empty when no request completed.
        var sentHistory: Set<UUID> = []
        /// The turn's `roundGate` stopped it after a request had left: its message. Never an error, never "sent nothing".
        var stoppedBetweenRounds: String? = nil
        /// The turn's `handOverGate` refused it: no request left. Always with `refused`.
        var withdrawn = false
        /// The error's card says nothing was sent: no connection was made, or the turn's first request could not be sealed.
        var saysNothingSent = false
        static let engineBusy = TurnResult(output: "", refused: true, busy: true)
    }

    /// This call's refusal, with its own error (if it set one).
    private var refusedNow: TurnResult { TurnResult(output: "", refused: true, error: lastError) }

    /// Streams a response from an OpenAI-compatible provider.
    ///
    /// Tool calls (e.g. BraveWebSearchTool) are executed by
    /// `GenerationEngine` mid-stream. `apiKey` comes from the caller — this
    /// type does not read the Keychain.
    @discardableResult
    func generate(
        provider: Provider,
        thread: Thread,
        systemPrompt: String,
        groundingAPIKey: String?,
        searchTurnedOff: Bool = false,
        apiKey: String,
        teeContext: TEEContext? = nil,
        effort: ReasoningEffort? = ReasoningEffort.chatDefault,
        withheld: Set<UUID> = []
    ) async -> String {
        await generateTurn(provider: provider, thread: thread, systemPrompt: systemPrompt,
                           groundingAPIKey: groundingAPIKey, searchTurnedOff: searchTurnedOff, apiKey: apiKey,
                           teeContext: teeContext, effort: effort, withheld: withheld).output
    }

    /// `generate`, with whether this call was refused before any request.
    func generateTurn(
        provider: Provider,
        thread: Thread,
        systemPrompt: String,
        groundingAPIKey: String?,
        searchTurnedOff: Bool = false,
        noTools: Bool = false,
        apiKey: String,
        teeContext: TEEContext? = nil,
        effort: ReasoningEffort? = ReasoningEffort.chatDefault,
        withheld: Set<UUID> = [],
        asking: UUID? = nil,
        turn: TurnContext? = nil
    ) async -> TurnResult {
        // Another turn holds the engine: this one sends nothing, and its caller must read that as refused.
        guard !running else { return .engineBusy }
        SealedTails.shared.end()
        turnToken += 1
        // A chat turn brings its own clock and verdict sink; a direct caller (Shortcuts, tests) keeps what it set.
        if let turn {
            turnOrigin = turn.origin
            gateEndedAt = turn.gateEndedAt
            onReplyVerified = turn.onReplyVerified
        }
        let superseding = turn?.superseding ?? ReplySupersession()
        let onFirstText = superseding.isActive ? turn?.onFirstText : nil

        running = true
        runningThreadID = thread.id
        cancelled = false
        backgroundTimeExpired = false
        lastTurnEnd = nil
        output = ""
        groundingSources = []
        searchQueries = []
        isExecutingTools = false
        awaitingTurn = nil
        chipProvider = Self.chipName(provider)
        modelText = nil
        chipRequest = nil
        // Only the PENDING capture resets. `offerByMessageID` deliberately
        // survives: those cards belong to turns that already happened.
        unconfiguredSearchQuery = nil
        unconfiguredSearchThreadID = nil
        scrollInterrupted = false
        lastError = nil
        lastErrorThreadID = nil
        lastRequestDebugInfo = nil
        interruptedThreadID = nil
        startTime = Date()
        turnIsOnDevice = false
        firstTokenTime = nil
        thinkingTime = nil
        // The chip must not outlive the generation that justified it: a cancel
        // or a throw leaves the last `onAwaitingModel(_, true)` unanswered.
        defer {
            running = false
            replyIsOver = false
            runningThreadID = nil
            awaitingTurn = nil
            resumeStopped()
        }

        // The view-model holds one from Send; a direct caller gets its own for this call.
        let ownLease = replyLease == nil ? holdInBackground(onDevice: provider.isLocal) : nil
        defer { if let ownLease { release(ownLease) } }

        // An empty reply row (the live one, or a turn that failed before any text) is never history. A withheld
        // (phone-only) question and its replies never are either.
        let allMessages = HeldSendStore.wireHistory(superseding.history(thread.sortedMessages), withheld: withheld).filter {
            !($0.role == .assistant && $0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        turnIsFirstMessage = allMessages.filter { $0.role == .user }.count == 1 && turn?.reask != true
        guard let lastMessage = allMessages.last, lastMessage.role == .user else { return refusedNow }
        // A turn asks the question it was started for, never whichever question happens to sort last.
        if let asking, lastMessage.id != asking { return refusedNow }

        guard let baseURL = provider.openAIBaseURL else {
            // A failed turn, never a reply: the card says why.
            lastError = LLMError(source: .provider(name: provider.name),
                                 userMessage: "this server address isn't valid: \(provider.endpoint)",
                                 httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                                 messageHistory: nil, responseBody: nil, underlyingError: nil)
            lastErrorThreadID = thread.id
            return refusedNow
        }
        // A SwiftData model must not be captured in an escaping closure, so the
        // id is lifted out here rather than reaching through `thread`.
        let capturedThreadID = thread.id
        // What this request may say about the person: decided here, beside the model it goes to (docs/DISCLOSURE.md).
        let disclosure = DisclosurePolicy(place: WhereLocality.of(provider), sealed: teeContext?.e2eePeer != nil)
        let tools = makeGroundingTools(
            provider: provider, groundingAPIKey: groundingAPIKey, searchTurnedOff: searchTurnedOff, noTools: noTools,
            threadID: capturedThreadID, today: disclosure.toolDay(Date())
        )

        // CANONICAL, not `provider.name` — see `LastRequestDebugInfo.providerName`.
        let capturedProviderName = provider.canonicalName
        let capturedModelID = provider.model
        let toolCallsBag = LockedBox<[ToolCallRecord]>([])
        let resultBag = LockedBox<RequestResult?>(nil)
        let requestsBag = LockedBox<Int>(0), sendsBag = LockedBox<Int>(0)
        let onlineAtStart = isNetworkSatisfied()
        var callbacks = makeStreamCallbacks(
            providerName: capturedProviderName,
            modelID: capturedModelID,
            threadID: capturedThreadID,
            toolCallsBag: toolCallsBag,
            resultBag: resultBag,
            requests: requestsBag,
            sends: sendsBag
        )
        let gateLink = StreamGateLink()
        callbacks.gateLink = gateLink
        callbacks.seal = turn?.seal
        let token = turnToken, clock = busyClock
        defer { if turnToken == token { busyWaiting = false } }
        let stoppedBag = LockedBox<String?>(nil)
        if let roundGate = turn?.roundGate {
            callbacks.stopsBeforeNextRound = {
                guard let why = await roundGate() else { return false }
                stoppedBag.value = why
                return true
            }
        }
        if let placeStands = turn?.placeStands { callbacks.placeStands = { await placeStands() } }
        if let retryGate = turn?.retryGate {
            let placeLeft = turn?.placeLeft
            callbacks.busy = BusyTurn(clock: clock, waiting: { [weak self] on in
                Task { @MainActor in if self?.turnToken == token, self?.running == true { self?.busyWaiting = on } }
            }, left: { await placeLeft?() ?? false }, stops: {
                guard let why = await retryGate() else { return false }
                stoppedBag.value = why
                return true
            })
        }
        let withdrawnBag = LockedBox<String?>(nil)
        if let handOverGate = turn?.handOverGate {
            callbacks.stopsBeforeFirstRequest = {
                guard let why = await handOverGate() else { return false }
                withdrawnBag.value = why
                return true
            }
        }
        turnGateLink = gateLink
        defer { if turnGateLink === gateLink { turnGateLink = nil } }

        // No tool-use stanza is appended to the persona. It was added on the theory that
        // small models read a persona like "if you don't know, say so" as license to ask
        // for clarification instead of searching — but the A/B in `ProviderSweepTests`
        // (5 trials each, easy and terse prompts) measured a 5/5 tool-call rate with no
        // system prompt, with the persona, and with persona+guidance alike. The real bugs
        // were elsewhere: the `@Generable` $ref schema and the dropped `reasoning` key.
        let resolvedPrompt = Self.resolvePromptTemplates(systemPrompt, disclosure: disclosure)
        // `effective…` rather than the stored fields: the one-message cap and the
        // omitted system prompt are HARD constraints of the endpoint (Brave 422s
        // otherwise), so a provider whose stored config predates them — or was
        // edited — must not be able to send a shape the API will reject.
        let timeNotes = Self.wantsTimeNotes(systemPrompt: systemPrompt,
                                            omitSystemPrompt: provider.effectiveOmitSystemPrompt)
        // Images go only to a model that takes them: the message being sent is refused (never sent
        // without its images), earlier ones become a line (IMAGES.md §4).
        turnIsOnDevice = provider.isLocal
        let promptImages = ImageAttachment.images(of: lastMessage).map(WireImage.init)
        let transcript = Self.buildTranscript(
            from: allMessages, systemPrompt: resolvedPrompt,
            maxMessages: provider.effectiveMaxMessages,
            omitSystemPrompt: provider.effectiveOmitSystemPrompt,
            timeNotes: timeNotes,
            seesImages: provider.modelSeesImages,
            maxImages: Self.requestImageBudget(localModelID: provider.localModelID), disclosure: disclosure,
            promptImages: promptImages,
            images: { ImageAttachment.images(of: $0).map(WireImage.init) }
        )
        // The memory check covers every image the request carries, earlier ones too (§4b).
        let requestImages = promptImages.count + transcript.messages.reduce(0) { $0 + $1.images.count }
        let onDeviceMax = provider.isLocal ? PhoneImageMemory.maxImages(modelID: provider.model) : nil
        let modelName = WhereProviderPresentation.chipLabel(for: provider).lowercased()
        let memoryLine = provider.isLocal && requestImages > 0
            ? PhoneImageMemory.turn(modelID: provider.model).text(model: modelName)
            : nil
        if let refusal = Self.imageRefusal(count: promptImages.count, seesImages: provider.modelSeesImages,
                                           onDeviceMax: onDeviceMax, memoryLine: memoryLine, model: modelName) {
            lastError = LLMError(
                source: .provider(name: provider.name),
                userMessage: refusal,
                httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: nil
            )
            lastErrorThreadID = capturedThreadID
            return refusedNow
        }
        // A mark the OS kill leaves behind; the next launch remembers this model can't do images here (§4b).
        let marksImageTurn = provider.isLocal && requestImages > 0
        if marksImageTurn { PhoneImageMemory.KillStore.shared.began(provider.model) }
        defer { if marksImageTurn { PhoneImageMemory.KillStore.shared.ended() } }
        imagesLeftOut = (transcript.imagesLeftOutForModel, transcript.imagesLeftOutForSize)
        let priorMessages = transcript.messages
        // The one place local and remote diverge. Both conform to
        // `LanguageModel`, both run the same `GenerationEngine` underneath, so
        // everything past this line — the session, the tool loop, the streaming,
        // the UI — is identical. Tests replace the whole construction.
        guard let model = resolveLanguageModel(
            provider: provider, apiKey: apiKey, priorMessages: priorMessages,
            teeContext: teeContext, callbacks: callbacks, threadID: capturedThreadID, effort: effort,
            promptImages: promptImages
        ) else { return refusedNow }

        seedDebugInfo(
            providerName: capturedProviderName,
            modelID: capturedModelID,
            url: baseURL,
            threadID: capturedThreadID,
            expectingE2EE: teeContext?.e2eePeer != nil
        )

        let session = LanguageModelSession(model: model, tools: tools)
        // Think Harder asks again now; its question is restamped only when the new reply lands.
        let askedAt = superseding.isActive ? Date() : lastMessage.timestamp
        let timeNote = timeNotes ? disclosure.sentAt(askedAt) : ""
        // The MODEL's stream, not `session.streamResponse`: AnyLanguageModel 0.8 relays that one
        // through a Task it never cancels, so a stop left the request running (Android 3917.7).
        let stream = model.streamResponse(within: session, to: Prompt(lastMessage.content + timeNote),
                                          generating: String.self, includeSchemaInPrompt: false,
                                          options: GenerationOptions())
        // Consumed on a task `stop()` can cancel — see `stop()`. Cancelling it
        // tears the stream down, which cancels the transport's turn.
        let consumer = Task { @MainActor [weak self] in
            var snapshotCount = 0
            var swapped = false
            for try await snapshot in stream {
                guard let self, !self.cancelled else { break }
                self.replyLease?.tick()
                if self.firstTokenTime == nil {
                    self.firstTokenTime = Date()
                    // `provider` is the one this generation actually ran on,
                    // which is not necessarily the store's current provider by
                    // the time the stream ends — the user can switch mid-answer.
                    self.onFirstToken?(provider)
                }
                snapshotCount += 1
                // ONLY write when the text actually changed. A same-value
                // write to @Observable state still notifies every observer,
                // and reasoning models yield a snapshot per REASONING chunk
                // with `content` still empty — ~50 no-op writes/second, each
                // one a full SwiftUI transaction that re-resolves every
                // realized table's anchor overlays in a long thread. On
                // device that flood WAS the thinking-phase freeze
                // (hang-reporter, 2026-08-07: 92 samples inside per-frame
                // beginTransaction doing anchor/TextKit work with no visible
                // text moving).
                if self.output != snapshot.content { self.output = snapshot.content }
                if self.thinkingTime == nil,
                   let thought = ThinkingClock.stamp(nil, output: snapshot.content, elapsed: self.elapsedTime) {
                    self.thinkingTime = thought
                }
                if let onFirstText, !swapped, !snapshot.content.isEmpty {
                    swapped = true
                    onFirstText()
                }
            }
            return snapshotCount
        }
        streamConsumer = consumer
        defer { streamConsumer = nil }
        var snapshotCount = 0, stoppedInTransport = false, saysNothingSent = false
        let thinkHarder = superseding.isActive
        /// The text the failed turn's row keeps, what had arrived but was not drawn yet included.
        func keepOrClear(after error: Error) {
            guard Self.keepsTextUnderCard(after: error, shown: output, thinkHarder: thinkHarder) else { output = ""; return }
            if let kept = turnGateLink?.flushForStop(), kept.utf8.count > output.utf8.count { output = kept }
        }
        do {
            snapshotCount = try await withTaskCancellationHandler {
                try await consumer.value
            } onCancel: {
                consumer.cancel()
            }
        } catch is CancellationError {
            // A cancelled turn is an INTERRUPTION, not a failure. Two sources:
            // the user tapped stop (`cancelled` is already true), or the turn
            // was cancelled from BELOW — the on-device transport abandons a
            // decode when the app leaves the foreground, because iOS revokes
            // GPU access. Only the second is worth resuming: record the thread
            // so the view can re-ask when the app returns.
            if !cancelled {
                interruptedThreadID = thread.id
                interruptedModelID = provider.localModelID
            }
            cancelled = true
        } catch is SendStopped {
            // `stoppedBag` holds the gate's words: the caller's card. The text so far stays, cut short.
            stoppedInTransport = true
        } catch where Self.keepsShownText(after: error, shown: output) {
            if let kept = turnGateLink?.flushForStop(), kept.utf8.count > output.utf8.count { output = kept }
            logger.warning("The connection ended after \(self.output.count, privacy: .public) chars: \(error)")
            stoppedInTransport = true
        } catch let llmError as LLMError {
            // The engine's single error channel: everything it can diagnose
            // arrives here as a fully-populated LLMError.
            logger.error("Stream error: \(llmError.userMessage)")
            saysNothingSent = llmError.underlyingError as? E2EEError == .encryptionFailed && sendsBag.value == 0
            lastError = llmError
            lastErrorThreadID = thread.id
            keepOrClear(after: llmError)
        } catch {
            logger.error("Stream error: \(error)")
            // A search round, a try after "busy": an earlier request of the turn left.
            let started = !output.isEmpty || gateLink.hasReceivedText, left = max(requestsBag.value, sendsBag.value) > 1, online = isNetworkSatisfied()
            saysNothingSent = Self.networkFailure(error, provider: provider, answerStarted: started, earlierRequestLeft: left,
                                                  onlineAtStart: onlineAtStart, online: online)?.sentNothing == true
            lastError = LLMError(
                source: .provider(name: provider.name),
                userMessage: Self.cardMessage(for: error, provider: provider, answerStarted: started, earlierRequestLeft: left,
                                              onlineAtStart: onlineAtStart, online: online),
                httpStatus: nil,
                url: baseURL,
                requestHeaders: nil,
                requestBodyJSON: nil,
                messageHistory: nil,
                responseBody: nil,
                underlyingError: error
            )
            lastErrorThreadID = thread.id
            keepOrClear(after: error)
        }
        lastTurnEnd = stoppedInTransport ? .endedWithoutDone : resultBag.value?.finish
        finishGeneration(
            provider: provider, baseURL: baseURL, threadID: capturedThreadID,
            toolCallsBag: toolCallsBag, resultBag: resultBag
        )

        logger.debug("Done — \(snapshotCount, privacy: .public) snapshots, output \(self.output.count, privacy: .public) chars")
        // The engine's rounds and the transport's own requests (an effort-refusal resend is a second one).
        // Unknown is none: never read a transport that reports nothing as having sent everything.
        if let why = withdrawnBag.value {
            // No request left: the card is the gate's refusal, and the caller takes this gate's marks back.
            lastError = LLMError(source: .provider(name: provider.name), userMessage: why, httpStatus: nil,
                                 url: baseURL, requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil,
                                 responseBody: nil, underlyingError: E2EEError.encryptionFailed)
            lastErrorThreadID = thread.id
            output = ""
            return TurnResult(output: "", refused: true, error: lastError, withdrawn: true)
        }
        let kept = resultBag.value?.historyKept ?? 0
        return TurnResult(output: output, refused: false, error: lastError,
                          requests: max(requestsBag.value, sendsBag.value),
                          sentHistory: Set(transcript.priorIDs.suffix(kept)),
                          stoppedBetweenRounds: stoppedBag.value, saysNothingSent: saysNothingSent)
    }
}
