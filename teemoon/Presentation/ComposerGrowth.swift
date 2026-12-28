//
//  ComposerGrowth.swift
//  teemoon
//
//  How tall the message box may grow in the wide layout. The box itself is the phone's panel in every layout, at the chat's
//  width (the maintainer, 2026-12-27: no change of layout as the list comes and goes); the phone's grows by its lines alone.
//

import CoreGraphics
import Foundation

enum ComposerGrowth {
    /// The chat keeps this much above the box, the keyboard up too.
    static let chatKept: CGFloat = 120
    /// Never fewer lines than this for it, unless the policy itself allows fewer.
    static let fewest = 3
    /// Around the text view: 16 over the panel and 8 under, 12 under the text, the bottom row's 44 and its 4.
    static let around: CGFloat = 16 + 8 + 12 + 44 + 4
    /// The photos over the text, and the line under them.
    static let photos: CGFloat = 81
    static let note: CGFloat = 22

    /// The text view's tallest. `available`: from under the top band to the keyboard, or the window's foot.
    static func fieldRoom(available: CGFloat, photos hasPhotos: Bool, note hasNote: Bool) -> CGFloat {
        available - chatKept - around - (hasPhotos ? photos : 0) - (hasNote ? note : 0)
    }

    /// Whole lines in that room; `room` nil: the policy's.
    static func lines(most: Int, room: CGFloat?, insets: CGFloat, lineHeight: CGFloat) -> Int {
        guard let room, lineHeight > 0 else { return most }
        return min(most, max(fewest, Int(((room - insets) / lineHeight).rounded(.down))))
    }
}

/// The room the wide box may grow in, out of ChatView's state: it moves with every frame of the keyboard, and only the
/// field needs it (ChatGeometry.swift). nil on the phone.
@Observable
@MainActor
final class ComposerRoom {
    private(set) var available: CGFloat?

    /// More than any field needs is no news.
    static let enough: CGFloat = 640

    /// `chat`: its frame on screen, the keyboard's room already gone. `top`: where the window's own top band ends.
    func measured(chat: CGRect, top: CGFloat, layout: WindowLayout) {
        let now: CGFloat? = layout == .split && chat.height > 0
            ? min(Self.enough, (chat.maxY - max(chat.minY, top)).rounded(.down)) : nil
        if now != available { available = now }
    }
}
