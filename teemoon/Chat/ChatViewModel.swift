//
//  ChatViewModel.swift
//  teemoon

import Foundation
import Observation
import UniformTypeIdentifiers
import SwiftData
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "chat")

@Observable
@MainActor
final class ChatViewModel {
    var prompt = ""
    /// Counts questions the gate handed back to the composer, so the field can show each from its start.
    private(set) var questionsReturned = 0
    /// The chat of the newest turn this view model started (one engine): its pending chip. Per-turn values are `turns`'.
    var generatingThreadID: UUID?
    /// Where is up, on whichever surface the layout routes it to. Here and not in ChatView: a fold or unfold rebuilds
    /// the chat, and where must move to the other surface open, as the draft does.
    var whereOpen = false
    /// The sidebar the where inspector folded to keep the chat at its floor; it comes back when where closes.
    var whereFoldedSidebar = false
    /// The trust view is up in the trailing inspector (regular width only); where and trust swap that one column.
    var trustInInspector = false
    /// The app is on screen. Written by the view's scene-phase change; a task that outlived its tap reads it here,
    /// never from the view's own environment (a captured view holds the phase of the tap).
    @ObservationIgnored private(set) var inFront = true
    func scenePhaseChanged(active: Bool) { inFront = active }

    /// Soft tap. Wired by the view — this type must not import Haptics.
    @ObservationIgnored
    var onPlayHaptic: (() -> Void)?
    /// Told each live turn's ending (ReadyNotice). Tests set their own.
    @ObservationIgnored var readyNotices = ReadyNoticeCenter.shared

