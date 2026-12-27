//
//  SealedReply.swift
//  teemoon
//
//  A sealed near.ai reply's bytes on their way to the SDK that opens them, kept as they came: near.ai's signature is over them.
//

import Foundation

/// Every byte of one streamed reply up to its `data: [DONE]` event; nothing after that is kept.
final class SealedReplyBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var ended = false
    private var drained = false
    /// How many bytes the reply has up to its authenticated end, that event included; nil until it opened.
    private var end: Int?
    private static let ends = [Data("data: [DONE]\n\n".utf8), Data("data: [DONE]\r\n\r\n".utf8)]

    /// The stream's last event is in. A server that keeps the connection open never says more.
    var isWhole: Bool { lock.withLock { ended } }

    /// Nothing of the reply is left to open. An error from here on is about the missing end; before, it is about an event: each one is
    /// complete, and opened or refused, before the next piece is handed on.
    var isDrained: Bool { lock.withLock { drained } }
    func drain() { lock.withLock { drained = true } }

    /// The reply's own end opened, `count` bytes in.
    func endOpened(at count: Int) { lock.withLock { end = count } }

    /// The part of `chunk` that belongs to the reply.
    @discardableResult
    func take(_ chunk: Data) -> Data {
        lock.withLock {
            guard !ended else { return Data() }
            let before = bytes.count
            bytes.append(chunk)
            let from = bytes.startIndex + max(0, before - 16)
            guard let end = Self.ends.compactMap({ bytes.range(of: $0, in: from..<bytes.endIndex)?.upperBound }).min() else { return chunk }
            ended = true
            bytes = Data(bytes[..<end])
            return Data(chunk.prefix(bytes.count - before))
        }
    }

    /// Reads on behind a turn that is over, for near.ai's `[DONE]` alone: it signs the stream up to there. Nothing it reads is opened,
    /// shown or waited for. True once `[DONE]` is in; false when `limit` is up, the connection ended, or `SealedTails.end` was called.
    func awaitDone(from body: AsyncThrowingStream<Data, any Error>, upTo limit: TimeInterval, tails: SealedTails = .shared,
                   close: @escaping @Sendable () -> Void) -> Task<Bool, Never> {
        let id = tails.began(close)
        return Task.detached { [self] in
            let timer = Task.detached { try? await Task.sleep(for: .seconds(limit)); if !Task.isCancelled { close() } }
            var read = 0
            if signedText == nil {
                do {
                    for try await chunk in body {
                        take(chunk)
                        read += chunk.count
                        if isWhole || read > 1 << 16 { break }
                    }
                } catch {}
            }
            timer.cancel()
            close()
            tails.ended(id)
            return signedText != nil
        }
    }

    /// What near.ai signs: the lines joined with "\n", the blank ones included, up to `[DONE]`. A stream that closed right after its
    /// `[DONE]` line is signed with that event's blank line. nil: that never came, and no signature can be checked.
    var signedText: String? {
        let (bytes, ended) = lock.withLock { (self.bytes, self.ended) }
        let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        return ended ? text : text.hasSuffix("\n\ndata: [DONE]\n") ? text + "\n" : nil
    }

    /// Something stood between the reply's end and `[DONE]`. Nobody authenticates it, so a response hash that doesn't fit then says
    /// nothing about the reply.
    var hasPlainTail: Bool {
        let (bytes, end) = lock.withLock { (self.bytes, self.end) }
        guard let end, end < bytes.count else { return false }
        return !String(decoding: bytes.dropFirst(end), as: UTF8.self).split(whereSeparator: \.isNewline).allSatisfy { $0 == "data: [DONE]" }
    }
}

/// The connections that still read behind a turn (`SealedReplyBytes.awaitDone`). A new send, another chat, a stop, the app leaving
/// the screen, or a setup edited, re-keyed or deleted ends them: the reply is whole already, and only its signature goes unasked.
final class SealedTails: Sendable {
    static let shared = SealedTails()
    private let open = LockedBox<[UUID: @Sendable () -> Void]>([:])

    func began(_ close: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        open.withValue { $0[id] = close }
        return id
    }
    func ended(_ id: UUID) { open.withValue { $0[id] = nil } }
    func end() {
        let closers = open.withValue { tails in defer { tails = [:] }; return Array(tails.values) }
        closers.forEach { $0() }
    }
}

/// A sealed reply's bytes as near.ai's SDK reads them. Its reply ends with its own authenticated end (`encrypted_end`): from there
/// on nothing of the connection is handed on. The SDK also asks for the `[DONE]` line, which nobody authenticates and which came up
/// to minutes late (2026-12-27): it is given one behind that event. It takes one only after an end that opened, so the reply is whole
/// only when the SDK ends without an error, never by the event's name.
struct SealedReplyWire: AsyncSequence, Sendable {
    let body: AsyncThrowingStream<Data, any Error>
    let bytes: SealedReplyBytes
    let onRead: @Sendable () -> Void

