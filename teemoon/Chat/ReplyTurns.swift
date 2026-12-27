//
//  ReplyTurns.swift
//  teemoon
//
//  Applies ReplyMachine effects to the store: one machine per chat, generation ids for reply rows. Only this type
//  writes Message.statusRaw. Effects that belong to the composer or the screen are handed back to the caller.
//

import Foundation
import Observation
import SwiftData
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "reply")

@MainActor @Observable
final class ReplyTurns {
    /// The held-send store rows' marks are dropped from, after a delete's save (ChatViewModel.heldSends sets it).
    @ObservationIgnored var heldSends = HeldSendStore()
    /// handle's saves. Tests only.
    @ObservationIgnored var save: (ModelContext) throws -> Void = { try $0.save() }
    /// Take-backs whose own save failed: their rows' marks drop with the next save that lands.
    @ObservationIgnored private var pendingTakeBacks: Set<UUID> = []

    /// Every save of this type: a pending take-back lands with it, and its row's marks go then.
    private func persist(_ context: ModelContext) throws {
        try save(context)
        if !pendingTakeBacks.isEmpty {
            heldSends.drop(messageIDs: Array(pendingTakeBacks))
            pendingTakeBacks.removeAll()
        }
    }
    @ObservationIgnored private var machines: [UUID: ReplyMachine] = [:]
    @ObservationIgnored private var lastIssued = 0
    @ObservationIgnored private var messageIDs: [ReplyGeneration: UUID] = [:]
    @ObservationIgnored private var generations: [UUID: ReplyGeneration] = [:]
    /// Reply rows of live generations: the streaming view draws these, the transcript must not.
    private(set) var liveRowIDs: Set<UUID> = []
    /// Gate events a newer turn made stale (a retired turn's gatePassed or confirm). Tests read it.
    @ObservationIgnored private(set) var staleGates = 0

    func newGeneration() -> ReplyGeneration {
        lastIssued += 1
        return ReplyGeneration(lastIssued)
    }

    /// A stable generation id for a stored row, so a retry or think harder can name what it replaces.
    func generation(of message: Message) -> ReplyGeneration {
        if let g = generations[message.id] { return g }
        let g = newGeneration()
        generations[message.id] = g
        messageIDs[g] = message.id
        return g
    }

