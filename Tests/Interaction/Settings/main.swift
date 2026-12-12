import AppKit
import Darwin
import DockFlipCore

// Invalid preferences may trap during initialization. One child per input
// keeps the report and subsequent tests alive. Only use a volatile domain.
if CommandLine.arguments.count == 3 {
    signal(SIGILL) { _exit(128 + $0) }
    signal(SIGTRAP) { _exit(128 + $0) }
    let defaults = UserDefaults(suiteName: "DockFlipAudit-\(UUID().uuidString)")!
    var values: [String: Any] = [:]
    let code = Int(CommandLine.arguments[1])
    let mask = CommandLine.arguments[2]
    values["dockflip.settingsHotKeyKeyCode"] = code
    if mask != "missing" {
        values["dockflip.settingsHotKeyModifiersRaw"] = Int(mask).map { $0 as Any } ?? mask
    }
    defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
    let setting = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: false)
    guard let key = setting.settingsHotKey else {
        print("cleared")
        exit(code == -1 || !setting.enableSettingsHotKey ? 0 : 1)
    }
    let valid = ShortcutConflictDetector.validateGlobalSettingsHotKey(key, systemHotKeys: []).severity != .blocking
    print("loaded \(key.displayString)")
    let safe = valid && key.keyCode < 128 && code != -1
    // Invalid or missing data must not become a different active shortcut.
    let expected = code == 53 ? KeyCombo(keyCode: 53, modifiers: .control) : .defaultSettingsHotKey
    exit(safe && (key == expected || !setting.enableSettingsHotKey) ? 0 : 1)
}

let inputs = [
    ("missing", "missing"), ("-1", "0"), ("53", "1"),
    ("0", "missing"), ("0", "garbage"), ("0", "0"), ("0", "16"), ("0", "-1"),
    ("12", "8"), ("56", "9"), ("4294967295", "1"), ("4294967296", "1"), (String(Int.max), "1"),
]
for (code, mask) in inputs {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [code, mask]
    let pipe = Pipe()
    child.standardOutput = pipe
    child.standardError = pipe
    try child.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    child.waitUntilExit()
    let firstLine = String(decoding: data, as: UTF8.self).split(separator: "\n").first ?? ""
    compare(
        child.terminationStatus == 0, "E03 code=\(code) modifiers=\(mask)",
        "\(firstLine) exit=\(child.terminationStatus)")
}

// Exercise AppKit's own cell tracking in a window that never orders on screen.
// Only this test process receives the queued events. No CGEvent is posted.
@MainActor
func trackControl(_ control: NSControl, at fraction: CGFloat = 0.5, outside: Bool) {
    guard let window = control.window else { return }
    let center = control.convert(NSPoint(x: control.bounds.width * fraction, y: control.bounds.midY), to: nil)
    let end = outside ? NSPoint(x: center.x, y: center.y + 80) : center
    func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1)!
    }
    guard let cell = control.cell else { return }
    NSApp.postEvent(event(.leftMouseUp, at: end), atStart: true)
    if outside { NSApp.postEvent(event(.leftMouseDragged, at: end), atStart: true) }
    _ = cell.trackMouse(
        with: event(.leftMouseDown, at: center), in: control.bounds, of: control,
        untilMouseUp: type(of: cell).prefersTrackingUntilMouseUp)
}

