import Carbon.HIToolbox
import CoreGraphics
import DockFlipCore
import Foundation

// These checks cover decisions and stored state. OS behavior is tested separately
// (docs/UX_TEST_PLAN.md). Never change the user's Dock or app preferences here.
func runInteractionScenarios(check: (Bool, String) -> Void) {
    checkClickMatrix(check)
    checkGestures(check)
    checkDisplaysAndWindows(check)
    checkPreferences(check)
}

private let pid: pid_t = 4242

private func app(
    front: Bool = true, hidden: Bool = false, visible: Bool = true,
    minimized: Bool = false, elsewhere: Bool = false
) -> DockClickedAppSnapshot {
    DockClickedAppSnapshot(
        pid: pid, isRunning: true, isFrontmost: front, isHidden: hidden,
        hasVisibleWindowOnCurrentSpace: visible,
        hasMinimizedWindowOnCurrentSpace: minimized, hasWindowOnOtherSpace: elsewhere)
}

// B01–B04, D02–D05. A cross-space decision is a request to inspect other
// desktops. It must not be interpreted as proof that any window was restored.
private func checkClickMatrix(_ check: (Bool, String) -> Void) {
    let toggle = [false, true]
    for action in FlipAction.allCases {
        for scope in MinimizeScope.allCases {
            for local in toggle {
                for all in toggle {
                    for fallback in toggle {
                        let config = DockFlipConfig(
                            flipAction: action, minimizeScope: scope, fallbackToHideOnNonMinimizable: fallback,
                            restoreAllMinimizedOnClick: all, currentSpaceOnly: local
                        )
                        let flip = DockClickDecision.flip(
                            pid: pid, action: action, minimizeScope: scope, fallbackToHide: fallback)
                        let batch = DockClickDecision.restoreAllMinimized(pid: pid)
                        let global: DockClickDecision = action == .minimize && !local && all ? batch : .passThrough
                        let here: DockClickDecision =
                            action == .minimize && local
                            ? (all ? batch : .restoreFrontMinimized(pid: pid)) : global
                        let away: DockClickDecision =
                            action == .minimize && local && all
                            ? .restoreOtherSpaceMRUMinimized(pid: pid) : global
                        let cases: [(String, DockClickedAppSnapshot?, DockClickDecision)] = [
                            ("unknown target", nil, .passThrough),
                            ("foreground", app(), flip),
                            ("mixed visible/minimized", app(minimized: true, elsewhere: true), flip),
                            ("activate only", app(front: false, minimized: true, elsewhere: true), .passThrough),
                            (
                                "unhide first", app(front: false, hidden: true, visible: false, minimized: true),
                                .passThrough
                            ),
                            ("local minimized", app(visible: false, minimized: true), here),
                            (
                                "background local first",
                                app(front: false, visible: false, minimized: true, elsewhere: true), here
                            ),
                            ("other desktops", app(visible: false, elsewhere: true), away),
                            ("no local candidates", app(front: false, visible: false), global),
                        ]
                        for (name, target, expected) in cases {
                            let actual = DockClickDecisionEngine().evaluate(
                                event: .init(timestamp: 1), clickedApp: target, config: config
                            )
                            check(actual == expected, "\(name) \(config) expected \(expected), got \(actual)")
                        }
                    }
                }
            }
        }
    }
}

