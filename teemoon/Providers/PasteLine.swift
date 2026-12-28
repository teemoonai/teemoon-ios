//
//  PasteLine.swift
//  teemoon
//
//  One pasted line made ready to read: an Asian keyboard's punctuation as ASCII, and what has no width taken out.
//  Never close a gap inside a key: a hidden character with a key's characters on both sides stays, and so does a
//  look-alike letter, and `isBroken` says that this is no key.
//

import Foundation

struct PasteLine {
    /// The line without its hidden characters, except `hiddenInside`.
    let plain: NSString
    /// `plain` with its punctuation and spaces as ASCII, unit for unit: a range in one is that range in the other.
    let folded: NSString
    var text: String { folded as String }

    /// Stands for hidden characters inside a word. Never U+200B: CharacterSet calls that whitespace, and a word would end there.
    static let hiddenInside: unichar = 0x2060

    init(_ line: String) {
        let units = Array(line.utf16)
        var kept: [unichar] = []
        var i = 0
        while i < units.count {
            guard Self.isHidden(units[i]) else { kept.append(units[i]); i += 1; continue }
            while i < units.count, Self.isHidden(units[i]) { i += 1 }
            if let before = kept.last, i < units.count, Self.joins(before), Self.joins(units[i]) { kept.append(Self.hiddenInside) }
        }
        plain = String(decoding: kept, as: UTF16.self) as NSString
        folded = String(decoding: kept.map { Self.ascii[$0] ?? $0 }, as: UTF16.self) as NSString
    }

    /// No width: joiners, direction marks, soft hyphen, byte order mark, variation selectors.
    private static func isHidden(_ c: unichar) -> Bool {
        switch c {
        case 0x00AD, 0x034F, 0x061C, 0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFE00...0xFE0F, 0xFEFF: true
        default: false
        }
    }

    /// Part of a key or of an address.
    private static func joins(_ c: unichar) -> Bool { isKeyUnit(c) || c == 0x2E || c == 0x2F || c == 0x40 || c == 0x25 }

    static func isKeyUnit(_ c: unichar) -> Bool {
        switch c {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x5F: true
        default: false
        }
    }

    private static let ascii: [unichar: unichar] = {
        var map: [unichar: unichar] = [
            0x201C: 0x22, 0x201D: 0x22, 0x201E: 0x22, 0x300C: 0x22, 0x300D: 0x22, 0x300E: 0x22, 0x300F: 0x22, 0xFF02: 0x22,
            0xFF62: 0x22, 0xFF63: 0x22,
            0x2018: 0x27, 0x2019: 0x27, 0x201A: 0x27, 0xFF07: 0x27,
            0xFF1A: 0x3A, 0xFF1D: 0x3D, 0xFF1B: 0x3B, 0xFF5D: 0x7D,
            0xFF0C: 0x2C, 0x3001: 0x2C, 0xFF64: 0x2C,
            0x00A0: 0x20, 0x1680: 0x20, 0x202F: 0x20, 0x205F: 0x20, 0x3000: 0x20,
        ]
        for space in 0x2000...0x200A { map[unichar(space)] = 0x20 }
        return map
    }()

    /// A letter of a script that shares its shapes with ASCII: Latin, Greek, Cyrillic, Armenian, full-width, an accent.
    /// Any other script's letter ends a word.
    static func isLookAlike(_ c: unichar) -> Bool {
        switch c {
        case 0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x02AF, 0x0300...0x036F, 0x0370...0x058F, 0x1E00...0x1FFF,
             0x212A, 0x212B, 0xFF0D, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF3F, 0xFF41...0xFF5A: true
        default: false
        }
    }

    /// Whether the word at `range` is only part of what was one key: a hidden character, a look-alike letter or a
    /// non-breaking space is in it. Never use such a word, and never join its parts.
    func isBroken(_ range: NSRange) -> Bool {
        let end = NSMaxRange(range)
        return touches(from: range.location - 1, step: -1) || touches(from: end, step: 1) || goesOnAfterSpace(end)
    }

    private func unit(_ i: Int) -> unichar? { i >= 0 && i < plain.length ? plain.character(at: i) : nil }

    /// A hidden character; one look-alike letter; or several with key characters behind them. A whole word of that
    /// script (ключsk-…) is only a neighbour.
    private func touches(from start: Int, step: Int) -> Bool {
        guard let first = unit(start) else { return false }
        if first == Self.hiddenInside { return true }
        var i = start
        while let c = unit(i), Self.isLookAlike(c) { i += step }
        let letters = abs(i - start)
        return letters == 1 || (letters > 1 && unit(i).map(Self.isKeyUnit) ?? false)
    }

    /// A non-breaking space, then more key: a word with a digit or a capital after a small letter, that starts no key and names no value.
    private func goesOnAfterSpace(_ end: Int) -> Bool {
        guard let space = unit(end), space == 0x00A0 || space == 0x202F || space == 0x2007 else { return false }
        var i = end + 1
        while let c = unit(i), Self.isKeyUnit(c) { i += 1 }
        let next = plain.substring(with: NSRange(location: end + 1, length: i - end - 1))
        let hasInnerCapital = zip(next, next.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
        guard next.contains(where: \.isNumber) || hasInnerCapital, KeyPrefix.guess(next) == nil else { return false }
        while i < folded.length, folded.character(at: i) == 0x20 { i += 1 }
        return i >= folded.length || (folded.character(at: i) != 0x3A && folded.character(at: i) != 0x3D)
    }
}
