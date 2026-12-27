//
//  PhotoBytes.swift
//  teemoon
//

import Foundation

/// Each image in a shown or copied text reads `image · jpeg · 412 KB · 1536×2048`, never its base64 (IMAGES.md §4), whichever request shape held it and
/// wherever an answer or an error quotes it: in the standard or the URL-safe alphabet, wrapped into lines, and escaped once or several times
/// over. One pass over the text, whatever it is. Only the image's header is read, by hand; a size that isn't in it is left out.
/// Android's `ImageBodyText` keeps the same rules.
enum PhotoBytes {
    private static let mark = Array(";base64,".utf8)
    /// How far before `mark` an address may begin.
    private static let address = 100
    /// Shorter than any photo: a bare run under this is left as it is.
    private static let bareMin = 60
    /// The shortest line a photo is wrapped at.
    private static let wrapMin = 40
    /// A photo's first bytes this far into a run of base64 still begin it: something was put right before them.
    private static let intoRun = 64
    /// As many backslashes in a row as an escaped escape can have.
    private static let escapes = 64
    /// Enough base64 to reach the size in a photo's header.
    private static let head = 88_000

    static func summarized(_ text: String) -> String {
        let body = Array(text.utf8)
        var out: [UInt8] = [], done = 0, i = 0, began = 0
        while i < body.count {
            let c = body[i], from: Int, type: String, photo: Run
            if c == UInt8(ascii: ";"), starts(body, mark, at: i, ignoringCase: true) {
                guard let found = dataAddress(body, before: i, done: done), case let run = Run(body, from: i + mark.count, isAddress: true), run.count > 0 else {
                    i += mark.count; began = i
                    continue
                }
                (from, type, photo) = (found.from, found.type, run)
            } else {
                guard isBase64(c) else { i += 1; began = i; continue }
                guard i - began <= intoRun, let named = bare(body, at: i), case let run = Run(body, from: i, isAddress: false), run.count >= bareMin else { i += 1; continue }
                var start = i
                while c == UInt8(ascii: "/"), start > done, i - start < escapes, body[start - 1] == backslash { start -= 1 }
                (from, type, photo) = (start, named, run)
            }
            out += body[done..<from]
            out += Array(line(type, photo).utf8)
            done = photo.end; i = done; began = done
        }
        return done == 0 ? text : String(decoding: out + body[done...], as: UTF8.self)
    }

    private static func line(_ type: String, _ photo: Run) -> String {
        let bytes = photo.count * 3 / 4
        let size = bytes >= 1024 * 1024 ? String(format: "%.1f MB", Double(bytes) / 1_048_576) : "\(max(1, bytes / 1024)) KB"
        let start = Data(base64Encoded: Data(photo.head.prefix(photo.head.count / 4 * 4))) ?? Data()
        return "image · \(type) · \(size)" + (dimensions([UInt8](start)).map { " · \($0.width)×\($0.height)" } ?? "")
    }

