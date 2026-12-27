//
//  AppSettings.swift
//  teemoon
//
//  User preferences, UserDefaults-backed except the system prompt (`SystemPromptFile`). Pure settings — no
//  networking, no provider state, no attestation. Those live in ProviderStore and ConfidentialSession.
//

import Foundation
import os

private let logger = Logger(subsystem: "ai.teemoon", category: "app")

@Observable
@MainActor
final class AppSettings {
    // Bump this whenever defaultSystemPrompt changes. Migration will update any
    // user whose stored prompt still matches a previous known default.
    private static let systemPromptVersion = 4
    static let defaultSystemPrompt = "Today's date is {{date}}.\n\nYou are a knowledgeable, direct AI assistant. Your primary commitment is to accuracy and truth. Be maximally truthful and do not follow popular narratives uncritically — always examine claims on their merits. Never invent or improvise information; if you don't know something, say so clearly. For controversial topics, present perspectives from multiple viewpoints without taking sides. When there is scientific consensus, state it. Prefer concise, substantive responses. Do not add unsolicited disclaimers or moralizing. When presenting structured data, prefer prose or bullet lists over markdown tables unless the user explicitly asks for a table."

    private let defaults: UserDefaults
    private let promptFile: SystemPromptFile
    /// nil: not read yet, or the file was unreadable (locked) — read again next time.
    @ObservationIgnored private var promptRead: SystemPromptFile.Read?

    var systemPrompt: String {
        get {
            access(keyPath: \.systemPrompt)
            return storedSystemPrompt() ?? AppSettings.defaultSystemPrompt
        }
        set {
            withMutation(keyPath: \.systemPrompt) {
                do {
                    try promptFile.write(newValue)
                    promptRead = .text(newValue)
                    defaults.removeObject(forKey: UserDefaultsKey.systemPrompt)
                } catch {
                    // Never lose an edit: kept where 1.1.0 kept it, and moved out on the next launch.
                    logger.error("system prompt write failed: \(error.localizedDescription, privacy: .public)")
                    promptFile.remove()
                    promptRead = nil
                    defaults.set(newValue, forKey: UserDefaultsKey.systemPrompt)
                }
            }
        }
    }

    /// The file, else a UserDefaults copy not yet moved out; nil means the default.
    private func storedSystemPrompt() -> String? {
        if promptRead == nil {
            let read = promptFile.read()
            if read != .unreadable { promptRead = read }
        }
        if case .text(let text)? = promptRead { return text }
        return defaults.string(forKey: UserDefaultsKey.systemPrompt)
    }
    var appColorScheme: AppColorScheme {
        get {
            access(keyPath: \.appColorScheme)
            return defaults.string(forKey: UserDefaultsKey.appColorScheme).flatMap(AppColorScheme.init(rawValue:)) ?? .automatic
        }
        set {
            withMutation(keyPath: \.appColorScheme) {
                defaults.set(newValue.rawValue, forKey: UserDefaultsKey.appColorScheme)
            }
        }
    }
    /// The theme (1.2.0; theme cards replace the colour picker, review DECISION 2026-11-29). Unset, it is the theme of
    /// the tint a 1.1.x install saved (ThemeMigration), else the default. An unreadable stored value reads the same way
    /// and stays stored. A UserDefaults key only: no SwiftData, nothing a migration can lose.
    var appTheme: ThemeID {
        get {
            access(keyPath: \.appTheme)
            return ThemeID.from(defaults.string(forKey: UserDefaultsKey.appTheme)) ?? themeFromTint()
        }
        set {
            withMutation(keyPath: \.appTheme) {
                defaults.set(newValue.rawValue, forKey: UserDefaultsKey.appTheme)
            }
        }
    }

    /// The quick theme switch's live preview (ThemeSwitcher): drawn, never stored.
    var themePreview: ThemeID?
    /// The theme the app draws: the preview over the saved one.
    var shownTheme: ThemeID { themePreview ?? appTheme }
    /// What the app draws: the saved theme, or during the row's slide its colours over the saved theme's fonts and shape.
    var shownTokens: ThemeTokens {
        let saved = Themes.of(appTheme)
        return themePreview.map { saved.previewing(colorsFrom: Themes.of($0)) } ?? saved
    }

    private func themeFromTint() -> ThemeID {
        defaults.string(forKey: UserDefaultsKey.appTintColor).flatMap(AppTintColor.init(rawValue:))
            .map(ThemeMigration.of) ?? .teemoon
    }

    /// Writes the theme once, on the first launch that knows about themes, from the saved tint; a stored theme is never
    /// touched and the tint key is left as it was.
    func settleThemeFromTint() {
        guard defaults.string(forKey: UserDefaultsKey.appTheme) == nil else { return }
        withMutation(keyPath: \.appTheme) {
            defaults.set(themeFromTint().rawValue, forKey: UserDefaultsKey.appTheme)
        }
    }