private func checkGestures(_ check: (Bool, String) -> Void) {
    let config = DockFlipConfig(flipAction: .minimize)
    let visible = app()
    let minimized = app(visible: false, minimized: true)
    let flip = DockClickDecision.flip(pid: pid, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true)

    // C02. Include all 15 nonempty combinations and a subsequent clean click.
    for raw in UInt32(1)...15 {
        let modifiers = ModifierKeyMask(rawValue: raw)
        check(ModifierKeyMask.from(cgEventFlags: modifiers.cgEventFlags) == modifiers, "modifier round trip \(raw)")
        for target in [visible, minimized] {
            let engine = DockClickDecisionEngine()
            let decision = engine.evaluate(event: .init(modifiers: modifiers), clickedApp: target, config: config)
            check(decision == .passThrough, "modified click \(raw) must pass through for \(target)")
            let next = engine.evaluate(event: .init(timestamp: 0.01), clickedApp: visible, config: config)
            check(next == flip, "modified click \(raw) consumed the following click")
        }
    }

    // C03–C04. Use zero as origin so rounding of absolute uptime cannot
    // masquerade as a boundary failure. Test both flip and restore paths.
    for target in [visible, minimized] {
        let expected: DockClickDecision = target == visible ? flip : .restoreAllMinimized(pid: pid)
        let cases: [(CGFloat, CGFloat, Double, Bool)] = [
            (13.9, 0, 0.449, true), (-14, 0, 0.450, true), (0, 14.1, 0.10, false),
            (10, -10, 0.1, false), (0, 0, 0.451, false), (0, 0, -0.01, false),
        ]
        for (x, y, time, accepted) in cases {
            let engine = DockClickDecisionEngine()
            guard
                let pending = engine.evaluatePress(
                    event: .init(), downLocation: .zero, clickedApp: target, config: config)
            else {
                check(false, "eligible press rejected for \(target)")
                continue
            }
            let result = engine.evaluateRelease(pending: pending, upLocation: CGPoint(x: x, y: y), upTime: time)
            check(
                result == (accepted ? expected : .passThrough), "\(target) release \(x),\(y) at \(time) got \(result)")
            if !accepted {
                let next = engine.evaluate(
                    event: .init(timestamp: max(0, time) + 0.001), clickedApp: target, config: config)
                check(next == expected, "cancelled release blocked the next click for \(target)")
            }
        }
    }

    // C05. Test the first allowed millisecond as well as both neighbors.
    for ms in [249, 250, 251, 299, 300, 301] {
        let event = DockClickEventSnapshot(clickCount: 4, timestamp: Double(ms) / 1000)
        let engine = DockClickDecisionEngine()
        engine.recordApplicationActivated(pid: pid, at: 0)
        check(
            engine.evaluate(event: event, clickedApp: visible, config: config) == (ms < 250 ? .passThrough : flip),
            "activation grace at \(ms) ms")
        engine.reset()
        _ = engine.evaluate(event: .init(), clickedApp: visible, config: config)
        check(
            engine.evaluate(event: event, clickedApp: minimized, config: config)
                == (ms < 300 ? .passThrough : .restoreAllMinimized(pid: pid)), "minimize cooldown at \(ms) ms")
    }
}

private func checkDisplaysAndWindows(_ check: (Bool, String) -> Void) {
    // D01. Quartz origins can be negative above or to the left of the main screen.
    let screens = [
        CGRect(x: 0, y: 0, width: 1512, height: 982),
        CGRect(x: -1920, y: -200, width: 1920, height: 1080),
        CGRect(x: 0, y: -1080, width: 1920, height: 1080),
    ]
    for edge in [DockOrientation.left, .bottom, .right] {
        let zones = DockHitZoneTester.computeDockZones(screenQuartzRects: screens, orientation: edge)
        for rect in screens {
            let x = edge == .left ? rect.minX + 1 : (edge == .right ? rect.maxX - 1 : rect.midX)
            let y = edge == .bottom ? rect.maxY - 1 : rect.midY
            check(DockHitZoneTester.contains(point: CGPoint(x: x, y: y), in: zones), "\(edge) missed \(rect)")
            check(
                !DockHitZoneTester.contains(point: CGPoint(x: rect.midX, y: rect.midY), in: zones),
                "\(edge) center \(rect)")
        }
    }
    // D07. A window moved and then minimized again must not be in two groups.
    let registry = MinimizedWindowSpaceRegistry()
    registry.recordMinimizedWindowIDs(pid: pid, spaceID: 5, frontToBackWindowIDs: [11, 12, 13])
    registry.recordMinimizedWindowIDs(pid: pid + 1, spaceID: 5, frontToBackWindowIDs: [21])
    registry.recordMinimizedWindowIDs(pid: pid, spaceID: 8, frontToBackWindowIDs: [12])
    check(registry.recordedWindowIDs(for: pid, in: [5]) == [11, 13], "old desktop still owns the moved window")
    check(registry.recordedWindowIDs(for: pid, in: [8]) == [12], "moved window missing on new desktop")
    registry.removeRestored(pid: pid, windowIDs: [11, 12], in: [5])
    check(registry.recordedWindowIDs(for: pid, in: [8]) == [12], "local restore cleared other desktop")
    check(registry.recordedWindowIDs(for: pid + 1, in: [5]) == [21], "restore affected another app")
}

