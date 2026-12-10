//
//  AppearanceModeDefaultTests.swift
//  teemoonTests
//
//  1.1.0 adds light mode (the maintainer, 2026-10-30): an update keeps dark until the user changes settings → appearance
//  → mode; a new install follows the phone. An earlier install is one whose defaults already hold
//  `systemPromptVersion`, which every release has written at launch.
//

import Foundation
import Testing
@testable import teemoon

@Suite("Appearance mode default")
struct AppearanceModeDefaultTests {
    static func defaults() -> UserDefaults {
        let name = "AppearanceModeDefaultTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func aNewInstallFollowsThePhone() {
        let d = Self.defaults()
        AppSettings.settleColorSchemeDefault(in: d)
        #expect(d.string(forKey: UserDefaultsKey.appColorScheme) == "automatic")
    }

    @Test func anUpdateKeepsDark() {
        let d = Self.defaults()
        d.set(4, forKey: UserDefaultsKey.systemPromptVersion)
        AppSettings.settleColorSchemeDefault(in: d)
        #expect(d.string(forKey: UserDefaultsKey.appColorScheme) == "dark")
    }

    @Test func aChosenModeIsNeverOverwritten() {
        let d = Self.defaults()
        d.set(4, forKey: UserDefaultsKey.systemPromptVersion)
        d.set("light", forKey: UserDefaultsKey.appColorScheme)
        AppSettings.settleColorSchemeDefault(in: d)
        #expect(d.string(forKey: UserDefaultsKey.appColorScheme) == "light")
    }

    @Test func theSecondLaunchOfANewInstallStaysAutomatic() {
        let d = Self.defaults()
        AppSettings.settleColorSchemeDefault(in: d)
        d.set(4, forKey: UserDefaultsKey.systemPromptVersion)   // the first launch wrote it
        AppSettings.settleColorSchemeDefault(in: d)
        #expect(d.string(forKey: UserDefaultsKey.appColorScheme) == "automatic")
    }
}
