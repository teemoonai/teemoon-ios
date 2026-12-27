//
//  KeyPrivacy.swift
//  teemoon
//
//  When a key someone tapped to see is drawn in full: state in, shown or masked out. Every screen that can show a key asks
//  `KeyReveal.shows` in its body (`ReadsKeyScreen` gives it the state), so no frame is drawn from an older answer.
//

import Foundation

/// What a screen with a key on it knows about where it is.
struct KeyScreen: Equatable {
    /// The scene is active. The app switcher keeps a picture of an inactive app.
    var isActive: Bool
    /// A recording, a mirrored screen or a call's screen share reads it.
    var isCaptured: Bool
    /// Moves on each time the key had to be masked. Only ever compared: a tap made before the last one shows nothing.
    var hides = 0

    var mayShow: Bool { isActive && !isCaptured }
}

/// Which keys of one screen someone tapped to see.
struct KeyReveal: Equatable {
    private var tapped: [Int: Int] = [:]

    /// The one rule: in front, read by nothing else, and tapped since it was last masked.
    func shows(_ id: Int = 0, on screen: KeyScreen) -> Bool { screen.mayShow && tapped[id] == screen.hides }

    /// The eye. Does nothing where a key may not be shown.
    mutating func toggle(_ id: Int = 0, on screen: KeyScreen) {
        guard screen.mayShow else { return }
        tapped[id] = shows(id, on: screen) ? nil : screen.hides
    }

    /// Scrolled off, or the page went away.
    mutating func hide(_ id: Int = 0) { tapped[id] = nil }
    mutating func hideAll() { tapped = [:] }
}

/// Counts what masks a key while its screen is up. A class: it is written while a body is read, and must redraw nothing.
final class KeyScreenMemory {
    private var hides = 0

    /// `left`: how often a scene of the app stopped being active, however little of that the screen's own state says.
    func screen(isActive: Bool, isCaptured: Bool, left: Int) -> KeyScreen {
        if !isActive || isCaptured { hides += 1 }
        return KeyScreen(isActive: isActive, isCaptured: isCaptured, hides: hides + left)
    }
}
