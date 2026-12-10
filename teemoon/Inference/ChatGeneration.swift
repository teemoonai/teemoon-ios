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
    var interruptedThreadID: UUID? = nil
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

    /// The request in flight with no response headers yet, or nil.
    var providerWait: ProviderWait?

    /// Think Harder's old reply while the new one has no text. Set and cleared by
    /// `ChatViewModel`; `generate` only leaves it out of the request and notes the swap.
    var superseding = ReplySupersession()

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
        Provider, String, [WireMessage], TEEContext?, StreamCallbacks
    ) -> any LanguageModel)?

    /// The question that was waiting on web search when the user tapped
    /// "set it up" — chosen-path frame 6, "re-run the pending question on
    /// success".
    ///
    /// Not polish. Without it, finishing setup strands the user in the ONE
    /// thread that cannot use what they just configured: the refusal from
    /// before the key existed is still in the history, and the model copies it
    /// instead of calling the tool. Measured on device — a fresh thread with
    /// the same key searches fine, the poisoned one never does.
    ///
    /// `ChatViewModel.retry(from:)` is the right instrument because it DELETES
    /// everything after the user's message, so the refusal goes with it. Re-
    /// asking without deleting would just poison the new turn too.
    struct PendingSearchRetry: Equatable {
        let threadID: UUID
        let userMessageID: UUID
    }
    var pendingSearchRetry: PendingSearchRetry?

    /// Threads where the offer was declined. Suppresses the card AND stops
    /// attaching the keyless tool at all — see `makeGroundingTools`.
    var declinedOfferThreadIDs: Set<UUID> = []

    var scrollInterrupted: Bool = false
    var scrollToBottomToken: Int = 0

    var elapsedTime: TimeInterval? {
        if let startTime { return Date().timeIntervalSince(startTime) }
        return nil
    }

    var startTime: Date?
    /// This turn runs on the phone, so an engine load can stand in for "thinking".
    var turnIsOnDevice = false

    /// The chip's engine-load line for this turn, or nil (EngineLoadLine). Counted from `startTime`.
    func engineLoadLine(at now: Date) -> String? {
        guard turnIsOnDevice else { return nil }
        return EngineLoadObserver.shared.line(sentAt: startTime, now: now)
    }
    /// The tap, and the moment the attestation gate let the send through.
    /// `startTime` is later: it opens when the request is built.
    var turnOrigin: Date?
    var turnIsFirstMessage = false
    /// Set by a retry or Think Harder for its one turn: the prompt was just sent, so a 0% is a miss.
    var turnIsReask = false
    var gateEndedAt: Date?
    /// prepareTurn is holding this turn's send. Set only for a provider whose gate waits (`.attestation`).
    var waitingForVerification = false

    /// The reply placeholder's phase at `now`.
    func pendingReplyPhase(at now: Date) -> PendingReplyPhase {
        PendingReplyPhase.of(gateWaiting: waitingForVerification, loadLine: engineLoadLine(at: now),
                             thinkingHarder: superseding.isActive)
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
        cancelled = true
        // Cancel the consumer, do not only flag it: a flag is read when the
        // next snapshot arrives, and during engine load, prefill or a stalled
        // decode none does — the stop button greyed and never left.
        streamConsumer?.cancel()
    }

    /// The task consuming the current turn's stream; nil between turns.
    @ObservationIgnored
    private var streamConsumer: Task<Int, any Error>?

    /// Waiters for `waitUntilStopped`. Resumed when `generate` clears
    /// `running` — `stop()` only sets `cancelled`; the defer ends the turn.
    @ObservationIgnored
    private var stoppedWaiters: [(UUID, CheckedContinuation<Void, Never>)] = []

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

    /// The error card's line for a failure that isn't already an `LLMError`.
    nonisolated static func cardMessage(for error: Error, provider: Provider, answerStarted: Bool) -> String {
        if let urlError = error as? URLError {
            return NetworkFailure(urlError.code, answerStarted: answerStarted, selfHosted: provider.isSelfHosted)
                .message(provider: provider.name)
        }
        if let local = error as? LocalInferenceError, let line = local.errorDescription { return line }
        return NetworkFailure.other.message(provider: provider.name)
    }

    /// Streams a response from an OpenAI-compatible provider.
    ///
    /// Tool calls (e.g. BraveWebSearchTool) are executed by
    /// `GenerationEngine` mid-stream. `apiKey` comes from the caller — this
    /// type does not read the Keychain.
    func generate(
        provider: Provider,
        thread: Thread,
        systemPrompt: String,
        groundingAPIKey: String?,
        searchTurnedOff: Bool = false,
        apiKey: String,
        teeContext: TEEContext? = nil,
        effort: ReasoningEffort? = ReasoningEffort.chatDefault
    ) async -> String {
        guard !running else { return "" }
        turnToken += 1

        running = true
        cancelled = false
        backgroundTimeExpired = false
        lastTurnEnd = nil
        output = ""
        groundingSources = []
        searchQueries = []
        isExecutingTools = false
        awaitingTurn = nil
        providerWait = nil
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
            awaitingTurn = nil
            providerWait = nil
            resumeStopped()
        }

        // The view-model holds one from Send; a direct caller gets its own for this call.
        let ownLease = replyLease == nil ? holdInBackground(onDevice: provider.isLocal) : nil
        defer { if let ownLease { release(ownLease) } }

        // An empty reply row (the live one, or a turn that failed before any text) is never history.
        let allMessages = superseding.history(thread.sortedMessages).filter {
            !($0.role == .assistant && $0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        turnIsFirstMessage = allMessages.filter { $0.role == .user }.count == 1 && !turnIsReask
        turnIsReask = false
        guard let lastMessage = allMessages.last, lastMessage.role == .user else { return "" }

        guard let baseURL = provider.openAIBaseURL else {
            // A failed turn, never a reply: the card says why.
            lastError = LLMError(source: .provider(name: provider.name),
                                 userMessage: "this server address isn't valid: \(provider.endpoint)",
                                 httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                                 messageHistory: nil, responseBody: nil, underlyingError: nil)
            lastErrorThreadID = thread.id
            return ""
        }
        // A SwiftData model must not be captured in an escaping closure, so the
        // id is lifted out here rather than reaching through `thread`.
        let capturedThreadID = thread.id
        // What this request may say about the person: decided here, beside the model it goes to (docs/DISCLOSURE.md).
        let disclosure = DisclosurePolicy(place: WhereLocality.of(provider), sealed: teeContext?.e2eePeer != nil)
        let tools = makeGroundingTools(
            provider: provider, groundingAPIKey: groundingAPIKey, searchTurnedOff: searchTurnedOff,
            threadID: capturedThreadID, today: disclosure.toolDay(Date())
        )

        // CANONICAL, not `provider.name` — see `LastRequestDebugInfo.providerName`.
        let capturedProviderName = provider.canonicalName
        let capturedModelID = provider.model
        let toolCallsBag = LockedBox<[ToolCallRecord]>([])
        let resultBag = LockedBox<RequestResult?>(nil)
        let callbacks = makeStreamCallbacks(
            providerName: capturedProviderName,
            modelID: capturedModelID,
            threadID: capturedThreadID,
            toolCallsBag: toolCallsBag,
            resultBag: resultBag
        )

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
            return ""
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
        ) else { return "" }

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
                if self.superseding.isActive, !self.superseding.swapped, !snapshot.content.isEmpty {
                    self.superseding.noteText(snapshot.content)
                }
            }
            return snapshotCount
        }
        streamConsumer = consumer
        defer { streamConsumer = nil }
        var snapshotCount = 0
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
            if !cancelled { interruptedThreadID = thread.id }
            cancelled = true
        } catch let llmError as LLMError {
            // The engine's single error channel: everything it can diagnose
            // arrives here as a fully-populated LLMError.
            logger.error("Stream error: \(llmError.userMessage)")
            lastError = llmError
            lastErrorThreadID = thread.id
            output = ""
        } catch {
            logger.error("Stream error: \(error)")
            lastError = LLMError(
                source: .provider(name: provider.name),
                userMessage: Self.cardMessage(for: error, provider: provider, answerStarted: !output.isEmpty),
                httpStatus: nil,
                url: baseURL,
                requestHeaders: nil,
                requestBodyJSON: nil,
                messageHistory: nil,
                responseBody: nil,
                underlyingError: error
            )
            lastErrorThreadID = thread.id
            output = ""
        }
        lastTurnEnd = resultBag.value?.finish
        finishGeneration(
            provider: provider, baseURL: baseURL, threadID: capturedThreadID,
            toolCallsBag: toolCallsBag, resultBag: resultBag
        )

        logger.debug("Done — \(snapshotCount, privacy: .public) snapshots, output \(self.output.count, privacy: .public) chars")
        return output
    }
}