    /// The rows the transcript draws: never a live generation's (its stored row reads "didn't finish" until it ends).
    /// Nor an empty failed reply while the chat's error card stands: one failure block, and the retry is the question's. Nor
    /// while its retry is on its way: drawn from the tap to the gate, "didn't finish" came and went over the waiting chip.
    func transcriptRows(_ messages: [Message]) -> [Message] {
        messages.filter { !liveRowIDs.contains($0.id) && !saidByTheCard($0, isLast: $0.id == messages.last?.id) }
    }
    /// Whether the chat shows a failed turn's error card.
    @ObservationIgnored var showsCard: (UUID) -> Bool = { _ in false }
    /// A row with words, or with a mark about the check, always stays.
    private func saidByTheCard(_ row: Message, isLast: Bool) -> Bool {
        let ends: [ReplyStatus] = [.failed, .interrupted, .decryptFailed]
        guard isLast, row.role == .assistant, ends.contains(where: { $0.rawValue == row.statusRaw }),
              row.sentBeforeConfirmed == nil, let chat = row.thread?.id, showsCard(chat) || isRetrying(in: chat) else { return false }
        return row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A turn is under way and nobody is being asked about it.
    private func isRetrying(in threadID: UUID) -> Bool {
        let state = self.state(in: threadID)
        return state.isLive && state != .awaitingConfirm
    }

    func state(in threadID: UUID) -> ReplyState { machines[threadID]?.state ?? .idle }
    func live(in threadID: UUID) -> ReplyGeneration? { machines[threadID]?.live }
    /// Some chat has a live reply (requesting, streaming or held back by the ask).
    var isLiveAnywhere: Bool { machines.values.contains { $0.state.isLive } }
    func takesEngine(besides threadID: UUID) -> Bool {
        machines.contains { $0.key != threadID && $0.value.state.isLive && $0.value.state != .awaitingConfirm }
    }
    func forget(_ threadID: UUID) { machines[threadID] = nil }
    /// The live generation's row, made now when the machine writes it only at the end (a Think Harder): a sealed
    /// send's record exists from its gate. The machine's later writes land on it, but not the gate's mark, which found no row: it comes with the row.
    func makeRow(for g: ReplyGeneration, in thread: Thread, context: ModelContext) -> Message {
        if let row = message(for: g, in: thread) { return row }
        let row = Message(role: .assistant, content: "", thread: thread)
        row.statusRaw = ReplyStatus.interrupted.rawValue
        row.sentBeforeConfirmed = machines[thread.id]?.sentMark(of: g)
        context.insert(row)
        messageIDs[g] = row.id
        generations[row.id] = g
        liveRowIDs.insert(row.id)
        thread.invalidateSortedMessages()
        return row
    }
    /// A row `makeRow` made, stopped by the user after text: the machine restores the old reply and writes nothing on
    /// it, so it reads "stopped", never "didn't finish".
    func markStopped(_ g: ReplyGeneration, in thread: Thread, context: ModelContext) {
        guard let row = message(for: g, in: thread), row.statusRaw == ReplyStatus.interrupted.rawValue else { return }
        row.statusRaw = ReplyStatus.stopped.rawValue
        thread.invalidateSortedMessages()
        do { try context.save() } catch { logger.error("Failed to save a stopped row: \(error)") }
    }
    /// A row `makeRow` made for a send that provably sent nothing.
    func dropRow(for g: ReplyGeneration, in thread: Thread, context: ModelContext) {
        guard let row = message(for: g, in: thread) else { return }
        let rowID = row.id
        if context.insertedModelsArray.contains(where: { ($0 as? Message)?.id == rowID }) {
            // Never in the store: cancelling the insert needs no save. Never save it first (deleteAndSave's pre-save
            // would write an empty row, or fail and leave it pending with nothing mapping it).
            unmap(g, rowID)
            MessageDeletion.delete([row], in: context)
            context.processPendingChanges()   // thread.messages drops it now: no empty row draws before a save
            heldSends.drop(messageIDs: [rowID])
        } else {
            // Unmapped only once its delete saved: a failed save leaves it mapped, never a stray row.
            do {
                try MessageDeletion.deleteAndSave([row], in: context, held: heldSends, save: { try self.persist(context) })
                unmap(g, rowID)
            } catch { logger.error("Failed to save a dropped row: \(error)") }
        }
        thread.invalidateSortedMessages()
    }
    /// A sealed send that provably sent nothing takes its gate row back. The delete stays pending when its save fails,
    /// never rolled back: the next save that lands writes it with the question's restored mark, so no unsent question
    /// reads as sealed beside an empty sealed row after a relaunch.
    /// `g`: the gate row's generation when the gate made one; nil saves the restored marks alone.
    func takeBack(_ g: ReplyGeneration?, in thread: Thread, context: ModelContext) {
        if let g, let row = message(for: g, in: thread) {
            let rowID = row.id
            unmap(g, rowID)
            MessageDeletion.delete([row], in: context)
            context.processPendingChanges()
            thread.invalidateSortedMessages()
            do {
                try persist(context)
                heldSends.drop(messageIDs: [rowID])
            } catch {
                logger.error("Failed to save a take-back; it stays pending: \(error)")
                pendingTakeBacks.insert(rowID)
            }
            return
        }
        do { try persist(context) } catch { logger.error("Failed to save a take-back; it stays pending: \(error)") }
    }
    /// A turn that sent nothing doesn't say on its reply that it was sent while the check ran. Its other marks are the gate's to take back.
    func takeBackSentMark(_ g: ReplyGeneration, in thread: Thread, context: ModelContext) {
        guard let row = message(for: g, in: thread), row.sentBeforeConfirmed != nil else { return }
        row.sentBeforeConfirmed = nil
        thread.invalidateSortedMessages()
        do { try persist(context) } catch { logger.error("Failed to save a mark's take-back; it stays pending: \(error)") }
    }
    private func unmap(_ g: ReplyGeneration, _ rowID: UUID) {
        messageIDs[g] = nil
        generations[rowID] = nil
        liveRowIDs.remove(rowID)
    }
    /// The newest generation started in this chat; a re-verify retry captures it.
    func latest(in threadID: UUID) -> ReplyGeneration { machines[threadID]?.highest ?? ReplyGeneration(0) }
    func resumeArmed(in threadID: UUID) -> Bool { machines[threadID]?.resumeArmed ?? false }

    func message(for g: ReplyGeneration, in thread: Thread) -> Message? {
        guard let id = messageIDs[g] else { return nil }
        return thread.messages.first { $0.id == id }
    }

    /// The kit's `restorable`: a replaced row has content and is not interrupted, failed or decryptFailed.
    static func restorable(_ replaced: [Message]) -> Bool {
        replaced.contains { m in
            m.role == .assistant && !m.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !["interrupted", "failed", "decryptFailed"].contains(m.statusRaw ?? "")
        }
    }

    /// Runs one event and applies its store effects. Returns every effect, for the caller's own.
    @discardableResult
    /// `question`: the question the turn asks, passed by its caller; the only question a gate event marks.
    func handle(_ event: ReplyEvent, in thread: Thread, context: ModelContext, question: Message? = nil) -> [ReplyEffect] {
        var machine = machines[thread.id] ?? ReplyMachine(highest: ReplyGeneration(0))
        let effects = machine.handle(event)
        machines[thread.id] = machine
        if effects.contains(where: { if case .ignoreStale = $0 { true } else { false } }) {
            switch event { case .gatePassed, .confirm: staleGates += 1; default: break }
        }
        var changed = false
        var doomed: [Message] = []
        // Rows this call inserted for a send that ended failed with nothing (a refused retry's row).
        var madeFailed: [(ReplyGeneration, Message)] = []
        for effect in effects {
            switch effect {
            case .persistRow(let g, let row):
                let message = self.message(for: g, in: thread) ?? {
                    let m = Message(role: .assistant, content: "", thread: thread)
                    // On a row that is there only the gate writes it (below) and its record's end (`SentBeforeConfirmed.settle`), which may come
                    // while the reply is written: the reply's own end must not put the old mark back.
                    m.sentBeforeConfirmed = row.sentBeforeConfirmed
                    context.insert(m)
                    messageIDs[g] = m.id
                    generations[m.id] = g
                    return m
                }()
                // Made here or by makeRow and never saved by anyone (the context's own pending inserts, so a save
                // elsewhere, the gate's included, is seen): a failed empty row this call may take back.
                if row.status == .failed, row.content.isEmpty,
                   context.insertedModelsArray.contains(where: { ($0 as? Message)?.id == message.id }) {
                    madeFailed.append((g, message))
                }
                message.content = row.content
                message.statusRaw = row.status.rawValue
                changed = true
            case .deleteRows(let gs):
                // Deleted after the writes are saved (below), never in the same save.
                doomed += gs.compactMap { self.message(for: $0, in: thread) }
            case .persistSentBeforeConfirmed(let g, let value):
                self.message(for: g, in: thread)?.sentBeforeConfirmed = value
                // Never "the user row before it": a row written at commit sorts after any later question.
                if let question, question.thread?.id == thread.id { question.sentBeforeConfirmed = value }
                changed = true
            default:
                break
            }
        }
        // The live generation's row is drawn by the streaming view; every other row by the transcript.
        let rows: Set<UUID> = machine.live.flatMap { messageIDs[$0] }.map { [$0] } ?? []
        if rows != liveRowIDs { liveRowIDs = rows }   // same-value writes still notify every observer
        // The writes first: a failed save leaves them pending (a reply's text, a question's mark) and deletes nothing.
        if changed || !doomed.isEmpty && context.hasChanges {
            thread.invalidateSortedMessages()
            do { try persist(context) } catch {
                logger.error("Failed to save reply rows: \(error)")
                // The rows it would replace stay (no delete without a save): a failed empty row beside them would show
                // two replies for one send. The card says what happened; the old row stands.
                if !doomed.isEmpty, !madeFailed.isEmpty {
                    for (g, row) in madeFailed {
                        unmap(g, row.id)
                        context.delete(row)
                    }
                    context.processPendingChanges()
                    thread.invalidateSortedMessages()
                }
                return effects
            }
        }
        guard !doomed.isEmpty else { return effects }
        // Then the deletes, alone in their save: everything else pending (a take-back's delete and restored marks
        // included) was saved just above, so a failure rolls back nothing else. Never let a failed delete stay pending:
        // the next fetch reads the rows as gone while the store keeps them.
        let ids = doomed.map(\.id)
        MessageDeletion.delete(doomed, in: context)
        thread.invalidateSortedMessages()
        do {
            try persist(context)
            // Only once saved: a rolled-back row stays in the search index and keeps its marks.
            ChatSearchService.shared.didDelete(messageIDs: ids)
            heldSends.drop(messageIDs: ids)
        } catch {
            logger.error("Failed to save deleted reply rows: \(error)")
            context.rollback()
            thread.invalidateSortedMessages()
        }
        return effects
    }
}
