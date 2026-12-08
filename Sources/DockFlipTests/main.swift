import CoreGraphics
import DockFlipCore
import Foundation

private var passedCount = 0
private var failedCount = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if condition() {
        passedCount += 1
    } else {
        failedCount += 1
        fputs("❌ FAIL [\(file):\(line)] \(message)\n", stderr)
    }
}

private func runTest(_ name: String, _ body: () -> Void) {
    print("▶ \(name)")
    body()
}

// MARK: - 1. Dock Geometry & Pre-Filter Tests

runTest("DockHitZoneTester - Bottom / Left / Right & Multi-Monitor") {
    let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let external = CGRect(x: 1728, y: 0, width: 2560, height: 1440)

    let bottomZones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [primary, external],
        orientation: .bottom,
        bandThickness: 200
    )
    expect(bottomZones.count == 2, "Should compute one Dock zone per screen")
    expect(DockHitZoneTester.contains(point: CGPoint(x: 864, y: 1100), in: bottomZones), "Bottom of primary screen should hit Dock zone")
    expect(DockHitZoneTester.contains(point: CGPoint(x: 2400, y: 1420), in: bottomZones), "Bottom of external screen should hit Dock zone")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 864, y: 500), in: bottomZones), "Center of primary screen must fast-reject")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 2400, y: 600), in: bottomZones), "Center of external screen must fast-reject")

    let leftZones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [primary],
        orientation: .left,
        bandThickness: 200
    )
    expect(DockHitZoneTester.contains(point: CGPoint(x: 32, y: 550), in: leftZones), "Left edge should hit left Dock zone")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 400, y: 550), in: leftZones), "Middle area must not hit left Dock zone")

    let rightZones = DockHitZoneTester.computeDockZones(
        screenQuartzRects: [primary],
        orientation: .right,
        bandThickness: 200
    )
    expect(DockHitZoneTester.contains(point: CGPoint(x: 1700, y: 550), in: rightZones), "Right edge should hit right Dock zone")
    expect(!DockHitZoneTester.contains(point: CGPoint(x: 1200, y: 550), in: rightZones), "Middle area must not hit right Dock zone")
}

// MARK: - 2. Click Decision Engine Tests

runTest("DockClickDecisionEngine - Hide & Minimize Decisions") {
    let engine = DockClickDecisionEngine(debounceInterval: 0.18)
    let activeVisibleApp = DockClickedAppSnapshot(
        pid: 4242,
        isRunning: true,
        isFrontmost: true,
        isHidden: false,
        hasVisibleWindowOnCurrentSpace: true
    )

    let hideConfig = DockFlipConfig(isEnabled: true, flipAction: .hide, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true)
    let d1 = engine.evaluate(
        event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.0),
        clickedApp: activeVisibleApp,
        config: hideConfig
    )
    expect(d1 == .flip(pid: 4242, action: .hide, minimizeScope: .allWindows, fallbackToHide: true), "Active visible app should trigger .hide")

    // Debounce within 180ms for same PID
    let dDebounce = engine.evaluate(
        event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.10),
        clickedApp: activeVisibleApp,
        config: hideConfig
    )
    expect(dDebounce == .passThrough, "Rapid click within debounce interval should pass through")

    // After debounce interval with minimize mode
    let minConfig = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .frontWindowOnly, fallbackToHideOnNonMinimizable: false)
    let d2 = engine.evaluate(
        event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.25),
        clickedApp: activeVisibleApp,
        config: minConfig
    )
    expect(d2 == .flip(pid: 4242, action: .minimize, minimizeScope: .frontWindowOnly, fallbackToHide: false), "After debounce, minimize config should trigger .minimize")
}