    /// Where the data address before the mark at `at` begins, and its type; nil when it isn't an image's.
    private static func dataAddress(_ body: [UInt8], before at: Int, done: Int) -> (from: Int, type: String)? {
        let start = max(done, at - address), text = Array(body[start..<at]), name = Array("data:image".utf8)
        guard text.count > name.count, let from = (0...(text.count - name.count)).last(where: { starts(text, name, at: $0, ignoringCase: true) }) else { return nil }
        let rest = text[(from + name.count)...].drop { $0 == backslash }
        guard rest.first == UInt8(ascii: "/"), rest.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != UInt8(ascii: "\"") && $0 != UInt8(ascii: ",") }) else { return nil }
        return (start + from, String(decoding: rest.dropFirst().prefix { $0 != UInt8(ascii: ";") }, as: UTF8.self).lowercased())
    }

    private static let png = Array("iVBORw0KGgo".utf8), webp = Array("UklGR".utf8), gif = Array("R0lGOD".utf8), jpeg = Array("9j".utf8)

    /// The type of the photo whose first bytes stand at `i`.
    private static func bare(_ body: [UInt8], at i: Int) -> String? {
        switch body[i] {
        case UInt8(ascii: "/"), UInt8(ascii: "_"):
            guard starts(body, jpeg, at: i + 1) else { return nil }
            let next = pastEscapes(body, i + 3)
            return next < body.count && (body[next] == UInt8(ascii: "/") || body[next] == UInt8(ascii: "_")) ? "jpeg" : nil
        case png[0]: return starts(body, png, at: i) ? "png" : nil
        case webp[0]: return starts(body, webp, at: i) ? "webp" : nil
        case gif[0]: return starts(body, gif, at: i) ? "gif" : nil
        default: return nil
        }
    }

    private static let backslash = UInt8(ascii: "\\")

    private static func starts(_ body: [UInt8], _ word: [UInt8], at i: Int, ignoringCase: Bool = false) -> Bool {
        guard i >= 0, i + word.count <= body.count else { return false }
        for (n, want) in word.enumerated() {
            let c = body[i + n]
            guard c == want || ignoringCase && (0x41...0x5A).contains(c) && c + 0x20 == want else { return false }
        }
        return true
    }

    private static func isBase64(_ c: UInt8) -> Bool {
        switch c {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="), UInt8(ascii: "-"), UInt8(ascii: "_"): true
        default: false
        }
    }

    private static func pastEscapes(_ body: [UInt8], _ from: Int) -> Int {
        var i = from
        while i < body.count, i - from < escapes, body[i] == backslash { i += 1 }
        return i
    }

    /// The base64 from a place on, over its escapes and its line ends. `count`: its letters without the padding; `head`: the first of them, in
    /// the standard alphabet.
    private struct Run {
        private(set) var count = 0
        private(set) var end: Int
        private(set) var head: [UInt8] = []

        init(_ body: [UInt8], from: Int, isAddress: Bool) {
            end = from
            var line = Line(body, from: isAddress ? Self.pastLineEnds(body, from) : from, most: .max), width = 0
            take(line, of: body)
            while line.letters >= wrapMin {
                let next = Self.pastLineEnds(body, line.end)
                guard next != line.end else { break }
                // The first line can be the shorter one, for what stood before it.
                let more = Line(body, from: next, most: width > 0 ? width : line.letters + address)
                guard more.letters > 0, !more.isLonger else { break }
                let isWhole = width > 0 ? more.letters == width : more.letters >= line.letters
                guard isWhole || more.closes(body) && !more.isWord else { break }
                take(more, of: body)
                guard isWhole else { break }
                width = more.letters; line = more
            }
        }

        private mutating func take(_ line: Line, of body: [UInt8]) {
            var i = line.from
            while i < line.end, let (c, next) = Self.letter(body, i) {
                i = next
                if c == UInt8(ascii: "=") { continue }
                count += 1
                if head.count < PhotoBytes.head { head.append(c == UInt8(ascii: "-") ? UInt8(ascii: "+") : c == UInt8(ascii: "_") ? UInt8(ascii: "/") : c) }
            }
            end = line.end
        }

        private struct Line {
            let from: Int
            private(set) var end: Int
            private(set) var letters = 0
            private(set) var isLonger = false
            /// Small letters alone: a word, not a photo's end.
            private(set) var isWord = true

            init(_ body: [UInt8], from: Int, most: Int) {
                self.from = from
                end = from
                while let (c, next) = Run.letter(body, end) {
                    if letters == most { isLonger = true; break }
                    if !(0x61...0x7A).contains(c) { isWord = false }
                    letters += 1; end = next
                }
            }

            /// What ends a last, shorter line: not the next word of a sentence.
            func closes(_ body: [UInt8]) -> Bool { end >= body.count || Self.ends.contains(body[end]) }
            /// The last: "…", in its first byte.
            private static let ends = Set(Array("\n\r\"'\\<)}],`".utf8) + [0xE2])
        }

        /// The base64 letter at `i`, escaped or not, and where the next one begins.
        private static func letter(_ body: [UInt8], _ i: Int) -> (UInt8, Int)? {
            guard i < body.count else { return nil }
            if isBase64(body[i]) { return (body[i], i + 1) }
            guard body[i] == backslash else { return nil }
            let j = pastEscapes(body, i)
            guard j < body.count else { return nil }
            if body[j] == UInt8(ascii: "/") { return (body[j], j + 1) }
            for (code, c) in codes where starts(body, code, at: j, ignoringCase: true) { return (c, j + code.count) }
            return nil
        }

        private static let codes = [(Array("u002b".utf8), UInt8(ascii: "+")), (Array("u002f".utf8), UInt8(ascii: "/")), (Array("u003d".utf8), UInt8(ascii: "="))]

        /// Past the line ends at `from`, real or written out as `\n`, and the indent of the next line.
        private static func pastLineEnds(_ body: [UInt8], _ from: Int) -> Int {
            var i = from, ended = false
            while i < body.count, i - from < address {
                let c = body[i]
                if c == 0x0A || c == 0x0D { ended = true; i += 1; continue }
                if ended, c == 0x20 || c == 0x09 { i += 1; continue }
                let j = pastEscapes(body, i)
                guard j > i, j < body.count, body[j] == UInt8(ascii: "n") || body[j] == UInt8(ascii: "r") else { break }
                ended = true; i = j + 1
            }
            return ended ? i : from
        }
    }

    /// Width and height from a PNG's IHDR or a JPEG's SOF marker; nil when neither is found.
    private static func dimensions(_ b: [UInt8]) -> (width: Int, height: Int)? {
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        if b.count >= 24, b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return (u16(16) << 16 | u16(18), u16(20) << 16 | u16(22)) }
        guard b.starts(with: [0xFF, 0xD8]) else { return nil }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if (0xC0...0xC3).contains(marker) { return (u16(i + 7), u16(i + 5)) }
            if marker == 0xD9 || marker == 0xDA { return nil }
            i += 2 + u16(i + 2)
        }
        return nil
    }
}
