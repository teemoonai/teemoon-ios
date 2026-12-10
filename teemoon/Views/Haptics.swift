//
//  Haptics.swift
//  teemoon
//
//  Soft impact feedback, gated by the user's haptics setting. A view-layer
//  effect — model types never touch UIKit feedback generators.
//

import SwiftUI

@MainActor
enum Haptics {
    #if os(iOS)
    private static let generator: UIImpactFeedbackGenerator = {
        let gen = UIImpactFeedbackGenerator(style: .soft)
        gen.prepare()
        return gen
    }()
    #endif

    /// The haptics setting; on until the user turns it off.
    static func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: UserDefaultsKey.shouldPlayHaptics) as? Bool ?? true
    }

    /// Plays a soft impact if the user has haptics enabled.
    static func play() {
        guard enabled() else { return }
        #if os(iOS)
        generator.impactOccurred()
        generator.prepare()
        #endif
    }
}