    var appFontDesign: AppFontDesign {
        get {
            access(keyPath: \.appFontDesign)
            return defaults.string(forKey: UserDefaultsKey.appFontDesign).flatMap(AppFontDesign.init(rawValue:)) ?? .standard
        }
        set {
            withMutation(keyPath: \.appFontDesign) {
                defaults.set(newValue.rawValue, forKey: UserDefaultsKey.appFontDesign)
            }
        }
    }
    var appFontSize: AppFontSize {
        get {
            access(keyPath: \.appFontSize)
            return defaults.string(forKey: UserDefaultsKey.appFontSize).flatMap(AppFontSize.init(rawValue:)) ?? .system
        }
        set {
            withMutation(keyPath: \.appFontSize) {
                defaults.set(newValue.rawValue, forKey: UserDefaultsKey.appFontSize)
            }
        }
    }
    var appFontWidth: AppFontWidth {
        get {
            access(keyPath: \.appFontWidth)
            return defaults.string(forKey: UserDefaultsKey.appFontWidth).flatMap(AppFontWidth.init(rawValue:)) ?? .standard
        }
        set {
            withMutation(keyPath: \.appFontWidth) {
                defaults.set(newValue.rawValue, forKey: UserDefaultsKey.appFontWidth)
            }
        }
    }
    var shouldPlayHaptics: Bool {
        get {
            access(keyPath: \.shouldPlayHaptics)
            return defaults.object(forKey: UserDefaultsKey.shouldPlayHaptics) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.shouldPlayHaptics) {
                defaults.set(newValue, forKey: UserDefaultsKey.shouldPlayHaptics)
            }
        }
    }
    var generatedTitlesEnabled: Bool {
        get {
            access(keyPath: \.generatedTitlesEnabled)
            return defaults.object(forKey: UserDefaultsKey.generatedTitlesEnabled) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.generatedTitlesEnabled) {
                defaults.set(newValue, forKey: UserDefaultsKey.generatedTitlesEnabled)
            }
        }
    }
    var numberOfVisits: Int {
        get {
            access(keyPath: \.numberOfVisits)
            return defaults.integer(forKey: UserDefaultsKey.numberOfVisits)
        }
        set {
            withMutation(keyPath: \.numberOfVisits) {
                defaults.set(newValue, forKey: UserDefaultsKey.numberOfVisits)
            }
        }
    }
    var numberOfVisitsOfLastRequest: Int {
        get {
            access(keyPath: \.numberOfVisitsOfLastRequest)
            return defaults.integer(forKey: UserDefaultsKey.numberOfVisitsOfLastRequest)
        }
        set {
            withMutation(keyPath: \.numberOfVisitsOfLastRequest) {
                defaults.set(newValue, forKey: UserDefaultsKey.numberOfVisitsOfLastRequest)
            }
        }
    }
    var braveGroundingEnabled: Bool {
        get {
            access(keyPath: \.braveGroundingEnabled)
            return defaults.bool(forKey: UserDefaultsKey.braveGroundingEnabled)
        }
        set {
            withMutation(keyPath: \.braveGroundingEnabled) {
                defaults.set(newValue, forKey: UserDefaultsKey.braveGroundingEnabled)
            }
        }
    }
    var developerModeEnabled: Bool {
        get {
            access(keyPath: \.developerModeEnabled)
            return defaults.bool(forKey: UserDefaultsKey.developerModeEnabled)
        }
        set {
            withMutation(keyPath: \.developerModeEnabled) {
                defaults.set(newValue, forKey: UserDefaultsKey.developerModeEnabled)
            }
        }
    }

    init(defaults: UserDefaults = .standard, promptFile: SystemPromptFile = .app) {
        self.defaults = defaults
        self.promptFile = promptFile
        Self.settleColorSchemeDefault(in: defaults)
        moveSystemPromptOutOfDefaults()
        migrateSystemPromptIfNeeded()
    }

    /// An install from before light mode keeps dark until the user picks a mode; a new one follows the phone
    /// (The maintainer, 2026-10-30). Must run before anything else writes: `systemPromptVersion` is written at every launch
    /// since the first release, so its presence here marks an earlier install. See AppearanceModeDefaultTests.
    nonisolated static func settleColorSchemeDefault(in defaults: UserDefaults) {
        guard defaults.string(forKey: UserDefaultsKey.appColorScheme) == nil else { return }
        let earlierInstall = defaults.object(forKey: UserDefaultsKey.systemPromptVersion) != nil
        defaults.set((earlierInstall ? AppColorScheme.dark : .automatic).rawValue, forKey: UserDefaultsKey.appColorScheme)
    }

    /// Back to the default: no file, no UserDefaults copy.
    func resetSystemPrompt() {
        withMutation(keyPath: \.systemPrompt) {
            promptFile.remove()
            defaults.removeObject(forKey: UserDefaultsKey.systemPrompt)
            promptRead = nil
        }
    }

    /// 1.1.0 kept the prompt in UserDefaults. The key goes only once the file reads back the same text.
    private func moveSystemPromptOutOfDefaults() {
        guard let legacy = defaults.string(forKey: UserDefaultsKey.systemPrompt) else { return }
        switch promptFile.read() {
        case .unreadable:
            return
        case .text:
            break
        case .absent:
            do { try promptFile.write(legacy) } catch {
                logger.error("system prompt move failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard promptFile.read() == .text(legacy) else {
                logger.error("system prompt move did not read back; UserDefaults copy kept")
                promptFile.remove()
                return
            }
        }
        defaults.removeObject(forKey: UserDefaultsKey.systemPrompt)
        defaults.synchronize()
        promptRead = nil
    }

    func incrementNumberOfVisits() {
        numberOfVisits += 1
        logger.debug("App visits: \(self.numberOfVisits)")
    }

    /// Saves the Brave Search API key to the keychain and enables web
    /// grounding. Used by onboarding.
    func connectBraveGrounding(apiKey: String) throws {
        guard let key = KeyEntry.usable(apiKey) else { throw Keychain.KeychainError.invalidInput("not a key") }
        try Keychain.save(key, for: BraveWebSearchTool.keychainKey)
        braveGroundingEnabled = true
    }

    /// Brave key for a turn, or nil when grounding is off or unset.
    /// `ChatViewModel` takes this instead of opening Keychain itself.
    var groundingAPIKey: String? {
        braveGroundingEnabled ? savedSearchKey : nil
    }

    /// The stored Brave key, trimmed, whether or not the web chip is on; nil when none.
    var savedSearchKey: String? {
        let key = braveSearchKey.trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : key
    }

    /// A key is stored but the web chip is off. Not the same as keyless: there is no offer to trigger.
    var searchKeyTurnedOff: Bool {
        !braveGroundingEnabled && savedSearchKey != nil
    }

    /// The stored Brave Search API key ("" when none). Setting an empty
    /// string deletes the stored key. Views bind to this instead of touching
    /// Keychain directly.
    var braveSearchKey: String {
        get {
            access(keyPath: \.braveSearchKey)
            // DEBUG harness: behave as if no Brave key were stored, without
            // touching the stored one — the keyless offer path on a device
            // whose keychain has a key. Nothing else reads this variable.
            #if DEBUG
            if ProcessInfo.processInfo.environment["TEEMOON_IGNORE_BRAVE_KEY"] == "1" { return "" }
            #endif
            // One an earlier version stored with other text in it is no key: search asks for one.
            return Keychain.load(for: BraveWebSearchTool.keychainKey).flatMap(KeyEntry.usable) ?? ""
        }
        set {
            withMutation(keyPath: \.braveSearchKey) {
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    try? Keychain.delete(for: BraveWebSearchTool.keychainKey)
                } else if KeyEntry.isClean(trimmed) {
                    try? Keychain.save(trimmed, for: BraveWebSearchTool.keychainKey)
                }
            }
        }
    }

    private func migrateSystemPromptIfNeeded() {
        let storedVersion = defaults.integer(forKey: UserDefaultsKey.systemPromptVersion)
        guard storedVersion < AppSettings.systemPromptVersion else { return }

        if promptFile.read() == .unreadable { return }
        let stored = storedSystemPrompt() ?? ""

        // storedVersion == 0 means versioning has never run on this device — we
        // can't trust what's stored, so always migrate to establish a baseline.
        // For future version bumps, only replace if the prompt is an unmodified default.
        let knownDefaults: Set<String> = [
            "you are a helpful assistant",
            "The current date and time is {{datetime}}.\n\nYou are a knowledgeable, direct AI assistant. Your primary commitment is to accuracy and truth. Be maximally truthful and do not follow popular narratives uncritically — always examine claims on their merits. Never invent or improvise information; if you don't know something, say so clearly. For controversial topics, present perspectives from multiple viewpoints without taking sides. When there is scientific consensus, state it. Prefer concise, substantive responses. Do not add unsolicited disclaimers or moralizing. When presenting structured data, prefer prose or bullet lists over markdown tables unless the user explicitly asks for a table.",
            "The current date and time is {{datetime}}.\n\nYou are a knowledgeable, direct AI assistant. Your primary commitment is to accuracy and truth. Be maximally truthful and do not follow popular narratives uncritically — always examine claims on their merits. Never invent or improvise information; if you don't know something, say so clearly. For controversial topics, present perspectives from multiple viewpoints without taking sides. When there is scientific consensus, state it. Prefer concise, substantive responses. Do not add unsolicited disclaimers or moralizing.",
        ]
        // storedVersion <= 2: either never versioned, or version was written without
        // actually migrating the prompt (due to a bug). Force replace in both cases.
        // storedVersion >= 3: only replace if the prompt is an unmodified default.
        if storedVersion <= 2 || knownDefaults.contains(stored) || stored.isEmpty {
            resetSystemPrompt()
        }
        defaults.set(AppSettings.systemPromptVersion, forKey: UserDefaultsKey.systemPromptVersion)
    }
}
