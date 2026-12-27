//
//  LastAnswers.swift
//  teemoon
//
//  The last few answers of a pure function, by its whole input. For a function the views call at every redraw
//  whose answer only changes when its input does: the attested compose's analysis behind near.ai's title block.
//  Never for anything that reads the clock, the network or state outside its input.
//

import Foundation

/// A text compared byte for byte. Swift's `==` calls two texts equal when they differ only in how an accented letter is
/// encoded, and they would share a kept answer: key a document by this, never by the bare String.
struct ExactText: Equatable, Sendable {
    let text: String?

    init(_ text: String?) { self.text = text }

    static func == (a: ExactText, b: ExactText) -> Bool {
        switch (a.text, b.text) {
        case (nil, nil): true
        case let (x?, y?): sameBytes(x, y)
        default: false
        }
    }

    /// memcmp over each text's own storage: asked at every redraw for documents of tens of kilobytes.
    private static func sameBytes(_ x: String, _ y: String) -> Bool {
        let fast = x.utf8.withContiguousStorageIfAvailable { a in
            y.utf8.withContiguousStorageIfAvailable { b in
                a.count == b.count && (a.count == 0 || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0)
            }
        }
        if let fast, let same = fast { return same }
        return x.utf8.elementsEqual(y.utf8)
    }
}

final class LastAnswers<Input: Equatable, Answer>: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(Input, Answer)] = []
    private let capacity: Int

    init(capacity: Int = 8) { self.capacity = capacity }

    /// The kept answer for `input`, without computing one (TrustHeroRedrawTests).
    func kept(for input: Input) -> Answer? {
        lock.lock(); defer { lock.unlock() }
        return kept.first(where: { $0.0 == input })?.1
    }

    func answer(for input: Input, _ compute: () -> Answer) -> Answer {
        lock.lock()
        if let hit = kept.first(where: { $0.0 == input }) { lock.unlock(); return hit.1 }
        lock.unlock()
        let answer = compute()
        lock.lock()
        kept.removeAll { $0.0 == input }
        kept.insert((input, answer), at: 0)
        if kept.count > capacity { kept.removeLast(kept.count - capacity) }
        lock.unlock()
        return answer
    }
}