runTest("DockClickDecisionEngine - PassThrough Edge Cases") {
    let engine = DockClickDecisionEngine(debounceInterval: 0.18)
    let config = DockFlipConfig(isEnabled: true, flipAction: .hide)
    let activeVisibleApp = DockClickedAppSnapshot(
        pid: 1001,
        isRunning: true,
        isFrontmost: true,
        isHidden: false,
        hasVisibleWindowOnCurrentSpace: true
    )

    // Disabled config
    let disabledConfig = DockFlipConfig(isEnabled: false, flipAction: .hide)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 1.0), clickedApp: activeVisibleApp, config: disabledConfig) == .passThrough,
        "Disabled config must pass through"
    )

    // Modifier keys preserved
    for mod in [ModifierKeyMask.command, .option, .control, .shift] {
        expect(
            engine.evaluate(event: DockClickEventSnapshot(modifiers: mod, clickCount: 1, timestamp: 2.0), clickedApp: activeVisibleApp, config: config) == .passThrough,
            "Modifier \(mod.displayName) click must pass through"
        )
    }

    // Double click preserved
    expect(
        engine.evaluate(event: DockClickEventSnapshot(modifiers: [], clickCount: 2, timestamp: 3.0), clickedApp: activeVisibleApp, config: config) == .passThrough,
        "Double click must pass through"
    )

    // Background (non-frontmost) app must pass through to activate
    let backgroundApp = DockClickedAppSnapshot(pid: 1002, isRunning: true, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: true)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 4.0), clickedApp: backgroundApp, config: config) == .passThrough,
        "Non-frontmost app must pass through so Dock activates it"
    )

    // Hidden app must pass through to unhide
    let hiddenApp = DockClickedAppSnapshot(pid: 1003, isRunning: true, isFrontmost: true, isHidden: true, hasVisibleWindowOnCurrentSpace: false)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 5.0), clickedApp: hiddenApp, config: config) == .passThrough,
        "Hidden app must pass through so Dock unhides it"
    )

    // Frontmost app with all windows minimized/closed/other space must pass through to restore/open
    let noVisibleWinApp = DockClickedAppSnapshot(pid: 1004, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: false)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 6.0), clickedApp: noVisibleWinApp, config: config) == .passThrough,
        "Frontmost app with no visible window on current Space must pass through"
    )

    // Not running app must pass through to launch
    let notRunningApp = DockClickedAppSnapshot(pid: 0, isRunning: false, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: false)
    expect(
        engine.evaluate(event: DockClickEventSnapshot(timestamp: 7.0), clickedApp: notRunningApp, config: config) == .passThrough,
        "Non-running app must pass through to launch"
    )
}

runTest("DockClickDecisionEngine - Release Trigger, Drag & Long-Press Protection") {
    let engine = DockClickDecisionEngine(debounceInterval: 0.18, maxDragDistancePt: DockClickDecisionEngine.defaultMaxDragDistancePt, maxClickDurationSeconds: 0.45)
    let config = DockFlipConfig(isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true)
    let app = DockClickedAppSnapshot(pid: 5555, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true)

    // 1. Dragging > 14pt cancels flip and does NOT consume debounce; minor <= 14pt click jitter is tolerated
    let pDrag = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 20.0),
        downLocation: CGPoint(x: 500, y: 1080),
        clickedApp: app,
        config: config
    )
    expect(pDrag != nil, "Valid press should create PendingDockClick")
    expect(DockClickDecisionEngine.defaultMaxDragDistancePt == 14.0, "Default drag tolerance should be 14pt")
    expect(engine.isDragExceeded(from: CGPoint(x: 500, y: 1080), to: CGPoint(x: 520, y: 1080)), "20pt move should be detected as drag")
    expect(!engine.isDragExceeded(from: CGPoint(x: 500, y: 1080), to: CGPoint(x: 508, y: 1085)), "9.4pt click jitter should NOT be treated as drag")
    if let pDrag = pDrag {
        let dragResult = engine.evaluateRelease(pending: pDrag, upLocation: CGPoint(x: 525, y: 1080), upTime: 20.12)
        expect(dragResult == .passThrough, "Release after drag must passThrough")
    }

    // 2. Long press > 0.45s cancels flip (preserves Dock hold context menu)
    let pHold = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 21.0),
        downLocation: CGPoint(x: 500, y: 1080),
        clickedApp: app,
        config: config
    )
    expect(pHold != nil, "Press after cancelled drag must still be accepted")
    if let pHold = pHold {
        let holdResult = engine.evaluateRelease(pending: pHold, upLocation: CGPoint(x: 501, y: 1080), upTime: 21.60)
        expect(holdResult == .passThrough, "Release after long press (>0.45s) must passThrough")
    }

    // 3. Clean click and release (small jitter <= 14pt, duration <= 0.45s) triggers flip
    let pClick = engine.evaluatePress(
        event: DockClickEventSnapshot(timestamp: 22.0),
        downLocation: CGPoint(x: 500, y: 1080),
        clickedApp: app,
        config: config
    )
    expect(pClick != nil, "Clean click press should be accepted")
    if let pClick = pClick {
        let clickResult = engine.evaluateRelease(pending: pClick, upLocation: CGPoint(x: 507, y: 1084), upTime: 22.09)
        expect(clickResult == .flip(pid: 5555, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true), "Clean release must trigger .minimize")
    }
}

runTest("SystemAppFlipper - Self-Process Safety & Bounce Recovery Protocol") {
    let flipper = SystemAppFlipper()
    expect((flipper as Any) is BounceRecoverableAppFlipping, "SystemAppFlipper must conform to BounceRecoverableAppFlipping")
    let receipt = FlipReceipt(pid: ProcessInfo.processInfo.processIdentifier, appliedAction: .minimize)
    expect(flipper.recoverIfBounced(receipt: receipt) == false, "Self-process bounce recovery must be a safe no-op")
}

// MARK: - 3. Settings Persistence & Defaults Tests