    struct AsyncIterator: AsyncIteratorProtocol {
        private enum Step { case reading, sourceEnded, endHandedOn, doneHandedOn }
        private static let lf: UInt8 = 0x0A, cr: UInt8 = 0x0D
        var source: AsyncThrowingStream<Data, any Error>.AsyncIterator
        let bytes: SealedReplyBytes
        let onRead: @Sendable () -> Void
        /// Lines of the last read not handed on yet, the next one last.
        private var pieces: [Data] = []
        private var line = Data()
        private var lastByte: UInt8?
        /// The event under way: how many lines it has, and whether it is the reply's end.
        private var eventLines = 0
        private var holdsEnd = false
        private var handedOn = 0
        private var step = Step.reading
        private var failure: (any Error)?

        init(source: AsyncThrowingStream<Data, any Error>.AsyncIterator, bytes: SealedReplyBytes, onRead: @escaping @Sendable () -> Void) {
            self.source = source; self.bytes = bytes; self.onRead = onRead
        }

        /// A line at a time: given a whole read, near.ai's SDK holds back the failure of a later event in it until the next read.
        mutating func next() async throws -> Data? {
            if step == .doneHandedOn { return nil }
            if step == .endHandedOn {
                // The SDK sees a lone CR as a line's end only with the next byte: the end must open, or fail, before [DONE] is given.
                if lastByte == Self.cr { lastByte = Self.lf; return Data([Self.lf]) }
                bytes.endOpened(at: handedOn)
                bytes.drain()
                step = .doneHandedOn
                return Data("data: [DONE]\n\n".utf8)
            }
            if pieces.isEmpty, step == .reading, !bytes.isWhole { try await read() }
            guard let piece = pieces.popLast() else {
                // Asked for more with nothing left: every event that came opened.
                if step == .reading, !bytes.isWhole { return Data() }
                bytes.drain()
                if let failure { throw failure }
                return nil
            }
            handedOn += piece.count
            // [DONE] on its own is no event of the reply: refused, it says that the end is missing.
            let isLoneDone = pieces.isEmpty && bytes.isWhole && eventLines <= 1
            follow(piece)
            if isLoneDone, step == .reading { bytes.drain() }
            return piece
        }

        private mutating func read() async throws {
            do {
                if let chunk = try await source.next() {
                    onRead()
                    pieces = SealedReplyWire.lines(bytes.take(chunk)).reversed()
                    return
                }
            } catch { failure = error }
            step = .sourceEnded
            // Ended in the middle of a line: that event is cut, not refused. Any other one is completed, so that one that does not open says so.
            if !line.isEmpty, !SealedReplyWire.isEnd(line) { return }
            let isOpen = eventLines > 0 || !line.isEmpty
            var rest = Data()
            if lastByte == Self.cr || !line.isEmpty { rest.append(Self.lf) }
            if isOpen { rest.append(Self.lf) }
            pieces = SealedReplyWire.lines(rest).reversed()
        }

        /// Follows the lines handed on, for where an event ends and which one is the reply's end.
        private mutating func follow(_ piece: Data) {
            // The second half of a line end that came in two reads is no line of its own.
            let completesCRLF = lastByte == Self.cr && piece.elementsEqual([Self.lf])
            lastByte = piece.last
            guard !completesCRLF else { return }
            line += piece
            guard lastByte == Self.lf || lastByte == Self.cr else { return }
            if line.allSatisfy({ $0 == Self.lf || $0 == Self.cr }) {
                eventLines = 0
                if holdsEnd { step = .endHandedOn }
            } else if line.first != UInt8(ascii: ":") {
                eventLines += 1
                if SealedReplyWire.isEnd(line) { holdsEnd = true }
            }
            line = Data()
        }
    }

    /// Whether a line is the event `encrypted_end` stands in. Only a guess at which event it is: opening it is the SDK's.
    static func isEnd(_ line: Data) -> Bool {
        guard line.starts(with: Data("data:".utf8)), line.range(of: Data("encrypted_end".utf8)) != nil else { return false }
        return (try? JSONSerialization.jsonObject(with: line.dropFirst(5)) as? [String: Any])?["encrypted_end"] != nil
    }

    /// `chunk` cut after each line end; its bytes stay as they are.
    static func lines(_ chunk: Data) -> [Data] {
        var lines: [Data] = [], start = chunk.startIndex, at = chunk.startIndex
        while at < chunk.endIndex {
            let byte = chunk[at], next = chunk.index(after: at)
            if byte == 0x0A || byte == 0x0D && (next == chunk.endIndex || chunk[next] != 0x0A) {
                lines.append(Data(chunk[start..<next]))
                start = next
            }
            at = next
        }
        if start < chunk.endIndex { lines.append(Data(chunk[start...])) }
        return lines
    }

    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(source: body.makeAsyncIterator(), bytes: bytes, onRead: onRead) }
}
