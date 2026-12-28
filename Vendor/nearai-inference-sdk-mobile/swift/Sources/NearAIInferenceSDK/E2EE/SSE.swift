// Ported from nearai/inference-sdk go/stream.go (MIT, Copyright (c) 2026 NEAR AI).
import Foundation

/// Preserves exact record separators, including lone CR and split CRLF.
enum SSE {
    static let done = Array("[DONE]".utf8)
    private static let cr = UInt8(ascii: "\r")
    private static let lf = UInt8(ascii: "\n")
    private static let dataName = Array("data".utf8)
    private static let dataPrefix = Array("data:".utf8)
    private static let eventName = Array("event".utf8)
    private static let eventPrefix = Array("event:".utf8)
    private static let dataReplacement = Array("data: ".utf8)

    struct Fields {
        let data: [UInt8]
        let event: [UInt8]
        let hasEvent: Bool
    }

    private static func forEachLine(_ record: [UInt8], _ line: (_ start: Int, _ end: Int, _ endingEnd: Int) -> Bool) {
        record.withUnsafeBufferPointer { bytes in
            let count = bytes.count
            var at = 0
            while true {
                var end = at
                while end < count, bytes[end] != cr, bytes[end] != lf { end += 1 }
                var endingEnd = end
                if end < count {
                    endingEnd = end + 1
                    if bytes[end] == cr, endingEnd < count, bytes[endingEnd] == lf { endingEnd += 1 }
                }
                if !line(at, end, endingEnd) || end == count { return }
                at = endingEnd
            }
        }
    }

    private static func isField(_ record: [UInt8], _ start: Int, _ end: Int, _ name: [UInt8]) -> Bool {
        end - start == name.count && hasPrefix(record, start, end, name)
    }

    private static func hasPrefix(_ record: [UInt8], _ start: Int, _ end: Int, _ prefix: [UInt8]) -> Bool {
        if end - start < prefix.count { return false }
        for i in 0..<prefix.count where record[start + i] != prefix[i] { return false }
        return true
    }

    private static func isDataLine(_ record: [UInt8], _ start: Int, _ end: Int) -> Bool {
        isField(record, start, end, dataName) || hasPrefix(record, start, end, dataPrefix)
    }

    private static func valueStart(_ record: [UInt8], _ start: Int, _ end: Int, after prefix: Int) -> Int {
        let from = start + prefix
        return from < end && record[from] == UInt8(ascii: " ") ? from + 1 : from
    }

    static func fields(_ record: [UInt8]) -> Fields {
        var data: [UInt8] = []
        var hasData = false
        var event: [UInt8] = []
        var hasEvent = false
        forEachLine(record) { start, end, _ in
            if isDataLine(record, start, end) {
                if hasData { data.append(lf) }
                hasData = true
                if end - start > dataName.count { data.append(contentsOf: record[valueStart(record, start, end, after: 5)..<end]) }
            } else if isField(record, start, end, eventName) {
                event = []
                hasEvent = true
            } else if hasPrefix(record, start, end, eventPrefix) {
                event = Array(record[valueStart(record, start, end, after: 6)..<end])
                hasEvent = true
            }
            return true
        }
        return Fields(data: data, event: event, hasEvent: hasEvent)
    }

    static func hasDataLine(_ record: [UInt8]) -> Bool {
        var found = false
        forEachLine(record) { start, end, _ in
            found = isDataLine(record, start, end)
            return !found
        }
        return found
    }

    /// Keeps controls and line endings, and puts the new JSON in the final data line.
    static func replaceData(_ record: [UInt8], with encoded: [UInt8]) -> [UInt8] {
        var last = -1
        forEachLine(record) { start, end, _ in
            if isDataLine(record, start, end) { last = start }
            return true
        }
        var out: [UInt8] = []
        out.reserveCapacity(record.count + encoded.count + 6)
        forEachLine(record) { start, end, endingEnd in
            if isDataLine(record, start, end) {
                if start == last {
                    out.append(contentsOf: dataReplacement)
                    out.append(contentsOf: encoded)
                    out.append(contentsOf: record[end..<endingEnd])
                }
            } else {
                out.append(contentsOf: record[start..<endingEnd])
            }
            return true
        }
        return out
    }
}

final class SSEDecryptCore {
    static let defaultMaxRecordBytes = 16 << 20

    struct Spent: Error {}

    private enum Mode { case records, strictTail, discardTail, passTail, ended }

    private let decrypt: ([UInt8]) throws -> [UInt8]?
    private let finish: (() throws -> Void)?
    private let strictTail: Bool
    private let maxRecordBytes: Int
    private let terminal: (() -> Bool)?

    private var mode = Mode.records
    private var raw: [UInt8] = []
    private var lineBytes = 0
    private var pendingCR = false
    private var started = false
    private var held: [UInt8]?
    private var tailCarry: [UInt8] = []
    private var kept: (any Error)?

