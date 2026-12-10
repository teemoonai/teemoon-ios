//
//  UserDefaultsKeys.swift
//  teemoon
//

enum UserDefaultsKey {
    static let systemPrompt = "systemPrompt"
    /// Retired in 1.2.0: read once to settle `appTheme`, never written, left as it was.
    static let appTintColor = "appTintColor"
    /// Settings → appearance → theme (1.2.0): a ThemeID raw value. Absent on an upgrade, it is settled once from the tint.
    static let appTheme = "appTheme"
    static let appColorScheme = "appColorScheme"
    static let appFontDesign = "appFontDesign"
    static let appFontSize = "appFontSize"
    static let appFontWidth = "appFontWidth"
    static let shouldPlayHaptics = "shouldPlayHaptics"
    /// Settings → chats → generate chat titles (docs/CHAT_TITLES.md); absent reads as on.
    static let generatedTitlesEnabled = "generatedTitlesEnabled"
    static let numberOfVisits = "numberOfVisits"
    static let numberOfVisitsOfLastRequest = "numberOfVisitsOfLastRequest"
    static let currentProviderID = "currentProviderID"
    static let braveGroundingEnabled = "braveGroundingEnabled"
    static let developerModeEnabled = "developerModeEnabled"
    /// Developer mode's reasoning level per model: [API host | model id: level] (docs/REASONING_LEVEL.md).
    static let reasoningLevels = "reasoningLevels"
    static let providers = "providers"
    static let systemPromptVersion = "systemPromptVersion"
    /// Last N Where-sheet picks (provider id + model id), JSON-encoded.
    static let whereRecents = "whereRecents"
}
