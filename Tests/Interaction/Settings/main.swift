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
    settings.enableSettingsHotKey = true
    for code: UInt16 in [48, 51, 117] {
        settings.settingsHotKey = .defaultSettingsHotKey
        recorder.startRecording()
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: code)!
        let forwarded = recorder.handleLocalEvent(key) != nil
        compare(forwarded == (code == 48) && !recorder.isRecordingGlobalHotKey
                && settings.settingsHotKey == (code == 48 ? .defaultSettingsHotKey : nil),
                "E01 Tab keeps focus navigation, Delete clears shortcut (\(code))")
    }
    let monitor = GlobalHotKeyMonitor(onTrigger: {})
    let prior = KeyCombo(keyCode: 40, modifiers: [.control, .option, .command])
    settings.enableSettingsHotKey = true
    settings.settingsHotKey = prior
    recorder.attach(settings: settings, onSuspendGlobalHotKey: { suspended in
        if suspended { monitor.stop() }
        else if settings.enableSettingsHotKey, let saved = settings.settingsHotKey { monitor.start(hotKey: saved) }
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

    // General allows recording directly from a disabled shortcut. Only a valid change enables it.
    settings.enableSettingsHotKey = false
    settings.settingsHotKey = prior
    StubHotKeys.rejectedCode = KeyCombo.defaultSettingsHotKey.keyCode
    recorder.startRecording()
    _ = recorder.handleLocalEvent(conflict)
    compare(!settings.enableSettingsHotKey && settings.settingsHotKey == prior && StubHotKeys.active.isEmpty
            && recorder.feedbackResult.severity == .blocking, "E01 disabled shortcut stays off after conflict")
    StubHotKeys.rejectedCode = nil
    recorder.startRecording()
    _ = recorder.handleLocalEvent(conflict)
    compare(settings.enableSettingsHotKey && settings.settingsHotKey == .defaultSettingsHotKey
            && Array(StubHotKeys.active.values) == [KeyCombo.defaultSettingsHotKey.keyCode],
            "E01 recording directly from disabled enables the accepted shortcut")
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
}

MainActor.assumeIsolated { inspectControls() }
let language = L10n.resolveLocalizationCode(
    preferredLanguages: ["ja-JP", "zh-CN"],
    availableLocalizations: L10n.availableLocalizations)
compare(language == "zh-Hans", "E04 first supported language", language)
finish()
