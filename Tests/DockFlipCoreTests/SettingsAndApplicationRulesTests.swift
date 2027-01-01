import Carbon.HIToolbox
import CoreGraphics
import DockFlipCore
import Foundation
import Testing

@Suite("Settings Persistence, Upgrades & Per-App Rules")
@MainActor
struct SettingsAndApplicationRulesTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "com.dockflip.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            preconditionFailure("Unable to create isolated UserDefaults suite \(suite)")
        }
        return (defaults, suite)
    }

    @Test("DockFlipSettings defaults, persistence, configSnapshot, and reset")
    func settingsPersistenceAndReset() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let s1 = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
        #expect(s1.isEnabled == true)
        #expect(s1.flipAction == .hide)
        #expect(s1.minimizeScope == .allWindows)
        #expect(s1.restoreAllMinimizedOnClick == true)
        #expect(s1.currentSpaceOnly == true)
        #expect(s1.rightClickCloseInExpose == true)
        #expect(s1.rightClickCloseSpaceInExpose == true)
        #expect(s1.settingsHotKey == .defaultSettingsHotKey)

        s1.flipAction = .minimize
        s1.minimizeScope = .frontWindowOnly
        s1.fallbackToHideOnNonMinimizable = false
        s1.restoreAllMinimizedOnClick = false
        s1.currentSpaceOnly = false
        s1.rightClickCloseInExpose = false
        s1.rightClickCloseSpaceInExpose = false
        s1.hideStatusBarIcon = true
        s1.showInDock = true

        let snapshot = s1.configSnapshot()
        #expect(snapshot.flipAction == .minimize)
        #expect(snapshot.minimizeScope == .frontWindowOnly)
        #expect(snapshot.fallbackToHideOnNonMinimizable == false)
        #expect(snapshot.restoreAllMinimizedOnClick == false)
        #expect(snapshot.currentSpaceOnly == false)
        #expect(snapshot.rightClickCloseInExpose == false)
        #expect(snapshot.rightClickCloseSpaceInExpose == false)

        let s2 = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
        #expect(s2.flipAction == .minimize)
        #expect(s2.minimizeScope == .frontWindowOnly)
        #expect(s2.fallbackToHideOnNonMinimizable == false)
        #expect(s2.restoreAllMinimizedOnClick == false)
        #expect(s2.currentSpaceOnly == false)
        #expect(s2.rightClickCloseInExpose == false)
        #expect(s2.rightClickCloseSpaceInExpose == false)
        #expect(s2.hideStatusBarIcon == true)
        #expect(s2.showInDock == true)

        s2.resetToDefaults()
        #expect(s2.flipAction == .hide)
        #expect(s2.minimizeScope == .allWindows)
        #expect(s2.fallbackToHideOnNonMinimizable == true)
        #expect(s2.restoreAllMinimizedOnClick == true)
        #expect(s2.currentSpaceOnly == true)
        #expect(s2.rightClickCloseInExpose == true)
        #expect(s2.rightClickCloseSpaceInExpose == true)
        #expect(s2.hideStatusBarIcon == false)
        #expect(s2.showInDock == false)
    }

    @Test("Per-app rules precedence, isolation, Codable & legacy persistence, and recovery")
    func applicationRulesPrecedenceAndRecovery() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = URL(fileURLWithPath: "/Applications/Studio/Editor.app", isDirectory: true)
        let second = URL(fileURLWithPath: "/Applications/Beta/Editor.app", isDirectory: true)
        func load() -> DockFlipSettings { DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false) }

        let settings = load()
        #expect(settings.applicationRules.isEmpty)
        settings.flipAction = .hide
        settings.currentSpaceOnly = false
        settings.restoreAllMinimizedOnClick = false
        settings.setApplicationRule(for: second, behavior: .system)

        func click(_ url: URL?, visible: Bool = true, minimized: Bool = false, other: Bool = false) -> DockClickDecision
        {
            DockClickDecisionEngine().evaluate(
                event: .init(timestamp: 1),
                clickedApp: DockClickedAppSnapshot(
                    pid: 123, isRunning: true, isFrontmost: visible, isHidden: false,
                    hasVisibleWindowOnCurrentSpace: visible, hasMinimizedWindowOnCurrentSpace: minimized,
                    hasWindowOnOtherSpace: other, applicationPath: url?.path
                ),
                config: settings.configSnapshot()
            )
        }

        for behavior in ApplicationBehavior.allCases {
            settings.setApplicationRule(for: first, behavior: behavior)
            #expect(load().applicationRule(for: first)?.behavior == behavior)
            #expect(settings.applicationRules.map(\.path) == [second.path, first.path])
            #expect(click(second) == .passThrough)
            settings.isEnabled = false
            #expect(click(first) == .passThrough)
            settings.isEnabled = true

            let expected: DockClickDecision
            switch behavior {
            case .system: expected = .passThrough
            case .hide: expected = .flip(pid: 123, action: .hide, minimizeScope: .allWindows, fallbackToHide: true)
            case .minimizeAll:
                expected = .flip(pid: 123, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true)
            case .minimizeFront:
                expected = .flip(pid: 123, action: .minimize, minimizeScope: .frontWindowOnly, fallbackToHide: true)
            case .cycle:
                expected = .flip(pid: 123, action: .cycle, minimizeScope: .frontWindowOnly, fallbackToHide: false)
            case .managed:
                expected = .flip(pid: 123, action: .minimize, minimizeScope: .allWindows, fallbackToHide: false)
            }
            #expect(click(first) == expected)
        }

        #expect(click(first, visible: false, minimized: true) == .restoreAllMinimized(pid: 123))
        #expect(click(first, visible: false, other: true) == .passThrough)
        #expect(click(nil) == .passThrough)

        let snapshot = settings.configSnapshot()
        let resolved = snapshot.resolved(for: first.path)
        #expect(resolved.managedOnly && resolved.currentSpaceOnly && resolved.restoreAllMinimizedOnClick)
        #expect(snapshot.flipAction == .hide && !snapshot.currentSpaceOnly)

        settings.removeApplicationRule(for: first)
        #expect(load().applicationRule(for: first) == nil)
        #expect(click(first) == .flip(pid: 123, action: .hide, minimizeScope: .allWindows, fallbackToHide: true))
        #expect(snapshot.resolved(for: first.path).managedOnly)

        settings.setApplicationRule(for: URL(string: "https://example.invalid/Editor.app")!, behavior: .managed)
        settings.setApplicationRule(for: URL(fileURLWithPath: "/tmp/note.txt"), behavior: .system)
        #expect(settings.applicationRules.count == 1)

        let remote = URL(string: "file://other.invalid/Applications/Beta/Editor.app")!
        settings.removeApplicationRule(for: remote)
        #expect(
            settings.applicationRule(for: remote) == nil && settings.applicationRule(for: second)?.behavior == .system)

        let privateApp = URL(fileURLWithPath: "/private/var/tmp/RuleExample.app", isDirectory: true)
        let alias = URL(fileURLWithPath: "/var/tmp/RuleExample.app", isDirectory: true)
        settings.setApplicationRule(for: privateApp, behavior: .managed)
        #expect(load().applicationRule(for: alias)?.behavior == .managed)
        #expect(load().configSnapshot().resolved(for: privateApp.path).managedOnly)
        settings.removeApplicationRule(for: alias)
        #expect(!settings.configSnapshot().resolved(for: privateApp.path).managedOnly)

        settings.resetToDefaults()
        #expect(load().applicationRules.isEmpty && load().configSnapshot() == DockFlipConfig())

        // Backward compatibility: legacy [[String: String]] array with malformed/duplicate/unknown entries
        defaults.set(
            [
                ["path": first.path, "behavior": "minimizeAll"],
                ["path": first.path, "behavior": "system"],
                ["path": "/tmp/../Bad.app", "behavior": "managed"],
                ["path": "relative.app", "behavior": "hide"],
                ["path": second.path, "behavior": "unknown"],
                42
            ] as [Any],
            forKey: "dockflip.applicationRules"
        )
        let recovered = load()
        #expect(
            recovered.applicationRules.count == 1 && recovered.applicationRule(for: first)?.behavior == .minimizeAll)

        #expect(ApplicationBehavior.defaultChoices == [.hide, .minimizeAll, .minimizeFront, .cycle])
        #expect(ApplicationBehavior.minimizeAll.minimizeScope == .allWindows)
        #expect(ApplicationBehavior.minimizeFront.minimizeScope == .frontWindowOnly)
        #expect(ApplicationBehavior.hide.minimizeScope == nil)
        #expect(ApplicationBehavior.cycle.minimizeScope == nil)
        #expect(ApplicationBehavior.managed.minimizeScope == nil)

        let selfBundle = URL(fileURLWithPath: "/private/var/tmp/DockFlip.app", isDirectory: true)
        let selfAlias = URL(fileURLWithPath: "/var/tmp/DockFlip.app", isDirectory: true)
        #expect(!ApplicationBehavior.managed.isAvailable(forApplicationAt: selfAlias, currentAppBundleURL: selfBundle))
        #expect(ApplicationBehavior.hide.isAvailable(forApplicationAt: selfAlias, currentAppBundleURL: selfBundle))
        #expect(ApplicationBehavior.managed.isAvailable(forApplicationAt: first, currentAppBundleURL: selfBundle))

        #expect(ApplicationRule.isLocal(first))
        #expect(ApplicationRule.isLocal(URL(string: "file://localhost/Applications/Editor.app")!))
        #expect(!ApplicationRule.isLocal(URL(string: "file://remote.invalid/Applications/Editor.app")!))
        #expect(!ApplicationRule.isLocal(URL(string: "https://example.invalid/Editor.app")!))

        settings.defaultBehavior = .minimizeFront
        #expect(settings.defaultBehavior == .minimizeFront)
        #expect(settings.configSnapshot().flipAction == .minimize)
        #expect(settings.configSnapshot().minimizeScope == .frontWindowOnly)
        settings.defaultBehavior = .managed
        #expect(settings.defaultBehavior == .minimizeFront)

        settings.currentSpaceOnly = false
        settings.defaultBehavior = .cycle
        settings.setApplicationRule(for: first, behavior: .minimizeAll)
        let reloaded = load()
        #expect(reloaded.defaultBehavior == .cycle)
        let cycle = reloaded.configSnapshot().resolved(for: second.path)
        #expect(cycle.flipAction == .cycle && cycle.currentSpaceOnly)
        #expect(!cycle.restoreAllMinimizedOnClick && !cycle.fallbackToHideOnNonMinimizable)
        let ordinary = reloaded.configSnapshot().resolved(for: first.path)
        #expect(ordinary.flipAction == .minimize && !ordinary.currentSpaceOnly)
        #expect(ordinary.restoreAllMinimizedOnClick && ordinary.fallbackToHideOnNonMinimizable)
    }

    @Test("Upgrade from pre-rules UserDefaults and invalid/out-of-range hotkey values (E03)")
    func upgradeAndInvalidHotKeyDefaults() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        func load() -> DockFlipSettings { DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false) }

        defaults.set("invalid", forKey: "dockflip.flipAction")
        defaults.set("retired", forKey: "dockflip.minimizeScope")
        defaults.set("unknown", forKey: "dockflip.appLanguage")
        let s = load()
        #expect(s.configSnapshot() == DockFlipConfig())
        #expect(s.appLanguage == "system")

        s.isEnabled = false
        s.settingsHotKey = nil
        s.enableSettingsHotKey = false
        s.hideStatusBarIcon = true
        s.appLanguage = "zh-Hans"
        let reopened = load()
        #expect(!reopened.configSnapshot().isEnabled && reopened.hideStatusBarIcon)
        #expect(!reopened.enableSettingsHotKey && reopened.settingsHotKey == nil)
        #expect(reopened.appLanguage == "zh-Hans")
        reopened.resetToDefaults()
        let reset = load()
        #expect(reset.configSnapshot() == DockFlipConfig() && !reset.hideStatusBarIcon)
        #expect(reset.enableSettingsHotKey && reset.settingsHotKey == .defaultSettingsHotKey)
        #expect(reset.appLanguage == "system")

        // Pre-rules legacy preferences upgrade
        let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: [.control, .option])
        defaults.setPersistentDomain(
            [
                "dockflip.isEnabled": false,
                "dockflip.flipAction": "minimize",
                "dockflip.minimizeScope": "frontWindowOnly",
                "dockflip.currentSpaceOnly": false,
                "dockflip.restoreAllMinimizedOnClick": false,
                "dockflip.fallbackToHideOnNonMinimizable": false,
                "dockflip.hideStatusBarIcon": true,
                "dockflip.showInDock": true,
                "dockflip.appLanguage": "zh_Hans",
                "dockflip.enableSettingsHotKey": false,
                "dockflip.settingsHotKeyKeyCode": Int(custom.keyCode),
                "dockflip.settingsHotKeyModifiersRaw": Int(custom.modifiers.rawValue)
            ], forName: suite)
        let legacy = load()
        let original = DockFlipConfig(
            isEnabled: false, flipAction: .minimize, minimizeScope: .frontWindowOnly,
            fallbackToHideOnNonMinimizable: false, restoreAllMinimizedOnClick: false, currentSpaceOnly: false
        )
        #expect(legacy.applicationRules.isEmpty && legacy.configSnapshot() == original)
        let appURL = URL(fileURLWithPath: "/Applications/Legacy/Audit.app", isDirectory: true)
        legacy.setApplicationRule(for: appURL, behavior: .managed)
        let upgraded = load()
        #expect(upgraded.configSnapshot().resolved(for: "/Applications/Other.app") == original)
        #expect(!upgraded.configSnapshot().resolved(for: appURL.path).isEnabled)
        #expect(upgraded.hideStatusBarIcon && upgraded.showInDock && upgraded.appLanguage == "zh-Hans")
        #expect(!upgraded.enableSettingsHotKey && upgraded.settingsHotKey == custom)
        upgraded.resetToDefaults(resetHotKey: false)
        let preserved = load()
        #expect(
            preserved.configSnapshot() == DockFlipConfig() && !preserved.enableSettingsHotKey
                && preserved.settingsHotKey == custom)

        // E03: out-of-range / invalid UserDefaults hotkey values never crash or become unsafe active shortcuts
        let invalidInputs: [(String, String)] = [
            ("missing", "missing"), ("-1", "0"), ("53", "1"),
            ("0", "missing"), ("0", "garbage"), ("0", "0"), ("0", "16"), ("0", "-1"),
            ("12", "8"), ("56", "9"), ("4294967295", "1"), ("4294967296", "1"), (String(Int.max), "1")
        ]
        for (codeStr, maskStr) in invalidInputs {
            let caseSuite = "com.dockflip.e03.\(UUID().uuidString)"
            guard let caseDefaults = UserDefaults(suiteName: caseSuite) else {
                Issue.record("Unable to create isolated UserDefaults suite \(caseSuite)")
                continue
            }
            defer { caseDefaults.removePersistentDomain(forName: caseSuite) }
            let code = Int(codeStr)
            if let code { caseDefaults.set(code, forKey: "dockflip.settingsHotKeyKeyCode") }
            if maskStr != "missing" {
                caseDefaults.set(
                    Int(maskStr).map { $0 as Any } ?? maskStr, forKey: "dockflip.settingsHotKeyModifiersRaw")
            }
            let loaded = DockFlipSettings(userDefaults: caseDefaults, syncsGlobalLanguage: false)
            if let key = loaded.settingsHotKey {
                let valid =
                    ShortcutConflictDetector.validateGlobalSettingsHotKey(key, systemHotKeys: []).severity != .blocking
                let expected = code == 53 ? KeyCombo(keyCode: 53, modifiers: .control) : .defaultSettingsHotKey
                #expect(valid && key.keyCode < 128 && code != -1 && (key == expected || !loaded.enableSettingsHotKey))
            } else {
                #expect(code == -1 || !loaded.enableSettingsHotKey)
            }
        }
    }

    @Test("Settings didChange fires after snapshot update (no Combine willSet lag)")
    func didChangePublishesAfterSnapshotUpdate() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
        settings.isEnabled = false
        var observedSnapshotEnabled: Bool?
        let cancellable = settings.didChange.sink { change in
            if case .isEnabled(let value) = change {
                observedSnapshotEnabled = settings.configSnapshot().isEnabled
                #expect(value == true)
            }
        }
        settings.isEnabled = true
        cancellable.cancel()
        #expect(observedSnapshotEnabled == true)
    }
}