private func checkPreferences(_ check: (Bool, String) -> Void) {
    // E01, E03, E04. Avoid registering keys or consulting the actual user's preference domain.
    let name = "com.dockflip.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: name) else {
        check(false, "cannot create isolated preferences")
        return
    }
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("invalid", forKey: "dockflip.flipAction")
    defaults.set("retired", forKey: "dockflip.minimizeScope")
    defaults.set("unknown", forKey: "dockflip.appLanguage")
    func load() -> DockFlipSettings { DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false) }
    let settings = load()
    check(settings.configSnapshot() == DockFlipConfig(), "unknown enum or missing setting should use defaults")
    check(settings.appLanguage == "system", "unknown language should follow system")
    settings.isEnabled = false
    settings.settingsHotKey = nil
    settings.enableSettingsHotKey = false
    settings.hideStatusBarIcon = true
    settings.appLanguage = "zh-Hans"
    let reopened = load()
    check(!reopened.configSnapshot().isEnabled && reopened.hideStatusBarIcon, "paused and hidden must persist")
    check(!reopened.enableSettingsHotKey && reopened.settingsHotKey == nil, "cleared hotkey came back")
    check(reopened.appLanguage == "zh-Hans", "language did not survive restart")
    reopened.resetToDefaults()
    let reset = load()
    check(
        reset.configSnapshot() == DockFlipConfig() && !reset.hideStatusBarIcon, "reset should expose menu and re-enable"
    )
    check(
        reset.enableSettingsHotKey && reset.settingsHotKey == .defaultSettingsHotKey,
        "reset did not restore settings key")
    check(reset.appLanguage == "system", "reset did not return to system language")
    for code in KeyCodeFormatter.modifierOnlyKeyCodes.sorted() {
        let result = ShortcutConflictDetector.validateGlobalSettingsHotKey(
            .init(keyCode: code, modifiers: .command), systemHotKeys: [])
        check(result.severity == .blocking, "modifier-only key \(code) allowed")
    }

    // Use the SDK's actual virtual key codes. The five extended function keys
    // are interleaved with keypad and volume keys, not a contiguous range.
    let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]
    for (index, code) in functionKeys.enumerated() {
        let combo = KeyCombo(keyCode: UInt32(code), modifiers: [])
        let label = "F\(index + 1)"
        let occupied = SystemHotKeyEntry(name: "System action", combo: combo)
        check(combo.displayString == label && KeyCodeFormatter.isFunctionKey(combo.keyCode),
              "\(label) has a matching label and virtual key")
        check(ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: []).severity == .none
              && ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: [occupied]).severity == .blocking,
              "\(label) respects system reservations")
        reset.settingsHotKey = combo
        check(load().settingsHotKey == combo, "stored \(label) survives upgrade")
    }
    let otherCodes = (0..<128).filter { !functionKeys.contains($0) }
    check(otherCodes.allSatisfy { code in
        let combo = KeyCombo(keyCode: UInt32(code), modifiers: [])
        return !KeyCodeFormatter.isFunctionKey(combo.keyCode)
            && ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: []).severity == .blocking
    }, "No unmodified non-function key becomes a global shortcut")

    // Installations predating per-app rules have only the original primitive keys.
    // Preserve explicit opt-outs and an inactive custom shortcut across the first edit.
    let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: [.control, .option])
    defaults.setPersistentDomain([
        "dockflip.isEnabled": false, "dockflip.flipAction": "minimize", "dockflip.minimizeScope": "frontWindowOnly",
        "dockflip.currentSpaceOnly": false, "dockflip.restoreAllMinimizedOnClick": false,
        "dockflip.fallbackToHideOnNonMinimizable": false, "dockflip.hideStatusBarIcon": true,
        "dockflip.showInDock": true, "dockflip.appLanguage": "zh_Hans",
        "dockflip.enableSettingsHotKey": false, "dockflip.settingsHotKeyKeyCode": Int(custom.keyCode),
        "dockflip.settingsHotKeyModifiersRaw": Int(custom.modifiers.rawValue),
    ], forName: name)
    let legacy = load()
    let original = DockFlipConfig(
        isEnabled: false, flipAction: .minimize, minimizeScope: .frontWindowOnly,
        fallbackToHideOnNonMinimizable: false, restoreAllMinimizedOnClick: false, currentSpaceOnly: false)
    check(legacy.applicationRules.isEmpty && legacy.configSnapshot() == original, "Upgrade keeps all explicit behavior choices")
    let app = URL(fileURLWithPath: "/Applications/Legacy/Audit.app", isDirectory: true)
    legacy.setApplicationRule(for: app, behavior: .managed)
    let upgraded = load()
    check(upgraded.configSnapshot().resolved(for: "/Applications/Other.app") == original
          && !upgraded.configSnapshot().resolved(for: app.path).isEnabled,
          "Adding a managed rule after upgrade preserves pause and unrelated settings")
    check(upgraded.hideStatusBarIcon && upgraded.showInDock && upgraded.appLanguage == "zh-Hans"
          && !upgraded.enableSettingsHotKey && upgraded.settingsHotKey == custom,
          "Upgrade retains visibility, language and the saved disabled shortcut")
    upgraded.resetToDefaults(resetHotKey: false)
    let preserved = load()
    check(preserved.configSnapshot() == DockFlipConfig() && !preserved.enableSettingsHotKey
          && preserved.settingsHotKey == custom, "Reset without a new hotkey keeps the prior shortcut and enabled state")
}