runTest("DockFlipSettings - Persistence, Snapshot & Reset") {
    let suiteName = "com.dockflip.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        expect(false, "Failed to create isolated UserDefaults suite")
        return
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let s1 = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
    expect(s1.isEnabled == true, "Default isEnabled should be true")
    expect(s1.flipAction == .hide, "Default flipAction should be .hide")
    expect(s1.minimizeScope == .allWindows, "Default minimizeScope should be .allWindows")
    expect(s1.settingsHotKey == .defaultSettingsHotKey, "Default hotkey should be ⌃⌥⌘.")

    s1.flipAction = .minimize
    s1.minimizeScope = .frontWindowOnly
    s1.fallbackToHideOnNonMinimizable = false
    s1.hideStatusBarIcon = true
    s1.showInDock = true

    let snapshot = s1.configSnapshot()
    expect(snapshot.flipAction == .minimize, "Snapshot should reflect updated flipAction")
    expect(snapshot.minimizeScope == .frontWindowOnly, "Snapshot should reflect updated minimizeScope")
    expect(snapshot.fallbackToHideOnNonMinimizable == false, "Snapshot should reflect fallback setting")

    let s2 = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
    expect(s2.flipAction == .minimize, "Persisted flipAction should reload")
    expect(s2.minimizeScope == .frontWindowOnly, "Persisted minimizeScope should reload")
    expect(s2.fallbackToHideOnNonMinimizable == false, "Persisted fallback setting should reload")
    expect(s2.hideStatusBarIcon == true, "Persisted hideStatusBarIcon should reload")
    expect(s2.showInDock == true, "Persisted showInDock should reload")

    s2.resetToDefaults()
    expect(s2.flipAction == .hide, "Reset should restore .hide")
    expect(s2.minimizeScope == .allWindows, "Reset should restore .allWindows")
    expect(s2.fallbackToHideOnNonMinimizable == true, "Reset should restore fallback true")
    expect(s2.hideStatusBarIcon == false, "Reset should restore hideStatusBarIcon false")
    expect(s2.showInDock == false, "Reset should restore showInDock false")
}

// MARK: - 4. Shortcuts & Conflict Detection Tests

runTest("ShortcutConflictDetector - Validation & Series Compatibility") {
    let defaultKey = KeyCombo.defaultSettingsHotKey
    expect(defaultKey.displayString == "⌃⌥⌘.", "Default settings hotkey should be ⌃⌥⌘. (distinct from TopSwitch's ⌃⌥⌘,)")
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(defaultKey, systemHotKeys: []).severity == .none,
        "Default hotkey must have no conflicts"
    )

    let cmdQ = KeyCombo(keyCode: 12, modifiers: [.command])
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(cmdQ, systemHotKeys: []).severity == .blocking,
        "⌘Q must be blocked as reserved"
    )

    let plainA = KeyCombo(keyCode: 0, modifiers: [])
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(plainA, systemHotKeys: []).severity == .blocking,
        "Unmodified letter key must be blocked"
    )

    let customSystem = [SystemHotKeyEntry(name: "Test Spotlight", combo: KeyCombo(keyCode: 49, modifiers: [.option]))]
    expect(
        ShortcutConflictDetector.validateGlobalSettingsHotKey(KeyCombo(keyCode: 49, modifiers: [.option]), systemHotKeys: customSystem).severity == .blocking,
        "Active system hotkey must be blocked"
    )
}

// MARK: - 5. Localization Completeness Tests

runTest("L10n - Bilingual Key Parity & Resolution") {
    let available = L10n.availableLocalizations
    expect(available.contains("en"), "en localization must be bundled")
    expect(available.contains("zh-Hans"), "zh-Hans localization must be bundled")

    expect(
        L10n.resolveLocalizationCode(preferredLanguages: ["zh-Hans-CN", "en-US"], availableLocalizations: available) == "zh-Hans",
        "zh-Hans-CN should resolve to zh-Hans"
    )
    expect(
        L10n.resolveLocalizationCode(preferredLanguages: ["en-GB"], availableLocalizations: available) == "en",
        "en-GB should resolve to en"
    )
    expect(
        L10n.resolveLocalizationCode(preferredLanguages: ["ja-JP"], availableLocalizations: available) == "en",
        "Unsupported language should fallback to en"
    )

    guard let enDict = L10n.stringsDictionary(forLocalization: "en"),
          let zhDict = L10n.stringsDictionary(forLocalization: "zh-Hans") else {
        expect(false, "Both en and zh-Hans Localizable.strings must load")
        return
    }

    let enKeys = Set(enDict.keys)
    let zhKeys = Set(zhDict.keys)
    expect(enKeys == zhKeys, "en and zh-Hans must have identical key sets (missing in zh: \(enKeys.subtracting(zhKeys)), extra in zh: \(zhKeys.subtracting(enKeys)))")
    expect(enDict.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "No empty en strings")
    expect(zhDict.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, "No empty zh-Hans strings")
}

print("\n===============================")
print("DockFlipTests: \(passedCount) passed, \(failedCount) failed")
print("===============================")
exit(failedCount == 0 ? 0 : 1)