    func throwIfFailed() throws {
        if let kept { throw kept }
    }

    private func failed(_ error: any Error, _ out: [[UInt8]]) throws {
        mode = .ended
        kept = error
        if out.isEmpty { throw error }
    }

    init(
        decrypt: @escaping ([UInt8]) throws -> [UInt8]?, finish: (() throws -> Void)?, strictTail: Bool,
        maxRecordBytes: Int = SSEDecryptCore.defaultMaxRecordBytes, terminal: (() -> Bool)? = nil
    ) {
        self.decrypt = decrypt
        self.finish = finish
        self.strictTail = strictTail
        self.maxRecordBytes = maxRecordBytes
        self.terminal = terminal
    }

    func feed(_ chunk: [UInt8]) throws -> [[UInt8]] {
        try throwIfFailed()
        var out: [[UInt8]] = []
        do {
            var at = 0
            while at < chunk.count {
                switch mode {
                case .ended: throw Spent()
                case .passTail:
                    out.append(Array(chunk[at...]))
                    at = chunk.count
                case .strictTail:
                    try checkStrictTail(Array(chunk[at...]))
                    at = chunk.count
                case .discardTail:
                    at = chunk.count
                case .records:
                    let b = chunk[at]
                    if pendingCR {
                        pendingCR = false
                        if b == UInt8(ascii: "\n") {
                            raw.append(b)
                            at += 1
                            try lineEnd(&out)
                            continue
                        }
                        try lineEnd(&out)
                        if mode != .records { continue }
                    }
                    at += 1
                    if raw.count >= maxRecordBytes { throw failure(.apiBodyTooLarge) }
                    raw.append(b)
                    if b == UInt8(ascii: "\r") {
                        pendingCR = true
                    } else if b == UInt8(ascii: "\n") {
                        try lineEnd(&out)
                    } else {
                        lineBytes += 1
                    }
                }
            }
        } catch {
            try failed(error, out)
        }
        return out
    }

    func end() throws -> [[UInt8]] {
        try throwIfFailed()
        var out: [[UInt8]] = []
        do {
            if mode == .records {
                if pendingCR {
                    pendingCR = false
                    try lineEnd(&out)
                }
                if mode == .records && !raw.isEmpty { try record(&out) }
            }
            switch mode {
            case .records: try finish?()
            case .strictTail:
                if !tailCarry.isEmpty { throw e2eeDecryptionFailed() }
                try finish?()
                if let held { out.append(held) }
                held = nil
            case .discardTail:
                // Capture the entire body before returning the last event.
                try finish?()
                if let held, !held.isEmpty { out.append(held) }
                held = nil
            case .passTail: break
            case .ended: throw Spent()
            }
            mode = .ended
        } catch {
            try failed(error, out)
        }
        return out
    }

    private func lineEnd(_ out: inout [[UInt8]]) throws {
        if lineBytes == 0 { try record(&out) } else { lineBytes = 0 }
    }

    private func record(_ out: inout [[UInt8]]) throws {
        var record = raw
        raw = []
        lineBytes = 0
        if !Utf8.isValid(record) { throw failure(.apiInvalidResponse) }
        if !started {
            started = true
            if record.starts(with: [0xef, 0xbb, 0xbf]) { record.removeFirst(3) }
        }
        let done = SSE.fields(record).data == SSE.done
        let result = try decrypt(record)
        if done || (terminal?() ?? false) {
            if strictTail {
                held = result
                mode = .strictTail
            } else if finish != nil {
                held = result
                mode = .discardTail
            } else {
                if let result, !result.isEmpty { out.append(result) }
                mode = .passTail
            }
        } else if let result, !result.isEmpty {
            out.append(result)
        }
    }

    private func checkStrictTail(_ chunk: [UInt8]) throws {
        let bytes = tailCarry + chunk
        var at = 0
        while at < bytes.count {
            let n = Utf8.sequenceLength(bytes, at)
            if n == 0 {
                // The next chunk may complete this character.
                if bytes.count - at < 4 && couldContinue(bytes, at) { break }
                throw e2eeDecryptionFailed()
            }
            if !Utf8.isGoSpace(Utf8.codePoint(bytes, at, n)) { throw e2eeDecryptionFailed() }
            at += n
        }
        tailCarry = Array(bytes[at...])
    }

    private func couldContinue(_ b: [UInt8], _ at: Int) -> Bool {
        let length: Int
        switch b[at] {
        case 0xc2: length = 2
        case 0xe1, 0xe2, 0xe3: length = 3
        default: return false
        }
        if b.count - at >= length { return false }
        for i in (at + 1)..<b.count where b[i] < 0x80 || b[i] > 0xbf { return false }
        return true
    }
}