@MainActor
func inspectControls() {
    _ = NSApplication.shared
    let suite = "DockFlipAudit-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = DockFlipSettings(userDefaults: defaults, syncsGlobalLanguage: true)
    let recorder = ShortcutRecorderController()
    recorder.attach(settings: settings, onSuspendGlobalHotKey: nil)
    for (code, mask, disable) in [
        (53, NSEvent.ModifierFlags(), false), (0, [], false),
        (12, .command, false), (13, .command, true),
    ] {
        recorder.startRecording()
        if disable { settings.enableSettingsHotKey = false }
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mask, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: UInt16(code))!
        let consumed = recorder.handleLocalEvent(key) == nil
        let severity = recorder.feedbackResult.severity
        compare(
            consumed != disable && !recorder.isRecordingGlobalHotKey
                && settings.settingsHotKey == .defaultSettingsHotKey
                && severity == (disable || code == 53 ? .none : .blocking),
            "E01 key \(code) disabled=\(disable)", "consumed=\(consumed) severity=\(severity)")
    }
    let monitor = GlobalHotKeyMonitor(onTrigger: {})
    let prior = KeyCombo(keyCode: 40, modifiers: [.control, .option, .command])
    settings.enableSettingsHotKey = true
    settings.settingsHotKey = prior
    recorder.attach(settings: settings, onSuspendGlobalHotKey: { suspended in
        if suspended { monitor.stop() }
        else if let saved = settings.settingsHotKey { monitor.start(hotKey: saved) }
    }, tryRegister: { monitor.start(hotKey: $0) })
    monitor.start(hotKey: prior)
    StubHotKeys.rejectedCode = KeyCombo.defaultSettingsHotKey.keyCode
    recorder.startRecording()
    let conflict = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control, .option, .command], timestamp: 0,
        windowNumber: 0, context: nil, characters: ".", charactersIgnoringModifiers: ".",
        isARepeat: false, keyCode: UInt16(KeyCombo.defaultSettingsHotKey.keyCode))!
    _ = recorder.handleLocalEvent(conflict)
    func preservedOldShortcut() -> Bool {
        settings.settingsHotKey == prior && DockFlipSettings(userDefaults: defaults).settingsHotKey == prior
            && Array(StubHotKeys.active.values) == [prior.keyCode] && recorder.feedbackResult.severity == .blocking
    }
    compare(preservedOldShortcut(), "E01 rejected new shortcut preserves old registration and preference")
    compare(!recorder.resetGlobalSettingsHotKey() && preservedOldShortcut(), "E01 rejected reset preserves old shortcut")
    StubHotKeys.rejectedCode = nil
    compare(recorder.resetGlobalSettingsHotKey() && settings.settingsHotKey == .defaultSettingsHotKey
            && Array(StubHotKeys.active.values) == [KeyCombo.defaultSettingsHotKey.keyCode],
            "E01 successful change replaces only the prior shortcut")
    monitor.stop()

    let login = LaunchAtLoginManager()
    login.setEnabled(true)
    compare(login.needsApproval && login.isRequested, "E02 pending registration is visible")
    login.setEnabled(false)
    compare(!login.isRequested && StubLoginService.mainApp.status == .notRegistered, "E02 pending registration can be cancelled")
    StubLoginService.mainApp.rejectRegistration = true
    login.setEnabled(true)
    compare(!login.isRequested && login.lastErrorMessage != nil, "E02 failed request explains the error")
    StubLoginService.mainApp.status = .enabled
    login.refreshStatus()
    compare(login.isRequested && !login.needsApproval && login.lastErrorMessage == nil, "E02 approved externally")
    func flatten(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(flatten) }
    for lang in ["zh-Hans", "en"] {
        settings.appLanguage = lang
        settings.isEnabled = false
        settings.flipAction = .hide
        var authorize = false
        var quit = false
        var opened = false
        let pop = StatusPopoverViewController(
            settings: settings, isTrusted: true, isRunning: false,
            onOpenSettings: { opened = true }, onOpenOnboarding: { authorize = true }, onQuit: { quit = true })
        let url = URL(fileURLWithPath: "/Applications/Studio/Editor.app", isDirectory: true)
        let appName = lang == "en" ? "Professional Editor With An Extraordinarily Long Name" : "超长应用名称的专业音频视频编辑工具增强版"
        pop.ruleTarget = (url, appName)
        var managed = false
        pop.onManageRules = { managed = true }
        let root = pop.view
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: pop.preferredContentSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }
        root.layoutSubtreeIfNeeded()
        var views: [NSView] { flatten(root) }
        func button(_ key: String) -> NSButton? {
            views.compactMap { $0 as? NSButton }.first { $0.title == L10n.string(key) }
        }
        func containsControl(_ view: NSView) -> Bool {
            view.window === window && root.bounds.contains(view.convert(view.bounds, to: root)) && !view.isHiddenOrHasHiddenAncestor
        }
        guard let modes = views.compactMap({ $0 as? NSSegmentedControl }).first,
              let openButton = button("menu.settings"), let quitButton = button("action.quit_app") else {
            compare(false, "E05 \(lang) native actions missing")
            continue
        }
        if let picker = views.compactMap({ $0 as? NSPopUpButton }).first {
            func pick(_ raw: String?) {
                let index = picker.itemArray.firstIndex { ($0.representedObject as? String) == raw }
                picker.selectItem(at: index ?? -1)
                picker.sendAction(picker.action, to: picker.target)
            }
            let labels = NSAccessibility.unignoredChildren(from: [picker])
                .compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityLabel() }
            let label = L10n.format("rules.action", appName)
            compare(labels.contains(label), "Rules \(lang) accessibility exposes the complete application name")
            pick("managed")
            compare(settings.applicationRule(for: url)?.behavior == .managed, "Rules \(lang) apply to pinned target")
            pick("manage")
            compare(managed && settings.applicationRule(for: url)?.behavior == .managed,
                    "Rules \(lang) managing does not mutate")
            pick(nil)
            compare(settings.applicationRule(for: url) == nil, "Rules \(lang) revert to global preference")
            let name = views.compactMap { $0 as? NSTextField }.first { $0.stringValue == appName }
            let noOverlap = name.map { $0.convert($0.bounds, to: root).maxX < picker.convert(picker.bounds, to: root).minX } ?? false
            compare(name?.lineBreakMode == .byTruncatingMiddle && name?.toolTip == url.path && noOverlap
                && picker.frame.width > 100 && containsControl(picker), "Rules \(lang) long name leaves picker usable")
            settings.setApplicationRule(for: url, behavior: .managed)
            pop.updateStatus(isTrusted: true, isRunning: false)
            compare(picker.title == ApplicationBehavior.managed.title, "Rules \(lang) current app reflects external changes")
            settings.removeApplicationRule(for: url)
        } else { compare(false, "Rule picker missing") }
        guard let toggle = views.compactMap({ $0 as? NSSwitch }).first else {
            compare(false, "A04 enable switch missing")
            continue
        }
        compare(toggle.state == .off && toggle.toolTip == L10n.string("popover.toggle.resume_help"),
                "A04 \(lang) paused switch offers to resume")
        toggle.state = .on
        toggle.sendAction(toggle.action, to: toggle.target)
        pop.updateStatus(isTrusted: true, isRunning: true)
        func hasLabel(_ key: String) -> Bool {
            views.contains { ($0 as? NSTextField)?.stringValue == L10n.string(key) }
        }
        compare(settings.isEnabled && hasLabel("status.active"), "A04 \(lang) running after resume")
        pop.updateStatus(isTrusted: false, isRunning: false)
        root.layoutSubtreeIfNeeded()
        let grant = button("action.authorize")
        compare(toggle.isHidden && hasLabel("status.permission_needed") && grant?.keyEquivalent == "\r"
                && grant.map(containsControl) == true, "A02 \(lang) prompt on revoke")
        grant?.performClick(nil)
        compare(authorize, "A02 \(lang) authorization button opens onboarding")
        pop.updateStatus(isTrusted: true, isRunning: false)
        compare(!toggle.isHidden && hasLabel("status.stopped"), "A04 \(lang) installation failed")
        var retried = false
        pop.onRetry = { retried = true }
        let retry = button("action.retry")
        if let retry, !retry.isHidden { retry.performClick(nil) }
        compare(retried, "A04 \(lang) retry available while stopped")
        pop.updateStatus(isTrusted: true, isRunning: true)
        compare(retry?.isHidden == true, "A04 \(lang) retry disappears after success")
        let buttons = [openButton, quitButton]
        let group = NSAccessibility.unignoredChildren(from: [modes]).compactMap { $0 as? NSAccessibilityProtocol }.first
        let segments = (group?.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
        let exposed = NSAccessibility.unignoredChildren(from: buttons).compactMap { $0 as? NSAccessibilityProtocol }
        let names = (segments + exposed).compactMap { $0.accessibilityLabel() }
        let expected = [FlipAction.hide.title, FlipAction.minimize.title, L10n.string("menu.settings"), L10n.string("action.quit_app")]
        compare(names == expected && group?.accessibilityLabel() == L10n.string("rules.default.action"),
                "E05 \(lang) four named actions", "\(names)")
        compare(modes.trackingMode == .selectOne && modes.segmentCount == 2 && modes.segmentDistribution == .fillEqually
            && modes.selectedSegment == 0 && segments.allSatisfy { $0.accessibilityRole() == .radioButton },
            "E05 \(lang) modes expose native single selection")
        let controls: [NSControl] = [modes, openButton, quitButton]
        compare(controls.allSatisfy { $0.bounds.height >= 24 && $0.bounds.width >= 44 && containsControl($0) }
                && modes.bounds.width >= 88, "E05 \(lang) each popover action has a visible hit area")
        let cancellable = controls.allSatisfy {
            let mask = NSEvent.EventTypeMask(rawValue: UInt64($0.sendAction(on: .leftMouseUp)))
            _ = $0.sendAction(on: mask)
            return mask.contains(.leftMouseUp) && !mask.contains(.leftMouseDown)
        }
        compare(cancellable && !quit, "A04 \(lang) all actions defer until mouse-up")
        trackControl(quitButton, outside: true)
        compare(!quit, "A04 \(lang) release outside cancels quit")
        trackControl(quitButton, outside: false)
        compare(quit, "A04 \(lang) release inside triggers quit")
        quit = false
        trackControl(modes, at: 0.75, outside: true)
        compare(settings.flipAction == .hide, "A04 \(lang) release outside cancels mode switch")
        trackControl(modes, at: 0.75, outside: false)
        compare(settings.flipAction == .minimize, "A04 \(lang) release inside selects minimize")
        _ = segments.first?.accessibilityPerformPress()
        compare(settings.flipAction == .hide, "E05 \(lang) assistive technology selects hide")
        _ = segments.last?.accessibilityPerformPress()
        exposed.forEach { _ = $0.accessibilityPerformPress() }
        compare(quit && opened && settings.flipAction == .minimize, "A04 \(lang) accessibility presses trigger actions")
        let states = segments.compactMap { $0.accessibilityValue() as? Bool }
        compare(states == [false, true], "E05 \(lang) selected mode is available to assistive technology")
        opened = false
        quit = false
        func sendShortcut(_ key: String, _ code: UInt16) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
            return root.performKeyEquivalent(with: event)
        }
        compare(sendShortcut(",", 43) && opened && !quit, "E05 \(lang) Command-comma opens settings")
        compare(sendShortcut("q", 12) && quit, "E05 \(lang) Command-Q quits")
        for theme: NSAppearance.Name in [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            guard let appearance = NSAppearance(named: theme) else {
                compare(false, "E05 \(lang) missing appearance \(theme.rawValue)")
                continue
            }
            window.appearance = appearance
            root.layoutSubtreeIfNeeded()
            // Content must leave the system popover material unobstructed.
            let family = appearance.bestMatch(from: [.aqua, .darkAqua])
            let inherited = controls.allSatisfy {
                $0.appearance == nil && $0.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == family
            }
            compare(!(root is NSVisualEffectView) && !root.isOpaque && root.appearance == nil
                    && family != nil && inherited
                    && modes.selectedSegmentBezelColor == nil && modes.selectedSegment == 1
                    && controls.allSatisfy(containsControl) && root.frame.size == pop.preferredContentSize
                    && modes.frame.width >= modes.intrinsicContentSize.width,
                    "E05 \(lang) theme \(theme.rawValue) preserves native controls and selection",
                    "resolved=\(appearance.name.rawValue) controls=\(modes.effectiveAppearance.name.rawValue)")
        }
        let plain = StatusPopoverViewController(
            settings: settings, isTrusted: true, isRunning: true, onOpenSettings: {}, onOpenOnboarding: {}, onQuit: {})
        let plainViews = flatten(plain.view)
        compare(!plainViews.contains { $0 is NSPopUpButton }
                && plainViews.contains { ($0 as? NSTextField)?.stringValue == L10n.string("popover.mode.label") }
                && plain.preferredContentSize.height < pop.preferredContentSize.height,
                "Rules \(lang) no target omits app picker and its space")
    }
}

MainActor.assumeIsolated { inspectControls() }
let language = L10n.resolveLocalizationCode(
    preferredLanguages: ["ja-JP", "zh-CN"],
    availableLocalizations: L10n.availableLocalizations)
compare(language == "zh-Hans", "E04 first supported language", language)
finish()