    var isPromptEmpty: Bool {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Images to send (IMAGES.md §4)

    static let cloudImagesPerSend = 10
    /// The on-device model keeps 4 until the phone probe sets its number per phone (IMAGES.md §4b).
    /// A phone model takes what was measured for it (PhoneImageMemory.maxImages); a server model the cloud cap.
    static func imagesPerSend(localModelID: String?) -> Int {
        localModelID.map(PhoneImageMemory.maxImages(modelID:)) ?? cloudImagesPerSend
    }
    static func tooManyImagesMessage(limit: Int) -> String { "up to \(limit) images per message" }
    static let unreadableImageMessage = "this image couldn't be read"

    /// Picked or taken, already re-encoded by ImageIntake; stored with the message when it is sent.
    var pendingImages: [ImageIntake.Image] = []
    /// A one-line note for the composer after an add (too many, or one couldn't be read).
    var imageNote: String?
    /// What the still-checking ask held back in one chat: "send anyway" there answers it, never the composer's newer
    /// draft.
    private struct GatedTurn {
        var question: Message?
        var effort: ReasoningEffort
        /// A turn's own flag is its argument, never a shared field: another chat's turn would overwrite it mid-prepare.
        var startedAttestable: Bool
        var supersession: ReplySupersession
        var reask: Bool
        /// What was still pending when the settle timeout asked.
        var askKind: ConfidentialSession.PendingKind
        /// "send anyway" answered it and its turn is on the way: never asked or started again.
        var confirmed = false
    }

    /// One chat's turn. Every value a turn sets lives here, keyed by its chat: never add a per-turn field to this type
    /// or to ChatGeneration outside it, or one chat's turn reads or overwrites another's.
    private struct TurnState {
        /// The question this chat's newest turn asked: the error card retries only it.
        var question: Message?
        /// The turn the still-checking ask holds back here; nil once answered.
        var gated: GatedTurn?
        /// The ask's alert is due for this chat; only the open chat's is raised.
        var askRaised = false
        /// Think Harder's old reply while the new one has no text: this chat's transcript draws it.
        var supersession = ReplySupersession()
        /// The turn that set `supersession`: an older turn's end must not clear a newer one's.
        var supersessionTurn = 0
        /// The level a running Think Harder's request carries, for developer mode's chip.
        var thinkHarderLevel: String?
        /// A released held question's phone model, until its turn ends ("gemma is ready — sending").
        var releasingModelID: String?
        /// The failed turn's card.
        var lastError: LLMError?
        /// The place and key the newest turn was asked of: only while the turn runs or its card stands. It holds a key.
        var askedOf: SendTap.Place?
    }
    private var turns: [UUID: TurnState] = [:]
    /// The chat on screen, once ChatView has said (`chatOpened`). An ask lives only there.
    private var openChat: (id: UUID?, known: Bool) = (nil, false)
    /// Something is presented over the chat (any sheet, cover, popover or alert; ChatView injects the probe): the ask's
    /// alert could never present, so an ask arriving then is declined. Tests inject.
    @ObservationIgnored var askCovered: @MainActor () -> Bool = { false }
    /// The gate's save. Tests inject a failing one.
    @ObservationIgnored var saveGate: @MainActor (ModelContext) throws -> Void = { try $0.save() }
    /// Chats a delete was tapped for (`chatDeleted`): a turn still checking for one never sends.
    /// Starts from the deletes a kill cut off (PendingChatDeletes): those chats are hidden and release nothing before
    /// launch finishes them.
    private var deletedChats: Set<UUID> = PendingChatDeletes.ids()
    /// Once per launch (`dropOrphanedHolds`).
    private var orphansChecked = false
    /// The chats that have turn state. Tests read it.
    var turnChatIDs: Set<UUID> { Set(turns.keys) }
    /// The chat keeps an ask's held-back turn. Tests read it.
    func keepsAsk(in threadID: UUID) -> Bool { turns[threadID]?.gated != nil }

    /// Whether `threadID`'s still-checking ask is due on screen. A view asks only for the open chat.
    func askRaised(in threadID: UUID?) -> Bool { threadID.flatMap { turns[$0]?.askRaised } ?? false }
    /// Every chat whose ask is due, with its kind. Tests read it; a view asks `askRaised(in:)` for its own chat.
    var raisedAsks: [UUID: ConfidentialSession.PendingKind] {
        turns.compactMapValues { $0.askRaised ? $0.gated?.askKind : nil }
    }
    /// The send question that is up (`shown`: the alert, raised by a tap or by a held turn) once the check has ended GREEN (the maintainer, 2026-12-24):
    /// it asks about something that is no longer so. True: it goes down, as if "wait" had been tapped. The message is in the composer (a retry's stays
    /// in its chat), nothing is sent, and the next tap on send meets the gate as it is now. Any other end keeps it up, in that end's words (`e2eeAsk`).
    func settleAsk(shown: Bool, session: ConfidentialSession, thread: Thread?, modelContext: ModelContext) -> Bool {
        guard shown || askRaised(in: thread?.id), session.checkedClean else { return false }
        clearPendingRetry()
        declineAsk(in: thread, toComposer: true, modelContext: modelContext)
        return true
    }
    /// The alert went down: it is raised again only when the chat opens again with the turn still held back.
    func askDismissed(in threadID: UUID?) {
        guard let threadID else { return }
        turns[threadID]?.askRaised = false
    }
    /// A chat opened: every other chat's ask is declined (an ask lives only in the open chat). This chat's asks again
    /// with the kind pending NOW, or is declined with nothing pending. Another chat's kept retry goes.
    func chatOpened(_ thread: Thread?, session: ConfidentialSession, modelContext: ModelContext) {
        openChat = (thread?.id, true)
        if session.openChat != thread?.id {
            session.openChat = thread?.id
            SealedTails.shared.end()
        }
        declineAsks(outside: thread?.id, modelContext: modelContext)
        if let retry = pendingRetry, retry.question.thread?.id != thread?.id { pendingRetry = nil }
        guard let thread, heldBackTurn(in: thread) != nil, let gated = turns[thread.id]?.gated, !gated.confirmed
        else { return }
        // Still up, its checks ended without confirming the hardware: it stays (`settleAsk`). The view may only have been made anew.
        let staysUp = askRaised(in: thread.id) && session.sendPolicy != .allow
        guard session.pendingKind != nil || staysUp, !askCovered() else {
            declineAsk(in: thread, toComposer: false, modelContext: modelContext)
            return
        }
        if let kind = session.pendingKind { turns[thread.id]?.gated?.askKind = kind }
        turns[thread.id]?.askRaised = true
    }
    /// Before a chat is let go for deletion: its ask and turn state go, and nothing comes back to the composer. A turn on
    /// the engine stays; it ends itself on the deleted chat.
    func chatDeleted(_ threadID: UUID) {
        deletedChats.insert(threadID)
        if pendingRetry?.question.thread?.id == threadID { pendingRetry = nil }
        let state = replies.state(in: threadID)
        guard !state.isLive || state == .awaitingConfirm && turns[threadID]?.gated?.confirmed != true else { return }
        forgetChat(threadID)
    }
    /// A delete whose store write failed put the chat back: it may send again.
    func chatRestored(_ threadID: UUID) { deletedChats.remove(threadID) }
    private func forgetChat(_ threadID: UUID) {
        replies.forget(threadID)
        turns[threadID] = nil
        heldRevision += 1
    }
    /// Never written as a fetch of every chat: a failed fetch must still decline (it fails closed, to an unsent row).
    private func declineAsks(outside openID: UUID?, modelContext: ModelContext) {
        for id in Array(turns.keys) where id != openID
            && replies.state(in: id) == .awaitingConfirm && turns[id]?.gated?.confirmed != true {
            if let thread = turns[id]?.gated?.question.flatMap({ Self.liveThread(of: $0) }) {
                declineAsk(in: thread, toComposer: false, modelContext: modelContext)
            } else {
                forgetChat(id)
            }
        }
        // A deleted chat's idle turn state goes.
        guard let threads = try? modelContext.fetch(FetchDescriptor<Thread>()) else { return }
        let present = Set(threads.map(\.id))
        for id in Array(turns.keys) where !present.contains(id) && !replies.state(in: id).isLive { forgetChat(id) }
    }
    /// The question's chat, unless it or the chat was deleted.
    private static func liveThread(of question: Message) -> Thread? {
        guard !isGone(question), let thread = question.thread, !isGone(thread) else { return nil }
        return thread
    }
    private static func isGone(_ model: some PersistentModel) -> Bool { model.modelContext == nil || model.isDeleted }
    /// Deleted, or a delete was tapped for it and has not landed yet.
    private func isGone(_ thread: Thread) -> Bool { Self.isGone(thread) || deletedChats.contains(thread.id) }
    /// This chat's Think Harder supersession (the old reply, dimmed then swapped out).
    func supersession(in threadID: UUID?) -> ReplySupersession {
        threadID.flatMap { turns[$0]?.supersession } ?? ReplySupersession()
    }
    func thinkHarderLevel(in threadID: UUID?) -> String? { threadID.flatMap { turns[$0]?.thinkHarderLevel } }
    /// A Think Harder's level for its chat's chip (nil: the pick). Called by the turn that sets it.
    func noteThinkHarderLevel(_ level: String?, in threadID: UUID) {
        turns[threadID, default: TurnState()].thinkHarderLevel = level
    }
    /// The chat's failed turn, for its error card.
    func lastError(in threadID: UUID?) -> LLMError? { threadID.flatMap { turns[$0]?.lastError } }
    /// The chat's card is about the place and key that would be asked now. After another pick or a new key it asks for no key: it has the retry.
    func cardPlaceStands(in threadID: UUID, providers: ProviderStore) -> Bool {
        guard lastError(in: threadID) != nil, let asked = turns[threadID]?.askedOf else { return true }
        return asked.same(as: SendTap.Place(providers), ignoringKey: false)
    }
    /// The chat has a turn under way, a held-back one included: no retry is drawn there, and a tap on one is refused.
    func turnUnderWay(in threadID: UUID) -> Bool {
        _ = heldRevision   // a held-back turn ends without `generatingThreadID` changing
        return generatingThreadID == threadID || replies.state(in: threadID).isLive
    }
    /// A send tapped while the last reply, over on screen, still waits for its stream's end: a few seconds at most
    /// (`ChatGeneration.replyIsOver`), and then until its row is saved.
    func replyEnds(_ llm: ChatGeneration) async {
        await llm.waitUntilStopped(timeout: .seconds(StreamStallWatchdog.Limits.chat.afterFinish + 3))
        for _ in 0..<80 where generatingThreadID != nil { try? await Task.sleep(for: .milliseconds(25)) }
    }
    /// A tap on a drawn retry, or its read again after a wait: false once the chat has a turn under way, so two taps send once, and
    /// false with another chat open: a key card's check can end after the chat was left, and `retry` would pull the reader back.
    func retryTapStands(_ question: Message, open: Thread?) -> Bool {
        guard let chat = question.thread else { return true }
        return chat.id == open?.id && !turnUnderWay(in: chat.id)
    }
    /// The chat's released held question is being sent.
    func isReleasing(in threadID: UUID) -> Bool { turns[threadID]?.releasingModelID != nil }

    /// Only the chat's live turn sets its card: a retired turn's late refusal must not.
    private func failTurn(_ error: LLMError, g: ReplyGeneration, in threadID: UUID) {
        guard replies.live(in: threadID) == g else { return }
        showCard(error, in: threadID)
    }
    func showCard(_ error: LLMError, in threadID: UUID) { turns[threadID, default: TurnState()].lastError = error }
    /// The card goes, and with it the key it was about.
    private func clearCard(in threadID: UUID) {
        turns[threadID]?.lastError = nil
        turns[threadID]?.askedOf = nil
    }
    /// The chat still knows the place and key its turn was asked of. Tests read it.
    func keepsAskedPlace(in threadID: UUID) -> Bool { turns[threadID]?.askedOf != nil }
    /// Every reply's lifecycle; the only writer of Message.statusRaw.
    let replies = ReplyTurns()
    init() { replies.showsCard = { [weak self] in self?.lastError(in: $0) != nil } }
    /// The latest turn this view model started. An older turn's task ending must not end the newer one.
    private var latestTurn = 0
    /// Chats a title was asked for since launch: one request each, never retried (docs/CHAT_TITLES.md).
    private static var titlesTried: Set<UUID> = []
    /// Chats whose title fell due while the send was not clear: asked at the next clear complete reply, never before.
    private static var titlesOwed: Set<UUID> = []

    /// Background time for the title request: it runs after the reply's lease ended, so in the background iOS
    /// suspended it mid-request (the maintainer 2026-12-08: -1005 after 284 s). Tests count the calls.
    @ObservationIgnored var titleBackgroundTime: (String) -> () -> Void = { name in
        let token = BackgroundWork.begin(name) {}
        return { BackgroundWork.end(token) }
    }
    /// A title lost on the way, asked once more when the app is active again; one per chat per launch.
    @ObservationIgnored private var pendingTitleRetry: (() -> Void)?
    private static var titlesRetried: Set<UUID> = []

    /// The app is active again: a title lost on the way goes once more, through every guard again.
    func appBecameActive() {
        guard let retry = pendingTitleRetry else { return }
        pendingTitleRetry = nil
        retry()
    }
    /// The title request's transport; nil takes the turn's own path. Tests inject a fake.
    @ObservationIgnored var makeTitleTransport: ChatTitleRequest.MakeTransport?
    /// The title request in flight, if any; tests await it.
    @ObservationIgnored private(set) var titleTask: Task<Void, Never>?

    /// The active provider's images-per-message; the host keeps it current.
    var imageLimit = ChatViewModel.cloudImagesPerSend
    /// More images than the limit (a returned question, or a switch to a lower limit): every one is kept, send is
    /// refused and the composer shows `overLimitNote` until enough are removed.
    var imagesOverLimit: Bool { pendingImages.count > imageLimit }
    var overLimitNote: String? { imagesOverLimit ? Self.tooManyImagesMessage(limit: imageLimit) : nil }

    /// Nothing to send: no text and no image.
    var hasNothingToSend: Bool { isPromptEmpty && pendingImages.isEmpty }

    /// Photos picked, pasted or taken whose decode has not finished; the composer shows a placeholder for each.
    private(set) var imagesLoading = 0
    /// A share's photos are in the strip on the first frame; do not animate them in (Android's 81 dp climb).
    private(set) var animatesImageArrival = true
    var canSend: Bool {
        ComposerImages.canSend(prompt: prompt, picked: pendingImages.count, pending: imagesLoading, limit: imageLimit)
    }

    /// A load's results, handed back on the main queue.
    typealias ImageLoad = (@escaping ([Result<ImageIntake.Image, ImageIntake.Failure>]) -> Void) -> Void

    /// Counts `count` photos as loading before `load` starts; send waits until it calls back.
    func loadImages(count: Int, limit: Int, _ load: ImageLoad) {
        let tiles = ComposerImages.loadingTiles(requested: count, limit: limit, ready: pendingImages.count,
                                                loading: imagesLoading)
        imagesLoading += tiles
        load { results in
            MainActor.assumeIsolated { self.finishLoad(count: tiles, results, limit: limit) }
        }
    }

    private func finishLoad(count: Int, _ results: [Result<ImageIntake.Image, ImageIntake.Failure>], limit: Int) {
        imagesLoading = max(0, imagesLoading - count)
        addImages(results, limit: limit)
    }

    /// Adds picker or camera results, at most `limit` in all.
    func addImages(_ results: [Result<ImageIntake.Image, ImageIntake.Failure>], limit: Int) {
        var note: String?
        for result in results {
            switch result {
            case .success(let image):
                if pendingImages.count < limit { pendingImages.append(image) }
                else { note = Self.tooManyImagesMessage(limit: limit) }
            case .failure:
                note = note ?? Self.unreadableImageMessage
            }
        }
        imageNote = note
    }

    /// A paste attaches like a pick, on any model: the send is where a model that can't see images stops it (§4d).
    func pasteImages(_ results: [Result<ImageIntake.Image, ImageIntake.Failure>], limit: Int) {
        addImages(results, limit: limit)
    }

    #if os(iOS)
    /// A paste whose text came from an item offering an image (§4c): the text goes back out and the item's image attaches.
    /// Only a focused composer can have been pasted into; do not read the pasteboard for any other change.
    @discardableResult
    func takeImageItemPaste(before old: String, focused: Bool, from pasteboard: () -> PastedImage.Items,
                            limit: Int) -> Task<Void, Never>? {
        guard focused, PastedImage.mayHavePutInAURL(before: old, after: prompt) else { return nil }
        let board = pasteboard()
        guard PastedImage.mayHoldImageItemText(board.types) else { return nil }
        let items = board.types.indices.map { PastedImage.ItemText(isImage: board.isImage($0), texts: board.texts($0)) }
        guard let kept = PastedImage.keptText(before: old, after: prompt, items: items) else { return nil }
        prompt = kept
        // In item order: each image item, and each text item that is a data: URL (S41).
        let reads: [PastedImage.Read] = board.types.indices.compactMap { item in
            if board.isImage(item) {
                guard let id = PastedImage.choice(offered: board.types[item]).readIdentifier else { return .refused }
                return .bytes(board.data(item, id), id)
            }
            return items[item].texts.lazy.compactMap { PastedImage.soleDataURL(before: "", after: $0) }.first.map { .dataURL($0) }
        }
        imagesLoading += reads.count
        return Task {
            let results = await Task.detached(priority: .userInitiated) { reads.map(\.result) }.value
            finishLoad(count: reads.count, results, limit: limit)
        }
    }

    /// A paste of a lone `data:` URL becomes an image, never text (§4c). nil when `prompt` changed some other way.
    @discardableResult
    func takeDataURLPaste(before old: String, limit: Int) -> Task<Void, Never>? {
        guard let url = PastedImage.soleDataURL(before: old, after: prompt) else { return nil }
        prompt = old
        imagesLoading += 1
        return Task {
            let result = await Task.detached(priority: .userInitiated) { ImageIntake.fromDataURL(url) }.value
            finishLoad(count: 1, [result], limit: limit)
        }
    }

    /// The newest shared entry replaces this composer's draft (docs/SHARE_IN.md step 3); nil when the inbox is empty.
    /// Photos go through paste's intake. Never sends: the user presses send.
    @discardableResult
    func takeShare(from inbox: ShareInbox?) -> Task<Void, Never>? {
        guard let entry = inbox?.take() else { return nil }
        prompt = entry.text
        pendingImages = []
        imageNote = nil
        let limit = imageLimit
        let tiles = ComposerImages.loadingTiles(requested: entry.imageFiles.count, limit: limit, ready: 0,
                                                loading: imagesLoading)
        animatesImageArrival = false
        imagesLoading += tiles
        return Task {
            let results = await Task.detached(priority: .userInitiated) {
                entry.readImages().map { PastedImage.imported($0, as: .image).result }
            }.value
            finishLoad(count: tiles, results, limit: limit)
            let failed = results.filter { if case .failure = $0 { true } else { false } }.count
            if entry.unreadable > 0, imageNote == nil || imageNote == Self.unreadableImageMessage {
                imageNote = ShareJump.Line.unreadable(entry.unreadable + failed)
            }
            animatesImageArrival = true
        }
    }
    #endif

    func removePendingImage(at index: Int) {
        guard pendingImages.indices.contains(index) else { return }
        pendingImages.remove(at: index)
        imageNote = nil
    }

    /// Same send policy the ladder and title block render — delegated to the
    /// session's canonical `sendPolicy` so there is exactly ONE definition
    /// (the Siri/Shortcuts intent consults the same one). The view shows the
    /// alert; the send path refuses to generate unless the policy is `.allow`.
    func sendPolicy(session: ConfidentialSession) -> TrustSendPolicy {
        session.sendPolicy
    }

    /// Why send cannot proceed. Trust allow/confirm/block is `TrustSendPolicy`;
    /// this adds no-provider and still-downloading. The view presents; it does
    /// not decide. See SendPrepTests.
    enum SendPrep: Equatable {
        case blockedEmptyPrompt
        case blockedImagesLoading
        /// More images than the current limit; the composer already says so.
        case blockedTooManyImages
        /// Images attached for a model whose catalogue doesn't say it takes them.
        case blockedImagesUnsupported
        case blockedNoProvider
        case blockedNoKey
        /// The setup was saved before its list was known and no model is picked: the view opens its models.
        case blockedNoModel
        case blockedDownloading
        /// A running phone download: the question waits in the chat and goes when the file lands.
        case holdUntilDownloaded
        case confirmE2EE
        case blockedE2EE
        case ready
    }

    func prepareSend(
        hasProvider: Bool,
        hasKey: Bool,
        isDownloading: Bool,
        trust: TrustSendPolicy,
        requirePrompt: Bool = true,
        seesImages: Bool = true,
        canHold: Bool = false,
        hasModel: Bool = true
    ) -> SendPrep {
        if requirePrompt, imagesLoading > 0 { return .blockedImagesLoading }
        if requirePrompt, hasNothingToSend { return .blockedEmptyPrompt }
        if requirePrompt, imagesOverLimit { return .blockedTooManyImages }
        if !hasProvider { return .blockedNoProvider }
        if hasKey, !hasModel { return .blockedNoModel }
        if requirePrompt, !pendingImages.isEmpty, !seesImages { return .blockedImagesUnsupported }
        if !hasKey { return .blockedNoKey }
        if isDownloading { return canHold ? .holdUntilDownloaded : .blockedDownloading }
        switch trust {
        case .allow: return .ready
        case .confirm: return .confirmE2EE
        case .block: return .blockedE2EE
        }
    }

    /// Weights still arriving on the phone or a home pull. Copy is data.
    /// See SendPrepTests.
    struct Arrival: Equatable {
        enum Kind: Equatable { case phone, home, homeManifest }
        var name: String
        var fraction: Double?
        var kind: Kind

        var alertMessage: String {
            if let fraction {
                return "\(name) is \(Int(fraction * 100))% downloaded. it'll answer as soon as the rest lands — you can leave this message here and send it then."
            }
            if kind == .homeManifest {
                return "\(name) is still downloading onto that machine. it'll answer as soon as it lands — you can leave this message here and send it then."
            }
            return "\(name) isn't downloaded. pick it again in where to restart the download, or choose something else to send now."
        }
    }

    /// Whether this turn must be refused because the provider promised
    /// attestation + E2EE but no peer could be established — the transport
    /// would run with a nil codec and send PLAINTEXT under that promise
    /// Pure so the regression tests can pin the decision.
    /// Non-attested providers (peer legitimately absent) are unaffected.
    /// The gate, re-read AFTER `prepareTurn` settled the refresh it may have
    /// started. The composer's check ran on the state before that refresh; a
    /// verdict that changed underneath it must not ride the earlier answer.
    /// `acceptedDegrade` is the user having chosen "send anyway" on the soft
    /// alert, which a `.confirm` after settling may honour; a `.block` never
    /// is. Returns the refusal to show, or nil to proceed.
    static func postPrepareRefusal(policy: TrustSendPolicy, acceptedDegrade: Bool,
                                   verdictsPending: Bool, framing: BlockFraming? = nil) -> String? {
        switch policy {
        case .block where framing == .cannotRecheck:
            return "\(TrustScopeText.runningMismatchCannotRecheckBanner) nothing was sent."
        case .block where framing == .unconfirmed:
            // DRAFT (final wording is the maintainer's).
            return "teemoon couldn't confirm what's running while preparing this message, so nothing was sent. re-verify from the lock icon."
        case .block where framing == .checking:
            return "verification is still running, so nothing was sent. try again in a moment."
        case .block where framing == nil || framing == .couldntCheck:
            // No evidence blocks this one: a check couldn't finish, the list didn't load, or near.ai refused the key.
            return SendRefusalDraftCopy.couldntFinish
        case .block:
            return "verification failed while preparing this message, so nothing was sent. re-verify from the lock icon."
        case .confirm where !acceptedDegrade:
            return "verification changed while preparing this message, so nothing was sent. send again to review it."
        case .confirm, .allow:
            if verdictsPending {
                return "verification is still running, so nothing was sent. try again in a moment."
            }
            return nil
        }
    }

    enum PostPrepare: Equatable { case proceed, confirmPending, refuse(String) }

    /// The chat's gate after `prepareTurn`: verdicts still pending at the settle timeout ask instead of
    /// refusing, but only when the message would go out sealed (near-send-gate-rule). Shortcuts keeps
    /// `postPrepareRefusal`: it has no one to ask.
    static func postPrepare(policy: TrustSendPolicy, acceptedDegrade: Bool, verdictsPending: Bool,
                            sealed: Bool, framing: BlockFraming? = nil) -> PostPrepare {
        guard let refusal = postPrepareRefusal(policy: policy, acceptedDegrade: acceptedDegrade,
                                               verdictsPending: verdictsPending, framing: framing) else { return .proceed }
        if verdictsPending, policy != .block, sealed { return acceptedDegrade ? .proceed : .confirmPending }
        return .refuse(refusal)
    }

    /// The chat's own step after `postPrepare` (2026-12-24): a check that ended without an answer while the message waited for it raises its question now, with
    /// the message held, as one still running does. It was an error card, and only its retry asked. Evidence, and a message that wouldn't be sealed, still
    /// refuse; nothing goes without the answer. `sealed`: there is a peer to seal to, and nothing worse than a soft reason (`softButSealed`).
    static func askingNow(_ read: PostPrepare, policy: TrustSendPolicy, sealed: Bool) -> PostPrepare {
        if case .refuse = read, policy == .confirm, sealed { return .confirmPending }
        return read
    }

    static func mustRefuseUnsealedSend(provider: Provider, teeContext: TEEContext?) -> Bool {
        provider.capabilities.contains(.attestation) && teeContext?.e2eePeer == nil
    }

    /// Whether this turn must be refused because the provider needs an API
    /// key and none is stored. Consulted BEFORE `prepareTurn`, so a missing
    /// key is reported as a missing key — not as the E2EE failure an
    /// unauthenticated attestation fetch would produce. Keyless providers
    /// (self-hosted, on-device) are unaffected. Pure; see SendPrepTests.
    static func mustRefuseMissingKey(provider: Provider, credential: String) -> Bool {
        provider.requiresAPIKey && !provider.isLocal
            && credential.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Whether this turn must be refused because its setup has no model. `prepareSend` opens the setup's models instead; the turn
    /// asks again, for a model that went while the gate's question was up (formal/NoModelSend.tla).
    static func mustRefuseMissingModel(provider: Provider) -> Bool {
        provider.model.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The card for a refused keyless send. Names the key and where it goes;
    /// no HTTP status, because nothing went over the wire.
    static func missingKeyError(for provider: Provider) -> LLMError {
        LLMError(
            source: .provider(name: provider.name),
            userMessage: "\(provider.name) needs an api key and none is saved, so nothing was sent. paste one in settings → places & keys → cloud keys, then retry.",
            httpStatus: nil, url: provider.openAIBaseURL, requestHeaders: nil,
            requestBodyJSON: nil, messageHistory: nil, responseBody: nil,
            underlyingError: nil
        )
    }

    func generate(
        currentThread: inout Thread?,
        modelContext: ModelContext,
        settings: AppSettings,
        providers: ProviderStore,
        session: ConfidentialSession,
        llm: ChatGeneration,
        acceptedDegrade: Bool = false
    ) {
        // Deleted under this ask (another window): nothing goes, and nothing reads the chat. Its turn goes at chatOpened.
        if acceptedDegrade, let thread = currentThread, isGone(thread) { return }
        // The held-back turn is the machine's, not the alert's: dismissing the alert (Re-verify) must not wedge it (F3).
        if acceptedDegrade, let thread = currentThread, let gatedG = heldBackTurn(in: thread) {
            // The chat's gated turn stays until the request goes out: a gate that now blocks returns it to the composer.
            // Send anyway confirms the held-back turn: its question and images are saved, the composer keeps whatever
            // was typed since, and a think harder keeps the reply it supersedes.
            let held = turns[thread.id]?.gated
            turns[thread.id]?.askRaised = false
            if held?.confirmed == true { return }
            turns[thread.id]?.gated?.confirmed = true
            // A question that is no longer the newest is not asked again here: the turn ends like a re-verify.
            if let question = held?.question, !Self.ordinaryRetryAllowed(question, in: thread) {
                _ = reverifyHeldTurn(currentThread: thread, modelContext: modelContext)
                pendingRetry = nil
                return
            }
            // Never wait for the engine: busy fails closed (a wait showed and stopped the other chat's turn).
            if llm.running || replies.takesEngine(besides: thread.id) {
                refuseBusy(gatedG, in: thread, provider: providers.activeProvider, context: modelContext,
                           question: held?.question)
                return
            }
            let effort = held?.effort ?? .chatDefault
            // Unknown is attestable: such a turn never leaves unsealed.
            let startedAttestable = held?.startedAttestable ?? true
            generatingThreadID = thread.id
            var context = Self.startTurnClock(llm, providers: providers, reask: held?.reask ?? false)
            context.superseding = held?.supersession ?? ReplySupersession()
            onPlayHaptic?()
            latestTurn += 1
            let turn = latestTurn
            if let question = held?.question { turns[thread.id]?.question = question }
            clearCard(in: thread.id)
            turns[thread.id]?.supersession = context.superseding
            turns[thread.id]?.supersessionTurn = turn
            Task {
                await generateResponse(in: thread, settings: settings, providers: providers, session: session,
                                       llm: llm, modelContext: modelContext, effort: effort,
                                       generation: gatedG, turn: turn, startedAttestable: startedAttestable,
                                       question: held?.question, context: context)
                if latestTurn == turn { generatingThreadID = nil }
            }
            return
        }
        guard !hasNothingToSend, imagesLoading == 0 else { return }
        // One live reply per chat: a send now is refused and the draft stays (reply-machine.json).
        if let thread = currentThread, replies.state(in: thread.id).isLive { return }
        if currentThread == nil {
            let newThread = Thread()
            currentThread = newThread
            modelContext.insert(newThread)
        }
        guard let thread = currentThread else { return }
        // A fresh send retires any older ask's pending retry; a later "send anyway" must not resend it.
        pendingRetry = nil
        // A send answers only its own question: held and phone-only questions stay as they are, off other places' wire.
        // A plain send carries the pick; a Think Harder's level must not stay on the chip.
        turns[thread.id, default: TurnState()] = TurnState()
        heldRevision += 1
        generatingThreadID = thread.id
        // The card's phases count from the tap, on a plain send as on a retry.
        let context = Self.startTurnClock(llm, providers: providers, reask: false)
        let message = prompt
        let images = pendingImages
        prompt = ""
        pendingImages = []
        imageNote = nil
        onPlayHaptic?()
        // Unmarked until its request goes out sealed (the gate): an unsent question never reads as encrypted.
        let sent = Message(role: .user, content: message, thread: thread)
        askedThisLaunch.insert(sent.id)
        for (index, image) in images.enumerated() {
            modelContext.insert(ImageAttachment(id: UUID(), messageID: sent.id, index: index, mimeType: image.mimeType,
                                                width: image.width, height: image.height,
                                                data: image.data, thumbnail: image.thumbnail))
        }
        sendMessage(sent, modelContext: modelContext)
        ThreadActivity.touch(thread, at: sent.timestamp)
        turns[thread.id]?.question = sent
        let startedAttestable = providers.activeProvider?.capabilities.contains(.attestation) == true
        let generation = replies.newGeneration()
        replies.handle(.send(generation, place: Self.place(providers), images: images.count), in: thread, context: modelContext)
        // One save on the tap carries the thread, the question and the reply row; never save between them (send glide).
        if modelContext.hasChanges {
            do { try modelContext.save() } catch { logger.error("Failed to save the send: \(error)") }
        }
        ChatSearchService.shared.didWrite(sent)
        latestTurn += 1
        let turn = latestTurn
        Task {
            await generateResponse(in: thread, settings: settings, providers: providers, session: session,
                                   llm: llm, modelContext: modelContext,
                                   generation: generation, turn: turn, startedAttestable: startedAttestable,
                                   question: sent, context: context)
            if latestTurn == turn { generatingThreadID = nil }
        }
    }

    /// reply-machine.json composerReturn: question first, a blank line, then the draft; every image kept, the
    /// draft's only where its bytes are new. `overLimit` is reported, never acted on here.
    static func composerAfterReturn(question: (text: String, images: [ImageIntake.Image]),
                                    draft: (text: String, images: [ImageIntake.Image]),
                                    limit: Int) -> (text: String, images: [ImageIntake.Image], overLimit: Bool) {
        let draftIsEmpty = draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let text = draftIsEmpty ? question.text : question.text + "\n\n" + draft.text
        var images = question.images
        for image in draft.images where !images.contains(where: { $0.data == image.data }) { images.append(image) }
        return (text, images, images.count > limit)
    }

    /// The still-checking ask was declined (wait, don't send, or dismissed): effect `returnQuestionToComposer`.
    /// A fresh send's unsent question leaves the chat with its images and lands back in the composer.
    func returnGatedQuestion(currentThread: Thread?, modelContext: ModelContext) {
        declineAsk(in: currentThread, toComposer: true, modelContext: modelContext)
    }

    /// `toComposer` only for a tapped decline. A decline nobody tapped (left, covered, arrived elsewhere) leaves the
    /// question in its chat with the ordinary "not sent · retry": never in another chat's composer, never lost.
    private func declineAsk(in thread: Thread?, toComposer: Bool, modelContext: ModelContext) {
        askDismissed(in: thread?.id)
        guard let thread, let gatedG = heldBackTurn(in: thread) else { return }
        let question = turns[thread.id]?.gated?.question
        let effects = replies.handle(.decline(gatedG), in: thread, context: modelContext)
        turns[thread.id]?.gated = nil
        heldRevision += 1
        if toComposer, effects.contains(.returnQuestionToComposer(gatedG)) {
            returnToComposer(thread: thread, context: modelContext, question: question)
        }
    }

    struct PendingRetry { let question: Message; let effort: ReasoningEffort }

    /// The retry an alert holds until the user answers it: a pre-send ask, or a held retry Re-verify kept.
    private(set) var pendingRetry: PendingRetry?

    func holdRetryForAlert(_ question: Message, effort: ReasoningEffort) {
        // A phone-only question never waits for "send anyway": that would send it wherever is active then.
        if heldSends.entry(for: question.id) != nil { return }
        // The alert is a cloud place's: a question that may not leave is never kept for its resend.
        if !mayLeaveWhileUnreadable(question, local: false) { return }
        pendingRetry = PendingRetry(question: question, effort: effort)
    }

    func clearPendingRetry() { pendingRetry = nil }

    /// A phone-only question's retry goes to its own phone model, past the active place's gate (retryOnPhone).
    func retriesOnPhone(_ question: Message) -> Bool { heldSends.entry(for: question.id) != nil }

    /// The model a phone-only question's retry can't go to yet: the caller says so ("still downloading") and the
    /// question stays "not sent". Nil when it can go, or when it may wait for the download instead.
    func modelMissing(forRetryOf question: Message) -> String? {
        guard !holdsOffered, let modelID = heldSends.entry(for: question.id)?.modelID, phoneModelCanRun(modelID),
              !phoneModelInstalled(modelID) else { return nil }
        return modelID
    }

    /// Re-verify: decline the held-back turn. A held retry becomes the pending retry; a fresh send's question goes back
    /// to the composer and clears any older pending retry, which must never be sent in its place.
    func reverify(currentThread: Thread?, modelContext: ModelContext) {
        let heldFresh = currentThread.map { heldBackTurn(in: $0) != nil } ?? false
        if let kept = reverifyHeldTurn(currentThread: currentThread, modelContext: modelContext) {
            pendingRetry = kept
        } else if heldFresh {
            pendingRetry = nil
        }
    }

    /// What a send, retry or think-harder tap does after its confirm/block gate (sendgate.json `sendRefetchRule`).
    enum GateRefetch: Equatable {
        /// Draw the ask from what is there.
        case askNow
        /// near.ai was asked again: read the gate once more, and never refetch on that re-read.
        case readAgain
        /// A refetch for another tap is running, or the provider or model changed during the wait: do nothing.
        case drop
    }

    /// True while a tap's refetch runs; a second tap meanwhile is dropped.
    private(set) var refetchingBeforeAsk = false

    /// `tappedIn`/`openNow`: the chat of the tap and the chat open after the wait; another chat open drops the ask, or
    /// its alert would answer this tap there.
    /// `tap`: what the tap was for, read again after the wait.
    func refetchBeforeAsk(session: ConfidentialSession, tappedIn threadID: UUID? = nil,
                          openNow: (() -> UUID?)? = nil, tap: SendTap? = nil,
                          providers: ProviderStore? = nil) async -> GateRefetch {
        guard !refetchingBeforeAsk else { return .drop }
        refetchingBeforeAsk = true
        defer { refetchingBeforeAsk = false }
        let context = session.attestedContext
        let fetched = await session.refetchBeforeAsk()
        if let openNow, openNow() != threadID { pendingRetry = nil; return .drop }
        // A held retry is the ask's to answer; the re-read holds it again if it still asks, and a switch retires it.
        guard session.attestedContext == context else { pendingRetry = nil; return .drop }
        // The place (its address and key too) or the draft changed during the wait: the tap asks and sends nothing.
        if let tap, let providers, !tapStands(tap, providers: providers) { pendingRetry = nil; return .drop }
        if fetched { pendingRetry = nil }
        return fetched ? .readAgain : .askNow
    }

    /// The ask the send gate shows now. ChatView draws it on every redraw and its buttons carry this kind, so the kind
    /// a tap answers is the ask on screen at the tap.
    /// `threadID`: the open chat; only its own held-back turn's kind is asked about.
    func e2eeAsk(session: ConfidentialSession, in threadID: UUID? = nil) -> E2EEAsk {
        let held = askRaised(in: threadID) ? threadID.flatMap { turns[$0]?.gated?.askKind } : nil
        // Up past its checks, it says how they ended.
        return session.e2eeAsk(pendingAsk: session.sendPending ? held : nil)
    }

    /// Whether what is asked now is still `ask`, word for word: a tap on "send anyway" answers the words that were read, never others. Read it
    /// right before the answer counts, with nothing awaited between. The held turn's own question, though the alert is already down.
    func stillAsks(_ ask: E2EEAsk, session: ConfidentialSession, in threadID: UUID?) -> Bool {
        let held = threadID.flatMap { turns[$0]?.gated?.askKind }
        return !session.checkedClean && session.e2eeAsk(pendingAsk: session.sendPending ? held : nil) == ask
    }

    /// A tap that answered words no longer asked sent nothing: whether the question is raised again, as it reads now. Green since: it closes as
    /// `settleAsk` closes it. Another chat open since: nothing is asked there.
    func askAgain(in thread: Thread?, session: ConfidentialSession, modelContext: ModelContext) -> Bool {
        guard !openChat.known || openChat.id == thread?.id else { return false }
        if settleAsk(shown: true, session: session, thread: thread, modelContext: modelContext) { return false }
        if let thread, heldBackTurn(in: thread) != nil { turns[thread.id]?.askRaised = true; return true }
        return session.sendPolicyAfterConfirmations != .allow
    }

    /// The question can't come up (something covers the chat): declined as an ask that arrives covered is, to an unsent row in its chat.
    func askCantBeAsked(in thread: Thread?, modelContext: ModelContext) {
        declineAsk(in: thread, toComposer: false, modelContext: modelContext)
    }

    /// "send anyway": the held-back turn first, then a pending retry, else the composer as it is now.
    /// `answering`: the kind of the ask the user tapped on, not the one the session would show now.
    func sendAnyway(answering ask: E2EEAsk.Kind, currentThread: inout Thread?, modelContext: ModelContext,
                    settings: AppSettings, providers: ProviderStore, session: ConfidentialSession, llm: ChatGeneration) {
        if let thread = currentThread, isGone(thread) { return }
        // Busy is refused before the confirmation is remembered: a refused tap confirms nothing.
        if let thread = currentThread, let g = heldBackTurn(in: thread),
           llm.running || replies.takesEngine(besides: thread.id) {
            refuseBusy(g, in: thread, provider: providers.activeProvider, context: modelContext,
                       question: turns[thread.id]?.gated?.question)
            return
        }
        session.rememberConfirmation(pending: askRaised(in: currentThread?.id) || session.sendPending, answering: ask)
        if let thread = currentThread, heldBackTurn(in: thread) != nil {
            generate(currentThread: &currentThread, modelContext: modelContext, settings: settings, providers: providers,
                     session: session, llm: llm, acceptedDegrade: true)
            return
        }
        // Only this chat's: another chat's retry kept by an ask answered elsewhere is dropped, never sent from here.
        if let retry = pendingRetry, retry.question.thread?.id != currentThread?.id {
            pendingRetry = nil
            return
        }
        if let retry = pendingRetry {
            pendingRetry = nil
            self.retry(from: retry.question, currentThread: &currentThread, modelContext: modelContext, settings: settings,
                       providers: providers, session: session, llm: llm, acceptedDegrade: true, effort: retry.effort)
            return
        }
        generate(currentThread: &currentThread, modelContext: modelContext, settings: settings, providers: providers,
                 session: session, llm: llm, acceptedDegrade: true)
    }

    /// Re-verify answers the still-checking ask by declining the held-back turn. A fresh send's question returns to
    /// the composer; a retry, think harder or auto-resume stays pending, returned for a later "send anyway" to resend.
    /// The reply it would replace is untouched until that request goes out.
    func reverifyHeldTurn(currentThread: Thread?, modelContext: ModelContext) -> PendingRetry? {
        askDismissed(in: currentThread?.id)
        guard let thread = currentThread, let g = heldBackTurn(in: thread) else { return nil }
        let held = turns[thread.id]?.gated
        let effects = replies.handle(.decline(g), in: thread, context: modelContext)
        if effects.contains(.returnQuestionToComposer(g)) {
            returnToComposer(thread: thread, context: modelContext, question: held?.question)
            return nil
        }
        turns[thread.id]?.gated = nil
        return held?.question.map { PendingRetry(question: $0, effort: held?.effort ?? .chatDefault) }
    }

    /// Effect returnQuestionToComposer: the held-back question leaves the chat and its text and images join the draft.
    /// `question`: the turn's own, always passed; nothing stands in for it.
    /// False when it stays in its chat (another chat is open: never into that chat's composer): the unsent row.
    @discardableResult
    private func returnToComposer(thread: Thread, context modelContext: ModelContext, question returning: Message?) -> Bool {
        turns[thread.id]?.gated = nil
        turns[thread.id]?.askRaised = false
        heldRevision += 1
        guard !(openChat.known && openChat.id != thread.id), let returning, returning.thread?.id == thread.id
        else { return false }
        let images = ImageAttachment.images(of: returning).map {
            ImageIntake.Image(mimeType: $0.mimeType, width: $0.width, height: $0.height, data: $0.data, thumbnail: $0.thumbnail)
        }
        let merged = Self.composerAfterReturn(question: (returning.content, images), draft: (prompt, pendingImages),
                                              limit: imageLimit)
        ChatSearchService.shared.didDelete(messageIDs: [returning.id])
        do { try MessageDeletion.deleteAndSave([returning], in: modelContext, held: heldSends) } catch {
            logger.error("Failed to save after returning a question: \(error)")
        }
        thread.invalidateSortedMessages()
        prompt = merged.text
        pendingImages = merged.images
        questionsReturned += 1
        return true
    }

    /// The user message to re-ask when the app returns to the foreground, or
    /// nil. Non-nil only when `thread` is the one whose last turn the on-device
    /// transport abandoned because the app left the foreground (iOS revokes
    /// GPU access), AND that turn left the user message unanswered. A turn the
    /// user stopped is not resumed — they asked for it to stop.
    ///
    /// CONSUMES the flag: the caller re-asks exactly once. Without the resume
    /// the thread carries an orphaned request, and the next question is
    /// answered as if it were that request — "hello" got the potato essay.
    ///
    /// `activeModelID` is the active place's phone model. Nil unless it is the model pinned at the cut-off and still
    /// on the phone: a re-ask is a send nobody tapped, so it never follows the user to another place. The caller
    /// hands the same id to `retry(reaskOn:)`.
    func interruptedUserMessage(in thread: Thread?, llm: ChatGeneration, activeModelID: String?) -> Message? {
        guard let thread, llm.interruptedThreadID == thread.id, !llm.running else { return nil }
        let pinned = llm.interruptedModelID
        llm.interruptedThreadID = nil
        guard let pinned, pinned == activeModelID, phoneModelInstalled(pinned) else { return nil }
        // THE CUT-OFF REPLY MAY ALREADY BE SAVED after the question: what streamed before iOS revoked the GPU is
        // persisted as the assistant message, so requiring the LAST message to be the user's never matched — the
        // user came back to an essay cut off at its title line and nothing re-asked (iPhone 16 Pro, 2026-10-04,
        // testBackgroundingMidAnswerAbandonsAndResumes). Re-ask the last question when only replies follow it;
        // retry(from:) deletes those replies before asking again.
        let sorted = thread.sortedMessages
        guard let i = sorted.lastIndex(where: { $0.role == .user }),
              sorted[(i + 1)...].allSatisfy({ $0.role == .assistant }) else { return nil }
        return sorted[i]
    }

    /// The offer's question to re-ask as the settings sheet closes, or nil. CONSUMES an answered offer.
    /// Nil unless it is still `thread`'s latest question: retry(from:) deletes everything after it. Nil while a turn is under way there
    /// too, one in a wait or held back included: it would be replaced, as a tap's would (`retryTapStands`).
    /// `currentPlace` is the provider retry(from:) would send to; a question asked elsewhere is dropped.
    func searchRetryMessage(in thread: Thread?, llm: ChatGeneration, currentKey: String?,
                            currentPlace: Provider?) -> Message? {
        guard let due = llm.searchKeyRetry.takeDue(currentKey: currentKey, currentPlace: currentPlace),
              !llm.running, let thread, thread.id == due.threadID,
              let latest = thread.sortedMessages.last(where: { $0.role == .user }),
              latest.id == due.userMessageID, retryTapStands(latest, open: thread)
        else { return nil }
        return latest
    }

    /// The settings sheet opened: the stored key now is what its close compares against.
    func settingsOpened(llm: ChatGeneration, settings: AppSettings) {
        llm.searchKeyVisit.opened(savedKey: settings.savedSearchKey)
    }

    /// The settings sheet closed. "Paste, done" closes it before Brave answers, so a key not yet
    /// accepted is checked first (or its running check awaited) — only for the offer's own thread.
    /// `savedKey` finds that check (default `currentKey`); `turnOn` runs when this close's check is `.valid`.
    /// Does nothing unless the stored key changed during this visit: no check, no chip, no re-ask.
    func searchRetryAfterSettings(thread: () -> Thread?, llm: ChatGeneration,
                                  currentKey: () -> String?,
                                  currentPlace: () -> Provider?,
                                  savedKey: (() -> String?)? = nil,
                                  turnOn: () -> Void = {}) async -> Message? {
        func saved() -> String? {
            if let savedKey { return savedKey() }
            return currentKey()
        }
        // A visit that only flipped the switch re-asks nothing: the switch is not a send. Keep this first.
        guard llm.searchKeyVisit.closed(savedKey: saved()) else { return nil }
        if let pending = llm.searchKeyRetry.pending, thread()?.id == pending.threadID,
           let key = saved(), llm.searchKeyRetry.acceptedKey != key {
            // One check per key per visit: the field's answer stands. A switch-off in the visit beats a pass.
            let verdict: BraveWebSearchTool.KeyCheck
            if let answered = llm.searchKeyVisit.answer(for: key) { verdict = answered } else { verdict = await llm.checkSearchKey(key) }
            if verdict == .valid, saved() == key, !llm.searchKeyVisit.switchedOff { turnOn() }
        }
        return searchRetryMessage(in: thread(), llm: llm, currentKey: currentKey(), currentPlace: currentPlace())
    }

    /// ChatView's close. Never find the check through `groundingAPIKey`: it is nil while the chip is off,
    /// which is exactly when a pasted key is still being checked. The chip is turned on here too, because
    /// the field's own `enabled = true` may resume after this does.
    func searchRetryAfterSettings(thread: () -> Thread?, llm: ChatGeneration, settings: AppSettings,
                                  providers: ProviderStore) async -> Message? {
        await searchRetryAfterSettings(thread: thread, llm: llm,
                                       currentKey: { settings.groundingAPIKey },
                                       currentPlace: { providers.activeProvider },
                                       savedKey: { settings.savedSearchKey },
                                       turnOn: { settings.braveGroundingEnabled = true })
    }

    func retry(
        from message: Message,
        currentThread: inout Thread?,
        modelContext: ModelContext,
        settings: AppSettings,
        providers: ProviderStore,
        session: ConfidentialSession,
        llm: ChatGeneration,
        acceptedDegrade: Bool = false,
        effort: ReasoningEffort = .chatDefault,
        release: HeldRelease? = nil,
        reaskOn: String? = nil
    ) {
        guard let thread = message.thread ?? currentThread else { return }
        // Only the caller of takeHeldRelease passes a release, for its own question; never look one up later.
        let release = release?.question.id == message.id ? release : nil
        // A release while unreadable could never be cleared (takeHeldRelease hands none out then).
        if release != nil, heldSends.unreadable { return }
        // Phone-only is read from the store, never from who asked: a re-ask, a tap and a "send anyway" all stay on it.
        if release == nil, let entry = heldSends.entry(for: message.id) {
            // A re-ask goes to the model that was cut off, never to another phone model the question names.
            if let reaskOn, entry.modelID != reaskOn { return }
            retryOnPhone(message, entry: entry, in: thread, currentThread: &currentThread, modelContext: modelContext,
                         settings: settings, providers: providers, session: session, llm: llm, effort: effort,
                         userInitiated: reaskOn == nil)
            return
        }
        // The ordinary retry asks only the newest question; a later row keeps its own retry (the maintainer, 2026-12-18).
        if release == nil, !Self.ordinaryRetryAllowed(message, in: thread) { return }
        if release == nil, !mayLeaveWhileUnreadable(message, local: providers.activeProvider?.isLocal == true) { return }
        let phoneOnlyQuestion = release != nil ? message : nil
        heldRevision += 1
        noteThinkHarderLevel(effort == .thinkHarder ? providers.activeProvider.flatMap {
            ReasoningLevel.turnLabel(effort: effort, provider: $0, chosen: ReasoningLevel.chosen(for: $0))
        } : nil, in: thread.id)
        turns[thread.id]?.releasingModelID = release?.held.modelID
        turns[thread.id]?.question = message
        turns[thread.id]?.gated = nil
        turns[thread.id]?.askRaised = false
        clearCard(in: thread.id)
        let startedAttestable = providers.activeProvider?.capabilities.contains(.attestation) == true

        // Stop any in-progress generation (e.g. stuck after background timeout)
        if llm.running {
            llm.stop()
        }

        let sorted = thread.sortedMessages
        // A live turn retired by this one keeps what it had shown.
        if let live = replies.live(in: thread.id), replies.state(in: thread.id) == .requesting, !llm.output.isEmpty {
            replies.handle(.firstToken(live, text: llm.output), in: thread, context: modelContext)
        }
        // Only its own replies: never a later question or anything under it.
        let after = sorted.firstIndex(where: { $0.id == message.id })
            .map { Array(sorted[($0 + 1)...].prefix(while: { $0.role == .assistant })) } ?? []
        let generation = replies.newGeneration()
        // The old reply stays until the new one lands (`ReplySupersession`); this turn's own, never read off the engine.
        let supersession = release == nil && effort == .thinkHarder
            ? ReplySupersession(replyIDs: Set(after.map(\.id))) : ReplySupersession()
        if release != nil {
            // Not here: the release's turn opens in its Task, where its place and provider are read together.
        } else if effort == .thinkHarder {
            replies.handle(.thinkHarder(generation, place: Self.place(providers), supersedes: after.map(replies.generation(of:))),
                           in: thread, context: modelContext)
        } else {
            // What follows the question goes only when the request goes out; a reply with content survives a refusal.
            replies.handle(.retry(generation, place: Self.place(providers), replaces: after.map(replies.generation(of:)),
                                  restorable: ReplyTurns.restorable(after)),
                           in: thread, context: modelContext)
        }

        // Clear stale state so the pending activity chip appears immediately.
        llm.output = ""

        // A release runs in its own chat; the open chat does not move.
        if release == nil { currentThread = thread }
        generatingThreadID = thread.id
        var context = Self.startTurnClock(llm, providers: providers, reask: true)
        context.superseding = supersession
        latestTurn += 1
        let turn = latestTurn
        turns[thread.id]?.supersession = supersession
        turns[thread.id]?.supersessionTurn = turn
        // Live from here (queued too) to the turn's end: a deferred endUnreplied never calls it "not sent".
        let liveIDs = Set([message.id] + (release?.held.messageIDs ?? []))
        HeldSendStops.markLive(liveIDs)
        // The place of the tap: the wait below is long enough to pick, edit or delete one.
        let tapped = providers.activeProvider
        let tappedPlace = SendTap.Place(providers)
        Task {
            defer { HeldSendStops.markEnded(liveIDs) }
            await llm.waitUntilStopped(timeout: .seconds(1))
            // Only when the tap's place is no longer the selected one. No await from here to generateResponse's
            // provider read.
            var own: Provider?
            if release == nil, reaskOn == nil {
                switch Self.afterStopWait(tapped: tapped, place: tappedPlace, providers: providers) {
                case .selected: break
                case .own(let saved): own = saved
                case .refuse:
                    refuseGate(generation, in: thread, context: modelContext, question: message)
                    if latestTurn == turn {
                        llm.waitingForVerification = false
                        generatingThreadID = nil
                    }
                    return
                }
            }
            if let release {
                // No await from here to generateResponse's provider read: the place checked is the place asked.
                guard providers.activeProvider?.localModelID == release.held.modelID, release.stillWaited(heldStops),
                      !heldSends.isKept(release.question.id)
                else {
                    holdAgain(release, turn: turn, llm: llm)
                    return
                }
                // Asked now: it and the older questions of its hold move to the chat's end, so its turn replaces
                // nothing (a question held after it for another model stays) and none of them sits mid-history later.
                // A sibling a completed phone turn kept stays where it is and is not answered by this turn.
                let siblings = release.held.messageIDs.filter { !heldSends.isKept($0) }
                    .compactMap { id in thread.messages.first { $0.id == id } }
                    .filter { $0.id != release.question.id }
                HeldSendStore.moveToEnd(siblings + [release.question], in: thread)
                replies.handle(.retry(generation, place: Self.place(providers), replaces: [], restorable: false),
                               in: thread, context: modelContext)
            } else if let reaskOn, providers.activeProvider?.localModelID != reaskOn {
                // The place moved during the wait above. No await from here to generateResponse's provider read.
                refuseGate(generation, in: thread, context: modelContext, question: message)
                if latestTurn == turn {
                    llm.waitingForVerification = false
                    generatingThreadID = nil
                }
                return
            }
            onPlayHaptic?()
            await generateResponse(in: thread, settings: settings, providers: providers, session: session,
                                   llm: llm, modelContext: modelContext,
                                   effort: effort, generation: generation, turn: turn,
                                   startedAttestable: startedAttestable,
                                   question: message, phoneOnlyQuestion: phoneOnlyQuestion,
                                   answering: phoneOnlyQuestion.map {
                                       HeldSendStore.answeredBy($0.id, release: release?.held)
                                           .filter { !heldSends.isKept($0) }
                                   } ?? [], phone: own, context: context)
            if latestTurn == turn { generatingThreadID = nil }
        }
    }

    /// The phone model a phone-only question was asked of: it goes there with no tools, whatever place is active, and
    /// moves to the chat's end with the replies it had, so nothing after it is replaced. A model not on the phone holds
    /// it again only while its download will arrive (a re-ask nobody tapped ends "not sent"); otherwise it ends "not sent".
    private func retryOnPhone(_ message: Message, entry: HeldSendStore.PhoneOnly, in thread: Thread,
                              currentThread: inout Thread?, modelContext: ModelContext, settings: AppSettings,
                              providers: ProviderStore, session: ConfidentialSession, llm: ChatGeneration,
                              effort: ReasoningEffort, userInitiated: Bool) {
        let phone = entry.modelID.flatMap { id in providers.providers.first { $0.localModelID == id } }
        guard let modelID = entry.modelID, let phone, phoneModelInstalled(modelID) else {
            // Never hold for a download that is not coming: the row would wait with no retry until a relaunch.
            if holdsOffered, userInitiated, let modelID = entry.modelID, phone != nil, phoneModelArriving(modelID) {
                heldSends.hold(messageID: message.id, threadID: thread.id, modelID: modelID)
            } else {
                heldSends.end([message.id])
            }
            heldRevision += 1
            return
        }
        // Asked now, not by a release: out of any hold, "not sent" until the turn goes out (hidden while it is live).
        heldSends.end([message.id])
        heldRevision += 1
        noteThinkHarderLevel(effort == .thinkHarder
            ? ReasoningLevel.turnLabel(effort: effort, provider: phone, chosen: ReasoningLevel.chosen(for: phone)) : nil,
                             in: thread.id)
        turns[thread.id]?.releasingModelID = nil
        turns[thread.id]?.question = message
        turns[thread.id]?.gated = nil
        turns[thread.id]?.askRaised = false
        clearCard(in: thread.id)
        if llm.running { llm.stop() }
        if let live = replies.live(in: thread.id), replies.state(in: thread.id) == .requesting, !llm.output.isEmpty {
            replies.handle(.firstToken(live, text: llm.output), in: thread, context: modelContext)
        }
        let generation = replies.newGeneration()
        llm.output = ""
        currentThread = thread
        generatingThreadID = thread.id
        let context = Self.startTurnClock(llm, provider: phone, reask: true)
        latestTurn += 1
        let turn = latestTurn
        // A phone retry supersedes nothing: it carries its own empty supersession, never another chat's.
        turns[thread.id]?.supersession = ReplySupersession()
        turns[thread.id]?.supersessionTurn = turn
        HeldSendStops.markLive([message.id])
        Task {
            defer { HeldSendStops.markEnded([message.id]) }
            await llm.waitUntilStopped(timeout: .seconds(1))
            // Only its own replies go with it; a later exchange (a user row) is never replaced.
            let sorted = thread.sortedMessages
            var answers: [Message] = []
            if let at = sorted.firstIndex(where: { $0.id == message.id }) {
                answers = Array(sorted[(at + 1)...].prefix(while: { $0.role == .assistant }))
            }
            HeldSendStore.moveToEnd([message] + answers, in: thread)
            replies.handle(.retry(generation, place: .local, replaces: answers.map(replies.generation(of:)),
                                  restorable: ReplyTurns.restorable(answers)),
                           in: thread, context: modelContext)
            onPlayHaptic?()
            await generateResponse(in: thread, settings: settings, providers: providers, session: session,
                                   llm: llm, modelContext: modelContext, effort: effort, generation: generation,
                                   turn: turn, startedAttestable: false, question: message, phoneOnlyQuestion: message,
                                   answering: HeldSendStore.answeredBy(message.id, release: nil), phone: phone,
                                   context: context)
            if latestTurn == turn { generatingThreadID = nil }
        }
    }

    /// How a retry goes on after waiting out a stopped reply. `own`: the tap's place, saved as it was but no longer the
    /// selected one; the turn runs on it with the session having no say.
    enum StopWaitEnd: Equatable { case selected, own(Provider), refuse }

    /// A retry keeps the place of its tap: unchanged and selected, it goes on as before. Another place picked meanwhile
    /// leaves a place that attests nothing its turn; an attested one (its checks are the session's, another place's by
    /// now) and any place edited, re-keyed or deleted get nothing, and the question keeps its retry.
    static func afterStopWait(tapped: Provider?, place: SendTap.Place?, providers: ProviderStore) -> StopWaitEnd {
        guard let tapped, let place else { return providers.activeProvider == nil ? .selected : .refuse }
        if place.same(as: SendTap.Place(providers), ignoringKey: false) { return .selected }
        guard !tapped.capabilities.contains(.attestation), let saved = place.stillSaved(in: providers),
              !saved.capabilities.contains(.attestation) else { return .refuse }
        return .own(saved)
    }

    /// Set in the same frame as `generatingThreadID`, or the placeholder reads thinking before the gate's wait shows.
    /// The clock is the turn's own (its context), never left on the engine for the next turn to read.
    private static func startTurnClock(_ llm: ChatGeneration, providers: ProviderStore,
                                       reask: Bool) -> ChatGeneration.TurnContext {
        startTurnClock(llm, provider: providers.activeProvider, reask: reask)
    }

    private static func startTurnClock(_ llm: ChatGeneration, provider: Provider?,
                                       reask: Bool) -> ChatGeneration.TurnContext {
        // Only an attested provider's prepareTurn waits; a plain-TLS or on-device turn must not flash the label.
        llm.waitingForVerification = provider?.capabilities.contains(.attestation) == true
        llm.chipProvider = ChatGeneration.chipName(provider)
        return ChatGeneration.TurnContext(origin: Date(), reask: reask)
    }

    /// The gate refused: the question stays in its chat as an unsent row with its retry.
    private func refuseGate(_ g: ReplyGeneration, in thread: Thread, context: ModelContext, question: Message?) {
        replies.handle(.gateRefused(g), in: thread, context: context)
        keepUnsent(in: thread)
    }

    /// A refusal keeps the question in its chat as an unsent row with its retry; only a tapped cancel returns it to
    /// the composer (the maintainer's call, 2026-12-18).
    private func keepUnsent(in thread: Thread) {
        turns[thread.id]?.gated = nil
        turns[thread.id]?.askRaised = false
        heldRevision += 1
    }

    /// The turn the still-checking ask holds back in this chat, if any: live and waiting on the user.
    func heldBackTurn(in thread: Thread) -> ReplyGeneration? {
        replies.state(in: thread.id) == .awaitingConfirm ? replies.live(in: thread.id) : nil
    }

    /// The card for a turn that found another chat's turn holding the engine; nothing went over the wire.
    static func engineBusyError(for provider: Provider) -> LLMError {
        LLMError(source: .provider(name: provider.name),
                        userMessage: "another reply wasn't finished, so nothing was sent. retry.",
                        httpStatus: nil, url: provider.openAIBaseURL, requestHeaders: nil, requestBodyJSON: nil,
                        messageHistory: nil, responseBody: nil, underlyingError: nil)
    }

    /// Never touch the session or the engine here: both belong to the turn that holds it.
    private func refuseBusy(_ g: ReplyGeneration, in thread: Thread, provider: Provider?, context: ModelContext,
                            question: Message?) {
        let live = replies.live(in: thread.id) == g
        replies.handle(.gateRefused(g), in: thread, context: context)
        keepUnsent(in: thread)
        if live, let provider {
            turns[thread.id, default: TurnState()].lastError = Self.engineBusyError(for: provider)
        }
    }

    /// The gate's record could not be saved: nothing goes, the question stays with its retry (fails closed).
    private func failGateSave(_ error: Error, g: ReplyGeneration, in thread: Thread, provider: Provider,
                              place: ConfidentialSession.TurnPlace, session: ConfidentialSession,
                              before: [(id: UUID, row: Message, at: Date, sealed: Bool)], committed: Bool,
                              context: ModelContext, llm: ChatGeneration) {
        logger.error("Failed to save a gate's record before its send: \(error)")
        // Its own marks go back first, retired or not: left pending, the newer turn's save would write them.
        Self.restore(before)
        // A retired turn ends silently: the chat's ask state and the session's turn are the newer turn's now.
        guard replies.live(in: thread.id) == g else { return }
        session.abandonTurn(for: place, reason: nil)
        turns[thread.id]?.gated = nil
        turns[thread.id]?.askRaised = false
        failTurn(LLMError(source: .provider(name: provider.name), userMessage: Self.recordNotSavedMessage,
                          httpStatus: nil, url: provider.openAIBaseURL, requestHeaders: nil, requestBodyJSON: nil,
                          messageHistory: nil, responseBody: nil, underlyingError: error), g: g, in: thread.id)
        // Before the commit the machine still gates: a refusal keeps a retry's replies. A confirmed fresh send (its row
        // already written) is committed first, so it ends as a failed row with its retry, never back in the composer.
        if !committed, replies.state(in: thread.id) == .awaitingConfirm, replies.message(for: g, in: thread) != nil {
            replies.handle(.confirm(g, sentBeforeConfirmed: nil), in: thread, context: context)
            replies.handle(.error(g, kind: "other"), in: thread, context: context)
        } else {
            replies.handle(committed ? .error(g, kind: "other") : .gateRefused(g), in: thread, context: context)
        }
        llm.scrollToBottomToken += 1
    }
    /// The held questions a turn's history carries: only a phone turn's (a sealed turn is never local).
    static func carriedIDs(local: Bool, phoneOnlyInChat: Set<UUID>, withheld: Set<UUID>) -> Set<UUID> {
        local ? phoneOnlyInChat.subtracting(withheld) : []
    }

    /// A phone turn's carried mark could not be written before its commit.
    struct HeldMarkNotSaved: Error {}

    /// The can't-save card (the maintainer's wording, 2026-12-18): change it here only.
    static let recordNotSavedMessage = "not sent · couldn't save chat · retry"

    /// Puts rows back as they were before a gate; one the gate's commit deleted is left alone.
    private static func restore(_ rows: [(id: UUID, row: Message, at: Date, sealed: Bool)]) {
        for b in rows where !isGone(b.row) { b.row.timestamp = b.at; b.row.isE2EE = b.sealed }
    }

    /// `rows` in order, the first at `at` (never a moment before it), each later one a step after.
    private static func time(_ rows: [Message], at: Date, in thread: Thread) {
        HeldSendStore.moveToEnd(rows, in: thread, now: at.addingTimeInterval(0.001 * Double(max(rows.count - 1, 0))))
    }

    /// The trust layer's half: when the current record's verdict settles, the rows sent before it was confirmed
    /// lose their mark (pass) or get the failed one (hard fail).
    func settleSentBeforeConfirmed(session: ConfidentialSession, modelContext: ModelContext) {
        // Settle on the record's own verdicts only: losing the attestation capability (an unknown tier resolving
        // to third-party) makes verdictsPending read false while the checks still run, which is not a pass (F5).
        guard session.activeProvider?.capabilities.contains(.attestation) == true,
              let record = session.attestation, !session.sendPending else { return }
        let outcome = SentBeforeConfirmed.Outcome(policy: session.sendPolicy, framing: session.degradeIsHardFailure ? session.blockFraming : nil)
        let key = SentBeforeConfirmed.recordKey(for: record)
        session.sealedMessages.settled(recordKey: key, outcome: outcome)
        do {
            try SentBeforeConfirmed.settle(recordKey: key, outcome: outcome, in: modelContext)
        } catch { logger.error("Failed to settle sentBeforeConfirmed: \(error)") }
    }

    /// A re-verify captures the chat's newest turn before it waits (reply-machine.json `reverifyRetry`).
    struct ReverifyCapture: Equatable { let threadID: UUID?; let latest: ReplyGeneration? }

    func reverifyCapture(in thread: Thread?) -> ReverifyCapture {
        ReverifyCapture(threadID: thread?.id, latest: thread.map { replies.latest(in: $0.id) })
    }

    /// Its retry runs only in the chat it was tapped in, and only if no newer turn started there meanwhile; otherwise
    /// it would delete that turn (G6) or send another chat's composer.
    func reverifyStillCurrent(_ captured: ReverifyCapture, in thread: Thread?) -> Bool {
        captured == reverifyCapture(in: thread)
    }

    /// The composer and the selected place, as a tap finds them. `draft: false` for a retry.
    func sendTap(providers: ProviderStore, draft: Bool = true) -> SendTap {
        SendTap(place: SendTap.Place(providers),
                draft: draft ? SendTap.Draft(text: prompt, images: pendingImages.map(\.data)) : nil)
    }

    /// Whether a tap's place and draft are still what they were.
    func tapStands(_ tap: SendTap, providers: ProviderStore, ignoringKey: Bool = false) -> Bool {
        tap.placeStands(providers, ignoringKey: ignoringKey) && tap.draftStands(text: prompt, images: pendingImages)
    }

    /// How a home model's photo check ends for the tap that started it.
    enum ImageRecheckEnd: Equatable { case send, refuse, drop }

    /// After the photo check's wait: `sees` is the machine's answer.
    func afterImageRecheck(_ tap: SendTap, sees: Bool, providers: ProviderStore) -> ImageRecheckEnd {
        // The answer is about the tap's place and photo: nothing is sent or refused for another.
        guard tapStands(tap, providers: providers) else { return .drop }
        return sees ? .send : .refuse
    }

    /// After the key card's save: whether its "send again" goes. `placeStands`: KeyFixModel.resendStands.
    func afterKeySaved(_ tap: SendTap?, placeStands: Bool) -> Bool {
        guard let tap, placeStands else { return false }
        return tap.draftStands(text: prompt, images: pendingImages)
    }

    /// A "retry check" tap, kept across its wait.
    struct ReverifyTap: Equatable {
        let capture: ReverifyCapture
        let tap: SendTap
        /// Read from the session at the tap, never from the alert as drawn.
        let hardAtTap: Bool
    }

    /// What the tap's wait ends in. `retry`: the kept `pendingRetry`; `send`: the composer.
    enum ReverifyEnd: Equatable { case drop, ask, retry, send }

    /// "retry check": declines a held turn (`reverify`), then captures what the tap was for.
    func reverifyTapped(currentThread: Thread?, modelContext: ModelContext, providers: ProviderStore,
                        session: ConfidentialSession) -> ReverifyTap {
        let hard = session.degradeIsHardFailure
        reverify(currentThread: currentThread, modelContext: modelContext)
        return ReverifyTap(capture: reverifyCapture(in: currentThread),
                           tap: sendTap(providers: providers, draft: pendingRetry == nil), hardAtTap: hard)
    }

    /// After the re-verify's wait. A hard failure at the tap never ends in a send: the user sends again on the
    /// settled state.
    func afterReverify(_ tapped: ReverifyTap, in thread: Thread?, providers: ProviderStore,
                       session: ConfidentialSession) -> ReverifyEnd {
        guard reverifyStillCurrent(tapped.capture, in: thread) else { return .drop }
        // Another place picked, or this one edited or deleted, during the wait: its gate is not this tap's. Nothing
        // asks, nothing goes, and a kept retry is retired so no later "send anyway" resends it there.
        guard tapped.tap.placeStands(providers) else { pendingRetry = nil; return .drop }
        // Failed at the tap and clean now: nothing to ask, and a hard failure never ends in a send.
        if tapped.hardAtTap, session.checkedClean { pendingRetry = nil; return .drop }
        if tapped.hardAtTap || session.sendPolicy != .allow { return .ask }
        // A send nobody is looking at is not sent.
        guard inFront else { pendingRetry = nil; return .drop }
        if pendingRetry != nil { return .retry }
        // Text typed after the tap never goes out with it.
        return tapped.tap.draftStands(text: prompt, images: pendingImages) ? .send : .drop
    }

    static func place(_ providers: ProviderStore) -> ReplyPlace {
        providers.activeProvider?.isLocal == true ? .local : .remote
    }

    /// How a turn that reached the engine ended, as reply events (reply-machine.json).
    static func endingEvents(_ g: ReplyGeneration, output: String, error: LLMError?, cancelled: Bool, interrupted: Bool,
                             backgroundExpired: Bool, local: Bool, end: TurnEnd?) -> [ReplyEvent] {
        if let error {
            if (error.underlyingError as? E2EEError) == .decryptionFailed { return [.decryptFailed(g, field: "content")] }
            // Words were shown: they are saved as a reply cut short, beside the card (ChatGeneration.keepsTextUnderCard left only those).
            if !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [.firstToken(g, text: output), .streamEndedWithoutDone(g)] }
            return [.error(g, kind: error.httpStatus.map { "http \($0)" } ?? "other")]
        }
        let text: [ReplyEvent] = output.isEmpty ? [] : [.firstToken(g, text: output)]
        if cancelled {
            // Cancelled from below: on device that is the GPU lost in the background (asked again on return);
            // a remote stream cut that way reads as interrupted, never as a stop the user made.
            if interrupted { return text + [local ? .appBackgrounded : .backgroundTimeExpired] }
            if backgroundExpired { return text + [.backgroundTimeExpired] }
            return text + [.userStop]
        }
        switch end {
        case .length: return text + [.finish(g, reason: .length)]
        case .contentFilter: return text + [.finish(g, reason: .contentFilter)]
        case .endedWithoutDone: return text + [.streamEndedWithoutDone(g)]
        case .none?: return text + [.finish(g, reason: .none)]
        case .stop?, nil: return text + [.finish(g, reason: .stop)]
        }
    }

    /// Think Harder asks again NOW, so its time note says so; a plain retry keeps
    /// the time the question was first sent. A sealed question keeps its send time: the incident exposure filter
    /// reads it (isE2EE + timestamp), and there is no other stored copy of when it went out sealed.
    static func restampIfReasked(_ question: Message, effort: ReasoningEffort, now: Date = Date()) {
        if effort == .thinkHarder, !question.isE2EE { question.timestamp = now }
    }

    /// The asked question's flags, on the question passed with the turn (never a row looked up by position). Its isE2EE is
    /// only ever raised. A question sealed before keeps its first time: each later sealed send has its own reply row,
    /// timed at its gate. A think harder that produced restamps an unsealed question.
    static func stampAsked(_ question: Message, ended: ReplyState, usedE2EE: Bool, reasked: Bool,
                           effort: ReasoningEffort, now: Date = Date()) {
        if ended.status != nil, usedE2EE, !question.isE2EE { question.isE2EE = true }
        if reasked, ended == .complete || ended == .cutOff { restampIfReasked(question, effort: effort, now: now) }
    }

    /// Whether the turn's wire (`withheld` taken out) asks `question`: no later question is on it, and it is on it.
    /// The replies a retry replaces still sort after it here; ChatGeneration.generateTurn re-checks after they go.
    static func wireAsks(_ question: Message?, in thread: Thread, withheld: Set<UUID>) -> Bool {
        guard let question else { return true }
        let wire = HeldSendStore.wireHistory(thread.sortedMessages, withheld: withheld)
        return wire.last { $0.role == .user }?.id == question.id
    }

    /// The question a reply answered: the user message just before it.
    static func question(answeredBy reply: Message, in thread: Thread) -> Message? {
        let sorted = thread.sortedMessages
        guard let idx = sorted.firstIndex(where: { $0.id == reply.id }) else { return nil }
        return sorted[..<idx].last(where: { $0.role == .user })
    }

    /// A phone-only turn carries no tools (no search request, no offer card), and neither does any phone turn whose
    /// history carries an unanswered phone-only question: a search query must never quote it off the phone.
    static func turnCarriesNoTools(phoneOnlyQuestion: Bool, provider: Provider, phoneOnlyInChat: Set<UUID>,
                                   withheld: Set<UUID>) -> Bool {
        phoneOnlyQuestion || (provider.isLocal && !phoneOnlyInChat.subtracting(withheld).isEmpty)
    }

    private func generateResponse(
        in thread: Thread,
        settings: AppSettings,
        providers: ProviderStore,
        session: ConfidentialSession,
        llm: ChatGeneration,
        modelContext: ModelContext,
        effort: ReasoningEffort = .chatDefault,
        generation g: ReplyGeneration,
        turn: Int,
        startedAttestable: Bool,
        question: Message?,
        phoneOnlyQuestion: Message? = nil,
        answering: Set<UUID> = [],
        phone: Provider? = nil,
        context: ChatGeneration.TurnContext
    ) async {
        // On every exit: a held-send write that failed earlier in this process gets one full write, so freed space
        // heals the store; the lines redraw when it does.
        defer {
            if heldSends.retryFailedWrite() { heldRevision += 1 }
            // A launch prune skipped while a write was pending runs once a turn has saved (it is a no-op once run).
            dropOrphanedHolds(in: modelContext)
        }
        var context = context
        let supersession = context.superseding
        let threadID = thread.id
        // A phone-only turn that never reaches the phone engine ends "not sent": never silently, never asked again.
        var reachedEngine = false
        // Its group ends with it: the question and its release's own hold (answeredBy), nothing by position.
        defer {
            if !reachedEngine, phoneOnlyQuestion != nil { endHeld(Array(answering)) }
        }
        // `phone`: the turn's own place when it need not be the active one (a phone-only retry's model, or the place
        // of a retry's tap after another was picked during its stop wait).
        let turnProvider = phone ?? providers.activeProvider
        // From Send, so the gate, the stream and the save all keep running off screen.
        let lease = llm.holdInBackground(onDevice: turnProvider?.isLocal == true)
        defer { llm.release(lease) }
        // The gate's wait ends on every path out of here, never later than the read below.
        defer { if latestTurn == turn { llm.waitingForVerification = false } }
        // A turn that ended with no card needs the key no more. A newer turn's stays.
        defer {
            if turns[threadID]?.lastError == nil, !replies.state(in: threadID).isLive || replies.live(in: threadID) == g {
                turns[threadID]?.askedOf = nil
            }
        }
        // Cleared on every exit, and only after the save below, or the old reply shows for a frame. Only this turn's.
        defer {
            if supersession.isActive, turns[threadID]?.supersessionTurn == turn {
                turns[threadID]?.supersession = ReplySupersession()
            }
        }
        guard let provider = turnProvider, phoneOnlyQuestion == nil || provider.isLocal else {
            refuseGate(g, in: thread, context: modelContext, question: question)
            return
        }
        let groundingKey = provider.capabilities.contains(.builtInGrounding)
            ? nil : settings.groundingAPIKey

        // FAIL CLOSED, and keep this ahead of `prepareTurn`: attestation with
        // no key 401s and would surface below as an E2EE failure that no
        // lock-icon re-verify can fix. Same presentation as a generation error.
        let apiKey = providers.credential(for: provider)
        let place = ConfidentialSession.TurnPlace(provider)
        // What the request will use; read again after each wait below.
        let sentTo = SendTap.Place(provider, key: apiKey)
        if replies.live(in: thread.id) == g { turns[thread.id]?.askedOf = sentTo }
        if Self.mustRefuseMissingKey(provider: provider, credential: apiKey) {
            logger.warning("[send] \(provider.name, privacy: .public) requires an API key and none is stored — refusing to send")
            llm.output = ""
            let error = Self.missingKeyError(for: provider)
            failTurn(error, g: g, in: thread.id)
            session.abandonTurn(for: place, reason: nil)   // that reason is an encryption failure's, and none failed
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        if Self.mustRefuseMissingModel(provider: provider) {
            llm.output = ""
            let said = SetupCopy.chooseModelInApp(provider.name)
            failTurn(LLMError(
                source: .provider(name: provider.name), userMessage: said,
                httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: nil
            ), g: g, in: thread.id)
            session.abandonTurn(for: place, reason: nil)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        // Keep ahead of the gate: a retry deletes the reply it replaces once the gate passes (RetryKeepsImagesTests).
        // This turn's own question (never a shared field).
        let asked = question ?? thread.sortedMessages.last { $0.role == .user }
        if let refusal = ChatGeneration.imageRefusal(count: asked.map { ImageAttachment.images(of: $0).count } ?? 0,
                                                     seesImages: provider.modelSeesImages, onDeviceMax: nil) {
            llm.output = ""
            failTurn(LLMError(
                source: .provider(name: provider.name), userMessage: refusal,
                httpStatus: nil, url: nil, requestHeaders: nil, requestBodyJSON: nil,
                messageHistory: nil, responseBody: nil, underlyingError: nil
            ), g: g, in: thread.id)
            session.abandonTurn(for: place, reason: refusal)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }

        // Busy: refused before prepareTurn writes the session the other turn reads.
        if llm.running {
            refuseBusy(g, in: thread, provider: provider, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        // A phone turn while another place is active: the session (that place's trust) has no say in it.
        let offActive = phone != nil && !session.ownsTurn(place)
        let teeContext = offActive ? nil : await session.prepareTurn(for: place)
        if isGone(thread) { session.abandonTurn(for: place, reason: nil); forgetChat(threadID); return }
        // Edited, re-keyed or deleted during the wait: `provider` and `apiKey` above are a place that is gone.
        guard sentTo.stillSaved(in: providers) != nil else {
            session.abandonTurn(for: place, reason: nil)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        context.gateEndedAt = Date()
        if latestTurn == turn { llm.waitingForVerification = false }
        // A verdict that lands after a provider or model switch must not count for the new one.
        context.onReplyVerified = { [weak session] verification in
            session?.signatureAnswered(verification, for: g, at: place, in: threadID)
            guard session?.ownsTurn(place) == true else { return }
            session?.recordVerification(verification)
        }
        let pending = offActive ? false : session.sendPending
        let ageAccepted = !offActive && session.ageAccepted(pending: pending)
        let read: PostPrepare = offActive ? .proceed : Self.postPrepare(policy: session.sendPolicy,
                                    // Only a confirmation for THIS record and reason (F4); "send anyway" is remembered by the session.
                                    acceptedDegrade: session.hasConfirmed(pending: pending),
                                    verdictsPending: pending, sealed: teeContext?.e2eePeer != nil,
                                    framing: session.blockFraming)
        // A question that must stay on the phone is never asked about here.
        let gate = phoneOnlyQuestion != nil ? read
            : Self.askingNow(read, policy: session.sendPolicy, sealed: session.softButSealed && teeContext?.e2eePeer != nil)
        if gate == .confirmPending, phoneOnlyQuestion != nil {
            session.abandonTurn(for: place, reason: nil)
            refuseGate(g, in: thread, context: modelContext, question: question)
            return
        }
        if gate == .confirmPending {
            // The ask is this chat's: raised only while it is open, again when it opens (ChatView), answered only there.
            turns[thread.id, default: TurnState()].gated = GatedTurn(
                question: question, effort: effort, startedAttestable: startedAttestable, supersession: supersession,
                reask: context.reask, askKind: session.pendingKind ?? .hardware)
            replies.handle(.gateNeedsConfirm(g), in: thread, context: modelContext)
            session.abandonTurn(for: place, reason: nil)
            if askCovered() || openChat.known && openChat.id != thread.id {
                declineAsk(in: thread, toComposer: false, modelContext: modelContext)
            } else {
                turns[thread.id]?.askRaised = true
            }
            return
        }
        if case .refuse(let refusal) = gate {
            logger.warning("[E2EE] gate refused after prepareTurn — \(refusal, privacy: .public)")
            llm.output = ""
            failTurn(LLMError(
                source: .provider(name: provider.name), userMessage: refusal,
                httpStatus: nil, url: provider.openAIBaseURL, requestHeaders: nil,
                requestBodyJSON: nil, messageHistory: nil, responseBody: nil,
                underlyingError: E2EEError.encryptionFailed
            ), g: g, in: thread.id)
            session.abandonTurn(for: place, reason: refusal)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        if Self.mustRefuseUnsealedSend(provider: provider, teeContext: teeContext) {
            // FAIL CLOSED. This used to log a warning and
            // proceed — an attested provider with no E2EE peer reached the
            // transport with a nil codec and sent PLAINTEXT under an E2EE
            // promise. Surface the degraded state exactly like a generation
            // error (the view renders `lastError` keyed to the thread;
            // `retry(...)` clears it) and send NOTHING.
            logger.warning("[E2EE] Ed25519 key unavailable after wait — refusing to send")
            llm.output = ""
            let error = LLMError(
                source: .provider(name: provider.name),
                userMessage: "end-to-end encryption couldn't be set up, so nothing was sent. try again. if it keeps happening, re-verify from the lock icon.",
                httpStatus: nil, url: provider.openAIBaseURL, requestHeaders: nil,
                requestBodyJSON: nil, messageHistory: nil, responseBody: nil,
                underlyingError: E2EEError.encryptionFailed
            )
            failTurn(error, g: g, in: thread.id)
            session.abandonTurn(for: place, reason: error.userMessage)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }

        // A turn that started attestable never leaves unsealed, ask or no ask: if the tier resolved to third-party (or no
        // peer remains), send nothing. The question stays with its retry, and the card says the retry asks again.
        if startedAttestable, teeContext?.e2eePeer == nil || !provider.capabilities.contains(.attestation) {
            if let refusal = Self.postPrepareRefusal(policy: .confirm, acceptedDegrade: false, verdictsPending: false) {
                failTurn(LLMError(source: .provider(name: provider.name), userMessage: refusal, httpStatus: nil,
                                  url: provider.openAIBaseURL, requestHeaders: nil, requestBodyJSON: nil,
                                  messageHistory: nil, responseBody: nil, underlyingError: nil), g: g, in: thread.id)
            }
            session.abandonTurn(for: place, reason: nil)
            replies.handle(.gateWouldGoPlain(g), in: thread, context: modelContext)
            keepUnsent(in: thread)
            llm.scrollToBottomToken += 1
            return
        }

        // Held questions stay off every other place's wire. Only a phone-only turn answers phone-only questions, and
        // only its own (`answering`: the question and its release's hold).
        // One read for the turn: withheld and carried below come from the same state.
        let heldView = heldSends.read()
        let withheld = turnWithheld(in: thread, localModelID: provider.localModelID, asking: question, view: heldView)
        // Decided before the gate: a turn its own wire would refuse must not first delete the replies it replaces. Not
        // defence only: a retry's older question gets here when the held state turns unreadable during its waits.
        if !Self.wireAsks(question, in: thread, withheld: withheld) {
            session.abandonTurn(for: place, reason: nil)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }

        await ReasoningControl.classifyIfNeeded(provider, store: providers)
        // The probe above can take two seconds: the same read as after prepareTurn. No await from here to generateTurn.
        guard sentTo.stillSaved(in: providers) != nil else {
            session.abandonTurn(for: place, reason: nil)
            refuseGate(g, in: thread, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        // Another chat's turn holds the engine: nothing goes, and before the gate, so the replies it replaces stay. No
        // await from here to generateTurn's own check.
        if llm.running {
            // prepareTurn's optimistic "sealed" is this turn's; it stays only as the holder's own (same session).
            if llm.engineHolder?.ownsSession != true { session.abandonTurn(for: place, reason: nil) }
            refuseBusy(g, in: thread, provider: provider, context: modelContext, question: question)
            llm.scrollToBottomToken += 1
            return
        }
        // Deleted during the gate (another window): nothing goes, and nothing reads its rows.
        if isGone(thread) { session.abandonTurn(for: place, reason: nil); forgetChat(threadID); return }

        // The request goes out: confirm the held-back turn, or pass the gate. A turn that is no longer live sends nothing.
        let sealed = teeContext?.e2eePeer != nil
        // A title never asks: only a turn that went out with nothing asked or pending clears one.
        let titleSendClear = replies.state(in: thread.id) != .awaitingConfirm && session.sendPolicy == .allow && !pending
        let sbc = offActive ? nil : SentBeforeConfirmed.atSend(sealed: sealed, pending: pending, policy: session.sendPolicy,
                                                               record: session.attestation)
        let gateEvent: ReplyEvent = replies.state(in: thread.id) == .awaitingConfirm
            ? .confirm(g, sentBeforeConfirmed: sbc)
            : .gatePassed(g, sealed: sealed, sentBeforeConfirmed: sbc)
        // Every sealed send is recorded by its own reply row, made, timed and marked at the gate, in its save: an
        // incident's exposure reads isE2EE and timestamp, and a turn killed mid-stream went out. A question sealed
        // before keeps its mark and its time; one sealed only now is timed now with it. Taken back only when the turn
        // provably sent nothing (over-counting is safe, under-counting is not).
        let sendsSealed = sealed && !offActive
        let gateAt = Date()
        // Ids as values: the retry's commit deletes the rows it replaces, and a deleted row's fields must not be read.
        var before: [(id: UUID, row: Message, at: Date, sealed: Bool)] = []
        // The replies under the question: a retry replaces them, a Think Harder supersedes them.
        let sorted = thread.sortedMessages
        let after = question.flatMap { q in sorted.firstIndex { $0.id == q.id } }
            .map { Array(sorted[($0 + 1)...].prefix { $0.role == .assistant }) } ?? []
        // A sealed reply under an unmarked question (saved before questions were marked at the gate): the question
        // carries that earlier send's mark, at its own time, before the reply that recorded it goes.
        if let question, !question.isE2EE, after.contains(where: \.isE2EE) { question.isE2EE = true }
        if sendsSealed, let question, !question.isE2EE {
            before = ([question] + after).map { ($0.id, $0, $0.timestamp, $0.isE2EE) }
            question.isE2EE = true
            Self.time([question] + after, at: gateAt, in: thread)
        }
        // Saved before the commit: a retry's commit deletes the replies it replaces, which a failed save could not
        // bring back. Fails closed, sealed or not, when there are replies to replace (other than this turn's own row).
        // A plain fresh send has no record to save before its commit, so it has no save here (the maintainer's call,
        // 2026-12-18: consistent with "a failed gate save fails closed").
        let ownRow = replies.message(for: g, in: thread)?.id
        // Captured before the commit: what this phone turn's history carries. Unreadable: always empty, safe since a
        // phone-only retry's reply sits under its question and wireHistory drops it with the question.
        let phoneOnlyInChat = heldView?.phoneOnlyIDs(in: thread.id) ?? []
        let carried = Self.carriedIDs(local: provider.isLocal, phoneOnlyInChat: phoneOnlyInChat, withheld: withheld)
        // Only a phone turn carries held questions, never a sealed one: the refusal below restores no seal.
        assert(carried.isEmpty || !sendsSealed, "a sealed turn carried a phone-only question")
        var madeRow = false
        // The mark is on disk before the commit (which deletes the replies a retry replaces) and before the request,
        // or nothing goes: a kill never leaves a reply that saw a held question unmarked. A Think Harder, which writes
        // its row only at the end, gets its row now for that.
        if !carried.isEmpty {
            let reply = replies.message(for: g, in: thread) ?? {
                madeRow = true
                return replies.makeRow(for: g, in: thread, context: modelContext)
            }()
            if !heldSends.carried(carried, by: reply.id) {
                // As the engine refusal of a phone Think Harder: no empty row stays.
                if madeRow { replies.dropRow(for: g, in: thread, context: modelContext) }
                llm.output = ""
                failGateSave(HeldMarkNotSaved(), g: g, in: thread, provider: provider, place: place, session: session,
                             before: before, committed: false, context: modelContext, llm: llm)
                heldRevision += 1
                return
            }
        }
        if sendsSealed || after.contains(where: { $0.id != ownRow }) {
            do {
                try saveGate(modelContext)
            } catch {
                // The row made above for the carried mark goes, as on the other two failure paths.
                if madeRow { replies.dropRow(for: g, in: thread, context: modelContext) }
                llm.output = ""
                failGateSave(error, g: g, in: thread, provider: provider, place: place, session: session,
                             before: before, committed: false, context: modelContext, llm: llm)
                heldRevision += 1
                return
            }
        }
        let markBefore = question?.sentBeforeConfirmed
        if replies.handle(gateEvent, in: thread, context: modelContext, question: question).contains(where: { if case .ignoreStale = $0 { true } else { false } }) {
            Self.restore(before)
            // The row made above for the carried mark goes with the retired turn.
            if madeRow { replies.dropRow(for: g, in: thread, context: modelContext) }
            if !before.isEmpty {
                do { try modelContext.save() } catch { logger.error("Failed to save a stale gate's marks: \(error)") }
            }
            session.abandonTurn(for: place, reason: nil)
            return
        }
        if sendsSealed {
            let reply = replies.message(for: g, in: thread) ?? {
                madeRow = true   // a Think Harder writes its row at the end; this send's record is made now
                return replies.makeRow(for: g, in: thread, context: modelContext)
            }()
            let replyID = reply.id
            if !before.contains(where: { $0.id == replyID }) {
                // After every row the gate timed (a Think Harder's superseded reply included): a stable order.
                let floor = before.filter { !Self.isGone($0.row) }.map { $0.row.timestamp.addingTimeInterval(0.001) }
                    .max().map { max($0, gateAt) } ?? gateAt
                before.append((replyID, reply, reply.timestamp, reply.isE2EE))
                if reply.timestamp < floor { Self.time([reply], at: floor, in: thread) }
            }
            reply.isE2EE = true
            do {
                try saveGate(modelContext)
            } catch {
                if madeRow { replies.dropRow(for: g, in: thread, context: modelContext) }
                failGateSave(error, g: g, in: thread, provider: provider, place: place, session: session,
                             before: before, committed: true, context: modelContext, llm: llm)
                return
            }
        }
        // Past the gate: the chat's held-back turn, if this was it, is answered.
        turns[thread.id]?.gated = nil
        turns[thread.id]?.askRaised = false
        // The old reply leaves this chat's transcript at the new one's first text; a newer turn's supersession stays.
        context.onFirstText = { [weak self] in
            guard let self, self.turns[threadID]?.supersessionTurn == turn else { return }
            self.turns[threadID]?.supersession.noteText(" ")
        }

        // Read again before each request, with nothing awaited between the read and the request (`TurnGates`). A phone turn on
        // another place's session reads only its own place.
        let gates = TurnGates(session: session, place: place, sentTo: sentTo, providers: providers, seal: TurnSeal(teeContext),
                              ageAccepted: ageAccepted)
        context.seal = gates.seal
        context.roundGate = { await gates.beforeNext() }
        context.handOverGate = { gates.beforeFirst() }
        context.placeStands = { gates.placeStillSaved }
        if !offActive {
            context.retryGate = { await gates.beforeRetry() }
            context.placeLeft = { gates.placeLeft }
        }

        ReasoningControl.note(ReasoningControl.resolve(provider: provider, store: providers), for: provider)
        // Unreadable: any turn may see a held question this build can't name, so none carries tools (a search query
        // could carry its words off the phone).
        let noTools = Self.turnCarriesNoTools(phoneOnlyQuestion: phoneOnlyQuestion != nil, provider: provider,
                                              phoneOnlyInChat: phoneOnlyInChat, withheld: withheld)
            || heldView == nil
        // The turn's view, not the live flag: turned unreadable mid-turn, tools stay on for this turn only, and withheld
        // is still whole (the same view).
        let holder = UUID()
        llm.engineHolder = (holder, !offActive)   // the engine was free just above, with no await since
        let result = await llm.generateTurn(
            provider: provider,
            thread: thread,
            systemPrompt: settings.systemPrompt,
            groundingAPIKey: noTools ? nil : groundingKey,
            searchTurnedOff: noTools || settings.searchKeyTurnedOff,
            noTools: noTools,
            apiKey: apiKey,
            teeContext: teeContext,
            effort: effort,
            withheld: withheld,
            asking: question?.id,
            turn: context
        )
        if llm.engineHolder?.token == holder { llm.engineHolder = nil }
        // The early row of a phone Think Harder the engine refused (nothing ran): no empty "didn't finish" row stays.
        if madeRow, !sendsSealed, result.refused || result.busy, result.output.isEmpty,
           replies.message(for: g, in: thread) != nil {
            replies.dropRow(for: g, in: thread, context: modelContext)   // and the row's marks, once it is out of the store
            heldRevision += 1
            madeRow = false
        }
        // Provably sent nothing: refused at the engine, or the pin refused the turn's only request (the transport counts
        // every request it starts, a resend included). Otherwise nothing is taken back.
        // A refusal after its task sent bytes (a retry over a new connection) is not "sent nothing".
        let pinRefused = (result.error?.underlyingError as? GatewayPinRefused).map { !$0.afterBytes } ?? false
        let sentNothing = result.refused || pinRefused && result.requests <= 1 && result.output.isEmpty
        // A pin refusal of a later request (after a tool round or any text) is not "nothing was sent": the card makes
        // no claim about what left, and the session keeps the request's sealed state, as after bytes.
        let turnError: LLMError? = pinRefused && !sentNothing ? result.error.map {
            LLMError(source: $0.source, userMessage: NetworkFailure.other.message(provider: provider.name),
                     httpStatus: nil, url: $0.url, requestHeaders: nil, requestBodyJSON: nil, messageHistory: nil,
                     responseBody: nil, underlyingError: GatewayPinRefused(afterBytes: true))
        } : result.error
        if sendsSealed, sentNothing {
            // Also for a turn a newer one retired: safe only because generateTurn frees the engine in a defer and
            // nothing awaits between its return and here, so no newer turn has run its gate on these rows yet
            // (aTurnFreesTheEngineBeforeItReturns). Never add an await above this line.
            Self.restore(before)
            thread.invalidateSortedMessages()
            // A retired turn returns below before any other save. A failed save leaves the take-back pending.
            replies.takeBack(madeRow ? g : nil, in: thread, context: modelContext)
        }
        // "sent while near.ai's hardware was still being checked" never stands beside a card that says nothing was sent (2026-12-24). The question's
        // here, where no newer turn has marked it yet; the reply's once its row has ended.
        let neverLeft = sbc != nil && (sentNothing || result.saysNothingSent)
        if neverLeft, let question, !Self.isGone(question) { question.sentBeforeConfirmed = markBefore }
        if neverLeft { replies.takeBackSentMark(g, in: thread, context: modelContext) }
        let output = result.output
        // Engine state (cancelled, timings, debug info) is this turn's only when it ran; busy, it is another turn's.
        let ran = !result.busy
        // This call's own refusal: another turn's generate must not decide whether this one reached the engine.
        reachedEngine = !result.refused
        if reachedEngine, !answering.isEmpty {
            heldSends.asking(answering)
            heldRevision += 1
        }
        // A refused turn sent nothing: prepareTurn's optimistic `lastRequestUsedE2EE` is no request's.
        let usedE2EE = ran && !sentNothing && !offActive && session.lastRequestUsedE2EE == true
        // `generate` has already set `running = false`. Do not yield before
        // the assistant row is in SwiftData — a hop here lets SwiftUI paint
        // one frame with the streaming view gone and no persisted message,
        // which is the flash before the debug panel.
        if result.withdrawn {
            session.abandonTurn(for: place, reason: result.error?.userMessage)
        } else if ran {   // busy: the session's last request is the other turn's
            // The mark as it is now: its record may have settled while the reply was written.
            let row = Self.isGone(thread) ? nil : replies.message(for: g, in: thread)
            session.finishTurn(for: place, debugInfo: llm.lastRequestDebugInfo, error: turnError,
                               mark: row.map(\.sentBeforeConfirmed) ?? sbc, left: !neverLeft)
            if let row, !provider.isLocal, !neverLeft, !(row.content + output).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.replyEnded(g, row: row.id, at: place, in: thread.id, rows: Set(thread.messages.map(\.id)))
            }
            if sbc != nil { settleSentBeforeConfirmed(session: session, modelContext: modelContext) }
        }

        // A turn that is no longer live (a retry or think harder took over) ends silently: its ending must not reach
        // the new turn, and app events (stop, background) carry no generation.
        guard replies.live(in: thread.id) == g else { return }
        // The chat was deleted mid-answer: write nothing more for it.
        if thread.modelContext == nil || thread.isDeleted {
            replies.handle(.deleteChat, in: thread, context: modelContext)
            return
        }
        // Busy past the gate: never a silent empty reply.
        let error = result.busy ? Self.engineBusyError(for: provider) : turnError
        if let error { failTurn(error, g: g, in: thread.id) }
        // Stopped between two rounds: the card carries the block's message; the reply ends as a stream cut short, and
        // no error is booked (finishTurn above saw none).
        if error == nil, let stopped = result.stoppedBetweenRounds {
            failTurn(LLMError(source: .provider(name: provider.name), userMessage: stopped, httpStatus: nil,
                              url: provider.openAIBaseURL, requestHeaders: nil, requestBodyJSON: nil,
                              messageHistory: nil, responseBody: nil, underlyingError: nil), g: g, in: thread.id)
        }
        for event in Self.endingEvents(g, output: output, error: error, cancelled: ran && llm.cancelled,
                                       interrupted: ran && llm.interruptedThreadID == thread.id,
                                       backgroundExpired: ran && llm.backgroundTimeExpired,
                                       local: provider.isLocal, end: ran ? llm.lastTurnEnd : nil) {
            replies.handle(event, in: thread, context: modelContext)
        }
        if neverLeft { replies.takeBackSentMark(g, in: thread, context: modelContext) }
        if !carried.isEmpty, let reply = replies.message(for: g, in: thread) {
            heldSends.carried(carried, by: reply.id)
            heldRevision += 1
        }
        let ended = replies.state(in: thread.id)
        readyNotices.turnEnded(ended, in: thread.id)
        // Answered means a whole answer: a cut-off, failed or stopped turn leaves them phone-only.
        // Only what the request carried: the asked question, and a release's older questions only if they were in the
        // history it sent after its trims (an on-device eviction or maxMessages may leave them out; they stay
        // phone-only).
        let answeredNow = answering.filter { $0 == question?.id || result.sentHistory.contains($0) }
        if provider.isLocal, ended == .complete, !answeredNow.isEmpty {
            heldSends.answered(answeredNow)
            heldRevision += 1
        }
        // A release's older questions a completed request did not carry were never asked: "not sent" again (their
        // release cleared), still phone-only. asking() above marked the whole group before the trim was known. A turn
        // that did not complete has no known history (the model may have had them): they stay as they are (the
        // maintainer's call, 2026-12-19).
        let leftOut = answering.filter { $0 != question?.id && !result.sentHistory.contains($0) }
        if reachedEngine, ended == .complete, !leftOut.isEmpty {
            heldSends.end(Array(leftOut))
            heldRevision += 1
        }
        // Held questions this completed phone turn sent (after every trim) are kept: no release asks them again.
        if ran, ended == .complete, let modelID = provider.localModelID, !carried.isEmpty {
            heldSends.keptByTurn(threadID: thread.id, modelID: modelID, sent: carried.intersection(result.sentHistory))
            heldRevision += 1
        }
        if let question {
            Self.stampAsked(question, ended: ended, usedE2EE: usedE2EE, reasked: supersession.isActive, effort: effort)
        }
        // A restamped question's new reply must still sort after it. A sealed reply keeps its gate time: it is the record.
        if supersession.isActive, ended == .complete || ended == .cutOff, let question,
           let reply = replies.message(for: g, in: thread), !reply.isE2EE, reply.timestamp <= question.timestamp {
            reply.timestamp = Date()
            thread.invalidateSortedMessages()
        }
        // The Think Harder row made at its gate, stopped after text: the machine restores the old reply and writes
        // nothing on it, so it says what happened.
        if madeRow, ran, llm.cancelled, !llm.backgroundTimeExpired, llm.interruptedThreadID != thread.id, !output.isEmpty {
            replies.markStopped(g, in: thread, context: modelContext)
        }
        if ThreadActivity.replyArrived(ended) { ThreadActivity.touch(thread) }
        if let reply = replies.message(for: g, in: thread), ended.status != nil {
            if ran { reply.generatingTime = ThinkingClock.savedTime(thinking: llm.thinkingTime, turn: llm.elapsedTime) }
            // Only raised here: the gate's mark stays once a request may have left.
            reply.isE2EE = reply.isE2EE || usedE2EE
            if !reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let sources = GroundingSource.citedOrAll(in: reply.content, grounding: ran ? llm.groundingSources : [])
                reply.sourcesJSON = GroundingSource.encodedJSON(sources)
                // The first moment the turn's web-search request can be tied to the reply it produced.
                if ran {
                    llm.attachPendingOffer(
                        to: reply.id,
                        question: Self.question(answeredBy: reply, in: thread)
                            .map {
                                PendingSearchRetry(threadID: thread.id, userMessageID: $0.id, askedOf: provider)
                            }
                    )
                }
                ChatSearchService.shared.didWrite(reply)
            }
            do { try modelContext.save() } catch { logger.error("Failed to save the reply: \(error)") }
        }
        if let reply = replies.message(for: g, in: thread) {
            requestTitleIfDue(after: reply, ended: ended, in: thread, provider: provider, apiKey: apiKey, place: place,
                              sendClear: titleSendClear, settings: settings, session: session, llm: llm,
                              modelContext: modelContext, providers: providers)
        }
        // Only a plain on-device turn abandoned in the background is asked again on return.
        if ran, !replies.resumeArmed(in: thread.id) { llm.interruptedThreadID = nil }

        llm.scrollToBottomToken += 1
        // Verification bookkeeping that used to sit in a pre-save yield.
        await Task.yield()
    }

    // MARK: Generated titles (docs/CHAT_TITLES.md)

    static func titleTurnEnd(_ ended: ReplyState) -> ChatTitleTrigger.TurnEnd {
        switch ended {
        case .complete: .complete
        case .stopped, .interrupted: .cancelled
        default: .failed
        }
    }

    /// Completed assistant replies with text, oldest first; a row from before V3 (no status) is complete.
    static func completedReplies(in thread: Thread) -> [Message] {
        thread.sortedMessages.filter {
            $0.role == .assistant && ($0.statusRaw == nil || $0.statusRaw == ReplyStatus.complete.rawValue)
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Why a title request sends nothing now. `owe`: a later clear reply asks for it; `drop`: never at this place again.
    private enum TitleStop { case owe, drop }

    /// The title's gate, nil to send: never weaker than the turn's path (an attested model goes sealed or not at all),
    /// never an ask. Read when the title falls due and again as the first step of the task that sends it.
    /// `sealedTo`: the record the request in hand was built on (`SentBeforeConfirmed.recordKey`); it goes only while that
    /// is still the session's.
    private func titleStop(_ provider: Provider, apiKey: String, place: ConfidentialSession.TurnPlace,
                           session: ConfidentialSession, providers: ProviderStore, sealedTo: String? = nil) -> TitleStop? {
        // Unreadable held state: a title would carry the chat's history (fail closed).
        if heldSends.unreadable { return .drop }
        guard session.ownsTurn(place), session.sendPolicy == .allow, !session.sendPending else { return .owe }
        // The turn's address and key, after its whole stream (and, on a retry, a stay in the background): a place
        // edited, re-keyed or deleted since is asked for no title.
        guard SendTap.Place(provider, key: apiKey).stillSaved(in: providers) != nil else { return .drop }
        if provider.capabilities.contains(.attestation) {
            // Nobody is asked for a title: a record past its hour, or whose key a send refused, waits for the next one.
            guard session.currentTEEContext()?.e2eePeer != nil, !session.heldPinRefused,
                  let record = session.attestation, !session.recordExpired(record) else { return .owe }
            // Never pass on a newer record what was sealed to the one before it.
            if let sealedTo, sealedTo != SentBeforeConfirmed.recordKey(for: record) { return .owe }
        }
        return nil
    }

    /// Failures are silent: no error card, no `lastError`, no retry. The chat keeps `ThreadListTitle`'s rule.
    private func requestTitleIfDue(after reply: Message, ended: ReplyState, in thread: Thread, provider: Provider,
                                   apiKey: String, place: ConfidentialSession.TurnPlace, sendClear: Bool,
                                   settings: AppSettings, session: ConfidentialSession, llm: ChatGeneration,
                                   modelContext: ModelContext, providers: ProviderStore) {
        // 1.2.0 (the maintainer 2026-12-10): no generated title on the device; the shared LiteRT engine paid for it in turns or
        // memory (ChatTitleRequestTests.anOnDeviceChatAsksNoTitle). The chat keeps its first-words title.
        guard !provider.isLocal else { return }
        // Unreadable held state: a title would carry the chat's history (fail closed).
        guard !heldSends.unreadable else { return }
        let completed = Self.completedReplies(in: thread)
        let state = ChatTitleTrigger.State(
            turnEnd: Self.titleTurnEnd(ended), completedReplies: completed.count,
            storedTitle: thread.title, source: thread.titleSource, settingOn: settings.generatedTitlesEnabled,
            sendClear: sendClear, triedThisLaunch: Self.titlesTried.contains(thread.id),
            owed: Self.titlesOwed.contains(thread.id))
        if ChatTitleTrigger.shouldOwe(state) { Self.titlesOwed.insert(thread.id); return }
        guard ChatTitleTrigger.shouldRequest(state) else { return }
        // A failed check sends nothing; it must never fall back to a weaker path.
        if let stop = titleStop(provider, apiKey: apiKey, place: place, session: session, providers: providers) {
            if stop == .owe { Self.titlesOwed.insert(thread.id) }
            return
        }
        var tee: TEEContext?
        if provider.capabilities.contains(.attestation) {
            guard let fresh = session.currentTEEContext(), fresh.e2eePeer != nil else { Self.titlesOwed.insert(thread.id); return }
            tee = fresh
        }
        Self.titlesTried.insert(thread.id)
        let wasOwed = Self.titlesOwed.remove(thread.id) != nil
        let make = makeTitleTransport ?? { ChatTitleRequest.liveTransport(provider: $0, apiKey: $1, teeContext: $2) }
        guard var transport = make(provider, apiKey, tee) else { return }
        let sealedTo = tee.map { SentBeforeConfirmed.recordKey(for: $0.attestation) }
        if var http = transport as? HTTPTransport {
            let stops: @MainActor @Sendable () async -> Bool = { [weak self, weak session, weak providers] in
                guard let self, let session, let providers else { return true }
                return self.titleStop(provider, apiKey: apiKey, place: place, session: session, providers: providers, sealedTo: sealedTo) != nil
            }
            http.stopsBeforeFirst = stops
            http.stopsBeforeNext = stops
            transport = http
        }
        // A question still held for the phone, or a phone reply that saw one, is not the chat's first words to anyone else.
        let onWire = HeldSendStore.wireHistory(thread.sortedMessages,
                                               withheld: heldSends.withheld(in: thread.id, localModelID: nil))
        let onWireIDs = Set(onWire.map(\.id))
        let firstUserText = onWire.first { $0.role == .user }?.content ?? ""
        let firstReply = completed.first { onWireIDs.contains($0.id) }?.content ?? reply.content
        let threadID = thread.id
        let replyID = reply.id
        let sealed = tee?.e2eePeer != nil
        let retry: () -> Void = { [weak self] in
            Self.titlesTried.remove(threadID)
            Self.titlesRetried.insert(threadID)
            self?.requestTitleIfDue(after: reply, ended: ended, in: thread, provider: provider, apiKey: apiKey, place: place,
                                    sendClear: sendClear, settings: settings, session: session, llm: llm,
                                    modelContext: modelContext, providers: providers)
        }
        let endBackground = titleBackgroundTime("chat title")
        titleTask = Task(priority: .utility) { [weak self, weak llm, weak session, weak providers] in
            defer { endBackground() }
            // The gate again: this task starts later than the read above. No await from here to the request.
            let stop: TitleStop? = if let self, let session, let providers {
                self.titleStop(provider, apiKey: apiKey, place: place, session: session, providers: providers, sealedTo: sealedTo)
            } else { .drop }
            if let stop {
                Self.titlesTried.remove(threadID)
                if stop == .owe || wasOwed { Self.titlesOwed.insert(threadID) }
                return
            }
            let outcome = await ChatTitleRequest.run(transport, provider: provider, threadID: threadID, sealed: sealed,
                                                     firstUserText: firstUserText, firstReply: firstReply)
            llm?.titleRequestDebugInfo[threadID] = TitleRequestDebug(replyID: replyID, info: outcome.debugInfo)
            if outcome.lostOnTheWay, !Self.titlesRetried.contains(threadID) { self?.pendingTitleRetry = retry }
            guard let text = outcome.reply, let title = ChatTitleSanitiser.title(from: text) else { return }
            Self.storeTitle(title, threadID: threadID, in: modelContext)
        }
    }

    /// Checked against the row as it is NOW: a rename or import that landed while the request ran wins.
    static func storeTitle(_ title: String, threadID: UUID, in context: ModelContext) {
        let descriptor = FetchDescriptor<Thread>(predicate: #Predicate { $0.id == threadID })
        guard let thread = try? context.fetch(descriptor).first, !thread.isDeleted,
              let write = ChatTitleWrite.apply(generated: title, storedTitle: thread.title, source: thread.titleSource)
        else { return }
        thread.title = write.title
        thread.titleSource = write.source
        do { try context.save() } catch { logger.error("Failed to save the chat title: \(error)") }
    }

    // MARK: Held send ( 4a)

    /// Which questions wait for which phone model; persisted, so a relaunch mid-download keeps them. Tests inject.
    @ObservationIgnored var heldSends = HeldSendStore() { didSet { replies.heldSends = heldSends } }
    /// Bumped on every hold change: the store is not observable, the line under the chat is.
    private(set) var heldRevision = 0
    /// Whether a phone model's file is on the phone (not downloading, not deleted). Tests inject.
    @ObservationIgnored var phoneModelInstalled: (String) -> Bool = { id in
        LocalModelCatalog.model(id: id).map(LocalModelStorage.isInstalled) ?? false
    }
    /// Whether a phone model's download is running or will restart (`LocalModelDownloader.willArrive`). Tests inject.
    @ObservationIgnored var phoneModelArriving: @MainActor (String) -> Bool = { id in
        LocalModelDownloader.shared.willArrive(id)
    }
    /// Whether a question may wait for its model's download. Tests inject.
    @ObservationIgnored var holdsOffered = FirstRunRedesign.isOn
    /// Counts stops of each phone download; the app's one is wired at the app entry. Tests inject.
    @ObservationIgnored var heldStops = HeldSendStops.shared
    /// Whether this phone can ever run a phone model (a retired id: never). Tests inject.
    @ObservationIgnored var phoneModelCanRun: (String) -> Bool = { id in LocalModelCatalog.model(id: id) != nil }

    /// Questions created in this launch: while the held state is unreadable, only one of these may leave the phone.
    private(set) var askedThisLaunch: Set<UUID> = []

    /// What a turn asking `question` must not carry (HeldSendStore.withheld). Unreadable state fails closed: every turn,
    /// a phone one too, carries only its own question and no other row (no reply either); off the phone, only a
    /// question created in this launch.
    func turnWithheld(in thread: Thread, localModelID: String?, asking question: Message?) -> Set<UUID> {
        turnWithheld(in: thread, localModelID: localModelID, asking: question, view: heldSends.read())
    }

    /// `view`: the turn's one read of the held-send state (HeldSendStore.read); nil is unreadable.
    func turnWithheld(in thread: Thread, localModelID: String?, asking question: Message?,
                      view: HeldSendStore.State?) -> Set<UUID> {
        if let view { return view.withheld(in: thread.id, localModelID: localModelID) }
        let keep = question.flatMap { mayLeaveWhileUnreadable($0, local: localModelID != nil) ? $0.id : nil }
        return Set(thread.messages.filter { $0.id != keep }.map(\.id))
    }

    /// THE rule while held state is unreadable: a question from before this launch never leaves the phone. Every
    /// control that would ask one again keys off this (questionsThatMayNotLeave); never add a second rule.
    func mayLeaveWhileUnreadable(_ question: Message, local: Bool) -> Bool {
        local || !heldSends.unreadable || askedThisLaunch.contains(question.id)
    }

    /// The chat's questions `mayLeaveWhileUnreadable` refuses (a phone-only one retries on its phone model instead):
    /// no retry, Think Harder or alert resend is drawn for them, and the composer shows the unreadable line.
    func questionsThatMayNotLeave(in thread: Thread, local: Bool) -> Set<UUID> {
        guard heldSends.unreadable, !local else { return [] }
        let phoneOnly = Set(heldSends.phoneOnly.map(\.messageID))
        return Set(thread.messages.filter {
            $0.role == .user && !phoneOnly.contains($0.id) && !mayLeaveWhileUnreadable($0, local: local)
        }.map(\.id))
    }

    /// Think Harder on the chat's newest reply: offered only when its question may leave.
    func thinkHarderMayAsk(in thread: Thread?, providers: ProviderStore) -> Bool {
        guard let thread, let reply = thread.sortedMessages.last, reply.role == .assistant,
              let question = Self.question(answeredBy: reply, in: thread) else { return true }
        return !questionsThatMayNotLeave(in: thread, local: providers.activeProvider?.isLocal == true)
            .contains(question.id)
    }

    /// The ordinary retry (error card, "send anyway", re-verify resend) exists only for the chat's newest question
    /// with nothing but its own replies after it.
    static func ordinaryRetryAllowed(_ question: Message, in thread: Thread) -> Bool {
        let sorted = thread.sortedMessages
        guard question.role == .user, let at = sorted.firstIndex(where: { $0.id == question.id }) else { return false }
        return sorted[(at + 1)...].allSatisfy { $0.role == .assistant }
    }

    /// The question the error card retries: the failed turn's, only while the ordinary retry is offered for it (and
    /// `retry` would send it: never a retry that silently does nothing). A chat that asked this launch retries only the
    /// question it last asked (gone: none); one that did not (a malformed reply from before) its last question.
    func errorRetryQuestionID(in thread: Thread, providers: ProviderStore) -> UUID? {
        _ = heldRevision
        let sorted = thread.sortedMessages
        let asked: Message?
        if let last = turns[thread.id]?.question {
            asked = sorted.first { $0.id == last.id }
        } else {
            asked = sorted.last { $0.role == .user }
        }
        guard let asked, Self.ordinaryRetryAllowed(asked, in: thread),
              mayLeaveWhileUnreadable(asked, local: providers.activeProvider?.isLocal == true) else {
            return nil
        }
        return asked.id
    }

    /// "remove" on a phone-only question that can go nowhere (HeldRows.removable): it and its own replies are deleted.
    func removeQuestion(_ question: Message, in thread: Thread, modelContext: ModelContext,
                        hasPhonePlace: (String) -> Bool) {
        guard heldRows(in: thread, hasPhonePlace: hasPhonePlace).removable.contains(question.id) else { return }
        let sorted = thread.sortedMessages
        guard let at = sorted.firstIndex(where: { $0.id == question.id }) else { return }
        let doomed = [question] + sorted[(at + 1)...].prefix(while: { $0.role == .assistant })
        ChatSearchService.shared.didDelete(messageIDs: doomed.map(\.id))
        do { try MessageDeletion.deleteAndSave(Array(doomed), in: modelContext, held: heldSends) } catch {
            logger.error("Failed to save a removed question: \(error)")
        }
        thread.invalidateSortedMessages()
        heldRevision += 1
    }

    func removeQuestion(_ question: Message, in thread: Thread, modelContext: ModelContext, providers: ProviderStore) {
        removeQuestion(question, in: thread, modelContext: modelContext,
                       hasPhonePlace: { id in providers.providers.contains { $0.localModelID == id } })
    }

    /// What takeHeldRelease hands out; the caller passes it to `retry(release:)`, and nothing else ever does.
    struct HeldRelease {
        let question: Message
        let held: HeldSendStore.Held
        /// `HeldSendStops.count` at the take.
        let stops: Int
        let installed: (String) -> Bool

        /// The model's file is still on the phone and its download has not stopped since the take.
        func stillWaited(_ stops: HeldSendStops) -> Bool {
            installed(held.modelID) && stops.count(for: held.modelID) == self.stops
        }
    }

    /// `.holdUntilDownloaded`: the question is saved in the chat with no reply row, and the composer clears.
    func hold(currentThread: inout Thread?, modelContext: ModelContext, modelID: String) {
        // A hold that cannot be saved would leave an ordinary question the next retry sends anywhere: the draft stays.
        guard !hasNothingToSend, imagesLoading == 0 else { return }
        if heldSends.unreadable {
            // One line: the composer's held line already says it for this chat.
            if currentThread.flatMap({ heldLine(in: $0, fraction: nil, activeModelID: modelID) }) == nil {
                imageNote = HeldSendStore.Copy.heldUnreadable
            }
            return
        }
        if let thread = currentThread, replies.state(in: thread.id).isLive { return }
        let madeThread = currentThread == nil
        if currentThread == nil {
            let newThread = Thread()
            currentThread = newThread
            modelContext.insert(newThread)
        }
        guard let thread = currentThread else { return }
        // Made outside the chat until its mark is written: a refused hold leaves no row in the chat, new or existing.
        let held = Message(role: .user, content: prompt)
        // The mark before the row: a row saved without it is an ordinary question any place may be sent. A mark that
        // could not be written holds nothing: the draft stays, and the store fails closed from here.
        heldSends.hold(messageID: held.id, threadID: thread.id, modelID: modelID)
        guard !heldSends.unreadable else {
            heldSends.forgetRefusedHold(messageID: held.id)   // not held: a later write that lands must not hold it
            if madeThread { modelContext.delete(thread); currentThread = nil }
            imageNote = HeldSendStore.Copy.heldUnreadable
            return
        }
        held.thread = thread
        for (index, image) in pendingImages.enumerated() {
            modelContext.insert(ImageAttachment(id: UUID(), messageID: held.id, index: index, mimeType: image.mimeType,
                                                width: image.width, height: image.height,
                                                data: image.data, thumbnail: image.thumbnail))
        }
        prompt = ""
        pendingImages = []
        imageNote = nil
        sendMessage(held, modelContext: modelContext)
        do { try modelContext.save() } catch { logger.error("Failed to save a held question: \(error)") }
        ChatSearchService.shared.didWrite(held)
        turns[thread.id]?.releasingModelID = nil
        heldRevision += 1
    }

    /// Once per launch: a phone-only mark or hold whose row is gone (a kill between the mark and the row) goes.
    func dropOrphanedHolds(in context: ModelContext) {
        // Never on evidence from the empty stand-in store: every row would read as gone (TeemoonApp.storeOpenFailure).
        guard !orphansChecked, !heldSends.unreadable, TeemoonApp.storeOpenFailure == nil else { return }
        // Conservative: not while any row's insert or delete is pending (a delete not yet saved, a take-back kept
        // pending). A pending delete reads as gone, and a failed save or a kill would then leave the row stored and
        // unmarked; a pending insert is seen by this context but not yet stored, so it waits too. Not checked: the next
        // call (a turn's end) tries again. A pending field edit changes no row's existence and does not hold it off.
        guard context.insertedModelsArray.isEmpty, context.deletedModelsArray.isEmpty else { return }
        let marked = Array(Set(heldSends.phoneOnly.map(\.messageID) + heldSends.all.flatMap(\.messageIDs)))
        guard let rows = try? context.fetch(FetchDescriptor<Message>(predicate: #Predicate { marked.contains($0.id) }))
        else { return }
        orphansChecked = true
        let present = Set(rows.map(\.id))
        let gone = marked.filter { !present.contains($0) }
        guard !gone.isEmpty else { return }
        heldSends.drop(messageIDs: gone)
        heldRevision += 1
    }

    /// "sends when gemma is ready · 37%" while held, "gemma is ready — sending" once released; nil otherwise. A question
    /// no turn carried says "not sent" on its own row (heldRows), never here. `fraction` is the arriving `activeModelID`'s.
    func heldLine(in threadID: UUID, fraction: Double?, activeModelID: String? = nil) -> String? {
        _ = heldRevision
        // Unreadable: nothing can say what waits (holds read as none), so every chat says so, the phone's too (the
        // maintainer's call, 2026-12-19); and no hold is released (takeHeldRelease), so never promise a send.
        if heldSends.unreadable { return HeldSendStore.Copy.heldUnreadable }
        let holds = heldSends.all.filter { $0.threadID == threadID }
        if let held = holds.first(where: { $0.modelID == activeModelID }) ?? holds.first {
            let shown = activeModelID == nil || held.modelID == activeModelID ? fraction : nil
            return HeldSendStore.Copy.waiting(name: HeldSendStore.shortName(ofModelID: held.modelID), fraction: shown)
        }
        if let releasing = turns[threadID]?.releasingModelID {
            return HeldSendStore.Copy.sending(name: HeldSendStore.shortName(ofModelID: releasing))
        }
        return nil
    }

    /// The composer's line for `thread`: the unreadable line also whenever it has a question that may not leave.
    func heldLine(in thread: Thread, fraction: Double?, activeModelID: String?) -> String? {
        if !questionsThatMayNotLeave(in: thread, local: activeModelID != nil).isEmpty {
            return HeldSendStore.Copy.heldUnreadable
        }
        return heldLine(in: thread.id, fraction: fraction, activeModelID: activeModelID)
    }

    /// The held question to ask now, at most once: no turn is live in any chat (one engine; a retry would stop it, and
    /// an older turn can outlive the newest), the active model is the one it waits for and its file is on the phone.
    /// One per call; the next waits for this turn to end. The caller sends it through the ordinary retry (and its gate).
    /// A hold whose messages are gone is dropped.
    func takeHeldRelease(activeModelID: String?, installed: @escaping (String) -> Bool,
                         in context: ModelContext) -> HeldRelease? {
        // Unreadable: its clear can't be written, so the same question would be released after every turn.
        // Never on the empty stand-in store: every hold's question would read as gone and be cleared.
        guard TeemoonApp.storeOpenFailure == nil,
              !heldSends.unreadable, generatingThreadID == nil, !replies.isLiveAnywhere, let activeModelID,
              installed(activeModelID) else { return nil }
        // A chat on its way out (hidden, store delete pending) releases nothing; a restore lets it again.
        for held in heldSends.all where held.modelID == activeModelID && !replies.state(in: held.threadID).isLive
            && !deletedChats.contains(held.threadID) {
            heldRevision += 1
            // A clear that did not land releases nothing: the hold stays (in memory, for the next write), never
            // dropped while its question goes.
            guard heldSends.clear(threadID: held.threadID, modelID: held.modelID) else {
                heldSends.restore(held)
                return nil
            }
            guard let question = held.messageIDs.reversed().lazy.compactMap({ Self.message(id: $0, in: context) }).first
            else { continue }
            return HeldRelease(question: question, held: held, stops: heldStops.count(for: held.modelID),
                               installed: installed)
        }
        return nil
    }

    /// The newest turn ended: every chat's "sending" line goes whose release is no longer live.
    func heldReleaseSettled() {
        for id in turns.keys where turns[id]?.releasingModelID != nil
            && generatingThreadID != id && !replies.state(in: id).isLive {
            turns[id]?.releasingModelID = nil
        }
    }

    /// The caller's prepareSend for a release taken just now: anything but ready ends it "not sent" (no alert, no
    /// pending retry that a later "send anyway" would send wherever is active then).
    func releaseMayStart(_ release: HeldRelease, prep: SendPrep) -> Bool {
        guard prep != .ready else { return true }
        endHeld(release.held.messageIDs)
        return false
    }

    /// A phone-only question whose turn could not begin: no hold, a "not sent" line and its row's retry on its model.
    private func endHeld(_ messageIDs: [UUID]) {
        heldSends.end(messageIDs)
        heldRevision += 1
    }

    /// HeldSendStops ended holds (a stopped download): the lines redraw. The questions stay unsent, each with its row's
    /// retry on its own phone model (heldRows), never the ordinary retry.
    func heldSendsChanged() { heldRevision += 1 }

    /// The chat's last message is a question with no reply, no live turn and no hold: it is unsent, and offers the
    /// retry. Nil otherwise, or when `retry` would send nothing (unreadable state). A phone-only question no turn carried
    /// is heldRows' wherever it sits.
    func unsentQuestionID(in thread: Thread, providers: ProviderStore) -> UUID? {
        _ = heldRevision
        guard generatingThreadID != thread.id, !replies.state(in: thread.id).isLive else { return nil }
        let held = Set(heldSends.all.filter { $0.threadID == thread.id }.flatMap(\.messageIDs))
        if let last = thread.sortedMessages.last, last.role == .user, !held.contains(last.id),
           mayLeaveWhileUnreadable(last, local: providers.activeProvider?.isLocal == true) { return last.id }
        return nil
    }

    /// What the transcript draws for phone-only questions: "not sent" on each row no turn carried, and "retry on <model>"
    /// on every one not held, or held for a model already on the phone (none while a turn is live in the chat, none
    /// when no place runs its model).
    struct HeldRows: Equatable {
        /// Every phone-only question in the chat: their rows' retry is this type's alone.
        var phoneOnly: Set<UUID> = []
        var notSent: Set<UUID> = []
        /// Question id -> "retry on gemma 4 e2b", for each phone-only question that offers its retry now.
        var retryLabels: [UUID: String] = [:]
        /// Replies no other place is sent: "kept on this phone" under each.
        var keptOnPhone: Set<UUID> = []
        /// Questions a completed phone turn sent as history (HeldSendStore.keptByTurn): "kept on this phone", no retry.
        var keptQuestions: Set<UUID> = []
        /// Question id -> its line, for a question whose phone model this phone can never run (no retry).
        var cannotRun: [UUID: String] = [:]
        /// Questions that can go nowhere now (not sent, or a model this phone can never run): "remove" on their rows.
        var removable: Set<UUID> = []
        /// ChatViewModel.questionsThatMayNotLeave: no row offers their retry, a cut-off reply's neither.
        var mayNotLeave: Set<UUID> = []

        /// Whether the row (or the reply under it) offers a retry of `questionID`. `ordinary`: what a row that is not
        /// phone-only would decide (a failed last question, the unsent newest one).
        func offersRetry(_ questionID: UUID, ordinary: Bool) -> Bool {
            if mayNotLeave.contains(questionID) { return false }
            return phoneOnly.contains(questionID) ? retryLabels[questionID] != nil : ordinary
        }

        /// What one transcript row draws (ConversationView renders this and decides nothing else).
        struct Row: Equatable {
            /// The question the row's retry asks again; nil: no retry.
            var retryOf: UUID?
            var retryLabel: String?
            var notSent: Bool
            var keptOnPhone: Bool = false
            var keptQuestion: Bool = false
            var cannotRun: String? = nil
            var removable: Bool = false
            /// The note MessageView draws under a question: "not sent", the retry, both, a model that can't run, or nil.
            var note: String? {
                cannotRun ?? (keptQuestion ? HeldSendStore.Copy.keptOnPhone
                    : HeldSendStore.Copy.rowNote(notSent: notSent, retryLabel: retryOf == nil ? nil : retryLabel))
            }
        }

        /// `ordinary`: the row's own retry were it not phone-only. `didntFinishOf`: the question before the row when the
        /// row is the newest reply and did not finish (it offers that question's retry).
        func row(_ messageID: UUID, ordinary: Bool, didntFinishOf questionID: UUID?) -> Row {
            let own = offersRetry(messageID, ordinary: ordinary)
            let question = own ? nil : questionID.flatMap { offersRetry($0, ordinary: true) ? $0 : nil }
            let target = own ? messageID : question
            return Row(retryOf: target, retryLabel: retryLabels[target ?? messageID], notSent: notSent.contains(messageID),
                       keptOnPhone: keptOnPhone.contains(messageID), keptQuestion: keptQuestions.contains(messageID),
                       cannotRun: cannotRun[messageID],
                       removable: removable.contains(messageID))
        }
    }

    /// `hasPhonePlace`: whether a place runs that phone model now (its retry has somewhere to go). `installed`: whether
    /// its file is on the phone (nil: `phoneModelInstalled`); a hold for an installed model waits on another place
    /// being active, and its row offers the retry instead of nothing.
    /// `local`: the active place is a phone model (an unreadable state then refuses no question).
    func heldRows(in thread: Thread, hasPhonePlace: (String) -> Bool, installed: ((String) -> Bool)? = nil,
                  local: Bool = false) -> HeldRows {
        let isInstalled = installed ?? phoneModelInstalled
        _ = heldRevision
        let live = generatingThreadID == thread.id || replies.state(in: thread.id).isLive
        let present = Set(thread.messages.map(\.id))
        let held = Set(heldSends.all.filter { $0.threadID == thread.id }.flatMap(\.messageIDs))
        var rows = HeldRows()
        rows.mayNotLeave = questionsThatMayNotLeave(in: thread, local: local)
        for entry in heldSends.phoneOnly where entry.threadID == thread.id && present.contains(entry.messageID) {
            rows.phoneOnly.insert(entry.messageID)
            if live { continue }
            if entry.kept == true {
                rows.keptQuestions.insert(entry.messageID)
                continue
            }
            if let modelID = entry.modelID, !phoneModelCanRun(modelID) {
                rows.cannotRun[entry.messageID] = HeldSendStore.Copy.cannotRun(name: HeldSendStore.shortName(ofModelID: modelID))
                rows.removable.insert(entry.messageID)
                continue
            }
            if entry.ended {
                rows.notSent.insert(entry.messageID)
                rows.removable.insert(entry.messageID)
            }
            if let modelID = entry.modelID, !held.contains(entry.messageID) || isInstalled(modelID), hasPhonePlace(modelID) {
                let name = LocalModelCatalog.model(id: modelID)?.displayName.lowercased() ?? HeldSendStore.shortName(ofModelID: modelID)
                rows.retryLabels[entry.messageID] = HeldSendStore.Copy.retry(on: name)
            }
        }
        // A held question is phone-only even with no entry yet: its row waits, it offers nothing.
        rows.phoneOnly.formUnion(held.intersection(present))
        let offWire = heldSends.withheld(in: thread.id, localModelID: nil)
        if !offWire.isEmpty {
            let sorted = thread.sortedMessages
            let onWire = Set(HeldSendStore.wireHistory(sorted, withheld: offWire).map(\.id))
            rows.keptOnPhone = Set(sorted.filter { $0.role == .assistant && !onWire.contains($0.id) }.map(\.id))
        }
        return rows
    }

    func heldRows(in thread: Thread, providers: ProviderStore) -> HeldRows {
        heldRows(in: thread, hasPhonePlace: { id in providers.providers.contains { $0.localModelID == id } },
                 local: providers.activeProvider?.isLocal == true)
    }

    /// The release's turn found another place active, or its download stopped since the take: nothing is sent. It holds
    /// again only if it still waits for a file on the phone; otherwise it stays unsent.
    private func holdAgain(_ release: HeldRelease, turn: Int, llm: ChatGeneration) {
        // A kept question is neither held again nor "not sent": a completed phone turn already sent it.
        var rest = release.held
        rest.messageIDs.removeAll { heldSends.isKept($0) }
        // Not waited for any more: "not sent" on its rows, or a question mid-history would be left with no retry.
        if !rest.messageIDs.isEmpty {
            if release.stillWaited(heldStops) { heldSends.restore(rest) } else { heldSends.end(rest.messageIDs) }
        }
        turns[release.held.threadID]?.releasingModelID = nil
        heldRevision += 1
        if latestTurn == turn {
            llm.waitingForVerification = false
            generatingThreadID = nil
        }
    }

    private static func message(id: UUID, in context: ModelContext) -> Message? {
        var fetch = FetchDescriptor<Message>(predicate: #Predicate { $0.id == id })
        fetch.fetchLimit = 1
        return (try? context.fetch(fetch))?.first
    }

    private func sendMessage(_ message: Message, modelContext: ModelContext) {
        onPlayHaptic?()
        modelContext.insert(message)
        message.thread?.invalidateSortedMessages()
    }
}
