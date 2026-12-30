import Carbon.HIToolbox
import DockFlipCore
import Foundation
import Testing

@Suite("Shortcuts, Key Formatting & Localization")
struct ShortcutsAndLocalizationTests {
    @Test("ShortcutConflictDetector validation, modifier-only, and function keys")
    @MainActor
    func shortcutValidationAndFunctionKeys() throws {
        let defaultKey = KeyCombo.defaultSettingsHotKey
        #expect(defaultKey.displayString == "⌃⌥⌘.")
        #expect(ShortcutConflictDetector.validateGlobalSettingsHotKey(defaultKey, systemHotKeys: []).severity == .none)

        let cmdQ = KeyCombo(keyCode: 12, modifiers: [.command])
        #expect(ShortcutConflictDetector.validateGlobalSettingsHotKey(cmdQ, systemHotKeys: []).severity == .blocking)

        let plainA = KeyCombo(keyCode: 0, modifiers: [])
        #expect(ShortcutConflictDetector.validateGlobalSettingsHotKey(plainA, systemHotKeys: []).severity == .blocking)

        let customSystem = [
            SystemHotKeyEntry(name: "Test Spotlight", combo: KeyCombo(keyCode: 49, modifiers: [.option]))
        ]
        #expect(
            ShortcutConflictDetector.validateGlobalSettingsHotKey(
                KeyCombo(keyCode: 49, modifiers: [.option]),
                systemHotKeys: customSystem
            ).severity == .blocking
        )

        for code in KeyCodeFormatter.modifierOnlyKeyCodes.sorted() {
            let result = ShortcutConflictDetector.validateGlobalSettingsHotKey(
                .init(keyCode: code, modifiers: .command),
                systemHotKeys: []
            )
            #expect(result.severity == .blocking)
        }

        let suite = "com.dockflip.shortcuts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)

        let functionKeys = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
        ]
        for (index, code) in functionKeys.enumerated() {
            let combo = KeyCombo(keyCode: UInt32(code), modifiers: [])
            let label = "F\(index + 1)"
            let occupied = SystemHotKeyEntry(name: "System action", combo: combo)
            #expect(combo.displayString == label && KeyCodeFormatter.isFunctionKey(combo.keyCode))
            #expect(ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: []).severity == .none)
            #expect(
                ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: [occupied]).severity
                    == .blocking)
            settings.settingsHotKey = combo
            #expect(DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false).settingsHotKey == combo)
        }

        let otherCodes = (0..<128).filter { !functionKeys.contains($0) }
        #expect(
            otherCodes.allSatisfy { code in
                let combo = KeyCombo(keyCode: UInt32(code), modifiers: [])
                return !KeyCodeFormatter.isFunctionKey(combo.keyCode)
                    && ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: []).severity
                        == .blocking
            })
    }

    @Test("L10n bilingual key parity, format specifier parity, localized key names, and language resolution")
    func localizationParityAndResolution() throws {
        let available = L10n.availableLocalizations
        #expect(available.contains("en"))
        #expect(available.contains("zh-Hans"))

        #expect(
            L10n.resolveLocalizationCode(
                preferredLanguages: ["zh-Hans-CN", "en-US"],
                availableLocalizations: available
            ) == "zh-Hans"
        )
        #expect(L10n.resolveLocalizationCode(preferredLanguages: ["en-GB"], availableLocalizations: available) == "en")
        #expect(L10n.resolveLocalizationCode(preferredLanguages: ["ja-JP"], availableLocalizations: available) == "en")
        #expect(
            L10n.resolveLocalizationCode(preferredLanguages: ["ja-JP", "zh-CN"], availableLocalizations: available)
                == "zh-Hans")

        let enDict = L10n.stringsDictionary(forLocalization: "en")
        let zhDict = L10n.stringsDictionary(forLocalization: "zh-Hans")
        #expect(enDict != nil && zhDict != nil)
        guard let enDict, let zhDict else { return }

        let enKeys = Set(enDict.keys)
        let zhKeys = Set(zhDict.keys)
        #expect(enKeys == zhKeys)
        #expect(enDict.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(zhDict.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })

        // Format specifier parity between en and zh-Hans
        let regex = try NSRegularExpression(pattern: "%[@dfi]")
        for key in enKeys {
            let enVal = enDict[key] ?? ""
            let zhVal = zhDict[key] ?? ""
            let enSpecs = regex.matches(in: enVal, range: NSRange(enVal.startIndex..., in: enVal)).map {
                (enVal as NSString).substring(with: $0.range)
            }
            let zhSpecs = regex.matches(in: zhVal, range: NSRange(zhVal.startIndex..., in: zhVal)).map {
                (zhVal as NSString).substring(with: $0.range)
            }
            #expect(enSpecs == zhSpecs)
        }

        let savedOverride = L10n.overrideLanguageCodeForTesting
        let savedPreferred = L10n.preferredLanguageOverride
        defer {
            L10n.overrideLanguageCodeForTesting = savedOverride
            L10n.preferredLanguageOverride = savedPreferred
        }

        L10n.overrideLanguageCodeForTesting = nil
        L10n.preferredLanguageOverride = "zh_hans"
        #expect(L10n.currentLanguageCode == "zh-Hans")
        #expect(L10n.string("tab.about") == zhDict["tab.about"])
        #expect(L10n.format("rules.list", "3").contains("3"))
        #expect(KeyCodeFormatter.displaySymbol(for: KeyCodeConstants.space) == zhDict["shortcuts.key.space"])
        #expect(ModifierKeyMask.command.displayName == zhDict["shortcuts.modifier.command"])

        L10n.preferredLanguageOverride = "en"
        #expect(L10n.currentLanguageCode == "en")
        #expect(L10n.string("tab.about") == enDict["tab.about"])
        #expect(KeyCodeFormatter.displaySymbol(for: KeyCodeConstants.space) == enDict["shortcuts.key.space"])

        L10n.overrideLanguageCodeForTesting = "zh-Hans"
        #expect(L10n.currentLanguageCode == "zh-Hans")
        #expect(L10n.string("tab.about") == zhDict["tab.about"])

        L10n.overrideLanguageCodeForTesting = "fr-FR"
        #expect(L10n.string("tab.about") == enDict["tab.about"])

        L10n.overrideLanguageCodeForTesting = nil
        L10n.preferredLanguageOverride = L10n.systemLanguageOption
        #expect(L10n.preferredLanguageOverride == nil)
        #expect(L10n.currentLanguageCode == L10n.systemResolvedLanguageCode)
        #expect(L10n.bundledLanguageOptions.map(\.code) == available)
    }
}
